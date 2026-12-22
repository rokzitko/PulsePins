// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Rok Zitko

#pragma once

#include <cstdint>
#include <ostream>
#include <string_view>

#include "ppmisc.hh"
#include "definitions.hh"

// These options belong only to ppinfo. Other tools use -v for a value.
struct PpInfoOptions {
  unsigned verbosity = 0;
  bool help = false;

  bool add(std::string_view arg) {
    if (arg == "-h" || arg == "--help")
      help = true;
    else if (arg == "--verbose")
      ++verbosity;
    else if (arg.size() > 1 && arg.front() == '-' && arg.find_first_not_of('v', 1) == arg.npos)
      verbosity += arg.size() - 1;
    else
      return false;
    return true;
  }
};

inline int report_ppinfo_identity(std::ostream &out, unsigned verbosity, uint32_t abi, uint32_t timestamp) {
  const auto width = data_width_from_abi(abi);
  const bool match = abi == FPGA_ABI && abi == SYSID_QSYS_1_ID;
  out << "FPGA data width: ";
  if (width)
    out << *width << " bits\n";
  else
    out << "unknown\n";
  out << "FPGA ABI version: " << abi << (match ? " (matches software)" : " (MISMATCH)") << '\n'
      << "Bitstream timestamp: " << format_sysid_timestamp(timestamp) << '\n';
  if (verbosity >= 1) {
    out << "Build: commit " << TOSTRING(GIT_HASH) << ", compiled " << __DATE__ << ' ' << __TIME__ << '\n'
        << "Design ID: " << tidbit << '\n';
    if (match) {
      out << "Streamers: " << STREAMER_MASK_BITS << ", external triggers: " << WIDTH_EXT_TRIGGER
          << ", AUX: " << (HAS_AUX ? "available" : "unavailable") << '\n'
          << "Data mask: 0x" << std::hex << DATA_MASK << std::dec << '\n'
          << "Bytes per element: " << BYTES_TOTAL << " FIFO/DMA, " << WIDTH_TOTAL/8 << " PPBF\n";
    }
  }
  if (verbosity >= 3)
    out << "SYSID timestamp: " << timestamp << ", ABI [0x" << std::hex
        << LWHPSFPGA_OFST + SYSID_QSYS_1_BASE << "] = 0x" << abi << std::dec << '\n';
  return match ? RC_OK : RC_ERROR_CHECK;
}
