// SPDX-License-Identifier: MIT
#pragma once

#include "data_width.hh"
#include "memory.hh"

// A low read freezes the high half; a low write commits both halves.
// Callers serialize register operations just as for other FPGA accesses.
inline value_t read_sample(const loc &low, uint32_t high_offset) {
  const uint64_t value = low.read();
  if constexpr (WIDTH_DATA > 32)
    return value | (uint64_t{low.read(high_offset)} << 32);
  return value;
}

inline void write_sample(const loc &low, uint32_t high_offset, value_t value) {
  Sample::checked(value);
  if constexpr (WIDTH_DATA > 32)
    low.write(uint64_t{value} >> 32, high_offset);
  low.write(uint32_t(value));
}
