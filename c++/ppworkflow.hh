// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Rok Zitko

#pragma once

// Shared execution helpers for commands that stream a Sequence into the FPGA.
//
// `send_and_trig(...)` is the common high-level workflow used by several tools:
//   - append the expected final output value
//   - transmit the sequence through the chosen transport
//   - arm or force the trigger
//   - optionally validate the readback stream
//   - wait for completion and check final-state invariants
//   - report FIFO, CRC, readback, and counter status
//
// The goal is consistent behavior across CLI entry points, so changes here should be
// treated as policy changes for multiple commands, not as a local helper tweak.

#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <functional>
#include <iomanip>
#include <iostream>
#include <optional>
#include <stdexcept>
#include <utility>

#include "colors.hh"
#include "format.hh"
#include "misc.hh"
#include "delay.hh"
#include "parser.hh"
#include "verbosity.hh"
#include "elements.hh"
#include "sequence.hh"
#include "stall_timeout.hh"
#include "streamer_control.hh"
#include "sequences.hh"
#include "readback.hh"
#include "counter.hh"
#include "definitions.hh"

inline void convert_for_readback_check(Sequence &s, const value_t initial_value = 0) {
  s.validate_final_is_terminal();
  Sequence reference;
  sequence_detail::execute(s, initial_value, &reference);
  s = std::move(reference);
}

inline constexpr double default_readback_first_element_timeout_s = 2.0;
inline constexpr double default_readback_idle_timeout_s = 2.0;
inline constexpr uint64_t default_output_fifo_ready_timeout_ms = 2'000;
inline constexpr const char *output_fifo_ready_timeout_text =
  "timed out waiting for streamer output FIFO data before force trigger";

inline ReadbackTimeoutPolicy readback_timeout_policy(const InputParser &input) {
  const bool has_timeout = input.exists("-timeout");
  const bool has_hard_timeout = input.exists("-hard-timeout");
  if (!has_timeout && !has_hard_timeout) {
    return {default_readback_first_element_timeout_s, default_readback_idle_timeout_s, 0.0};
  }

  double idle_timeout = 0.0;
  double hard_timeout = 0.0;
  bool timeout_disabled = false;

  if (has_timeout) {
    const double timeout = parse_double(input, "-timeout", "0");
    if (!std::isfinite(timeout))
      throw std::runtime_error("-timeout must be finite.");
    if (timeout == 0.0) {
      timeout_disabled = true;
    } else if (timeout > 0.0) {
      idle_timeout = timeout;
    } else {
      if (has_hard_timeout)
        throw std::runtime_error("Use either negative -timeout or -hard-timeout, not both.");
      hard_timeout = std::abs(timeout);
    }
  }

  if (has_hard_timeout) {
    hard_timeout = parse_time(input, "-hard-timeout", "0");
    if (!std::isfinite(hard_timeout) || hard_timeout <= 0.0)
      throw std::runtime_error("-hard-timeout must be greater than zero.");
  }

  if (timeout_disabled && idle_timeout == 0.0 && hard_timeout == 0.0) {
    std::cout << "readback timeout disabled" << std::endl;
    return {};
  }
  if (idle_timeout > 0.0)
    std::cout << "readback timeout=" << idle_timeout << "s [after last read]" << std::endl;
  if (hard_timeout > 0.0)
    std::cout << "readback hard-timeout=" << hard_timeout << "s [after start]" << std::endl;
  return {0.0, idle_timeout, hard_timeout};
}

inline std::optional<value_t> explicit_final_output(const Sequence &elements)
{
  elements.validate_final_is_terminal();
  if (!elements.empty() && elements.back().is_final())
    return elements.back().value();
  return std::nullopt;
}

inline bool random_final_requested(const InputParser &input)
{
  return input.exists("-random_final") || envVarExists("PP_RANDOM_FINAL");
}

inline el no_modify_final_output()
{
  return el::final_with_value(BitOr(0));
}

inline std::optional<value_t> infer_sequence_final_output(const Sequence &elements, value_t initial_value)
{
  elements.validate_final_is_terminal();
  return sequence_detail::execute(elements, initial_value).final;
}

inline void prepare_final_record(Sequence &elements, const InputParser &input)
{
  const bool use_t = input.exists("-t");
  const bool use_random = random_final_requested(input);
  if (use_t && use_random)
    throw std::runtime_error("Specify only one final output policy: -t, -random_final, or PP_RANDOM_FINAL");

  if (explicit_final_output(elements)) {
    if (use_t || use_random)
      throw std::runtime_error("Sequence already contains an explicit final output; omit -t/-random_final/PP_RANDOM_FINAL or remove the final record");
  } else if (use_t) {
    elements.push_back(el(parse_value(input, "-t", "0")));
  } else if (use_random) {
    elements.push_back(el(random_value()));
  } else {
    elements.push_back(no_modify_final_output());
  }
}

inline std::optional<value_t> append_final_output(Sequence &elements, const InputParser &input, value_t initial_value = 0)
{
  prepare_final_record(elements, input);
  return infer_sequence_final_output(elements, initial_value);
}

inline std::pair<Sequence, std::optional<value_t>> prepare_sequence_for_streaming(const Sequence &elements,
                                                                                  const InputParser &input,
                                                                                  const value_t initial_value = 0)
{
  Sequence prepared = elements;
  const auto final = append_final_output(prepared, input, initial_value);
  return {std::move(prepared), final};
}

struct PreparedPlayback {
  Sequence elements;
  Sequence reference;
  std::optional<value_t> final;
  bool require_sample = false;
};

inline void validate_queue_size(const Sequence &elements) {
  if (elements.size() > max_size)
    throw std::runtime_error(
      "Sequence will not fit in buffers. size=" + std::to_string(elements.size()) + " max_size=" + std::to_string(max_size));
}

inline PreparedPlayback prepare_playback(const Sequence &elements, const InputParser &input, value_t initial_value, bool check) {
  PreparedPlayback prepared;
  prepared.elements = elements;
  prepare_final_record(prepared.elements, input);
  validate_queue_size(prepared.elements);
  const auto execution = sequence_detail::execute(prepared.elements, initial_value, check ? &prepared.reference : nullptr);
  prepared.final = execution.final;
  // Checked no-strobe-only programs must still wait for the first sample.
  // A genuinely empty program can complete without any samples.
  prepared.require_sample = execution.emitted;
  return prepared;
}

struct PlaybackOptions {
  bool force;
  bool check;
  bool read;
  bool wait;
  double delay;
  ReadbackTimeoutPolicy timeout;
};

inline PlaybackOptions playback_options(const InputParser &input, const bool force) {
  const double delay = force && input.exists("-delay") ? parse_time(input, "-delay", "0") : 0.0;
  if (!std::isfinite(delay) || delay < 0 || delay >= std::chrono::duration<double>(std::chrono::nanoseconds::max()).count())
    throw std::invalid_argument("Invalid force trigger delay");
  return {force, input.exists("-check"), input.exists("-read"), !input.exists("-dont_wait"),
          delay, readback_timeout_policy(input)};
}

enum class PlaybackPhase { transmission, trigger, readback, completion, verification };

struct PlaybackResult {
  int rc;
  PlaybackPhase phase;
};

inline const char *playback_timeout_text(PlaybackPhase phase) {
  switch (phase) {
    case PlaybackPhase::transmission: return "timed out transmitting sequence";
    case PlaybackPhase::trigger: return output_fifo_ready_timeout_text;
    case PlaybackPhase::readback: return "timed out waiting for readback data";
    case PlaybackPhase::completion: return streamer_completion_timeout_text;
    case PlaybackPhase::verification: return "timed out verifying streamer output";
  }
  return "playback timeout";
}

inline void dump_sequence(const Sequence &elements, const Verbosity &v)
{
  if (v.veryverbose)
    elements.dump(std::cout, "| ");
}

template<typename Transport, typename StreamerControl>
inline void transmit_sequence(Transport &tr,
                              StreamerControl &sc,
                              const Sequence &elements,
                              const Verbosity &v)
{
  if (v.veryverbose)
    tr.report();
  validate_queue_size(elements);
  tr.send_sequence(elements);
  sc.status_report();
  if (v.veryverbose)
    tr.report();
}

template<typename Transport, typename StreamerControl>
inline int transmit_sequence_checked(Transport &tr,
                                     StreamerControl &sc,
                                     const Sequence &elements,
                                     const Verbosity &v,
                                     std::ostream &out = std::cout)
{
  try {
    transmit_sequence(tr, sc, elements, v);
    return RC_OK;
  } catch (const StallTimeout &e) {
    out << red << e.what() << rst << std::endl;
    return RC_TIMEOUT;
  }
}

template<typename StreamerControl>
inline bool output_fifo_has_pending_data(StreamerControl &sc,
                                         uint64_t &ctr_in,
                                         uint64_t &ctr_out)
{
  ctr_in = sc.get_output_fifo_ctr_in();
  ctr_out = sc.get_output_fifo_ctr_out();
  return ctr_in > ctr_out;
}

template<typename StreamerControl, typename Check>
inline int wait_for_output_fifo_data(StreamerControl &sc, const Verbosity &v, const uint64_t max_cnt, Check check)
{
  if (v.veryverbose)
    std::cout << "Waiting for streamer output FIFO data before force trigger" << std::endl;

  uint64_t ctr_in = 0;
  uint64_t ctr_out = 0;
  for (uint64_t cnt = 0; ; cnt++) {
    const bool ready = output_fifo_has_pending_data(sc, ctr_in, ctr_out);
    check();
    if (ready)
      return RC_OK;
    if (cnt >= max_cnt)
      break;
    sleep_1ms();
  }

  if (v.verbose) {
    std::cout << red << "activate_trigger(): " << output_fifo_ready_timeout_text
              << " (ctr_in=" << with_underscores(ctr_in)
              << " ctr_out=" << with_underscores(ctr_out) << ")." << rst << std::endl;
    sc.status_report();
  }
  return RC_TIMEOUT;
}

template<typename StreamerControl>
inline int force_trigger_when_output_fifo_ready(StreamerControl &sc,
                                               const Verbosity &v,
                                               const uint64_t output_fifo_ready_timeout_ms = default_output_fifo_ready_timeout_ms)
{
  const int rc = wait_for_output_fifo_data(sc, v, output_fifo_ready_timeout_ms, [] {});
  if (rc != RC_OK)
    return rc;
  if (v.verbose)
    std::cout << cyan << " ---> Forcing trigger." << rst << std::endl;
  sc.trigger_force();
  sc.status_report();
  return RC_OK;
}

template<typename StreamerControl>
inline int activate_trigger(StreamerControl &sc,
                            const PlaybackOptions &options,
                            const Verbosity &v,
                            const uint64_t output_fifo_ready_timeout_ms = default_output_fifo_ready_timeout_ms)
{
  if (options.force) {
    if (options.delay > 0)
      sleepd(options.delay);
    return force_trigger_when_output_fifo_ready(sc, v, output_fifo_ready_timeout_ms);
  } else {
    if (v.verbose)
      std::cout << cyan << " --->  Arming trigger." << rst << std::endl;
    sc.trigger_enable();
    sc.status_report();
  }
  return RC_OK;
}

template<typename StreamerControl>
inline void deactivate_trigger(StreamerControl &sc,
                               const bool force_trigger,
                               const Verbosity &v)
{
  if (force_trigger) {
    if (v.verbose)
      std::cout << cyan << " ---> Clearing trigger." << rst << std::endl;
    sc.trigger_clear();
    sc.status_report();
  } else {
    if (v.verbose)
      std::cout << cyan << " --->  Disarming trigger." << rst << std::endl;
    sc.trigger_disable();
    sc.status_report();
  }
}

// Owns only the cleanup obligation. A triggered chain stays triggered until
// reset, so disarming alone is insufficient on a partial transmission or run.
template<typename StreamerControl>
class PlaybackSession {
  StreamerControl &sc;
  const bool force;
  bool active = true;

  template<typename Action>
  static void cleanup(Action action, const char *name) noexcept {
    try {
      action();
    } catch (...) {
      std::fprintf(stderr, "Failed to %s during playback abort\n", name);
    }
  }

public:
  PlaybackSession(StreamerControl &control, bool forced) : sc(control), force(forced) {}
  PlaybackSession(const PlaybackSession &) = delete;
  PlaybackSession &operator=(const PlaybackSession &) = delete;

  void release() noexcept { active = false; }

  void finish(const Verbosity &v) {
    deactivate_trigger(sc, force, v);
    release();
  }

  ~PlaybackSession() {
    if (active) {
      cleanup([&] { sc.stop(true); }, "stop streamer");
      cleanup([&] { if (force) sc.trigger_clear(); else sc.trigger_disable(); }, "deactivate trigger");
      cleanup([&] { sc.reset_streamer(); }, "reset streamer");
    }
  }
};

template<typename DMA, typename StreamerControl>
inline int play_dma_sequence(
  DMA &dma, StreamerControl &sc, const Verbosity &v, size_t size,
  size_t repetitions = 1, std::optional<size_t> final_offset = std::nullopt,
  uint64_t ready_timeout_ms = default_output_fifo_ready_timeout_ms) {
  PlaybackSession session(sc, true);
  dma.transfer_with_start(size, repetitions, final_offset, final_offset ? BYTES_TOTAL : 0, [&] {
    if (wait_for_output_fifo_data(sc, v, ready_timeout_ms, [&] { dma.check_transfer(); }) != RC_OK)
      throw StallTimeout(output_fifo_ready_timeout_text);
    sc.trigger_force();
  });
  const int rc = sc.wait_to_complete(v);
  if (rc == RC_OK)
    session.finish(v);
  return rc;
}

template<typename StreamerControl, typename Readback, typename CounterBank>
inline int run_post_execution_checks(StreamerControl &sc,
                                    Readback &rb,
                                    CounterBank &ctr,
                                    const std::optional<value_t> final,
                                    bool rb_failure,
                                    const InputParser &input,
                                    int rc)
{
  // The remaining checks are post-completion invariants for the whole streamer path.
  bool post_execution_check_failure = false;
  sleep_1ms();
  // An extra run can cross the FIFO after the checker saw its last expected
  // element. Recheck once the streamer has finished and the status has settled.
  if (input.exists("-check") && rb.filled()) {
    std::cout << red << "Unexpected readback data after streamer completion." << rst << std::endl;
    rb_failure = true;
    rc |= RC_ERROR_CHECK;
  }
  value_t final_qout = sc.get_qout();
  const bool match = final && final_qout == *final;
  std::cout << "send_and_trig(): Final qout=" << hex8(final_qout) << " [" << dec13(final_qout) << "]";
  if (!final) {
    std::cout << " not checked (expected value not inferred)" << std::endl;
  } else if (match) {
    std::cout << " OK" << std::endl;
  } else {
    if (!(envVarExists("PP_IGNORE_QOUT_FINAL") || input.exists("-pp_ignore_qout_final"))) {
      std::cout << red << " Mismatch: expecting " << hex8(*final) << rst << std::endl;
      post_execution_check_failure = true;
      rc |= RC_ERROR_CHECK;
    }
  }
  sc.statistics();
  if (sc.get_input_fifo1_ctr_in() != sc.get_input_fifo1_ctr_out()) {
    std::cout << red << "Mismatch in the streamer input FIFO1 detected." << rst << std::endl;
    post_execution_check_failure = true;
    rc |= RC_ERROR_CHECK;
  }
  if (sc.get_input_fifo2_ctr_in() != sc.get_input_fifo2_ctr_out()) {
    std::cout << red << "Mismatch in the streamer input FIFO2 detected." << rst << std::endl;
    post_execution_check_failure = true;
    rc |= RC_ERROR_CHECK;
  }
  if (sc.get_output_fifo_ctr_in() != sc.get_output_fifo_ctr_out()) {
    std::cout << red << "Mismatch in the streamer output FIFO detected." << rst << std::endl;
    post_execution_check_failure = true;
    rc |= RC_ERROR_CHECK;
  }
  if (sc.get_overflow()) {
    std::cout << red << "Input FIFO overflow detected." << rst << std::endl;
    rc |= RC_ERROR_OVERFLOW;
  }
  if (rb.overflow()) {
    std::cout << red << "Readback overflow detected." << rst << std::endl;
    rc |= RC_ERROR_OVERFLOW;
  }
  ctr.latch_all();
  ctr.short_report();
  if (sc.buffer_error()) {
    std::cout << red << "Buffer error detected." << rst << std::endl;
    rc |= RC_ERROR_BUFFER_ERROR;
  }
  const auto crc32sc = sc.get_crc32();
  const auto crc32rb = rb.get_crc32();
  std::cout << "send_and_trig(): CRC=0x" << std::hex << std::setw(8) << std::setfill('0') << crc32sc;
  const bool crcOK = crc32sc == crc32rb;
  if (crcOK) {
    std::cout << green << " OK" << rst << std::endl;
  } else {
    std::cout << red << " Mismatch in readback CRC. Got=0x" << std::hex << std::setw(8) << std::setfill('0') << crc32rb << rst << std::endl;
    rc |= RC_ERROR_CRC_MISMATCH;
  }
  if (crcOK && rb_failure && !post_execution_check_failure)
    if (input.exists("-ignore_rb_error_if_crc_ok") || envVarExists("PP_IGNORE_RB_ERROR_IF_CRC_OK"))
      rc &= ~RC_ERROR_CHECK;
  return rc;
}

template<typename Transport, typename StreamerControl, typename Readback, typename CounterBank>
inline PlaybackResult play_sequence(Transport &tr, StreamerControl &sc, Readback &rb, CounterBank &ctr,
                                    const Sequence &elements, const InputParser &input, const bool force_trigger,
                                    const Verbosity &v, uint64_t ready_timeout_ms = default_output_fifo_ready_timeout_ms,
                                    const std::function<void()> &on_armed = {})
{
  const auto options = playback_options(input, force_trigger);
  auto prepared = prepare_playback(elements, input, sc.get_qout_streamer(), options.check);
  dump_sequence(prepared.elements, v);
  if (options.check && v.veryverbose && input.exists("-dump-converted"))
    prepared.reference.dump(std::cout, "% ");

  PlaybackSession session(sc, options.force);
  PlaybackResult result{RC_OK, PlaybackPhase::transmission};
  try {
    transmit_sequence(tr, sc, prepared.elements, v);
    result.phase = PlaybackPhase::trigger;
    result.rc = activate_trigger(sc, options, v, ready_timeout_ms);
    if (result.rc != RC_OK)
      return result;
    if (!options.force && on_armed)
      on_armed();

    result.phase = PlaybackPhase::readback;
    bool rb_failure = false;
    if (options.check) {
      if (v.veryverbose)
        rb.check_fill_status();
      rb_failure = !rb.check(std::move(prepared.reference), options.timeout, prepared.require_sample);
      if (rb_failure) {
        result.rc |= RC_ERROR_CHECK;
        if (rb.last_operation_timed_out()) {
          result.rc |= RC_TIMEOUT;
          return result;
        }
      }
    }
    if (options.read)
      rb.read_all(options.timeout);
    if (!options.wait) {
      if (result.rc == RC_OK)
        session.release(); // successful asynchronous playback remains active
      return result;
    }

    result.phase = PlaybackPhase::completion;
    const int wait_rc = sc.wait_to_complete(v);
    result.rc |= wait_rc;
    if (wait_rc != RC_OK) {
      if (wait_rc & RC_TIMEOUT)
        std::cout << red << "Skipping post-completion checks because the streamer "
                  << streamer_completion_timeout_text << "." << rst << std::endl;
      return result;
    }
    result.phase = PlaybackPhase::verification;
    result.rc = run_post_execution_checks(sc, rb, ctr, prepared.final, rb_failure, input, result.rc);
    if (result.rc == RC_OK)
      session.finish(v);
  } catch (const StallTimeout &e) {
    std::cerr << e.what() << std::endl;
    result.rc |= RC_TIMEOUT;
  } catch (const ReadbackOverflow &e) {
    std::cerr << e.what() << std::endl;
    result.rc |= RC_ERROR_OVERFLOW;
  }
  return result;
}

template<typename Transport>
inline int send_and_trig(
  Transport &tr, streamer_control &sc, readback &rb, counter &ctr,
  const Sequence &elements, const InputParser &input, const bool force_trigger, const Verbosity &v) {
  return play_sequence(tr, sc, rb, ctr, elements, input, force_trigger, v).rc;
}

constexpr bool force_trigger = true;
constexpr bool do_not_force_trigger = false;
