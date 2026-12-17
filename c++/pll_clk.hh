// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko
//
// Helpers for configuring the core and internal PLL clocks.
//
// These wrappers are intentionally thin: they translate typed `PllOptions` into the lower-
// level PLL reconfiguration API, apply symbolic preset expansion via `pll_rules.hh`, wait
// for the hardware to settle, and optionally report the resulting clock frequency.

#pragma once

#include <cstdlib>
#include <functional>
#include <string>
#include <iostream>
#include <utility>
#include <unistd.h>

#include "address_map.hh"
#include "pll.hh"
#include "pll_calc.hh"
#include "pll_rules.hh"
#include "parser.hh"
#include "options.hh"
#include "stall_timeout.hh"

static_assert(address_map::contains(address_map::lw::pll_reconfig_core_clk, 0b001011*4));
static_assert(address_map::contains(address_map::lw::pll_reconfig_int_clk, 0b001011*4));
static_assert(pllcalc::counter_min == pll_counter_min && pllcalc::counter_max == pll_counter_max);

constexpr int pll_delay = 2*1000;  // Allow for loss of lock after the start write and up to 1 ms to relock.

// gp_in in pulsepins.sv is available through the HPS FPGA manager even if
// core_clk stops. An Avalon read of the PLL itself can stall until lock.
using PllStatusReader = std::function<uint32_t()>;

inline bool pll_ready(uint32_t status, bool internal) {
  constexpr uint32_t core_locked = 1U << 0, int_locked = 1U << 1;
  constexpr uint32_t core_ready = 1U << 3, reset_hold = 1U << 4, reset_out = 1U << 6;
  const auto required = core_locked | core_ready | (internal ? int_locked : 0U);
  return (status & (required | reset_hold | reset_out)) == required;
}

inline void wait_for_pll_lock(const PllStatusReader &read_status, bool internal) {
  if (!read_status) return; // Standalone low-level bindings only own the LW map.
  TimeoutGuard timeout(internal ? "int_clk PLL lock" : "core_clk PLL lock", 0.010);
  for (;;) {
    const auto status = read_status();
    if (pll_ready(status, internal)) return;
    timeout.throw_if_total_timeout("FPGA manager gp_in=" + std::to_string(status));
    usleep(50);
  }
}

inline pllcalc::PllProfileResolution resolve_pll_profile_config(const std::string &profile) {
  return pllcalc::resolve_profile(profile, applyReplacement(profile, pll_rules));
}

inline pllcalc::PllProfileResolution resolve_pll_settings(const PllOptions &opts) {
  if (opts.charge_pump && *opts.charge_pump > 7)
    throw std::out_of_range("PLL charge pump must be in range [0, 7]");
  if (opts.bandwidth && *opts.bandwidth > 15)
    throw std::out_of_range("PLL bandwidth must be in range [0, 15]");
  return resolve_pll_profile_config(opts.profile);
}

inline void report_calculated_pll_profile(const char *label,
                                          const std::string &profile,
                                          const pllcalc::PllParameters &params) {
  std::cout << "WARNING: " << label << " PLL profile '" << profile
            << "' is not a preset; calculated strict Cyclone V parameters N,M,C="
            << params.config_string()
            << " actual=" << pllcalc::format_frequency_hz(params.actual_hz)
            << " fPFD=" << pllcalc::format_frequency_hz(params.pfd_hz)
            << " fVCO=" << pllcalc::format_frequency_hz(params.vco_hz)
            << std::endl;
}

inline void apply_pll_settings(pll &clock, const PllOptions &opts, const Verbosity &v,
                              const PllStatusReader &read_status, bool internal) {
  const auto label = internal ? "int_clk" : "core_clk";
  const auto resolved = resolve_pll_settings(opts);
  if (resolved.calculated)
    report_calculated_pll_profile(label, opts.profile, *resolved.calculated);
  auto settle = [&] {
    usleep(pll_delay);
    wait_for_pll_lock(read_status, internal);
  };
  wait_for_pll_lock(read_status, internal);
  if (!resolved.config.empty()) {
    if (v.verbose)
      std::cout << "Programming " << label << " PLL N,M,C=" << resolved.config << std::endl;
    clock.set_from_string(resolved.config);
    settle();
  }
  if (opts.charge_pump) {
    clock.set_charge_pump(*opts.charge_pump);
    settle();
  }
  if (opts.bandwidth) {
    clock.set_bandwidth(*opts.bandwidth);
    settle();
  }
  if (v.verbose)
    std::cout << label << "=" << with_underscores(int(clock.get_freq(0))) << "Hz" << std::endl;
  if (v.veryverbose)
    clock.report();
}

class pll_core_clk {
  PllStatusReader read_status;
public:
  pll core_clk;

  pll_core_clk(mm &dev_lw, std::string name = "pll_core"s, PllStatusReader status = {}) :
    read_status(std::move(status)),
    core_clk(dev_lw, address_map::lw::pll_reconfig_core_clk.base, name) {}

  // Program the core clock PLL using the resolved preset/raw string plus optional fine-tuning.
  void set_core_clk(const PllOptions &opts, const Verbosity &v) {
    apply_pll_settings(core_clk, opts, v, read_status, false);
  }
};

class pll_int_clk {
  PllStatusReader read_status;
public:
  pll int_clk;

  pll_int_clk(mm &dev_lw, std::string name = "pll_int"s, PllStatusReader status = {}) :
    read_status(std::move(status)),
    int_clk(dev_lw, address_map::lw::pll_reconfig_int_clk.base, name) {}

  // Program the internal candidate streamer clock PLL.
  void set_int_clk(const PllOptions &opts, const Verbosity &v) {
    apply_pll_settings(int_clk, opts, v, read_status, true);
  }
};
