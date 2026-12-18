# Run with quartus_sta -t scripts/check_runtime.tcl after fitting. Always
# analyze the native clocks first, before replacing them in memory.
if {![info exists runtime_rates]} { set runtime_rates {150 125 100} }

proc set_profile {rate} {
    switch $rate {
        150 { return }
        125 { set profile {2 20 4} }
        100 { set profile {5 40 4} }
        default { error "Unsupported runtime frequency: $rate MHz" }
    }
    lassign $profile n m c
    foreach kind {core int} {
        set prefix "u0|pll_${kind}_clk|altera_pll_i|cyclonev_pll"
        set pll "${prefix}|fpll_0|fpll"
        set counter "${prefix}|counter\[0\].output_counter"
        set vco "${pll}|vcoph\[0\]"
        set clock "${counter}|divclk"
        create_generated_clock -source "${pll}|refclkin" -divide_by $n -multiply_by $m -name $vco $vco
        create_generated_clock -source "${counter}|vco0ph\[0\]" -divide_by $c -name $clock $clock
    }
}

# Net-delay constraints are separate from the setup/hold reports. Check
# coverage as well as slack: a constraint on a missing net reports no failure.
proc check_net_delays {rate corner} {
    set report "runtime_${rate}_nets_${corner}.rpt"
    report_net_delay -file $report
    set file [open $report r]
    set tags {}
    set worst Inf
    set reload Inf
    while {[gets $file line] >= 0} {
        lassign [split $line ";"] _ name slack required actual from to type
        if {[string trim $name] ne "--"} { continue }
        set worst [expr {min($worst, $slack)}]
        if {[string match {*initial_reload_ack_cdc_inst|*sample*} $to]} {
            if {$required != 4.0 || [string trim $type] ne "max"} {
                error "$corner: unexpected reload tag constraint: $line"
            }
            if {![regexp {st_interface_([1-4])\|.*sample\[([0-9]+)\]} $to _ channel bit] || $bit >= 32} {
                error "$corner: unexpected reload tag endpoint: $to"
            }
            dict set tags $channel,$bit 1
            set reload [expr {min($reload, $slack)}]
        }
    }
    close $file
    if {[dict size $tags] != 128} {
        error "$corner: expected 128 constrained reload tag bits, got [dict size $tags]"
    }
    puts "$corner 128 reload tag bits: $reload ns minimum slack"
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

# Count each failing endpoint once within its corner, even if it has
# multiple violating launch paths. Do not sum endpoints across corners.
proc negative_slack {check clocks corner domain report} {
    set paths [get_timing_paths -$check -to_clock $clocks -npaths 0 -nworst 1 -less_than_slack 0.000]
    set tns 0.0
    foreach_in_collection path $paths {
        set slack [get_path_info -slack $path]
        set tns [expr {$tns + $slack}]
        if {$check eq "setup"} {
            set from [get_node_info -name [get_path_info -from $path]]
            set to [get_node_info -name [get_path_info -to $path]]
            puts $report "$corner $domain $slack $from -> $to"
        }
    }
    return [format "%d endpoints, TNS %.3f ns" [get_collection_size $paths] $tns]
}

proc check_profile {rate} {
    set_profile $rate
    set corners {}
    set worst {}
    set report [open "runtime_${rate}_setup.rpt" w]
    foreach_in_collection op [get_available_operating_conditions] {
        set_operating_conditions $op
        update_timing_netlist
        set corner "[get_operating_conditions_info $op -model]-[get_operating_conditions_info $op -temperature]C"
        lappend corners $corner
        foreach {domain pattern} {core *pll_core_clk*divclk int *pll_int_clk*divclk streamer STREAMER_FROM_INT} {
            set clocks [get_clocks $pattern]
            if {[get_collection_size $clocks] != 1} { error "Expected one clock matching $pattern" }
            foreach_in_collection clk $clocks {
                if {abs([get_clock_info -period $clk] - 1000.0/$rate) > 0.001} {
                    error "Expected $rate MHz on $pattern"
                }
            }
            if {$domain eq "int"} { continue }
            foreach check {setup hold recovery removal} {
                set slack [worst_slack $check -to_clock $clocks]
                set detail ""
                if {$slack < 0} { set detail ", [negative_slack $check $clocks $corner $domain $report]" }
                puts "$corner $domain $check: $slack ns$detail"
                set values($domain,$check) $slack
            }
        }
        # Also catch violations on clocks outside the two domains in the table.
        foreach check {setup hold recovery removal} {
            set values(global,$check) [worst_slack $check]
            puts "$corner $check: $values(global,$check) ns"
        }
        set values(pulse) [lindex [get_min_pulse_width -nworst 1] 0 0]
        if {$values(pulse) eq ""} { error "$corner: missing pulse width checks" }
        set values(nets) [check_net_delays $rate $corner]
        puts "$corner minimum pulse width slack: $values(pulse) ns, net delay slack: $values(nets) ns"
        foreach key [array names values] {
            if {![dict exists $worst $key] || $values($key) < [dict get $worst $key]} {
                dict set worst $key $values($key)
            }
        }
    }
    close $report
    if {[lsort $corners] ne {fast--40C fast-100C slow--40C slow-100C}} { error "Unexpected corners: $corners" }
    return $worst
}

project_open pulsepins
create_timing_netlist
read_sdc
set failures {}
set rows {}
foreach rate $runtime_rates {
    puts "Checking $rate MHz"
    set worst [check_profile $rate]
    set result PASS
    if {[tcl::mathfunc::min {*}[dict values $worst]] < 0} {
        set result FAIL
        lappend failures $rate
    } else {
        puts "Runtime $rate MHz timing passed at all four corners."
    }
    set row [format "%3d" $rate]
    foreach key {core,setup streamer,setup core,hold streamer,hold core,recovery streamer,recovery core,removal streamer,removal pulse nets} {
        append row [format " %+8.3f" [dict get $worst $key]]
    }
    dict set rows $rate "$row  $result"
}
delete_timing_netlist
project_close -dont_export_assignments
puts "Timing [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S %Z}] - four-corner minimum slack (ns), C=core S=streamer"
puts "MHz  C.setup  S.setup   C.hold   S.hold  C.recov  S.recov  C.remov  S.remov    pulse     nets  status"
foreach rate [lsort -integer $runtime_rates] { puts [dict get $rows $rate] }
if {[llength $failures]} { error "Runtime [join $failures {, }] MHz timing failed" }
