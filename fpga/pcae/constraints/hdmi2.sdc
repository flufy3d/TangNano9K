create_clock -name clk27 -period 37.037 -waveform {0 18.518} [get_ports {clk27}]
create_generated_clock -name clk -source [get_ports {clk27}] -master_clock clk27 -divide_by 2 -multiply_by 5 [get_pins {u_sys/u_pll/CLKOUT}]
create_generated_clock -name clk_p -source [get_ports {clk27}] -master_clock clk27 -divide_by 2 -multiply_by 5 -phase 90 [get_pins {u_sys/u_pll/CLKOUTP}]
create_generated_clock -name clk_5x -source [get_ports {clk27}] -master_clock clk27 -divide_by 4 -multiply_by 25 [get_pins {u_pll2/CLKOUT}]
create_generated_clock -name clk_pix -source [get_pins {u_pll2/CLKOUT}] -master_clock clk_5x -divide_by 5 [get_pins {u_div/CLKOUT}]
# the pixels cross from clk to clk_pix through registers that are steady when they are read (top_hdmi2)
set_clock_groups -asynchronous -group [get_clocks {clk clk_p}] -group [get_clocks {clk_5x clk_pix}]
