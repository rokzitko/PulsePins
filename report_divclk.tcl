# report_divclk.tcl

# Run with quartus_sta -t report_divclk.tcl after fitting.
project_open pulsepins

create_timing_netlist
read_sdc

# The streamer logic is clocked after the clock mux, not by the raw PLL output.
set report report_divclk_worst_100.rpt
set append_args {}
foreach_in_collection op [get_available_operating_conditions] {
    if {![string equal -nocase [get_operating_conditions_info $op -model] slow]} {
        continue
    }
    set_operating_conditions $op
    update_timing_netlist

    foreach {pattern blocks} {
        *pll_core_clk*divclk {*st_interface*st0*rl0* *st_interface*st0*fifo_i*proc*}
        STREAMER_FROM_INT    {*combiner_qout* *counter_q*runs_counter* *counter_q*packet_stats* *counter_q*seq_counter* *st_interface*crc32_inst*}
    } {
        set clk [get_clocks $pattern]
        if {[get_collection_size $clk] != 1} {
            error "Expected exactly one clock matching $pattern"
        }
        foreach check {setup recovery} {
            set result [report_timing -$check -from_clock $clk -to_clock $clk \
                -npaths 100 -nworst 1 -detail full_path -file $report {*}$append_args]
            puts "[get_operating_conditions_info $op -temperature] C $pattern $check: [lindex $result 0] paths, worst slack [lindex $result 1] ns"
            set append_args {-append}
        }

        # A busy interconnect can occupy all 100 slots. Keep the worst path
        # into each datapath block visible even after it meets timing.
        foreach block $blocks {
            set result [report_timing -setup -from_clock $clk -to_clock $clk \
                -to [get_keepers $block] -npaths 1 -detail full_path -file $report -append]
            if {[lindex $result 0]} {
                puts "[get_operating_conditions_info $op -temperature] C $block setup: worst slack [lindex $result 1] ns"
            }
        }
    }
}
if {![llength $append_args]} {
    error "No slow operating conditions found"
}

delete_timing_netlist
project_close -dont_export_assignments
