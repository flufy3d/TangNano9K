# Batch build, run from this directory:
#   gw_sh build.tcl          5-inch RGB LCD (default)   -> impl/pnr/pcae_lcd.fs
#   gw_sh build.tcl hdmi     HDMI 720p                  -> impl/pnr/pcae_hdmi.fs
#   gw_sh build.tcl lcd2     5-inch RGB LCD, 400x240 grid in the PSRAM -> impl/pnr/pcae_lcd2.fs
#   gw_sh build.tcl hdmi2    HDMI 848x480, the same design as lcd2     -> impl/pnr/pcae_hdmi2.fs
#   gw_sh build.tcl psram_test   PSRAM self-test, reports over the USB serial port -> impl/pnr/pcae_psram_test.fs
set target lcd
if {$argc > 0} { set target [lindex $argv 0] }
set_device GW1NR-LV9QN88PC6/I5 -name GW1NR-9C
if {$target eq "psram_test"} {
    add_file src/psram.v
} elseif {$target eq "lcd2" || $target eq "hdmi2"} {
    foreach f {pcae2_sys pcae2_core seed_keys row_xfer psram seed_ctrl ca_engine gs_engine lenia_engine lenia_rom grid_ram palette
               demo_rules gs_rules lenia_rules} { add_file src/$f.v }
} else {
    foreach f {pcae_core seed_ctrl ca_engine grid_ram palette} { add_file src/$f.v }
}
if {$target eq "hdmi" || $target eq "hdmi2"} { foreach f {hdmi_out tmds_enc} { add_file src/$f.v } }
if {$target eq "hdmi2"} { add_file src/pix_xing.v }
add_file src/top_$target.v
add_file constraints/$target.cst
add_file constraints/$target.sdc
set_option -top_module top_$target
set_option -verilog_std v2001
set_option -output_base_name pcae_$target
# the LCD data bus uses pins 54-56, which are SSPI pins unless released
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1
# The first-generation HDMI build (hdmi) has almost no margin at its 74.25 MHz (see the README).
# hdmi2 has its own placer and router settings: the ones that meet its clock with the sources as
# they are. One earlier routing of it (router setting 2) passed the timing analysis and still
# computed Gray-Scott wrong on the board, so a new bitstream is also checked there (see "The same
# worlds on HDMI" in the README).
if {$target eq "hdmi2"} {
    set_option -place_option 3
    set_option -route_option 1
} else {
    set_option -place_option 2
    set_option -route_option 2
}
run all
