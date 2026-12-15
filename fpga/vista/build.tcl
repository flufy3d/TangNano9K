# Batch build, run from this directory with gw_sh:
#   gw_sh build.tcl           -> fbtest: shell + PSRAM + LCD + test pattern (impl/pnr/vista_fbtest.fs)
#   gw_sh build.tcl fbtest    same
#   gw_sh build.tcl lcd       -> full LCD world renderer (to be added in Step 3)
set target fbtest
if {$argc > 0} { set target [lindex $argv 0] }
set_device GW1NR-LV9QN88PC6/I5 -name GW1NR-9C
if {$target eq "fbtest"} {
    foreach f {vista_sys fbtest_gen fb_writer fb_display row_xfer psram seed_keys} { add_file src/$f.v }
} elseif {$target eq "height"} {
    foreach f {vista_dpram vista_tables vista_sst_loader vista_noise_lane vista_height} { add_file src/$f.v }
} elseif {$target eq "march"} {
    foreach f {vista_dpram vista_tables vista_sst_loader vista_noise_lane vista_height vista_march} { add_file src/$f.v }
} elseif {$target eq "lcd"} {
    foreach f {vista_sys fb_writer fb_display row_xfer psram seed_keys vista_rom vista_dpram vista_tables vista_sst_loader vista_noise_lane vista_height vista_noise2 vista_norm vista_mul_srv vista_mul10s vista_aux_srv vista_val_loader vista_raygen vista_march vista_result_q vista_sky vista_land vista_water vista_hash} { add_file src/$f.v }
} else {
    puts "unknown target $target"; exit 1
}
add_file src/top_$target.v
if {$target eq "height" || $target eq "march"} {
    add_file constraints/height.cst
    add_file constraints/height.sdc
} else {
    add_file constraints/lcd.cst
    add_file constraints/lcd.sdc
}
set_option -top_module top_$target
set_option -verilog_std v2001
set_option -output_base_name vista_$target
# LCD data bus uses pins 54-56 (SSPI) and 55 (MSPI) as ordinary IO
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1
# keep large delay lines (march context ring) in flip-flops, not BSRAM shift-register mode
set_option -shift_reg registers
set_option -opt_goal area
set_option -place_option 2
set_option -route_option 2
run all
