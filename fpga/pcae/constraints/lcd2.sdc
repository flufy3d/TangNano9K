create_clock -name clk27 -period 37.037 -waveform {0 18.518} [get_ports {clk27}]
create_generated_clock -name clk -source [get_ports {clk27}] -master_clock clk27 -divide_by 2 -multiply_by 5 [get_pins {u_sys/u_pll/CLKOUT}]
create_generated_clock -name clk_p -source [get_ports {clk27}] -master_clock clk27 -divide_by 2 -multiply_by 5 -phase 90 [get_pins {u_sys/u_pll/CLKOUTP}]
