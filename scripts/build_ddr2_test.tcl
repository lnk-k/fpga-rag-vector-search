set root [file normalize [file join [file dirname [info script]] ..]]
set top ddr2_test
set lanes 16
set use_dsp 0
set suffix ""
if {$argc >= 1 && [lindex $argv 0] eq "search"} {set top ddr2_search}
if {$argc >= 2} {
    set lanes [lindex $argv 1]
    set suffix "_L${lanes}"
}
if {$argc >= 3} {
    set use_dsp [lindex $argv 2]
    if {$use_dsp != 0} {append suffix "_DSP"}
}
set output [file join $root build]
file mkdir $output
set project [file normalize [file join $::env(TEMP) ddr2_test_[pid]_[clock seconds]]]
create_project bench $project -part xc7a100tcsg324-1
set_property target_language Verilog [current_project]
create_ip -name mig_7series -vendor xilinx.com -library ip -module_name ddr
set ip [get_ips ddr]
set ipdir [file dirname [get_property IP_FILE $ip]]
file copy -force [file join $root rtl ddr2 mig_a.prj] [file join $ipdir mig_a.prj]
set_property CONFIG.XML_INPUT_FILE mig_a.prj $ip
generate_target all $ip
add_files [list [file join $root rtl uart_phy.v] [file join $root rtl ddr2 ${top}.v]]
if {$top eq "ddr2_search"} {
    foreach module {dot_top10_wide dot_product_wide stream_top10} {add_files [file join $root rtl ${module}.v]}
    add_files [list [file join $root rtl ddr2 ddr2_scan.v] [file join $root rtl ddr2 ddr2_protocol.v]]
}
add_files -fileset constrs_1 [file join $root constraints ddr2_test.xdc]
set_property top $top [current_fileset]
if {$top eq "ddr2_search"} {
    set_property generic "LANES=${lanes} USE_DSP=${use_dsp}" [current_fileset]
}
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Implementation failed in $project"}
open_run impl_1
report_timing_summary -file [file join $output ${top}${suffix}_timing.rpt]
report_utilization -file [file join $output ${top}${suffix}_utilization.rpt]
report_power -file [file join $output ${top}${suffix}_power.rpt]
foreach delay {max min} {
    if {[get_property SLACK [get_timing_paths -delay_type $delay -max_paths 1]] < 0} {error "Negative $delay timing slack"}
}
file copy -force [file join [get_property DIRECTORY [get_runs impl_1]] ${top}.bit] [file join $output ${top}${suffix}.bit]
puts "DDR2 implementation complete"
