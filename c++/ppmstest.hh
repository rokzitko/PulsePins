// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// Multistreamer tests

#pragma once

#include <functional>
#include <iostream>
#include <string>
#include <tuple>
#include <unistd.h>
#include <utility>

#include "misc.hh"
#include "pio.hh"
#include "parser.hh"
#include "basic_multi_dma.hh"
#include "config.h"
#include "elements.hh"
#include "sequence.hh"
#include "readback.hh"
#include "ppworkflow.hh"
#include "qout.hh"

class mstests {
public:
  multistreamer &ms;
  qout &q;
  readback &rb;
  pio_out &pio_trig_int;
  const InputParser &input;
  const Verbosity &verb;

  mstests(multistreamer &_ms, qout &_q, readback &_rb, pio_out &_pio_trig_int, const InputParser &_input, const Verbosity &_v) :
          ms(_ms), q(_q), rb(_rb), pio_trig_int(_pio_trig_int), input(_input), verb(_v) {}

  static void trig1(pio_out &p, const bool enabled) {
    if (enabled) {
      const int delay = 100*1000;
      usleep(delay);
      p.write(1);
      usleep(delay);
      p.write(0);
      std::cout << "## Trigger sequence emitted." << std::endl;
    }
  }

  int test1(multistreamer &ms, qout &q, readback &rb, const InputParser &input, pio_out &pio) {
    std::cout << "test1 - one or another" << std::endl;
    const auto c = parse_count(input, "-c", "10");
    const auto cm = ndx2mode(input.get_uint32("-mode", 1));
    const auto timeout = input.exists("-timeout") || input.exists("-hard-timeout")
      ? readback_timeout_policy(input) : checked_readback_timeout_policy(1.0);
    int rc = RC_OK;
    PlaybackSession session1(ms.s1.sc, false), session2(ms.s2.sc, false);
    PlaybackSession session3(ms.s3.sc, false), session4(ms.s4.sc, false);
    auto prepare = [&](int i, basic_streamer &st) {
      Sequence s;
      s.push_back(el(0b1, 0b1, true)); // pattern, mask
      const auto v = random_value();
      s.push_back(el(c, v));
      s.push_back(el());
      if (verb.veryverbose) s.dump(std::cout, std::to_string(i) + "| ");
      rc |= transmit_sequence_checked(st.fifo, st.sc, s, verb);
      if (rc == RC_OK) {
        st.sc.trigger_enable();
        st.sc.status_report();
      }
      return std::make_pair(v, s);
    };
    auto [v1, el1] = prepare(1, ms.s1);
    if (rc != RC_OK)
      return rc;
    auto [v2, el2] = prepare(2, ms.s2);
    if (rc != RC_OK)
      return rc;
    auto [v3, el3] = prepare(3, ms.s3);
    if (rc != RC_OK)
      return rc;
    auto [v4, el4] = prepare(4, ms.s4);
    if (rc != RC_OK)
      return rc;
    q.cq.mode(cm);
    value_t result = combine(cm, v1, v2, v3, v4);
    Sequence el_ref;
    el_ref.push_back(el(c, result));
    el_ref.push_back(el());
    if (verb.veryverbose)
      std::cout << "comb_mode=" << to_string(cm) << " result=0x" << std::hex << result << std::endl;
    const bool trig_enabled = input.exists("-trig");
    const bool check = input.exists("-check");
    trig1(pio, trig_enabled);
    if (check) {
      usleep(10);
      if (verb.veryverbose) rb.check_fill_status();
      try {
        if (!rb.check(std::move(el_ref), timeout))
          return RC_ERROR_CHECK | (rb.last_operation_timed_out() ? RC_TIMEOUT : RC_OK);
      } catch (const ReadbackOverflow &e) {
        std::cerr << e.what() << std::endl;
        return RC_ERROR_OVERFLOW;
      }
    }
    session1.release();
    session2.release();
    session3.release();
    session4.release();
    return rc;
  }

  int run(int test) {
    std::cout << "Requested test " << std::dec << test << std::endl;
    int rc = RC_OK;
    switch (test) {
    case 0:
      std::cout << "There is nothing to do!" << std::endl;
      break;
    case 1:
      rc = test1(ms, q, rb, input, pio_trig_int);
      break;
    default:
      std::cerr << "Unknown test " << test << std::endl;
      rc = RC_INVALID_ARG;
      break;
    }
    return rc;
  }
};
