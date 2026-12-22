// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// Predefined symbolic PLL settings.
//
// These aliases provide stable, human-friendly names for commonly used `(N,M,C)` triplets
// so CLI users and higher-level tools can request frequencies without spelling out raw PLL
// parameters every time.

#pragma once

#include <array>
#include <cstddef>
#include <string>
#include <string_view>
#include <utility>

using pll_rule_t = std::pair<std::string_view, std::string_view>;

template <std::size_t N>
inline std::string applyReplacement(std::string_view s,
                                    const std::array<pll_rule_t, N> &rules)
{
  for (const auto &[from, to] : rules)
    if (s == from)
      return std::string(to); // full-string match -> replace
  return std::string(s); // no replacement applied
}

// N,M,C triplets, freq = ref * M / (N * C), where ref = 50 MHz on DE10-Nano.
// With the fitted /2 VCO post-divider, 50 MHz * M/N must be 300..800 MHz.
inline constexpr std::array<pll_rule_t, 18> pll_rules {{
  {"125M", "2,15,3"},    // Native DE10-Nano clock
  {"100M", "5,40,4"},
  {"80M",  "3,24,5"},
  {"75M",  "5,30,4"},
  {"60M",  "5,30,5"},
  {"50M",  "5,30,6"},
  {"40M",  "5,40,10"},
  {"25M",  "10,60,12"},
  {"30M",  "10,60,10"},
  {"20M",  "10,80,20"},
  {"10M",  "10,80,40"},
  {"5M",   "10,80,80"},
  {"lj",   "2,24,6"},    // 100MHz, low jitter
  {"il",   "5,79,17"},   // 46.4706 MHz
  // Keep the original ratios for diagnostics. They require a /1 post-divider;
  // resolve_profile rejects them rather than silently approximating the clocks.
  {"ilj",  "1,17,13"},   // 65.3846 MHz, incommensurate low jitter
  {"ih",   "3,71,13"},   // 91.0256 MHz
  {"i2h",  "7,223,17"},  // 93.6975 MHz
  {"i2l",  "9,271,23"}   // 65.4589 MHz
}};

// Ratio ih/il is 6035/3081 ~ 1.95878.
// Ratio i2h/i2l is 46161/32249 (see pll_calc.nb).
// These combinations represent an approximant for an incommensurate frequency ratio.
