// SPDX-License-Identifier: MIT
// Hardware-independent execution of the preprocessor, decoder and qualified encoder.

#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <deque>
#include <optional>
#include <stdexcept>
#include <string>

#include "elements.hh"

namespace sequence_detail {

enum class Projection { bitload, readback };

struct Execution {
  std::optional<value_t> final;
  bool emitted = false;
};

// Bound host work and memory when a short program expands into many records.
// Ordinary run lengths never require per-tick expansion.
inline constexpr size_t expansion_limit = 1U << 20;

inline Execution execute(
  const std::deque<el> &program, value_t initial,
  std::deque<el> *output = nullptr, Projection projection = Projection::readback) {
  std::array<const el *, POSITIONS> slots{};
  Execution result{Sample::checked(initial)};
  auto previous = result.final;
  bool contiguous = false;
  size_t remaining = expansion_limit;
  // Reset state and recurrence from ip/streamer/prng.sv.
  uint64_t s0 = 0x0123456789abcdefULL, s1 = 0xfedcba9876543210ULL;
  bool random_known = true;

  auto emit = [&](const el &e, uint64_t count) {
    result.emitted = true;
    result.final = previous;
    if (!output)
      return;
    if (projection == Projection::bitload) {
      output->push_back(el(static_cast<count_t>(count), *previous).with_control(e.no_strobe() ? NOSTROBE : BITLOAD));
      return;
    }
    if (e.no_strobe()) {
      contiguous = false;
      return;
    }
    // A validity gap flushes the run, even if the next value is identical.
    if (contiguous && output->back().value() == *previous) {
      auto &last = output->back();
      const auto extra = std::min<uint64_t>(count, max_count_t - last.count());
      last.set_count(static_cast<count_t>(last.count() + extra));
      count -= extra;
    }
    while (count) {
      if (output->size() >= expansion_limit)
        throw std::length_error("Readback reference exceeds expansion limit");
      const auto n = std::min<uint64_t>(count, max_count_t);
      output->push_back(el(static_cast<count_t>(n), *previous));
      count -= n;
    }
    contiguous = true;
  };

  auto apply = [&](const el &e, uint64_t copies = 1) {
    if (e.count() == 0)
      return;
    if (e.is_prng()) {
      if (!random_known || e.count() > remaining) {
        if (output)
          throw std::length_error("Pseudo-random sequence exceeds expansion limit");
        random_known = false;
        previous.reset();
        emit(e, e.count());
        return;
      }
      remaining -= e.count();
      for (count_t i = 0; i < e.count(); ++i) {
        previous = (s0 + s1) & DATA_MASK;
        const uint64_t mixed = s0 ^ s1;
        s0 = ((s0 << 55) | (s0 >> 9)) ^ mixed ^ (mixed << 14);
        s1 = (mixed << 36) | (mixed >> 28);
        emit(e, 1);
      }
      return;
    }
    if (previous || e.mode() == BITLOAD)
      previous = e.updated_value(previous.value_or(0));
    emit(e, copies * e.count());
  };

  for (const auto &e : program) {
    if (e.is_stored()) {
      if (!e.is_regular() && !e.is_prng())
        throw std::runtime_error("Only data or pseudo-random records can be stored");
      slots[e.store_slot()] = &e;
    } else if (e.is_replay()) {
      const auto length = e.value();
      if (length == 0)
        continue;
      bool random = false;
      for (size_t i = 0; i < length; ++i) {
        if (!slots[i])
          throw std::runtime_error("Replay references uninitialized slot " + std::to_string(i));
        random |= slots[i]->is_prng() && slots[i]->count() != 0;
      }
      if (e.count() == 0) {
        if (output)
          throw std::runtime_error("Infinite replay has no finite reference sequence");
        return {std::nullopt, result.emitted};
      }
      if (length == 1 && !random && slots[0]->mode() == BITLOAD && projection == Projection::readback) {
        apply(*slots[0], e.count());
        continue;
      }
      if (output) {
        const uint64_t records = uint64_t(e.count()) * length;
        if (records > remaining)
          throw std::length_error("Replay exceeds sequence expansion limit");
        remaining -= records;
      }
      // For final state alone, skip repeated states. Compositions of these
      // bitwise updates and logical shifts settle to a fixed point or a
      // two-cycle. A live PRNG has additional state and cannot be skipped.
      auto before = previous;
      for (count_t left = e.count(); left; --left) {
        const auto start = previous;
        for (size_t i = 0; i < length; ++i)
          apply(*slots[i]);
        if (!output && (!random || !random_known)) {
          if (previous == start)
            break;
          if (left != e.count() && previous == before)
            left = 1 + (left - 1) % 2;
        }
        before = start;
      }
    } else if (e.control() & NOPASS) {
      continue; // discard
    } else if (e.is_regular() || e.is_prng()) {
      apply(e);
    } else if (e.is_final()) {
      if (previous || e.mode() == BITLOAD)
        previous = e.updated_value(previous.value_or(0));
      result.final = previous;
      if (output)
        output->push_back(e);
      break;
    } else {
      if (e.is_retrig()) {
        // The decoder consumes the payload; the output FIFO holds the pins.
        previous = e.value();
        contiguous = false;
      }
      if (output && projection == Projection::bitload)
        output->push_back(e);
    }
  }
  return result;
}

}
