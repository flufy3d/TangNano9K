# Batch build, run from this directory:
#   gw_sh build.tcl          5-inch RGB LCD (default)   -> impl/pnr/pcae_lcd.fs
#   gw_sh build.tcl hdmi     HDMI 720p                  -> impl/pnr/pcae_hdmi.fs
set target lcd
if {$argc > 0} { set target [lindex $argv 0] }
set_device GW1NR-LV9QN88PC6/I5 -name GW1NR-9C
foreach f {pcae_core seed_ctrl ca_engine grid_ram palette} { add_file src/$f.v }
if {$target eq "hdmi"} { foreach f {hdmi_out tmds_enc} { add_file src/$f.v } }
add_file src/top_$target.v
add_file constraints/$target.cst
add_file constraints/$target.sdc
set_option -top_module top_$target
set_option -verilog_std v2001
set_option -output_base_name pcae_$target
# the LCD data bus uses pins 54-56, which are SSPI pins unless released
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -place_option 2
set_option -route_option 2
run all
