## -----------------------------------------------------------------------------
## zybo_z7.xdc
## Constraints for demo_top on the Zybo Z7-10 (also valid for Z7-20).
## Pin numbers are copied from the Digilent master XDC for the Zybo Z7 Rev. B;
## only the pins used by demo_top are enabled and the ports are renamed to the
## names of the demo_top entity.
##
## Ports of demo_top: clk, sw[3:0], btn[3:0], led[3:0], led6_r, led6_g, led6_b
##
## IMPORTANT
##   * The 125 MHz clock (K17) comes from the Ethernet PHY clock output. It
##     stops when the PHY is held in reset. Do NOT constrain or drive the pin
##     eth_rst_b (PHYRSTB, E17) in this design.
##   * Z7-10 has only RGB LED 6 on the PL side (LED 5 exists on Z7-20 only).
## -----------------------------------------------------------------------------

## Clock signal (125 MHz)
set_property -dict { PACKAGE_PIN K17   IOSTANDARD LVCMOS33 } [get_ports { clk }];
create_clock -add -name sys_clk_pin -period 8.00 -waveform {0 4} [get_ports { clk }];

## Slide switches: SW[3:0] selects the ROM frame slot
set_property -dict { PACKAGE_PIN G15   IOSTANDARD LVCMOS33 } [get_ports { sw[0] }];
set_property -dict { PACKAGE_PIN P15   IOSTANDARD LVCMOS33 } [get_ports { sw[1] }];
set_property -dict { PACKAGE_PIN W13   IOSTANDARD LVCMOS33 } [get_ports { sw[2] }];
set_property -dict { PACKAGE_PIN T16   IOSTANDARD LVCMOS33 } [get_ports { sw[3] }];

## Push buttons: BTN0 send, BTN1 clear MAC table, BTN2 unused, BTN3 reset
set_property -dict { PACKAGE_PIN K18   IOSTANDARD LVCMOS33 } [get_ports { btn[0] }];
set_property -dict { PACKAGE_PIN P16   IOSTANDARD LVCMOS33 } [get_ports { btn[1] }];
set_property -dict { PACKAGE_PIN K19   IOSTANDARD LVCMOS33 } [get_ports { btn[2] }];
set_property -dict { PACKAGE_PIN Y16   IOSTANDARD LVCMOS33 } [get_ports { btn[3] }];

## LEDs: LD0..LD3 = egress mask (port 0..3)
set_property -dict { PACKAGE_PIN M14   IOSTANDARD LVCMOS33 } [get_ports { led[0] }];
set_property -dict { PACKAGE_PIN M15   IOSTANDARD LVCMOS33 } [get_ports { led[1] }];
set_property -dict { PACKAGE_PIN G14   IOSTANDARD LVCMOS33 } [get_ports { led[2] }];
set_property -dict { PACKAGE_PIN D18   IOSTANDARD LVCMOS33 } [get_ports { led[3] }];

## RGB LED 6: green = valid frame, red = dropped frame, blue = heartbeat
set_property -dict { PACKAGE_PIN V16   IOSTANDARD LVCMOS33 } [get_ports { led6_r }];
set_property -dict { PACKAGE_PIN F17   IOSTANDARD LVCMOS33 } [get_ports { led6_g }];
set_property -dict { PACKAGE_PIN M17   IOSTANDARD LVCMOS33 } [get_ports { led6_b }];

## Timing: switches and buttons are asynchronous (synchronized / debounced in
## demo_top) and the LEDs are not timing critical.
set_false_path -from [get_ports { sw[*] btn[*] }]
set_false_path -to   [get_ports { led[*] led6_r led6_g led6_b }]
