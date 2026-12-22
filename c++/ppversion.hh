// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Rok Zitko
//
// Build-time version constants for the PulsePins host tools.

#pragma once

#include "data_width.hh"

#define VERSION "2026.12"

const int tidbit = TIDBITNR;
const int version = FPGA_ABI; // must match SYSID_QSYS_1_ID
