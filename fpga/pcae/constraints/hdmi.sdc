create_clock -name clk27 -period 37.037 -waveform {0 18.518} [get_ports {clk27}]
create_generated_clock -name clk_5x -source [get_ports {clk27}] -master_clock clk27 -divide_by 4 -multiply_by 55 [get_pins {u_pll/CLKOUT}]
create_generated_clock -name clk_pix -source [get_pins {u_pll/CLKOUT}] -master_clock clk_5x -divide_by 5 [get_pins {u_div/CLKOUT}]
