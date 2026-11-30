set root [file normalize [file join [file dirname [info script]] ..]]
set image nexys_uart_search.bit
if {$argc == 1} {set image [lindex $argv 0]}
open_hw_manager
connect_hw_server
set targets [get_hw_targets]
if {[llength $targets] != 1} { error "Expected exactly one JTAG target, found: $targets" }
open_hw_target [lindex $targets 0]
set devices [get_hw_devices -filter {PART == xc7a100t}]
if {[llength $devices] != 1} { error "Expected one xc7a100t, found: [get_hw_devices]" }
set device [lindex $devices 0]
set_property PROGRAM.FILE [file join $root build $image] $device
program_hw_devices $device
close_hw_target
disconnect_hw_server
close_hw_manager

