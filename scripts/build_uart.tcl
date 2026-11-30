set root [file normalize [file join [file dirname [info script]] ..]]
set output [file join $root build]
file mkdir $output
read_verilog [glob [file join $root rtl *.v]]
read_xdc [file join $root constraints nexys_uart.xdc]
synth_design -part xc7a100tcsg324-1 -top nexys_uart_search
opt_design
place_design
route_design
report_timing_summary -file [file join $output uart_timing.rpt]
report_utilization -file [file join $output uart_utilization.rpt]
foreach check {max min} {
    set path [get_timing_paths -delay_type $check -max_paths 1]
    if {[get_property SLACK $path] < 0} { error "Negative $check timing slack" }
}
write_bitstream -force [file join $output nexys_uart_search.bit]
