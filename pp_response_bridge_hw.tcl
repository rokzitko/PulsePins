# SPDX-License-Identifier: MIT
package require -exact qsys 16.1

set_module_property NAME pp_response_bridge
set_module_property VERSION 1.0
set_module_property GROUP rzhw
set_module_property DISPLAY_NAME "Registered Avalon-MM bridge with write responses"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true

foreach type {QUARTUS_SYNTH SIM_VERILOG} {
    add_fileset $type $type "" ""
    set_fileset_property $type TOP_LEVEL pp_response_bridge
    add_fileset_file pp_response_bridge.sv SYSTEM_VERILOG PATH ip/pp_response_bridge/pp_response_bridge.sv TOP_LEVEL_FILE
}

add_parameter ADDRESS_WIDTH INTEGER 13
set_parameter_property ADDRESS_WIDTH HDL_PARAMETER true
set_parameter_property ADDRESS_WIDTH ALLOWED_RANGES {3:32}

add_interface clk clock end
add_interface_port clk clk clk Input 1
add_interface reset reset end
set_interface_property reset associatedClock clk
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset reset reset Input 1

# The upstream fabric expands bursts into individual 32-bit transfers.
# Both sides have responses, so the downstream master issues non-posted writes.
foreach {port role cmd rsp} {s0 end Input Output m0 start Output Input} {
    add_interface $port avalon $role
    set_interface_property $port associatedClock clk
    set_interface_property $port associatedReset reset
    set_interface_property $port addressUnits SYMBOLS
    set_interface_property $port bitsPerSymbol 8
    add_interface_port $port ${port}_address address $cmd ADDRESS_WIDTH
    add_interface_port $port ${port}_byteenable byteenable $cmd 4
    add_interface_port $port ${port}_read read $cmd 1
    add_interface_port $port ${port}_write write $cmd 1
    add_interface_port $port ${port}_writedata writedata $cmd 32
    add_interface_port $port ${port}_waitrequest waitrequest $rsp 1
    add_interface_port $port ${port}_readdata readdata $rsp 32
    add_interface_port $port ${port}_readdatavalid readdatavalid $rsp 1
    add_interface_port $port ${port}_writeresponsevalid writeresponsevalid $rsp 1
    add_interface_port $port ${port}_response response $rsp 2
}
set_interface_property s0 bridgesToMaster m0
set_interface_property s0 maximumPendingReadTransactions 8
set_interface_property s0 maximumPendingWriteTransactions 16
set_interface_property s0 readWaitTime 0
set_interface_property s0 writeWaitTime 0
