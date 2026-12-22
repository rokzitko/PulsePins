// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

`ifndef RL_CONFIG_VH
`define RL_CONFIG_VH

// Enable the dormant strobe-clocked readback mode. Normal builds leave this
// disabled and sample qin with qin_clk when qin_valid is asserted.
//`define WEIRD_CLOCK

`ifndef PP_DATA_WIDTH
`define PP_DATA_WIDTH 32
`endif
package cfg;
 parameter int WIDTH_AVS = 32;
 parameter int WIDTH_DATA = `PP_DATA_WIDTH;
 parameter int WIDTH_COUNTER = 32;
 parameter int WIDTH_CONTROL = 32;
 parameter int WIDTH_TOTAL = WIDTH_DATA+WIDTH_COUNTER+WIDTH_CONTROL;
 parameter int WIDTH_TRANSPORT = WIDTH_CONTROL+WIDTH_COUNTER+32*((WIDTH_DATA+31)/32);
endpackage

`endif
