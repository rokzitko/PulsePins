# Compatibility entry point for checking only the 125 MHz runtime profile.
set runtime_rates {125}
source [file join [file dirname [info script]] check_runtime.tcl]
