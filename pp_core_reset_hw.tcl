# SPDX-License-Identifier: MIT
package require -exact qsys 16.1

set_module_property NAME pp_core_reset
set_module_property VERSION 1.0
set_module_property GROUP rzhw
set_module_property DISPLAY_NAME "PulsePins core reset"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true

foreach type {QUARTUS_SYNTH SIM_VERILOG} {
    add_fileset $type $type "" ""
    set_fileset_property $type TOP_LEVEL pp_core_reset
    add_fileset_file pp_core_reset.sv SYSTEM_VERILOG PATH ip/pp_core_reset/pp_core_reset.sv TOP_LEVEL_FILE
}

add_interface clk clock end
add_interface_port clk clk clk Input 1
add_interface in_reset reset end
set_interface_property in_reset synchronousEdges NONE
add_interface_port in_reset in_reset reset Input 1

foreach branch {out lw control ingress playback capture dma board io config counter aux encoder trig qout stream1 stream2 stream3 stream4} {
    set port ${branch}_reset
    add_interface $port reset start
    set_interface_property $port associatedClock clk
    set_interface_property $port synchronousEdges DEASSERT
    add_interface_port $port $port reset Output 1
}
