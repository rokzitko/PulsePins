# Run with quartus_sta -t scripts/check_runtime_125.tcl after fitting.
# Model the runtime N,M,C = 2,20,4 profile in memory only. The fitted PLLs
# use 2,12,2, so the PLL multiplier cross-check warnings here are expected.
project_open pulsepins
create_timing_netlist
read_sdc
foreach kind {core int} {
    set prefix "u0|pll_${kind}_clk|altera_pll_i|cyclonev_pll"
    set pll "${prefix}|fpll_0|fpll"
    set counter "${prefix}|counter\[0\].output_counter"
    set vco "${pll}|vcoph\[0\]"
    set clock "${counter}|divclk"
    create_generated_clock -source "${pll}|refclkin" -divide_by 2 -multiply_by 20 -name $vco $vco
    create_generated_clock -source "${counter}|vco0ph\[0\]" -divide_by 4 -name $clock $clock
}

# Net-delay constraints are separate from the setup/hold reports. Check
# coverage as well as slack: a constraint on a missing net reports no failure.
proc check_net_delays {corner} {
    set report "runtime_125_nets_${corner}.rpt"
    report_net_delay -file $report
    set file [open $report r]
    set tags {}
    set worst Inf
    while {[gets $file line] >= 0} {
        lassign [split $line ";"] _ name slack required actual from to type
        if {[string trim $name] ne "--"} { continue }
        set worst [expr {min($worst, $slack)}]
        if {[string match {*initial_reload_ack_cdc_inst|*sample*} $to]} {
            if {$required != 4.0 || [string trim $type] ne "max"} {
                error "$corner: unexpected reload tag constraint: $line"
            }
            dict set tags [string trim $to] 1
        }
    }
    close $file
    if {[dict size $tags] != 128} {
        error "$corner: expected 128 constrained reload tag bits, got [dict size $tags]"
    }
    return $worst
}

proc worst_slack {check args} {
    set paths [get_timing_paths -$check -npaths 1 {*}$args]
    if {![get_collection_size $paths]} { error "Missing $check paths: $args" }
    foreach_in_collection path $paths {
        set slack [get_path_info -slack $path]
        if {$slack < 0} {
            puts "$check violation: [get_node_info -name [get_path_info -from $path]] -> [get_node_info -name [get_path_info -to $path]]"
        }
    }
    return $slack
}

set corners {}
set failed 0
foreach_in_collection op [get_available_operating_conditions] {
    set_operating_conditions $op
    update_timing_netlist
    set corner "[get_operating_conditions_info $op -model]-[get_operating_conditions_info $op -temperature]C"
    lappend corners $corner
    foreach {domain pattern} {core *pll_core_clk*divclk int *pll_int_clk*divclk streamer STREAMER_FROM_INT} {
        set clocks [get_clocks $pattern]
        if {[get_collection_size $clocks] != 1} { error "Expected one clock matching $pattern" }
        foreach_in_collection clk $clocks {
            if {abs([get_clock_info -period $clk] - 8.0) > 0.001} { error "Expected 8 ns on $pattern" }
        }
        if {$domain ne "int"} {
            puts "$corner $domain setup: [worst_slack setup -to_clock $clocks] ns"
        }
    }
    foreach check {setup hold recovery removal} {
        set slack [worst_slack $check]
        puts "$corner $check: $slack ns"
        if {$slack < 0} { set failed 1 }
    }
    set pulse [lindex [get_min_pulse_width -nworst 1] 0 0]
    if {$pulse eq ""} { error "$corner: missing pulse width checks" }
    set nets [check_net_delays $corner]
    puts "$corner minimum pulse width slack: $pulse ns, net delay slack: $nets ns"
    if {$pulse < 0 || $nets < 0} { set failed 1 }
}
delete_timing_netlist
project_close -dont_export_assignments
if {[lsort $corners] ne {fast--40C fast-100C slow--40C slow-100C}} { error "Unexpected corners: $corners" }
if {$failed} { error "Runtime 125 MHz timing failed" }
puts "Runtime 125 MHz timing passed at all four corners."
