// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Rok Zitko
//
// DMA-backed sequence transport for the PulsePins streamer.
//
// This transport writes the sequence into SDRAM first, then asks the MSGDMA engine to feed
// that buffer into the streamer ingress path. It is useful when long sequences or repeated
// replays would make CPU-driven FIFO writes less attractive.

#pragma once

#include <cstdio>
#include <cstdint> // integer types, uint32_t, etc.
#include <iostream>
#include <optional>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unistd.h> // usleep

#include "tidbit.hh"
#include "address_map.hh"
#include "delay.hh"
#include "fifo.hh"
#include "dma.hh"
#include "misc.hh"
#include "verbosity.hh"
#include "config.h"
#include "definitions.hh"
#include "colors.hh"
#include "elements.hh"
#include "sequence.hh"

static_assert(address_map::contains(address_map::h2f::msgdma_1_csr, 0x08));
static_assert(address_map::contains(address_map::h2f::msgdma_1_descriptor_slave, 0x0C));

// DMA transport wrapper for one streamer input path.
class streamer_dma : private c_dma
{
public:
  const size_t max_size; // in bytes
  mm sdram;
  int report_interval = 300; // report DMA status every report_interval milliseconds when waiting for transfer to complete
  const Verbosity &v;

  static void validate_sdram_range(std::uintptr_t base, size_t capacity, size_t offset, size_t size) {
    if (offset > capacity || size > capacity - offset)
      throw std::runtime_error("DMA transfer exceeds configured staging buffer size.");
    if (offset > UINTPTR_MAX - base)
      throw std::out_of_range("DMA transfer address overflows uintptr_t");
    c_dma::validate_range(base + offset, size);
    if (size > MSGDMA_1_DESCRIPTOR_SLAVE_MAX_BYTE)
      throw std::out_of_range("DMA transfer exceeds hardware descriptor limit");
    if (base % sizeof(bus_t) || offset % BYTES_TOTAL || size % BYTES_TOTAL)
      throw std::invalid_argument("Streamer DMA requires word-aligned storage and whole records");
  }

  void enqueue_sdram_range(const size_t offset, const size_t size) {
    validate_sdram_range(sdram.get_base(), max_size, offset, size);
    enqueue_src_addr(sdram.get_base() + offset, size);
  }

  streamer_dma(const mm &dev,
                const address_map::H2fRegion csr_base,
                const address_map::H2fRegion descriptor_base,
                const std::uintptr_t ram_addr,
                const size_t _max_size,
                const Verbosity &_v) :
    c_dma(dev, csr_base.base, descriptor_base.base, _v.veryverbose),
    max_size(_max_size),
    sdram(ram_addr, max_size),
    v(_v) {
      reset();
    }

  // Materialize one element into the SDRAM staging buffer at logical position `i`.
  void write_element(const int i, const el &e) {
    if (i < 0)
      throw std::out_of_range("DMA buffer element index must be non-negative");
    if (size_t(i) >= max_size/BYTES_TOTAL)
      throw std::runtime_error("Out of bounds.");
    auto *dest = static_cast<volatile bus_t *>(sdram.get_ptr(size_t(i)*BYTES_TOTAL));
    for (auto word : Sample::pack(e.control(), e.count(), e.value()))
      *dest++ = word;
  }

  // Copy the whole sequence into the SDRAM staging buffer and return the byte count.
  size_t prepare(const Sequence &elements) {
    if (elements.size() > max_size/BYTES_TOTAL)
      throw std::runtime_error("DMA buffer size exceeds configured staging buffer size.");
    size_t i = 0;
    for(const auto &e : elements)
      write_element(i++, e);
    return BYTES_TOTAL*i;
  }

  template <typename T>
  [[noreturn]] void throw_verify_mismatch(const size_t element_index,
                                          const char *field,
                                          const size_t byte_offset,
                                          const T expected,
                                          const T actual) const {
    std::ostringstream ss;
    ss << "DMA buffer mismatch at element " << std::dec << element_index
       << " field " << field
       << " byte_offset=" << byte_offset
       << ": expected=0x" << std::hex << static_cast<uint64_t>(expected)
       << " actual=0x" << static_cast<uint64_t>(actual);
    throw std::runtime_error(ss.str());
  }

  // Re-read the SDRAM staging buffer and check that it matches the source sequence.
  bool verify(const Sequence &elements) {
    if (elements.size() > max_size/BYTES_TOTAL)
      throw std::runtime_error("DMA buffer verification exceeds configured staging buffer size.");
    size_t element_index = 0;
    for(const auto &e : elements) {
      const size_t offset = element_index * BYTES_TOTAL;
      const auto words = Sample::pack(e.control(), e.count(), e.value());
      const auto *src = static_cast<volatile bus_t *>(sdram.get_ptr(offset));
      for (size_t i = 0; i < words.size(); i++) {
        const auto actual = src[i];
        if (actual != words[i])
          throw_verify_mismatch(element_index, i == 0 ? "control" : i == 1 ? "count" : "value",
                                offset + i*sizeof(bus_t), words[i], actual);
      }
      element_index++;
    }
    return true;
  }

  void report() {
    std::cout << "DMA " << status_string() << std::endl;
  }

  void check_transfer() {
    throw_if_error_status("DMA transfer");
  }

  static void validate_transfer(std::uintptr_t base, size_t capacity, size_t size, size_t repetitions,
                                std::optional<size_t> final_offset, size_t final_size) {
    validate_sdram_range(base, capacity, 0, size);
    if (final_offset) {
      if (!repetitions)
        throw std::invalid_argument("Infinite DMA transfer cannot have a final descriptor");
      validate_sdram_range(base, capacity, *final_offset, final_size);
    } else if (final_size) {
      throw std::invalid_argument("Final DMA descriptor requires an offset");
    }
  }

  // The engine runs independently once dispatched. Run the callback exactly
  // once, before waiting for a long transfer to drain through the streamer.
  template<typename OnStart>
  void transfer_with_start(
    size_t size, size_t repetitions, std::optional<size_t> final_offset, size_t final_size, OnStart on_start) {
    constexpr size_t depth = MSGDMA_1_DESCRIPTOR_SLAVE_DESCRIPTOR_FIFO_DEPTH;
    validate_transfer(sdram.get_base(), max_size, size, repetitions, final_offset, final_size);
    reset();
    try {
      auto start = [&] {
        initiate_transfer();
        check_transfer();
        on_start();
      };
      auto wait_for_room = [&] {
        TimeoutGuard watchdog("DMA descriptor FIFO space wait", default_transport_stall_timeout_s);
        std::optional<uint16_t> previous_fill;
        for (;;) {
          check_transfer();
          const auto fill = read_fill();
          if (fill < depth-2)
            break;
          watchdog.progress_if_changed(previous_fill, fill);
          watchdog.throw_if_stalled(status_string());
          usleep(100);
        }
      };
      bool started = false;
      for (size_t cnt = 0; cnt < repetitions || repetitions == 0; cnt++) {
        if (started)
          wait_for_room();
        enqueue_sdram_range(0, size);
        if (!started && cnt == depth-4) {
          start();
          started = true;
        }
      }
      if (final_offset) {
        if (started)
          wait_for_room();
        enqueue_sdram_range(*final_offset, final_size);
      }
      if (!started)
        start();
      wait(report_interval*1000);
      if (v.veryverbose) report();
    } catch (...) {
      // Cancel pending descriptors, retaining the original failure.
      try { reset(); } catch (...) { std::fprintf(stderr, "DMA abort reset failed\n"); }
      throw;
    }
  }

  void transfer(const size_t size) {
    transfer_with_start(size, 1, std::nullopt, 0, [] {});
  }

  // `repetitions = 0` means repeat indefinitely.
  void transfer_multiple_times(
    size_t size, size_t repetitions, std::optional<size_t> final_offset = std::nullopt, size_t final_size = 0) {
    transfer_with_start(size, repetitions, final_offset, final_size, [] {});
  }

  // End-to-end helper: prepare, optionally verify, then transfer.
  void send_sequence(const Sequence &elements, const bool verify_buffer = true) {
    const size_t size = prepare(elements);
    if (verify_buffer)
      verify(elements);
    transfer(size);
  }
};
