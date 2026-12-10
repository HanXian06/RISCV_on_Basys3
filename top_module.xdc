set_property PACKAGE_PIN W5 [get_ports clk]
set_property IOSTANDARD LVCMOS33 [get_ports clk]
set_property PACKAGE_PIN U18 [get_ports rst_raw]
set_property IOSTANDARD LVCMOS33 [get_ports rst_raw]
set_property IOSTANDARD LVCMOS33 [get_ports rx_in]
set_property IOSTANDARD LVCMOS33 [get_ports tx_out]
set_property PACKAGE_PIN B18 [get_ports rx_in]
set_property PACKAGE_PIN A18 [get_ports tx_out]

create_clock -name sys_clk -period 10.000 \
    -waveform {0.000 5.000} [get_ports clk]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]