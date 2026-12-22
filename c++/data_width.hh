// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstdint>
#include <limits>
#include <optional>
#include <stdexcept>
#include <type_traits>

#ifndef PP_DATA_WIDTH
#define PP_DATA_WIDTH 32
#endif

constexpr bool supported_data_width(unsigned width) {
  return width == 16 || width == 24 || width == 32 || width == 48 || width == 64;
}

constexpr unsigned fpga_abi_for_width(unsigned width) {
  return width == 32 ? 6 : (6 << 8) | width;
}

// Only decode known ABIs. The original 32-bit design has no width byte.
constexpr std::optional<unsigned> data_width_from_abi(uint32_t abi) {
  const auto width = abi == fpga_abi_for_width(32) ? 32U : abi & 0xffU;
  if (supported_data_width(width) && fpga_abi_for_width(width) == abi)
    return width;
  return std::nullopt;
}

template<unsigned W>
struct DataTraits {
  static_assert(supported_data_width(W), "Unsupported PulsePins data width");
  using value_type = std::conditional_t<(W <= 32), uint32_t, uint64_t>;
  static constexpr int words = (W + 31) / 32;
  static constexpr value_type mask = std::numeric_limits<value_type>::max() >> (32*words - W);

  static constexpr value_type checked(uint64_t value) {
    if (value > mask)
      throw std::out_of_range("PulsePins value exceeds the configured data width");
    return static_cast<value_type>(value);
  }

  // The FIFO and DMA send the most significant *word* first. The ARM
  // stores each individual bus word little-endian.
  static constexpr std::array<uint32_t, 2+words> pack(uint32_t control, uint32_t count, value_type v) {
    checked(v);
    if constexpr (words == 2)
      return {control, count, uint32_t(v >> 32), uint32_t(v)};
    else
      return {control, count, v};
  }
};

constexpr int WIDTH_DATA = PP_DATA_WIDTH;
using Sample = DataTraits<WIDTH_DATA>;
using value_t = Sample::value_type;
constexpr value_t DATA_MASK = Sample::mask;
constexpr int WORDS_TOTAL = 2 + Sample::words;
constexpr int BYTES_TOTAL = 4 * WORDS_TOTAL;
constexpr bool HAS_AUX = WIDTH_DATA != 48;
constexpr int WIDTH_EXT_TRIGGER = WIDTH_DATA == 48 ? 4 : 8;
constexpr int FPGA_ABI = fpga_abi_for_width(WIDTH_DATA);
