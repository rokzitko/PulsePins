// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// Host-side wrapper for the readback / run-length encoder subsystem.
//
// The readback path observes the streamer output (or external pins when output-enable is
// disabled), re-encodes it into run-length elements, and lets software either dump the
// captured sequence or compare it against a host-side reference `Sequence`.
// Architectural overview lives in `docs/docs/readback.md` and `ip/rl_encoder_if/README.md`.

#pragma once

#include <chrono>
#include <cmath>
#include <cstddef>
#include <exception>
#include <iomanip>
#include <iostream>
#include <limits>
#include <optional>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <utility>

#include "colors.hh"
#include "address_map.hh"
#include "delay.hh"
#include "fpga.hh"
#include "options.hh"
#include "stall_timeout.hh"
#include "streamer.hh"

static_assert(address_map::contains(address_map::h2f::rl_encoder_if, 8));

namespace readback_detail {

constexpr std::size_t ceil_div(const std::size_t numerator, const std::size_t denominator) {
  return (numerator + denominator - 1) / denominator;
}

inline constexpr std::size_t fifo_word_bits = WIDTH_AVS_BUS;
inline constexpr std::size_t element_bits = WIDTH_TOTAL;
// FIFO fill is reported in bus-width slices; a readback element spans the full encoded element width.
inline constexpr std::size_t fifo_words_per_element = ceil_div(element_bits, fifo_word_bits);

static_assert(fifo_word_bits > 0);
static_assert(element_bits == WIDTH_CONTROL + WIDTH_COUNTER + WIDTH_DATA);
static_assert(FIFO_RL_OUT_AVALONMM_AVALONMM_DATA_WIDTH == WIDTH_AVS_BUS);
static_assert(FIFO_RL_OUT_AVALONMM_AVALONST_DATA_WIDTH == WIDTH_AVS_BUS);
static_assert(std::numeric_limits<bus_t>::digits == WIDTH_AVS_BUS);
static_assert(std::numeric_limits<decltype(std::declval<fifo&>().read())>::digits >= WIDTH_AVS_BUS,
              "fifo::read() must return the complete readback FIFO bus word");

template <typename T>
constexpr T low_bits_mask(const std::size_t bits) {
  static_assert(std::is_unsigned_v<T>);
  constexpr auto width = std::numeric_limits<T>::digits;
  if (bits == 0)
    return T{0};
  if (bits >= width)
    return ~T{0};
  return static_cast<T>((T{1} << bits) - T{1});
}

template <typename Field, std::size_t width_bits, typename ReadWord>
Field read_fifo_field(bus_t &word, std::size_t &bits_available, ReadWord &&read_word) {
  static_assert(std::is_unsigned_v<Field>);
  static_assert(width_bits <= std::numeric_limits<Field>::digits);
  using unsigned_bus_t = std::make_unsigned_t<bus_t>;
  using unsigned_field_t = std::make_unsigned_t<Field>;

  unsigned_field_t result = 0;
  std::size_t remaining = width_bits;
  while (remaining > 0) {
    if (bits_available == 0) {
      word = static_cast<bus_t>(read_word());
      bits_available = fifo_word_bits;
    }
    const auto take = remaining < bits_available ? remaining : bits_available;
    const auto shift = bits_available - take;
    const auto chunk = (static_cast<unsigned_bus_t>(word) >> shift) & low_bits_mask<unsigned_bus_t>(take);
    if (take == std::numeric_limits<unsigned_field_t>::digits)
      result = static_cast<unsigned_field_t>(chunk);
    else
      result = static_cast<unsigned_field_t>((result << take) | static_cast<unsigned_field_t>(chunk));
    bits_available -= take;
    remaining -= take;
  }
  return static_cast<Field>(result);
}

}

class ReadbackException : public std::exception {
  std::string msg;
public:
  ReadbackException(const std::string &_msg) : msg(_msg) {}
  const char* what() const noexcept override {
    return msg.c_str();
  }
};

class ReadbackOverflow : public ReadbackException {
public:
  ReadbackOverflow() : ReadbackException("Readback overflow detected; capture is incomplete.") {}
};

enum class ReadbackEnd { complete, first_timeout, idle_timeout, total_timeout, failure };

struct ReadbackTimeoutPolicy {
  double first_element_timeout_s = 0.0;
  double idle_timeout_s = 0.0;
  double total_timeout_s = 0.0;

  bool enabled() const noexcept {
    return first_element_timeout_s > 0.0 || idle_timeout_s > 0.0 || total_timeout_s > 0.0;
  }
};

inline ReadbackTimeoutPolicy legacy_readback_timeout_policy(const double timeout) {
  if (!std::isfinite(timeout))
    throw std::invalid_argument("Readback timeout must be finite");
  if (timeout > 0.0)
    return {0.0, timeout, 0.0};
  if (timeout < 0.0)
    return {0.0, 0.0, std::abs(timeout)};
  return {};
}

inline ReadbackTimeoutPolicy checked_readback_timeout_policy(const double timeout) {
  auto policy = legacy_readback_timeout_policy(timeout);
  policy.first_element_timeout_s = policy.idle_timeout_s;
  return policy;
}

namespace readback_detail {

// A capture deadline ends a recording normally. Data loss and read failures
// must reach the caller even when the deadline expires at the same time.
template<typename Source, typename Accept, typename Complete>
ReadbackEnd receive(Source &source, const ReadbackTimeoutPolicy &policy, Accept accept, Complete complete) {
  using clock = std::chrono::steady_clock;
  const auto start = clock::now();
  std::optional<clock::time_point> last;
  for (;;) {
    if (source.overflow())
      throw ReadbackOverflow();
    const bool ready = source.filled();
    if (complete()) {
      // Check one unexpected run, without draining an unbounded bad stream.
      if (ready)
        accept(source.read());
      return ReadbackEnd::complete;
    }
    const auto now = clock::now();
    const auto elapsed = std::chrono::duration<double>(now - start).count();
    if (policy.total_timeout_s > 0 && elapsed >= policy.total_timeout_s)
      return ReadbackEnd::total_timeout;
    if (ready) {
      accept(source.read());
      last = clock::now();
      continue;
    }
    if (!last && policy.first_element_timeout_s > 0 && elapsed >= policy.first_element_timeout_s)
      return ReadbackEnd::first_timeout;
    if (last && policy.idle_timeout_s > 0 && std::chrono::duration<double>(now - *last).count() >= policy.idle_timeout_s)
      return ReadbackEnd::idle_timeout;
    sleep_1ms();
  }
}

}

class readback
{
private:
  FPGA &fpga;
  fifo f;
  loc lcontrol;                // control interface port (reset signal)
  loc lmode;                   // readback mode port
  loc lstatus;                 // status port
  loc lcounter;                // pulse counter port
  loc lcrc32;                  // CRC port
  const Verbosity &v;
  std::ostream &F = std::cout; // output stream for messages
  std::string prefix = "C ";   // prefix for element reporting
  ReadbackEnd last_end_ = ReadbackEnd::complete;

  template<typename Accept, typename Complete>
  void receive(const ReadbackTimeoutPolicy &policy, Accept accept, Complete complete, bool report_timeout) {
    last_end_ = ReadbackEnd::failure;
    const auto end = readback_detail::receive(*this, policy, accept, complete);
    if (overflow())
      throw ReadbackOverflow();
    last_end_ = end;
    if (report_timeout || v.veryverbose) {
      switch (last_end_) {
        case ReadbackEnd::first_timeout: F << "Timeout waiting for the first readback element.\n"; break;
        case ReadbackEnd::idle_timeout: F << "Timeout waiting for more readback data.\n"; break;
        case ReadbackEnd::total_timeout: F << "Timeout waiting for readback completion.\n"; break;
        case ReadbackEnd::complete:
        case ReadbackEnd::failure: break;
      }
    }
  }

  template <typename Field, std::size_t width_bits>
  Field read_fifo_field(bus_t &word, std::size_t &bits_available) {
    // The FIFO width adapter presents the encoded element MSB-first: control, then count, then value.
    return readback_detail::read_fifo_field<Field, width_bits>(word, bits_available, [this]() { return f.read(); });
  }

public:
  readback(FPGA &_fpga,
            const mm &dev,
            const address_map::H2fRegion base,
            const address_map::H2fRegion csr_base,
            const address_map::H2fRegion control_base,
            std::string name = "readback"s) :
    fpga(_fpga),
    f(dev, base.base, csr_base.base, name),
    lcontrol(dev, control_base.base, name + "/control"),    // w
    lmode(dev, control_base.base, 4, name + "/mode"),    // w
    lstatus(dev, control_base.base, name + "/status"),     // r
    lcounter(dev, control_base.base, 4, name + "/counter"), // r
    lcrc32(dev, control_base.base, 8, name + "/crc32"),   // r
    v(fpga.v)
    {
      reset();
    }

  readback(const ReadbackOptions &opts,
            FPGA &_fpga) :
    readback(_fpga, _fpga.dev_h2f,
             address_map::h2f::fifo_rl_out,
             address_map::h2f::fifo_rl_in_csr,
             address_map::h2f::rl_encoder_if) {
      mode(opts.mode);
    }

  readback(const InputParser &input,
            FPGA &_fpga) :
    readback(resolve_readback_options(input), _fpga) {
    }

  void check_fill_status() {
    f.fill();
    f.status();
  }

  // Returns true if there are elements to be read back.
  bool filled() {
    return f.fill() >= readback_detail::fifo_words_per_element;
  }

  void clear_fifo() {
    TimeoutGuard watchdog("readback FIFO drain", default_transport_stall_timeout_s);
    while (1) {
      const auto current_fill = f.fill();
      if (current_fill == 0)
        return;
      watchdog.throw_if_total_timeout("fill=" + std::to_string(current_fill));
      f.read(); // ignore return value
    }
  }

    // Reset the hardware encoder, wait long enough for the streamer domain to observe it,
    // then drain any stale FIFO contents.
    void reset() {
    if (v.veryverbose)
      F << "Readback: resetting" << std::endl;
    uint32_t control = 0;
    uint32_t mask = 0b1;
    BITMASK_SET(control, mask);
    lcontrol.write(control);
    fpga.sleep_for_at_least_n_streamer_periods(5);
    BITMASK_CLEAR(control, mask);
    lcontrol.write(control);
    clear_fifo();
  }

    // Normal bitstreams support only valid/qin_clk sampling. The strobe-clocked
    // mode is dormant in RTL behind WEIRD_CLOCK, so reject attempts to select it.
    void mode(const uint32_t m) {
    if (m != readback_mode_valid_clk)
      throw std::runtime_error("readback strobe mode requires a WEIRD_CLOCK RTL build");
    if (v.veryverbose)
      F << "Readback: setting mode=" << readback_mode_valid_clk << " {valid/clk}" << std::endl;
    lmode.write(readback_mode_valid_clk);
  }

  port_t get_crc32() {
    return lcrc32.read();
  }

  void status_report() {
    const auto s = lstatus.read();
    const auto c = lcounter.read();
    const auto crc32 = lcrc32.read();
    std::cout << "Readback status: ";
    if (s & 1) std::cout << yellow << "{empty} " << rst;;
    if (s & 2) std::cout << red << "{reset} " << rst;
    std::cout << (s & 4 ? "{mode=valid/clk} " : "{mode=valid/clk,strobe-disabled} ");
    if (s & 8) std::cout << red << "{overflow} " << rst;
    std::cout << " counter=" << std::dec << c;
    std::cout << " CRC=0x" << std::hex << std::setw(8) << std::setfill('0') << crc32 << std::endl;
  }

    // Returns true if the encoder attempted to write into a full FIFO. This implies data
    // loss and should be treated as a verification failure.
  bool overflow() {
    return lstatus.read() & 8;
  }

  bool last_operation_timed_out() const noexcept {
    return last_end_ != ReadbackEnd::complete && last_end_ != ReadbackEnd::failure;
  }

  ReadbackEnd last_end() const noexcept { return last_end_; }

  el read() {
    const auto current_fill = f.fill();
    if (current_fill < readback_detail::fifo_words_per_element)
      throw ReadbackException("Incomplete readback FIFO element: fill=" + std::to_string(current_fill) +
                              " required=" + std::to_string(readback_detail::fifo_words_per_element));
    bus_t word = 0;
    std::size_t bits_available = 0;
    [[maybe_unused]] const control_t control = read_fifo_field<control_t, WIDTH_CONTROL>(word, bits_available);
    const count_t count = read_fifo_field<count_t, WIDTH_COUNTER>(word, bits_available);
    const value_t value = read_fifo_field<value_t, Sample::words*WIDTH_AVS_BUS>(word, bits_available);
    return el{count, value}; // regular element
  }

  Sequence capture_sequence(const ReadbackTimeoutPolicy &timeout_policy = {}) {
    if (v.veryverbose)
      status_report();
    Sequence captured;
    receive(timeout_policy, [&](const el &e) { captured.push_back(e); }, [] { return false; }, false);
    if (v.veryverbose)
      status_report();
    return captured;
  }

  Sequence capture_sequence(const double timeout) {
    return capture_sequence(legacy_readback_timeout_policy(timeout));
  }

    // Read back indefinitely and print each captured run if verbosity is enabled.
    // If timeout>0: timeout in seconds after the last data were read.
    // If timeout<0: timeout in seconds (abs value) after the initial time.
  void read_all(const ReadbackTimeoutPolicy &timeout_policy = {}) {
    if (v.veryverbose)
      status_report();
    uint64_t n = 0, len = 0;
    receive(timeout_policy, [&](const el &e) {
      if (v.verbose)
        F << prefix << n << " " << e << std::endl;
      n++;
      len += e.count();
    }, [] { return false; }, true);
    F << "Readback report: size=" << std::dec << n << " length=" << std::dec << len << std::endl;
    if (v.veryverbose)
      status_report();
  }

  void read_all(const double timeout) {
    read_all(legacy_readback_timeout_policy(timeout));
  }

    // Compare a captured readback stream against a reference sequence.
    // Returns true if no errors are detected.
  bool check(Sequence elements, const ReadbackTimeoutPolicy &timeout_policy = {}, bool require_sample = false) {
    // size, data_size, length need to be computed now, because elements are consumed in the checking process
    const size_t size = elements.size();
    const size_t data_size = elements.data_size();
    const uint64_t length = elements.length();
    if (v.veryverbose)
      status_report();
    if (v.verbosecheck)
      F << prefix << "Starting a readback check, size=" << std::dec << size << " length=" << std::dec << length << std::endl;
    size_t n = 0;       // Element counter
    size_t n_error = 0; // Number of errors
    uint64_t len = 0;
    auto skip_controls = [&] {
      while (!elements.empty() && (!elements.front().is_regular() || !elements.front().count()))
        elements.pop_front();
    };
    skip_controls();
    receive(timeout_policy, [&](const el &e) {
      if (v.verbosecheck)
        F << prefix << n << " " << e << std::endl;
      if (elements.empty()) {
        F << prefix << "ERROR: unexpected readback element " << e << std::endl;
        n_error++;
      } else {
        if (e != elements.front()) {
          F << prefix << "ERROR: " << n << " " << e << "   <--->   " << elements.front() << std::endl;
          n_error++;
        }
        elements.pop_front();
        skip_controls();
      }
      n++;
      len += e.count();
    }, [&] { return elements.empty() && (!require_sample || n != 0); }, true);
    if (last_operation_timed_out())
      return false;
    F << prefix << "Checker report: " << n_error << " errors for " << n << " elements checked, error ratio=" << (n ? double(n_error)/n : 0)
          << ", length=" << len << std::endl;
    if (v.veryverbose)
      status_report();
    int64_t diff_size = int64_t(n) - int64_t(data_size);
    int64_t diff_length = int64_t(len) - int64_t(length);
    F << prefix << "Size difference=" << diff_size << " Length difference=" << diff_length << std::endl;
    F << prefix << (n_error ? red : green) << (n_error ? "#### FAILURE ####" : "SUCCESS") << rst << std::endl;
    return n_error == 0;
  }

  bool check(Sequence elements, const double timeout) {
    return check(std::move(elements), legacy_readback_timeout_policy(timeout));
  }
};
