#!/usr/bin/env python3
"""
gen_frames.py - generator frame golden untuk proyek Ethernet switching core.

Satu script ini menjadi SATU-SATUNYA sumber frame uji. Keluarannya dipakai oleh
testbench (simulasi) dan oleh ROM demo (board), sehingga hasil simulasi dan hasil
board bisa dibandingkan langsung.

Yang dilakukan script:
  1. Membuat frame Ethernet II (dst, src, EtherType, payload, padding ke 60 byte)
     lalu menambahkan FCS (CRC-32) dengan byte terendah dikirim lebih dulu.
  2. Membuat varian dengan FCS sengaja dirusak (satu bit di payload di-flip).
  3. Menjalankan model referensi switch (learning + lookup + flood + filter)
     untuk menghitung hasil yang DIHARAPKAN tiap frame.
  4. Membandingkan hasil model dengan tabel skenario di dokumen struktur proyek
     (self-check, hanya untuk N_PORTS = 4).
  5. Menulis:
       sim/vectors/ethernet_frames.txt          -> untuk testbench
       src/rtl/demo/frame_rom_data_pkg.vhd      -> untuk frame_rom di board

Pemakaian (dari root repo):
    python tools/gen_frames.py
    python tools/gen_frames.py --ports 4 --table-size 16
    python tools/gen_frames.py --dry-run          # hanya cek + cetak tabel

Format baris ethernet_frames.txt (dipisah spasi, baris '#' = komentar):
    idx ingress exp_mask exp_status exp_action fcs_ok frame_hex
      idx        : nomor frame (desimal)
      ingress    : port masuk (desimal)
      exp_mask   : egress mask, 2 digit hex (bit i = port i)
      exp_status : OK | CRC_ERROR | RUNT | OVERSIZE
      exp_action : FORWARD | FLOOD | FILTER | DROP
      fcs_ok     : 1 jika FCS frame benar, 0 jika salah
      frame_hex  : seluruh frame termasuk FCS, tanpa spasi

Catatan kebijakan model (harus sama dengan implementasi VHDL):
  * Urutan pemeriksaan: panjang (RUNT/OVERSIZE) lebih dulu, baru CRC.
  * Frame tidak valid TIDAK dipelajari (tidak mengubah MAC table).
  * Source multicast/broadcast tidak dipelajari.
  * Source dipelajari SEBELUM lookup destination.
  * Jika MAC table penuh, source baru tidak dipelajari (entri lama tetap).
  * Destination multicast/broadcast di-flood.
"""
from __future__ import annotations

import argparse
import sys
import zlib
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_VECTORS = ROOT / "sim" / "vectors" / "ethernet_frames.txt"
DEFAULT_ROM_PKG = ROOT / "src" / "rtl" / "demo" / "frame_rom_data_pkg.vhd"

# Konstanta frame (sama dengan switch_pkg.vhd)
HEADER_BYTES = 14
FCS_BYTES = 4
MIN_FRAME_BYTES = 64     # termasuk FCS
MAX_FRAME_BYTES = 1518   # termasuk FCS
ETHERTYPE = 0x88B5       # EtherType eksperimental lokal (IEEE 802)
BROADCAST = bytes([0xFF] * 6)
MULTICAST_EXAMPLE = bytes([0x01, 0x00, 0x5E, 0x00, 0x00, 0x01])

# Konstanta ROM
ROM_SLOTS = 16           # sesuai SW[3:0] pada board


# ----------------------------------------------------------------------------
# CRC-32
# ----------------------------------------------------------------------------
def crc32_bitwise(data: bytes, init: int = 0xFFFFFFFF, xor_out: int = 0xFFFFFFFF) -> int:
    """Implementasi bitwise reflected, independen dari zlib (untuk cross-check)."""
    crc = init
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xEDB88320 if crc & 1 else 0)
    return crc ^ xor_out


def fcs_of(body: bytes) -> bytes:
    """FCS untuk body frame; byte terendah dikirim lebih dulu."""
    return zlib.crc32(body).to_bytes(4, "little")


def fcs_ok(frame: bytes) -> bool:
    return len(frame) >= FCS_BYTES and fcs_of(frame[:-FCS_BYTES]) == frame[-FCS_BYTES:]


def selftest_crc() -> None:
    assert crc32_bitwise(b"123456789") == 0xCBF43926, "CRC check value salah"
    assert zlib.crc32(b"123456789") == 0xCBF43926
    assert crc32_bitwise(b"\x00") == 0xD202EF8D
    msg = b"123456789"
    with_fcs = msg + fcs_of(msg)
    # residue: register sebelum final XOR untuk frame yang benar
    assert crc32_bitwise(with_fcs, xor_out=0) == 0xDEBB20E3, "residue salah"
    assert fcs_ok(with_fcs)


# ----------------------------------------------------------------------------
# Pembuatan frame
# ----------------------------------------------------------------------------
def mac(n: int) -> bytes:
    """MAC unicast lokal 02:00:00:00:00:nn."""
    return bytes([0x02, 0x00, 0x00, 0x00, 0x00, n & 0xFF])


def make_payload(seed: int, length: int) -> bytes:
    return bytes(((seed * 16) + i) & 0xFF for i in range(length))


def build_frame(dst: bytes, src: bytes, payload: bytes,
                ethertype: int = ETHERTYPE, pad: bool = True,
                corrupt: bool = False) -> bytes:
    body = dst + src + ethertype.to_bytes(2, "big") + payload
    if pad and len(body) < MIN_FRAME_BYTES - FCS_BYTES:
        body += bytes(MIN_FRAME_BYTES - FCS_BYTES - len(body))
    frame = bytearray(body + fcs_of(body))
    if corrupt:
        frame[HEADER_BYTES + 4] ^= 0x01   # flip 1 bit di payload; FCS tetap lama
    return bytes(frame)


@dataclass
class TestFrame:
    index: int
    name: str
    ingress: int
    data: bytes
    in_rom: bool = True
    # diisi oleh model referensi
    mask: int = 0
    status: str = ""
    action: str = ""
    fcs_valid: bool = False


def build_frames() -> list[TestFrame]:
    A, B, C, D, E, F = (mac(0x0A + i) for i in range(6))

    # (nama, ingress, dst, src, corrupt)
    scenario = [
        ("A->B, B belum dikenal",       0, B, A, False),   # 0
        ("B->A",                        2, A, B, False),   # 1
        ("C->broadcast",                1, BROADCAST, C, False),  # 2
        ("A->B, known unicast",         0, B, A, False),   # 3
        ("D->A, A di port yang sama",   0, A, D, False),   # 4
        ("E->B, FCS salah",             1, B, E, True),    # 5
        ("F->E, E tidak dipelajari",    3, E, F, False),   # 6
        ("A->B, A pindah ke port 3",    3, B, A, False),   # 7
        ("C->A, A sekarang di port 3",  1, A, C, False),   # 8
    ]

    frames: list[TestFrame] = []
    for i, (name, ingress, dst, src, corrupt) in enumerate(scenario):
        data = build_frame(dst, src, make_payload(i, 46), corrupt=corrupt)
        frames.append(TestFrame(i, name, ingress, data, in_rom=True))

    # Frame tambahan: hanya untuk simulasi (tidak masuk ROM board)
    extras = [
        ("runt 38 byte, FCS benar",      0,
         build_frame(B, A, make_payload(9, 20), pad=False)),
        ("oversize 1600 byte, FCS benar", 1,
         build_frame(B, C, make_payload(10, 1582), pad=False)),
        ("multicast dari F",             2,
         build_frame(MULTICAST_EXAMPLE, F, make_payload(11, 46))),
        ("ukuran maksimum 1518 byte",    0,
         build_frame(mac(0x20), A, make_payload(12, 1500), pad=False)),
    ]
    for name, ingress, data in extras:
        frames.append(TestFrame(len(frames), name, ingress, data, in_rom=False))

    return frames


# ----------------------------------------------------------------------------
# Model referensi switch
# ----------------------------------------------------------------------------
class SwitchModel:
    def __init__(self, n_ports: int, table_size: int) -> None:
        self.n_ports = n_ports
        self.table_size = table_size
        self.table: dict[bytes, int] = {}

    def _flood_mask(self, ingress: int) -> int:
        full = (1 << self.n_ports) - 1
        return full & ~(1 << ingress)

    def process(self, frame: bytes, ingress: int) -> tuple[int, str, str]:
        n = len(frame)
        if n < MIN_FRAME_BYTES:
            return 0, "RUNT", "DROP"
        if n > MAX_FRAME_BYTES:
            return 0, "OVERSIZE", "DROP"
        if not fcs_ok(frame):
            return 0, "CRC_ERROR", "DROP"

        dst, src = frame[0:6], frame[6:12]

        # Learning (sebelum lookup)
        src_is_group = bool(src[0] & 0x01)
        if not src_is_group:
            if src in self.table or len(self.table) < self.table_size:
                self.table[src] = ingress

        # Lookup / forwarding
        if dst[0] & 0x01:                      # multicast atau broadcast
            return self._flood_mask(ingress), "OK", "FLOOD"
        if dst in self.table:
            port = self.table[dst]
            if port == ingress:
                return 0, "OK", "FILTER"
            return 1 << port, "OK", "FORWARD"
        return self._flood_mask(ingress), "OK", "FLOOD"


def run_model(frames: list[TestFrame], n_ports: int, table_size: int) -> None:
    model = SwitchModel(n_ports, table_size)
    for f in frames:
        f.mask, f.status, f.action = model.process(f.data, f.ingress)
        f.fcs_valid = fcs_ok(f.data)


# Tabel skenario dari dokumen struktur proyek (N_PORTS = 4):
# (egress mask, status, action) untuk frame 0..8
DOC_EXPECTED = [
    (0b1110, "OK",        "FLOOD"),     # 0 flood ke P1,P2,P3
    (0b0001, "OK",        "FORWARD"),   # 1 hanya P0
    (0b1101, "OK",        "FLOOD"),     # 2 broadcast ke P0,P2,P3
    (0b0100, "OK",        "FORWARD"),   # 3 hanya P2
    (0b0000, "OK",        "FILTER"),    # 4 filter
    (0b0000, "CRC_ERROR", "DROP"),      # 5 drop
    (0b0111, "OK",        "FLOOD"),     # 6 flood ke P0,P1,P2
    (0b0100, "OK",        "FORWARD"),   # 7 hanya P2
    (0b1000, "OK",        "FORWARD"),   # 8 hanya P3
]


def check_against_doc(frames: list[TestFrame]) -> None:
    for f, exp in zip(frames, DOC_EXPECTED):
        got = (f.mask, f.status, f.action)
        assert got == exp, (
            f"frame {f.index} ({f.name}): model={got} tetapi dokumen={exp}")


# ----------------------------------------------------------------------------
# Penulisan keluaran
# ----------------------------------------------------------------------------
def write_vectors(path: Path, frames: list[TestFrame], n_ports: int, table_size: int) -> None:
    lines = [
        "# GENERATED FILE - jangan diedit. Ubah tools/gen_frames.py lalu jalankan ulang.",
        f"# n_ports={n_ports} table_size={table_size}",
        "# Kolom: idx ingress exp_mask exp_status exp_action fcs_ok frame_hex",
        "# Frame dijalankan BERURUTAN dari MAC table kosong (state bergantung urutan).",
    ]
    for f in frames:
        lines.append(
            f"{f.index} {f.ingress} {f.mask:02X} {f.status} {f.action} "
            f"{1 if f.fcs_valid else 0} {f.data.hex().upper()}"
        )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="ascii")


def next_pow2(n: int) -> int:
    p = 1
    while p < n:
        p *= 2
    return p


def write_rom_pkg(path: Path, frames: list[TestFrame]) -> None:
    rom = [f for f in frames if f.in_rom]
    assert len(rom) <= ROM_SLOTS, "terlalu banyak frame untuk ROM"
    slot_bytes = max(64, next_pow2(max(len(f.data) for f in rom)))

    lens = [len(f.data) for f in rom] + [0] * (ROM_SLOTS - len(rom))
    ingr = [f.ingress for f in rom] + [0] * (ROM_SLOTS - len(rom))
    masks = [f.mask for f in rom] + [0] * (ROM_SLOTS - len(rom))

    flat = bytearray()
    for slot in range(ROM_SLOTS):
        data = rom[slot].data if slot < len(rom) else b""
        flat += data + bytes(slot_bytes - len(data))

    def nat_list(vals: list[int]) -> str:
        return ", ".join(str(v) for v in vals)

    def mask_list(vals: list[int]) -> str:
        return ", ".join(f'x"{v:02X}"' for v in vals)

    byte_lines = []
    for i in range(0, len(flat), 16):
        chunk = flat[i:i + 16]
        byte_lines.append("    " + ", ".join(f'x"{b:02X}"' for b in chunk))
    data_body = ",\n".join(byte_lines)

    names = "\n".join(
        f"--   slot {f.index:2d}: ingress P{f.ingress}, mask {f.mask:04b}, "
        f"{f.status}/{f.action} - {f.name}" for f in rom)

    text = f"""\
--------------------------------------------------------------------------------
-- frame_rom_data_pkg.vhd
-- GENERATED FILE - jangan diedit. Ubah tools/gen_frames.py lalu jalankan ulang.
--
-- Data frame untuk ROM demo. Alamat byte = slot * ROM_SLOT_BYTES + offset.
-- Slot di luar ROM_FRAMES berisi nol (panjang 0). Jalankan slot 0..{len(rom) - 1} berurutan
-- setelah MAC table dikosongkan.
--
{names}
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

package frame_rom_data_pkg is

  constant ROM_SLOTS      : natural := {ROM_SLOTS};   -- sesuai SW[3:0]
  constant ROM_FRAMES     : natural := {len(rom)};    -- jumlah frame yang terisi
  constant ROM_SLOT_BYTES : natural := {slot_bytes};  -- ukuran tiap slot (pangkat 2)

  type rom_nat_array  is array (0 to ROM_SLOTS - 1) of natural;
  type rom_mask_array is array (0 to ROM_SLOTS - 1) of std_logic_vector(7 downto 0);
  type rom_byte_array is array (0 to ROM_SLOTS * ROM_SLOT_BYTES - 1)
                           of std_logic_vector(7 downto 0);

  -- Panjang frame (byte, termasuk FCS) per slot; 0 = slot kosong
  constant ROM_LEN : rom_nat_array := ({nat_list(lens)});

  -- Port ingress yang dipakai saat frame slot ini dikirim
  constant ROM_INGRESS : rom_nat_array := ({nat_list(ingr)});

  -- Egress mask yang diharapkan (untuk assert di tb_demo_top)
  constant ROM_EXP_MASK : rom_mask_array := ({mask_list(masks)});

  constant ROM_DATA : rom_byte_array := (
{data_body}
  );

end package frame_rom_data_pkg;
"""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="ascii")


def print_table(frames: list[TestFrame], n_ports: int) -> None:
    print(f"{'idx':>3} {'in':>2} {'len':>5} {'fcs':>3} {'mask':>{max(4, n_ports)}} "
          f"{'status':<10} {'action':<8} {'rom':<3} nama")
    for f in frames:
        mask = format(f.mask, f"0{n_ports}b")
        print(f"{f.index:>3} {f.ingress:>2} {len(f.data):>5} "
              f"{'ok' if f.fcs_valid else 'BAD':>3} {mask:>{max(4, n_ports)}} "
              f"{f.status:<10} {f.action:<8} {'ya' if f.in_rom else '-':<3} {f.name}")


# ----------------------------------------------------------------------------
def main() -> int:
    ap = argparse.ArgumentParser(description="Generator frame golden untuk Ethernet switch.")
    ap.add_argument("--ports", type=int, default=4, help="jumlah port (default 4)")
    ap.add_argument("--table-size", type=int, default=16, help="kapasitas MAC table (default 16)")
    ap.add_argument("--vectors", type=Path, default=DEFAULT_VECTORS)
    ap.add_argument("--rom-pkg", type=Path, default=DEFAULT_ROM_PKG)
    ap.add_argument("--dry-run", action="store_true", help="hanya cek dan cetak tabel")
    args = ap.parse_args()

    if not 4 <= args.ports <= 8:
        ap.error("--ports harus 4..8 (skenario memakai port 0..3, MAX_PORTS = 8)")

    selftest_crc()
    frames = build_frames()
    run_model(frames, args.ports, args.table_size)
    if args.ports == 4 and args.table_size >= 16:
        check_against_doc(frames)

    print_table(frames, args.ports)

    if args.dry_run:
        print("\n(dry-run: tidak ada file yang ditulis)")
        return 0

    write_vectors(args.vectors, frames, args.ports, args.table_size)
    write_rom_pkg(args.rom_pkg, frames)
    print(f"\nDitulis: {args.vectors}")
    print(f"Ditulis: {args.rom_pkg}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
