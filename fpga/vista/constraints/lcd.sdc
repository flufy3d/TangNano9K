# top_lcd, FAST = 2: 54 MHz core / PSRAM clock (27 MHz x 2).  (Asking the place and route
# for more than it can reach - 60.75 MHz was tried - makes the result worse, not better.)
create_clock -name clk27 -period 37.037 -waveform {0 18.518} [get_ports {clk27}]
create_generated_clock -name clk -source [get_ports {clk27}] -master_clock clk27 -divide_by 1 -multiply_by 2 [get_pins {u_sys/u_pll/CLKOUT}]
create_generated_clock -name clk_p -source [get_ports {clk27}] -master_clock clk27 -divide_by 1 -multiply_by 2 -phase 90 [get_pins {u_sys/u_pll/CLKOUTP}]
