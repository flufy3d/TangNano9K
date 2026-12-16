# Batch build, run from this directory with gw_sh:
#   gw_sh build.tcl           -> fbtest: shell + PSRAM + LCD + test pattern (impl/pnr/vista_fbtest.fs)
#   gw_sh build.tcl fbtest    same
#   gw_sh build.tcl lcd       -> the world renderer on the LCD (impl/pnr/vista_lcd.fs); needs
#                                src/vsp_rom.mem and src/vsp_rf.mem from `python model/gen_vsp.py image`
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
    foreach f {vista_sys fb_writer fb_display row_xfer psram seed_keys vista_dpram vista_tables vista_sst_loader vista_noise_lane vista_height vista_val_loader vista_march vista_hash vista_mult18r vsp_roms vsp_noise vsp_nd vsp_shadow vsp_core} { add_file src/$f.v }
} else {
    puts "unknown target $target"; exit 1
}
add_file src/top_$target.v
if {$target eq "height" || $target eq "march"} {
    add_file constraints/height.cst
    add_file constraints/height.sdc
} elseif {$target eq "lcd"} {
    add_file constraints/lcd.cst
    add_file constraints/lcd.sdc
} else {
    add_file constraints/lcd.cst
    add_file constraints/fbtest.sdc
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
set_option -num_critical_paths 300
set_option -place_option 2
set_option -route_option 2
run all
