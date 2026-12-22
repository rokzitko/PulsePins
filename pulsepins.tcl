# The last stage of each release is local to its consumers.
set_instance_assignment -name GLOBAL_SIGNAL OFF -to {u0|reset_bridge_0|fabric_r[*]}
set_instance_assignment -name GLOBAL_SIGNAL OFF -to {u0|reset_bridge_0|local_r[*]}

# Optionally include local overrides (not tracked by git)
if {[file exists "local.qsf"]}  {
    puts "Applying local overrides from local.qsf"
    source local.qsf
  }
