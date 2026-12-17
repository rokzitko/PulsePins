# Keep the final core reset register close to the Cyclone V global reset
# network input. Its route sets recovery slack for the AXI interconnect.
set_location_assignment FF_X6_Y36_N32 -to {u0|rst_controller_001|alt_rst_sync_uq1|altera_reset_synchronizer_int_chain_out}

# Optionally include local overrides (not tracked by git)
if {[file exists "local.qsf"]}  {
    puts "Applying local overrides from local.qsf"
    source local.qsf
  }
