// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// PulsePins, Rok Zitko, 2020-2026

// Parts derived from rsyocto (c) Robin Sebastian (https://github.com/robseb/rsyocto).
// Licensed under the MIT license.

`default_nettype none

// Streamer clock build modes.
//
// `core_clk` is the control/Qsys clock used by the HPS-facing control plane.
// `streamer_clk` is the active output/measurement clock used by the streamer output path,
// readback encoder, and counters.
//
// Candidate sources for `streamer_clk` are:
// - `int_clk`: internal PLL-generated streaming clock
// - `EXT_CLKp`: direct external clock input
// - `clean_clk`: regenerated external clock after simple jitter-cleaning PLL
//
// Direct modes hard-wire one source at synthesis time.
// `SELECT_*` modes route the active source through `altclkctrl`, so software can switch
// sources at runtime using `gp_out[1:0]`.

// Uncomment one (and only one) of the following:
//`define INTERNAL_CLK
//`define EXTERNAL_CLK
//`define EXTERNAL_CLK_CLEAN
//`define SELECT_CLK
`define SELECT_CLK_CLEAN

`ifndef PP_DATA_WIDTH
`define PP_DATA_WIDTH 32
`endif
`define WIDTH_DATA         `PP_DATA_WIDTH
`define WIDTH_TRIGGER      8
`define WIDTH_TRIGGER_ALL  (`WIDTH_TRIGGER+3)
`define POS_TRIG_ENABLE    (`WIDTH_TRIGGER)
`define POS_TRIG_FORCE     (`WIDTH_TRIGGER+1)
`define POS_TRIG_RESET     (`WIDTH_TRIGGER+2)
`define WIDTH_AUX          8
`define WIDTH_CFG          21

parameter TS_SIGA_MUX_NR_IN = 8;
parameter TS_SIGA_MUX_WIDTH = $clog2(TS_SIGA_MUX_NR_IN);

`define CFG_OE                     0
`define CFG_TS_SEL_PPS             1
`define CFG_TS_SEL_SIGA_MUX_OFFSET 2
`define CFG_AUX_DIR_OFFSET         (2+TS_SIGA_MUX_WIDTH)
`define CFG_STREAMER_ACTIVE_MASK_OFFSET     13
`define CFG_STREAMER_ARMED_LIVE_MASK_OFFSET (`CFG_STREAMER_ACTIVE_MASK_OFFSET+4)

`define ARDUINO_DEBUG_PORT

// Top-level FPGA integration for PulsePins.
//
// This file ties together the major subsystems instantiated through `base_hps` and the
// board-level glue that is easier to understand at top level than inside Platform Designer:
//
// - the HPS/Avalon-MM control plane running on `core_clk`
// - four streamer cores sharing one active output/measurement path
// - trigger and qout combiners that select or merge those per-core signals
// - readback, counter, timestamp, and frequency-meter observability blocks
// - physical GPIO, AUX, PPS, external clock, and debug/status pin mappings
//
// A useful mental model is:
//   software -> HPS/Qsys control plane -> streamer/combiner fabric -> board pins
//                                              |
//                                              +-> readback / counters / timestamps / frequency meter

module pulsepins(
    // Optional debug/visibility header used during bring-up and probing.
`ifdef ARDUINO_DEBUG_PORT
    output          [15:0]      ARDUINO_IO,
`endif
    // HPS DDR and peripheral interfaces managed by the Platform Designer system.
    output          [14:0]      HPS_DDR3_ADDR,
    output           [2:0]      HPS_DDR3_BA,
    output                      HPS_DDR3_CAS_N,
    output                      HPS_DDR3_CKE,
    output                      HPS_DDR3_CK_N,
    output                      HPS_DDR3_CK_P,
    output                      HPS_DDR3_CS_N,
    output           [3:0]      HPS_DDR3_DM,
    inout           [31:0]      HPS_DDR3_DQ,
    inout            [3:0]      HPS_DDR3_DQS_N,
    inout            [3:0]      HPS_DDR3_DQS_P,
    output                      HPS_DDR3_ODT,
    output                      HPS_DDR3_RAS_N,
    output                      HPS_DDR3_RESET_N,
    input                       HPS_DDR3_RZQ,
    output                      HPS_DDR3_WE_N,
    output                      HPS_ENET_GTX_CLK,
    inout                       HPS_ENET_INT_N,
    output                      HPS_ENET_MDC,
    inout                       HPS_ENET_MDIO,
    input                       HPS_ENET_RX_CLK,
    input            [3:0]      HPS_ENET_RX_DATA,
    input                       HPS_ENET_RX_DV,
    output           [3:0]      HPS_ENET_TX_DATA,
    output                      HPS_ENET_TX_EN,
    inout                       HPS_I2C1_SCLK,
    inout                       HPS_I2C1_SDAT,
    inout                       HPS_KEY,
    inout                       HPS_LED,
    output                      HPS_SD_CLK,
    inout                       HPS_SD_CMD,
    inout            [3:0]      HPS_SD_DATA,
    input                       HPS_UART_RX,
    output                      HPS_UART_TX,
    input                       HPS_USB_CLKOUT,
    inout            [7:0]      HPS_USB_DATA,
    input                       HPS_USB_DIR,
    input                       HPS_USB_NXT,
    output                      HPS_USB_STP,
    // Board-visible status/debug GPIO and trigger/gate control pins.
    inout                       GPI0GPIO0,  // streamer_qout_strobe
    output                      GPI0GPIO1,  // oe
    output                      GPI0GPIO2,  // streamer_clk
    inout                       GPI0GPIO3,  // streamer_qout_valid
    output                      GPI0GPIO4,  // activity
    output                      GPI0GPIO5,  // heartbeat
    output                      GPI0GPIO6,  // streamer_trigger_armed
    output                      GPI0GPIO7,  // streamer_trigger_activated
    output                      GPI0GPIO8,  // streamer_done
    output                      GPI0GPIO9,  // streamer_buffer_error
    input                       GPI0GPIO10, // ext_trigger_enable
    input                       GPI0GPIO11, // ext_trigger_force
    input                       GPI0GPIO12, // ext_trigger_reset
    input                       GPI0GPIO13, // gate_in
`ifdef PP_DE10_48
    input            [3:0]      GPI0TRIG,
`else
    input [`WIDTH_TRIGGER-1:0]  GPI0TRIG,   // ext_trigger_in
    output                      GPI0GPIO22, // extra/debug muxed output
    output                      GPI0GPIO23, // extra/debug muxed output
    output                      GPI0GPIO24, // extra/debug muxed output
    output                      GPI0GPIO25, // extra/debug muxed output
    inout  [`WIDTH_AUX-1:0]     GPI0AUX,    // AUX I/O
`endif
    inout                       GPI0GPIO26, // SCL
    inout                       GPI0GPIO27, // SDA
    // External timing, main output bus, user controls, and board reference clock.
    input                       EXT_CLKp,   // GPI1GPIO[0]
    input                       PPS_IN,     // GPI1GPIO[1]
//  input                       PPCLK1,     // GPI1GPIO[2] (for future use)
//  input                       PPCLK2,     // GPI1GPIO[3] (for future use)
    inout  [`WIDTH_DATA-1:0]    GPI1Q,      // bits 32..47 use GPIO0 in the 48-bit profile
    input            [1:0]      KEY,
    output           [7:0]      LED,
    input            [3:0]      SW,
    input                       FPGA_CLK1_50
//  input                       FPGA_CLK2_50, // not used
//  input                       FPGA_CLK3_50  // not used
);

logic [`WIDTH_TRIGGER_ALL-1:0] pio_trig_int; // output PIO; triggering from software
logic [31:0] pio_trig_monitor;               // input PIO; read values of trigger signals
logic [`WIDTH_AUX-1:0] pio_aux_in;           // i/o PIO; auxiliary inputs
logic [`WIDTH_AUX-1:0] pio_aux_out;          // i/o PIO; auxiliary outputs
logic [31:0] pio_elapsed;                    // input PIO; time since last reset
logic [`WIDTH_CFG-1:0] pio_cfg;              // output PIO; output enable, time stamp select, etc.

logic scl1_o, scl1_o_e;
logic sda1_o, sda1_o_e;

// Software-visible control/status surfaces.
//
// These signals bridge the host-side C++ code to top-level FPGA behavior:
//
// - `pio_trig_int`     : software-driven internal trigger pattern + enable/force/reset bits
// - `pio_trig_monitor` : software-readable trigger visibility
// - `pio_aux_*`        : auxiliary I/O data paths
// - `pio_elapsed`      : low-rate elapsed-time counter
// - `pio_cfg`          : output enable, timestamp routing, AUX direction, and related config
// - `gp_out`           : direct HPS->FPGA control word (notably clock-selection bits)
// - `gp_in`            : FPGA->HPS status summary (PLL lock, reset state, activity, etc.)

logic core_clk_pll_locked; // locked signal from PLL that generates core_clk
logic int_clk_pll_locked;  // locked signal from PLL that generates int_clk

// Top-level named clocks.
// - `ref_clk`      : 50 MHz board crystal input used as the main reference clock
// - `core_clk`     : control/Qsys clock generated by the main PLL
// - `int_clk`      : internal candidate streaming clock generated by the PLL
// - `streamer_clk` : currently selected output/measurement clock
logic ref_clk;      // 50MHz xtal oscillator on the FPGA board (input to PLL)
logic core_clk;     // core clock (generated by the PLL)
logic int_clk;      // streamer clock (generated by the PLL)
logic streamer_clk; // streamer clock (int_clk, EXT_CLKp, or clean_clk)

assign ref_clk = FPGA_CLK1_50;

// ref_clk (FPGA_CLK1_50) nominal frequency
localparam integer REF_CLK_FREQ_HZ = 50_000_000;

logic ext_clk_pll_locked;
logic clean_clk;

localparam logic [2:0] CLOCK_MODE_INTERNAL       = 3'd0;
localparam logic [2:0] CLOCK_MODE_EXTERNAL       = 3'd1;
localparam logic [2:0] CLOCK_MODE_EXTERNAL_CLEAN = 3'd2;
localparam logic [2:0] CLOCK_MODE_SELECT         = 3'd3;
localparam logic [2:0] CLOCK_MODE_SELECT_CLEAN   = 3'd4;
localparam logic [2:0] CLOCK_MODE_INVALID        = 3'd7;

`ifdef INTERNAL_CLK
localparam logic [2:0] CLOCK_MODE_READBACK = CLOCK_MODE_INTERNAL;
`elsif EXTERNAL_CLK
localparam logic [2:0] CLOCK_MODE_READBACK = CLOCK_MODE_EXTERNAL;
`elsif EXTERNAL_CLK_CLEAN
localparam logic [2:0] CLOCK_MODE_READBACK = CLOCK_MODE_EXTERNAL_CLEAN;
`elsif SELECT_CLK
localparam logic [2:0] CLOCK_MODE_READBACK = CLOCK_MODE_SELECT;
`elsif SELECT_CLK_CLEAN
localparam logic [2:0] CLOCK_MODE_READBACK = CLOCK_MODE_SELECT_CLEAN;
`else
localparam logic [2:0] CLOCK_MODE_READBACK = CLOCK_MODE_INVALID;
`endif

// Simple external-clock cleanup PLL.
// This is not a separate user-facing clock domain; it is only a cleaned candidate source for
// `streamer_clk` in the external-clock-clean modes.
// Simple PLL instantiation for jitter attenuation
altpll my_pll (
  .inclk      ({1'b0, EXT_CLKp}), // inclk[0] is used, tie off [1]
  .areset     (reset),
  .clk        (clean_clk),     // regenerated clock
  .locked     (ext_clk_pll_locked)
);
defparam
  my_pll.bandwidth_type = "LOW",
  my_pll.inclk0_input_frequency = 100000, // input period in ps (10 MHz = 100,000 ps)
  my_pll.clk0_divide_by = 1,
  my_pll.clk0_multiply_by = 1,
  my_pll.clk0_phase_shift = "0",
  my_pll.operation_mode = "NORMAL",
  my_pll.compensate_clock = "CLK0";

// Runtime streamer-clock source selection.
// In `SELECT_*` builds, the active source is chosen by `sel_clk = gp_out[1:0]`.
// The exact mux input ordering is determined by the synthesized `altclkctrl` instance and
// must be verified against the built design.
wire [1:0] sel_clk; // used in SELECT_CLK case
wire clk_ena;

`ifdef INTERNAL_CLK
   assign streamer_clk = int_clk;
`elsif EXTERNAL_CLK
   assign streamer_clk = EXT_CLKp;
`elsif EXTERNAL_CLK_CLEAN
   assign streamer_clk = clean_clk;
`elsif SELECT_CLK
    altclkctrl #(
    .clock_type("GLOBAL CLOCK"),
    .ena_register_mode("none")
    ) u_clkctrl (
    .inclk     ({int_clk, '0, EXT_CLKp, '0}), // fitter may change order! test with "pptool -clk N"
    .clkselect (sel_clk),
    .ena       (clk_ena),
    .outclk    (streamer_clk)
    );
`elsif SELECT_CLK_CLEAN
   altclkctrl #(
    .clock_type("GLOBAL CLOCK"),
    .ena_register_mode("none")
    ) u_clkctrl (
    .inclk     ({int_clk, clean_clk, '0, '0}), // fitter may change order! test with "pptool -clk N"
    .clkselect (sel_clk),
    .ena       (clk_ena),
    .outclk    (streamer_clk)
    );
`else
    assign streamer_clk = 0;
`endif

// Reset philosophy.
//
// `h2f_reset` is the main functional reset coming from the HPS side and is the reset signal
// software normally manipulates.
//
// The additional lock/hold/reset-sync logic below exists to support cleaner reset release
// after PLL lock has been stable for a while. In the currently selected mode, that
// controlled-release path drives the top-level `reset` signal, while the Platform Designer
// system in `base_hps` still receives the direct HPS reset input.
//
// In other words:
// - `h2f_reset` is the direct HPS-driven reset source
// - `reset_out` is the currently selected top-level reset release path
// - `base_hps` still uses direct HPS reset
// - `core_clk_pll_ready` and `sys_reset_hold` are active parts of the top-level
//   controlled-release logic

// RESET LOGIC
// h2f_reset: general-purpose reset from HPS software or reset controllers; used as a
// functional reset line for FPGA subsystems.

logic h2f_reset, h2f_reset_n;
assign h2f_reset = ~h2f_reset_n;

// Reset logic (In reference clock domain)
logic [7:0] lock_cnt;
logic core_clk_pll_ready;
logic sys_reset_hold;

always_ff @(posedge ref_clk or posedge h2f_reset or negedge core_clk_pll_locked) begin
  if (h2f_reset | ~core_clk_pll_locked) begin
    core_clk_pll_ready <= 1'b0;
    sys_reset_hold <= 1'b1;
    lock_cnt <= 8'b0;
  end else begin
    if (core_clk_pll_locked) begin
      if (lock_cnt == 8'hFF) begin  // stable lock for 256 cycles
        core_clk_pll_ready <= 1'b1;
        sys_reset_hold <= 1'b0;
      end else begin
        lock_cnt <= lock_cnt + 1'b1;
      end
    end
  end
end

logic reset_out;
logic reset_ref;
reset_sync2_hold #(
 .ACTIVE_LOW(0),
 .STAGES(3),
 .HOLD_CYCLES(16)
) reset_controller (
.clk(core_clk),
.rst1_in(h2f_reset),
.rst2_in(sys_reset_hold),
.rst_out(reset_out)
);

reset_sync2_hold #(
 .ACTIVE_LOW(0),
 .STAGES(3),
 .HOLD_CYCLES(16)
) reset_ref_controller (
.clk(ref_clk),
.rst1_in(h2f_reset),
.rst2_in(sys_reset_hold),
.rst_out(reset_ref)
);


// Active top-level reset selection.
// Uncomment one (and only one) of the following:
//`define DIRECT_RESET
`define CONTROLLED_RELEASE_RESET

// Reset signal to the FPGA design
logic reset;

`ifdef DIRECT_RESET
// Follows the HPS-driven functional reset directly.
assign reset = h2f_reset;
`endif

`ifdef CONTROLLED_RELEASE_RESET
// Ensure PLL clock is stable before releasing reset.
assign reset = reset_out;
`endif

// Streamer aggregation model.
//
// The design instantiates four streamer cores. Each core has its own qout/valid/strobe/done/
// trigger-status signals, but only one combined output path is exposed at top level:
//
//   streamer1..4 -> qout combiner -> `streamer_qout` / `streamer_qout_valid` / strobe
//
// Trigger control is similarly combined through the trigger combiner before being presented
// to all streamer instances. Readback, counters, and most board-visible status outputs observe
// this combined active path rather than an individual raw streamer core.

// Combined signals
logic [`WIDTH_DATA-1:0] streamer_qout;
logic streamer_qout_valid; // valid/enable signal

// Output from individual streamer cores
logic [`WIDTH_DATA-1:0] streamer1_qout;
logic streamer1_qout_valid; // valid/enable signal
logic [`WIDTH_DATA-1:0] streamer2_qout;
logic streamer2_qout_valid; // valid/enable signal
logic [`WIDTH_DATA-1:0] streamer3_qout;
logic streamer3_qout_valid; // valid/enable signal
logic [`WIDTH_DATA-1:0] streamer4_qout;
logic streamer4_qout_valid; // valid/enable signal

logic streamer1_qout_strobe,
      streamer1_strobe_enable,
      streamer1_done,
      streamer1_buffer_error,
      streamer1_trigger_armed,
      streamer1_trigger_activated;

logic streamer2_qout_strobe,
      streamer2_strobe_enable,
      streamer2_done,
      streamer2_buffer_error,
      streamer2_trigger_armed,
      streamer2_trigger_activated;

logic streamer3_qout_strobe,
      streamer3_strobe_enable,
      streamer3_done,
      streamer3_buffer_error,
      streamer3_trigger_armed,
      streamer3_trigger_activated;

logic streamer4_qout_strobe,
      streamer4_strobe_enable,
      streamer4_done,
      streamer4_buffer_error,
      streamer4_trigger_armed,
      streamer4_trigger_activated;

logic streamer_qout_strobe;
logic streamer_strobe_enable;
logic streamer_done;
logic streamer_buffer_error;

logic [`WIDTH_TRIGGER-1:0] streamer_trigger_in;                                // input
logic streamer_trigger_enable, streamer_trigger_reset, streamer_trigger_force; // input
logic streamer_trigger_armed, streamer_trigger_activated;                      // output

wire gate_in; // input

logic [`WIDTH_DATA-1:0] combiner_qout_in_in1;
logic [`WIDTH_DATA-1:0] combiner_qout_in_in2;
logic [`WIDTH_DATA-1:0] combiner_qout_in_in3;
logic [`WIDTH_DATA-1:0] combiner_qout_in_in4;
logic [`WIDTH_DATA-1:0] combiner_qout_out_o;

logic [`WIDTH_TRIGGER_ALL-1:0] combiner_trig_in_in1;
logic [`WIDTH_TRIGGER_ALL-1:0] combiner_trig_in_in2;
logic [`WIDTH_TRIGGER_ALL-1:0] combiner_trig_in_in3;
logic [`WIDTH_TRIGGER_ALL-1:0] combiner_trig_in_in4;
logic [`WIDTH_TRIGGER_ALL-1:0] combiner_trig_out_o;

logic [31:0] gp_in; // HPS-FPGA direct GPIO
logic [31:0] gp_out;

// Verification/measurement tap points.
//
// Readback and counter sampling are attached to the final combined output path. They follow
// `streamer_clk` and are intended to observe the same effective signal that reaches the board
// pins (or the sensed pad value when IOBUF-based observation is enabled).

// Readback RLE encoder inputs
logic [`WIDTH_DATA-1:0] rl_qin;
logic rl_qin_valid;
logic rl_qin_strobe;
logic rl_qin_clk;

logic [`WIDTH_DATA-1:0] counter_q_input_data;
logic counter_q_input_clock;
logic counter_q_input_valid;

logic [3:0] freq_meter_0_conduit_end_signal;
logic freq_meter_0_conduit_end_clock;
logic freq_meter_0_conduit_end_reset;

logic ts_core_pps_sig;
logic ts_core_pps_sigA;

// Platform Designer / HPS subsystem.
//
// `base_hps` contains most Avalon-MM-visible IP blocks:
// - four streamer interfaces
// - readback encoder interface
// - qout and trigger combiners
// - counter, timestamp, and frequency-meter peripherals
// - HPS bridges, GPIO, and board control PIOs
//
// This top-level file provides the conduit wiring between those blocks and the actual board-
// level clocks, resets, output pins, trigger inputs, AUX pins, and debug/status signals.

logic streamer_rst; // reset synchronized to the streamer_clk clock domain
sync_bit_3stage sb(
 .clk_dest(streamer_clk),
 .async_in(reset),
 .sync_out(streamer_rst)
);

base_hps u0 (
      .clk_clk                           ( FPGA_CLK1_50 ), // 50MHz Xtal (input signal to PLLs)
      .reset_reset_n                     ( h2f_reset_n ),  // to FPGA core design
      .hps_0_h2f_reset_reset_n           ( h2f_reset_n ),  // from HPS

      .hps_0_ddr_mem_a                   ( HPS_DDR3_ADDR),
      .hps_0_ddr_mem_ba                  ( HPS_DDR3_BA),
      .hps_0_ddr_mem_ck                  ( HPS_DDR3_CK_P),
      .hps_0_ddr_mem_ck_n                ( HPS_DDR3_CK_N),
      .hps_0_ddr_mem_cke                 ( HPS_DDR3_CKE),
      .hps_0_ddr_mem_cs_n                ( HPS_DDR3_CS_N),
      .hps_0_ddr_mem_ras_n               ( HPS_DDR3_RAS_N),
      .hps_0_ddr_mem_cas_n               ( HPS_DDR3_CAS_N),
      .hps_0_ddr_mem_we_n                ( HPS_DDR3_WE_N),
      .hps_0_ddr_mem_reset_n             ( HPS_DDR3_RESET_N),
      .hps_0_ddr_mem_dq                  ( HPS_DDR3_DQ),
      .hps_0_ddr_mem_dqs                 ( HPS_DDR3_DQS_P),
      .hps_0_ddr_mem_dqs_n               ( HPS_DDR3_DQS_N),
      .hps_0_ddr_mem_odt                 ( HPS_DDR3_ODT),
      .hps_0_ddr_mem_dm                  ( HPS_DDR3_DM),
      .hps_0_ddr_oct_rzqin               ( HPS_DDR3_RZQ),

      .hps_0_io_hps_io_emac1_inst_TX_CLK ( HPS_ENET_GTX_CLK),
      .hps_0_io_hps_io_emac1_inst_TXD0   ( HPS_ENET_TX_DATA[0] ),
      .hps_0_io_hps_io_emac1_inst_TXD1   ( HPS_ENET_TX_DATA[1] ),
      .hps_0_io_hps_io_emac1_inst_TXD2   ( HPS_ENET_TX_DATA[2] ),
      .hps_0_io_hps_io_emac1_inst_TXD3   ( HPS_ENET_TX_DATA[3] ),
      .hps_0_io_hps_io_emac1_inst_RXD0   ( HPS_ENET_RX_DATA[0] ),
      .hps_0_io_hps_io_emac1_inst_MDIO   ( HPS_ENET_MDIO ),
      .hps_0_io_hps_io_emac1_inst_MDC    ( HPS_ENET_MDC  ),
      .hps_0_io_hps_io_emac1_inst_RX_CTL ( HPS_ENET_RX_DV),
      .hps_0_io_hps_io_emac1_inst_TX_CTL ( HPS_ENET_TX_EN),
      .hps_0_io_hps_io_emac1_inst_RX_CLK ( HPS_ENET_RX_CLK),
      .hps_0_io_hps_io_emac1_inst_RXD1   ( HPS_ENET_RX_DATA[1] ),
      .hps_0_io_hps_io_emac1_inst_RXD2   ( HPS_ENET_RX_DATA[2] ),
      .hps_0_io_hps_io_emac1_inst_RXD3   ( HPS_ENET_RX_DATA[3] ),

      .hps_0_io_hps_io_sdio_inst_CMD     ( HPS_SD_CMD         ),
      .hps_0_io_hps_io_sdio_inst_D0      ( HPS_SD_DATA[0]     ),
      .hps_0_io_hps_io_sdio_inst_D1      ( HPS_SD_DATA[1]     ),
      .hps_0_io_hps_io_sdio_inst_CLK     ( HPS_SD_CLK         ),
      .hps_0_io_hps_io_sdio_inst_D2      ( HPS_SD_DATA[2]     ),
      .hps_0_io_hps_io_sdio_inst_D3      ( HPS_SD_DATA[3]     ),

      .hps_0_io_hps_io_usb1_inst_D0      ( HPS_USB_DATA[0]    ),
      .hps_0_io_hps_io_usb1_inst_D1      ( HPS_USB_DATA[1]    ),
      .hps_0_io_hps_io_usb1_inst_D2      ( HPS_USB_DATA[2]    ),
      .hps_0_io_hps_io_usb1_inst_D3      ( HPS_USB_DATA[3]    ),
      .hps_0_io_hps_io_usb1_inst_D4      ( HPS_USB_DATA[4]    ),
      .hps_0_io_hps_io_usb1_inst_D5      ( HPS_USB_DATA[5]    ),
      .hps_0_io_hps_io_usb1_inst_D6      ( HPS_USB_DATA[6]    ),
      .hps_0_io_hps_io_usb1_inst_D7      ( HPS_USB_DATA[7]    ),
      .hps_0_io_hps_io_usb1_inst_CLK     ( HPS_USB_CLKOUT     ),
      .hps_0_io_hps_io_usb1_inst_STP     ( HPS_USB_STP        ),
      .hps_0_io_hps_io_usb1_inst_DIR     ( HPS_USB_DIR        ),
      .hps_0_io_hps_io_usb1_inst_NXT     ( HPS_USB_NXT        ),

      .hps_0_io_hps_io_uart0_inst_RX     ( HPS_UART_RX        ),
      .hps_0_io_hps_io_uart0_inst_TX     ( HPS_UART_TX        ),

      .hps_0_i2c1_clk_clk                (scl1_o_e),
      .hps_0_i2c1_scl_in_clk             (scl1_o),
      .hps_0_i2c1_out_data               (sda1_o_e),
      .hps_0_i2c1_sda                    (sda1_o),

      .hps_0_io_hps_io_i2c0_inst_SDA      (HPS_I2C1_SDAT),
      .hps_0_io_hps_io_i2c0_inst_SCL      (HPS_I2C1_SCLK),

      .hps_0_io_hps_io_gpio_inst_GPIO53  ( HPS_LED),
      .hps_0_io_hps_io_gpio_inst_GPIO54  ( HPS_KEY),

      .pb_pio_external_connection_export (KEY),
      .sw_pio_external_connection_export (SW),

      .pio_trig_int_external_connection_export     (pio_trig_int),     // output
      .pio_trig_monitor_external_connection_export (pio_trig_monitor), // input
      .pio_aux_external_connection_in_port         (pio_aux_in),       // input
      .pio_aux_external_connection_out_port        (pio_aux_out),      // output
      .pio_elapsed_external_connection_export      (pio_elapsed),      // input
      .pio_cfg_external_connection_export          (pio_cfg),          // output

      .pll_core_clk_locked_export(core_clk_pll_locked),
      .pll_int_clk_locked_export(int_clk_pll_locked),
      .pll_int_clk_outclk0_clk(int_clk),

      .clk_1_clk_clk(core_clk),

.st_interface_1_conduit_end_streamer_clk(streamer_clk),                     // input
.st_interface_1_conduit_end_qout(streamer1_qout),                           // output
.st_interface_1_conduit_end_qout_valid(streamer1_qout_valid),               // output
.st_interface_1_conduit_end_qout_strobe(streamer1_qout_strobe),             // output
.st_interface_1_conduit_end_strobe_enable(streamer1_strobe_enable),         // output
.st_interface_1_conduit_end_done(streamer1_done),                           // output
.st_interface_1_conduit_end_buffer_error(streamer1_buffer_error),           // output
.st_interface_1_conduit_end_trigger_in(streamer_trigger_in),                // input
.st_interface_1_conduit_end_trigger_enable(streamer_trigger_enable),        // input
.st_interface_1_conduit_end_trigger_reset(streamer_trigger_reset),          // input
.st_interface_1_conduit_end_trigger_force(streamer_trigger_force),          // input
.st_interface_1_conduit_end_trigger_armed(streamer1_trigger_armed),         // output
.st_interface_1_conduit_end_trigger_activated(streamer1_trigger_activated), // output
.st_interface_1_conduit_end_gate_in(gate_in),                               // input

.st_interface_2_conduit_end_streamer_clk(streamer_clk),                     // input
.st_interface_2_conduit_end_qout(streamer2_qout),                           // output
.st_interface_2_conduit_end_qout_valid(streamer2_qout_valid),               // output
.st_interface_2_conduit_end_qout_strobe(streamer2_qout_strobe),             // output
.st_interface_2_conduit_end_strobe_enable(streamer2_strobe_enable),         // output
.st_interface_2_conduit_end_done(streamer2_done),                           // output
.st_interface_2_conduit_end_buffer_error(streamer2_buffer_error),           // output
.st_interface_2_conduit_end_trigger_in(streamer_trigger_in),                // input
.st_interface_2_conduit_end_trigger_enable(streamer_trigger_enable),        // input
.st_interface_2_conduit_end_trigger_reset(streamer_trigger_reset),          // input
.st_interface_2_conduit_end_trigger_force(streamer_trigger_force),          // input
.st_interface_2_conduit_end_trigger_armed(streamer2_trigger_armed),         // output
.st_interface_2_conduit_end_trigger_activated(streamer2_trigger_activated), // output
.st_interface_2_conduit_end_gate_in(gate_in),                               // input

.st_interface_3_conduit_end_streamer_clk(streamer_clk),                     // input
.st_interface_3_conduit_end_qout(streamer3_qout),                           // output
.st_interface_3_conduit_end_qout_valid(streamer3_qout_valid),               // output
.st_interface_3_conduit_end_qout_strobe(streamer3_qout_strobe),             // output
.st_interface_3_conduit_end_strobe_enable(streamer3_strobe_enable),         // output
.st_interface_3_conduit_end_done(streamer3_done),                           // output
.st_interface_3_conduit_end_buffer_error(streamer3_buffer_error),           // output
.st_interface_3_conduit_end_trigger_in(streamer_trigger_in),                // input
.st_interface_3_conduit_end_trigger_enable(streamer_trigger_enable),        // input
.st_interface_3_conduit_end_trigger_reset(streamer_trigger_reset),          // input
.st_interface_3_conduit_end_trigger_force(streamer_trigger_force),          // input
.st_interface_3_conduit_end_trigger_armed(streamer3_trigger_armed),         // output
.st_interface_3_conduit_end_trigger_activated(streamer3_trigger_activated), // output
.st_interface_3_conduit_end_gate_in(gate_in),                               // input

.st_interface_4_conduit_end_streamer_clk(streamer_clk),                     // input
.st_interface_4_conduit_end_qout(streamer4_qout),                           // output
.st_interface_4_conduit_end_qout_valid(streamer4_qout_valid),               // output
.st_interface_4_conduit_end_qout_strobe(streamer4_qout_strobe),             // output
.st_interface_4_conduit_end_strobe_enable(streamer4_strobe_enable),         // output
.st_interface_4_conduit_end_done(streamer4_done),                           // output
.st_interface_4_conduit_end_buffer_error(streamer4_buffer_error),           // output
.st_interface_4_conduit_end_trigger_in(streamer_trigger_in),                // input
.st_interface_4_conduit_end_trigger_enable(streamer_trigger_enable),        // input
.st_interface_4_conduit_end_trigger_reset(streamer_trigger_reset),          // input
.st_interface_4_conduit_end_trigger_force(streamer_trigger_force),          // input
.st_interface_4_conduit_end_trigger_armed(streamer4_trigger_armed),         // output
.st_interface_4_conduit_end_trigger_activated(streamer4_trigger_activated), // output
.st_interface_4_conduit_end_gate_in(gate_in),                               // input

.rl_encoder_if_conduit_end_qin        (rl_qin),
.rl_encoder_if_conduit_end_qin_valid  (rl_qin_valid),
.rl_encoder_if_conduit_end_qin_strobe (rl_qin_strobe),
.rl_encoder_if_conduit_end_qin_clk    (rl_qin_clk),

.combiner_qout_in_in1,
.combiner_qout_in_in2,
.combiner_qout_in_in3,
.combiner_qout_in_in4,
.combiner_qout_out_o,
.combiner_qout_clk_clk(streamer_clk),
.combiner_qout_clk_reset_reset(streamer_rst),

.combiner_trig_in_in1,
.combiner_trig_in_in2,
.combiner_trig_in_in3,
.combiner_trig_in_in4,
.combiner_trig_out_o,
.combiner_trig_clk_clk(streamer_clk),
.combiner_trig_clk_reset_reset(streamer_rst),

.counter_q_input_data(counter_q_input_data),
.counter_q_input_clock(counter_q_input_clock),
.counter_q_input_valid(counter_q_input_valid),

.freq_meter_0_conduit_end_signal(freq_meter_0_conduit_end_signal),
.freq_meter_0_conduit_end_clock(freq_meter_0_conduit_end_clock),
.freq_meter_0_conduit_end_reset(freq_meter_0_conduit_end_reset),

.ts_core_pps_conduit_end_sig(ts_core_pps_sig),
.ts_core_pps_conduit_end_sigA(ts_core_pps_sigA),

// 32-Bit direct access registry between HPS and FPGA
.hps_0_h2f_gp_gp_in    (gp_in),    // FPGA to HPS -->
.hps_0_h2f_gp_gp_out   (gp_out)    // HPS to FPGA <--
);

// FPGA->HPS status summary used by host-side startup/debug code.
// This exports PLL lock, reset-release state, runtime activity, and the synthesized clock
// build mode into the direct HPS GPIO register space so software can reason about top-level
// clocking and reset behavior.
assign gp_in[0] = core_clk_pll_locked;
assign gp_in[1] = int_clk_pll_locked;
`ifdef EXTERNAL_CLK_CLEAN
   assign gp_in[2] = ext_clk_pll_locked;
`elsif SELECT_CLK_CLEAN
   assign gp_in[2] = ext_clk_pll_locked;
`else
   assign gp_in[2] = 0;
`endif
assign gp_in[3] = core_clk_pll_ready;
assign gp_in[4] = sys_reset_hold;
assign gp_in[5] = activity;
assign gp_in[6] = reset_out;
assign gp_in[9:7] = CLOCK_MODE_READBACK;
assign gp_in[31:10] = 0;

// Clock source switching
assign sel_clk = gp_out[1:0]; // bits [0:1] control clock source
assign clk_ena = 'b1;

parameter int LED_EN_BIT = 3;
parameter int STATUS_EN_BIT = 4;

logic led_en; // heartbeat & activity & on-board LEDs
assign led_en = ~gp_out[LED_EN_BIT];
logic status_en; // status output
assign status_en = ~gp_out[STATUS_EN_BIT];

logic oe; // output enable
assign oe = pio_cfg[`CFG_OE];

logic heartbeat;
heartbeat #(
 .CLK_FREQ_HZ(REF_CLK_FREQ_HZ),
 .PULSE_MS(80),
 .GAP_MS(70),
 .PERIOD_MS(1000)
) hb_inst (
 .clk(ref_clk),
 .reset(reset_ref),
 .heartbeat(heartbeat)
);

// Aggregate done configuration crosses from the software/control clock domain into the
// streamer clock as one bundle so active/live mask updates are committed coherently.
logic [7:0] streamer_done_cfg_core;
logic [7:0] streamer_done_cfg_streamer;
logic [3:0] streamer_active_mask;
logic [3:0] streamer_armed_live_mask;

assign streamer_done_cfg_core[3:0] =
  pio_cfg[`CFG_STREAMER_ACTIVE_MASK_OFFSET+3:`CFG_STREAMER_ACTIVE_MASK_OFFSET];
assign streamer_done_cfg_core[7:4] =
  pio_cfg[`CFG_STREAMER_ARMED_LIVE_MASK_OFFSET+3:`CFG_STREAMER_ARMED_LIVE_MASK_OFFSET];

cdc_snapshot #(
  .WIDTH(8),
  .RESET_VALUE('0)
) streamer_done_cfg_cdc (
  .src_clk(core_clk), .src_reset(reset), .src_data(streamer_done_cfg_core),
  .dst_clk(streamer_clk), .dst_reset(streamer_rst), .dst_data(streamer_done_cfg_streamer),
  .dst_valid()
);

assign streamer_active_mask     = streamer_done_cfg_streamer[3:0];
assign streamer_armed_live_mask = streamer_done_cfg_streamer[7:4];

logic activity;
logic activity_seen_streamer;
logic activity_clear_ref;
logic activity_clear_streamer;
logic activity_seen_ref;
logic activity_seen_ref_d;
wire activity_event_ref = activity_seen_ref && !activity_seen_ref_d;

cdc_bit_sync sync_activity_clear (
  .dst_clk(streamer_clk),
  .dst_reset(streamer_rst),
  .async_in(activity_clear_ref),
  .sync_out(activity_clear_streamer)
);

always_ff @(posedge streamer_clk) begin
  if (streamer_rst) begin
    activity_seen_streamer <= 1'b0;
  end else if (activity_clear_streamer) begin
    activity_seen_streamer <= 1'b0;
  end else if (streamer_qout_valid) begin
    activity_seen_streamer <= 1'b1;
  end
end

cdc_bit_sync sync_activity_seen (
  .dst_clk(ref_clk),
  .dst_reset(reset_ref),
  .async_in(activity_seen_streamer),
  .sync_out(activity_seen_ref)
);

always_ff @(posedge ref_clk) begin
  if (reset_ref) begin
    activity_seen_ref_d <= 1'b0;
    activity_clear_ref <= 1'b0;
  end else begin
    activity_seen_ref_d <= activity_seen_ref;
    if (activity_event_ref) begin
      activity_clear_ref <= 1'b1;
    end else if (!activity_seen_ref) begin
      activity_clear_ref <= 1'b0;
    end
  end
end

presence_detector_sync_pulse #(
 .CLK_FREQ_HZ(REF_CLK_FREQ_HZ),
 .WINDOW_MS(200)    // active if signal has at least one posedge within 200 ms
) u_activity_monitor (
 .clk(ref_clk),
 .reset(reset_ref),
 .pulse(activity_event_ref),
 .active(activity)
);

assign freq_meter_0_conduit_end_signal[0] = clean_clk;    // external clock after PLL cleaning
assign freq_meter_0_conduit_end_signal[1] = int_clk;      // internal clock generate by the PLL
assign freq_meter_0_conduit_end_signal[2] = streamer_clk; // currently selected streamer clock
assign freq_meter_0_conduit_end_signal[3] = core_clk;     // PulsePins core clock
assign freq_meter_0_conduit_end_clock = ref_clk;          // 50MHz xtal clock
assign freq_meter_0_conduit_end_reset = reset_ref;        // reset in the ref_clk clock domain

// Low-rate board-visible observability.
// LEDs and selected GPIO pins expose trigger/activity/error state for bring-up and quick
// diagnosis without host-side software polling.

// Onboard LEDs on DE10-Nano
// Recall: LEDs are not inverted, they show signals as they are.
// LED[0] is the one closest to the Ethernet port.
assign LED[0] = led_en && streamer_trigger_armed;
assign LED[1] = led_en && streamer_trigger_activated;
assign LED[2] = led_en && streamer_done;
assign LED[3] = led_en && streamer_buffer_error;
assign LED[4] = led_en && streamer_trigger_in[0];
assign LED[5] = led_en && streamer_trigger_in[1];
assign LED[6] = led_en && activity;
assign LED[7] = led_en && heartbeat;

// Physical output path.
//
// The active logical output bus is `streamer_qout`. With `USE_IOBUF`, the design can both
// drive and sense the output pads:
//
// - when `oe=1`, the streamer drives the pins and readback/counters observe the driven signal
// - when `oe=0`, the output drivers are released and readback/counters can observe the pad
//   level returning from external circuitry
//
// This is important for understanding why the readback and counter paths are wired after the
// final combined qout path rather than directly to an internal streamer signal.

// Output
// qout[0] - D4 (yellow)
// qout[1] - D5 (green)
// qout[2] - D6 (blue)
// qout[3] - D7 (violet)

// If USE_IOBUF is define, the outputs from the streamer are routed to the output pins via bidirection I/O
// buffers (ALT_IOBUF). The signals will appear on outputs only if output enabled (oe) signal is set. In the
// opposite case, the pins behave as inputs and can their values can be analyzed using readback and counter
// modules. It is recommended to keep USE_IOBUF defined.
`define USE_IOBUF

// USE_DDR is an experimental feature. It enables DDR on output pin 0. This allows to double the data rate
// (5ns period). It should be noted that most pins exposed on the GPIO connectors are actually DDR capable, thus
// this functionality could be extended to other signals, too.
// Since this is only a proof-of-principle experiment, it is recommened to keep USE_DDR undefined.
//`define USE_DDR

`ifdef USE_IOBUF
   logic [`WIDTH_DATA-1:0] q_in;
   logic q_in_valid;
   logic q_in_strobe;
   `ifdef USE_DDR
     // Use dual data rate on pin 0. On transitions to h, it streams out qout[0],
     // on transitions tol, it streams out qout[1].
     altddio_out #(
       .width(1),
       .power_up_high("OFF"),
       .oe_reg("UNREGISTERED"),
       .extend_oe_disable("OFF"),
       .intended_device_family("Cyclone V"),
       .lpm_type("altddio_out")
     ) u_altddio_out (
       .outclock(streamer_clk),
       .datain_h(streamer_qout[0]),
       .datain_l(streamer_qout[1]),
       .oe(oe),
       .dataout(GPI1Q[0])
     );
     `define J_START 1
   `else
     `define J_START 0
   `endif
   genvar j;
   generate
     for (j = `J_START; j < `WIDTH_DATA; j = j + 1) begin : gen_iobuf
       ALT_IOBUF iobuf_inst (
         .i(streamer_qout[j]),
         .oe(oe),
         .o(q_in[j]),
         .io(GPI1Q[j])
       );
     end
   endgenerate
   ALT_IOBUF valid_buf_inst (
     .i(streamer_qout_valid),
     .oe(oe),
     .o(q_in_valid),
     .io(GPI0GPIO3)
   );
   ALT_IOBUF strobe_buf_inst (
     .i(streamer_qout_strobe),
     .oe(oe),
     .o(q_in_strobe),
     .io(GPI0GPIO0)
   );
   assign rl_qin        = (oe ? streamer_qout        : q_in);
   assign rl_qin_valid  = (oe ? streamer_qout_valid  : q_in_valid);
   assign rl_qin_strobe = (oe ? streamer_qout_strobe : q_in_strobe);
   assign rl_qin_clk    = streamer_clk;
   assign counter_q_input_data =  (oe ? streamer_qout       : q_in);
   assign counter_q_input_clock = streamer_clk;
   assign counter_q_input_valid = (oe ? streamer_qout_valid : q_in_valid);
`else
   assign GPI1Q        = streamer_qout;
   assign GPI0GPIO3    = streamer_qout_valid;
   assign GPI0GPIO0    = streamer_qout_strobe;
   assign rl_qin         = streamer_qout;
   assign rl_qin_valid   = streamer_qout_valid;
   assign rl_qin_strobe  = streamer_qout_strobe;
   assign rl_qin_clk     = streamer_clk;
   assign counter_q_input_data  = streamer_qout;
   assign counter_q_input_clock = streamer_clk;
   assign counter_q_input_valid = streamer_qout_valid;
`endif

// Additional debug/status pins on the GPIO header.
// These mirror key output/trigger/status signals so the active output clock and run state can
// be observed directly with a scope or logic probe.

// clocking (orange)
// GPI0GPIO[0] <-> streamer_qout_strobe;             // data strobe, D0 (black)
assign GPI0GPIO1 = oe;                               // output enable, D1 (brown)
assign GPI0GPIO2 = streamer_clk;                     // streamer clock, D2 (red)
// GPI0GPIO[3] <-> streamer_qout_valid;              // valid/enable signal, D3 (orange)

// monitoring
assign GPI0GPIO4 = led_en && activity;               // activity (on when data is streamed out)
assign GPI0GPIO5 = led_en && heartbeat;              // pulses when FPGA is programmed

// streaming and trigger status [OUTPUTS] (green)
assign GPI0GPIO6 = status_en && streamer_trigger_armed;           // D8~d0 (black)
assign GPI0GPIO7 = status_en && streamer_trigger_activated;       // D9~d1 (brown)
assign GPI0GPIO8 = status_en && streamer_done;                    // D10~d2 (red)
assign GPI0GPIO9 = status_en && streamer_buffer_error;            // D11~d3 (buffer_error)

// trigger control [INPUTS]
logic ext_trigger_enable, ext_trigger_force, ext_trigger_reset;
assign ext_trigger_enable = GPI0GPIO10;
assign ext_trigger_force  = GPI0GPIO11;
assign ext_trigger_reset  = GPI0GPIO12;

// gating
assign gate_in            = GPI0GPIO13;

// trigger signals [INPUTS]
logic [`WIDTH_TRIGGER-1:0] ext_trigger_in;
assign ext_trigger_in = `WIDTH_TRIGGER'(GPI0TRIG);

`ifndef PP_DE10_48
// Optional debug-pin multiplexing.
// GPIO[25:22] can expose either trigger-related visibility (`EXTRA_SETA`) or synthetic random
// signals (`EXTRA_SETB`) for probing and bring-up experiments.

// GPIO0GPIO[25:22] are extra signals that may be configured in various ways by the end user.
// The currently selected set is `EXTRA_SETB`. This interface is intentionally not stable:
// end users may want to repurpose these pins, and future top-level revisions may assign
// different debug signals here without treating that as an interface break.
//`define EXTRA_SETA
`define EXTRA_SETB

`ifdef EXTRA_SETA
// trigger control and signals as seen by the streamer core [OUTPUT]
assign GPI0GPIO22 = streamer_trigger_enable;         // D12~d4 (yellow)
assign GPI0GPIO23 = streamer_trigger_force;          // D13~d5 (green)
assign GPI0GPIO24 = streamer_trigger_reset;          // D14~d6 (blue)
assign GPI0GPIO25 = streamer_trigger_in[0];          // D15~d7 (violet)
`endif

`ifdef EXTRA_SETB
wire rnd1, rnd2;
assign GPI0GPIO22 = rnd1;
assign GPI0GPIO23 = rnd2;
assign GPI0GPIO24 = 1'b0;
assign GPI0GPIO25 = 1'b0;

rand_signal_gen #(
  .MIN_PERIOD_CYCLES (1),
  .MAX_PERIOD_CYCLES (100),
  .SEED              (32'h1234_5678)
) rand1 (
  .clk    (ref_clk), // 50MHz, period = 20ns
  .reset  (reset_ref),
  .oe     ('1),
  .signal (rnd1)
);

rand_signal_gen #(
  .MIN_PERIOD_CYCLES (100),
  .MAX_PERIOD_CYCLES (10_000_000),
  .SEED              (32'h1234_5678)
) rand2 (
  .clk    (ref_clk),
  .reset  (reset_ref),
  .oe     ('1),
  .signal (rnd2)
);
`endif

`endif

// I2C
ALT_IOBUF i2c1_scl_iobuf   (
 .i(1'b0),      // always drive '0' when enabled (open-drain)
 .oe(scl1_o_e), // from HPS: 1 = pull low, 0 = release
 .o(scl1_o),    // to HPS: sampled bus level
 .io(GPI0GPIO27)
);
ALT_IOBUF i2c1_sda_iobuf   (
 .i(1'b0),
 .oe(sda1_o_e),
 .o(sda1_o),
 .io(GPI0GPIO26)
);

// Auxiliary i/o
`ifdef PP_DE10_48
assign pio_aux_in = '0;
`else
logic [`WIDTH_AUX-1:0] aux_oe;                                                 // i/o direction select
assign aux_oe = pio_cfg[`CFG_AUX_DIR_OFFSET+`WIDTH_AUX-1:`CFG_AUX_DIR_OFFSET]; // 1 = out, 0 = in (default: input)
genvar k;
generate
  // NOTE: when aux_oe=1, i drives the pin and o reflects the voltage on the pad (in practice the driven value,
  // unless there is bus contention)
  for (k = 0; k < `WIDTH_AUX; k = k + 1) begin : gen_iobuf_aux
    ALT_IOBUF iobuf_aux_inst (
      .i(pio_aux_out[k]),
      .oe(aux_oe[k]),
      .o(pio_aux_in[k]),
      .io(GPI0AUX[k])
    );
  end
endgenerate

`endif

// internal trigger signals and control (via pio_trig_int GPIO)
logic [`WIDTH_TRIGGER-1:0] int_trigger_in;
logic int_trigger_enable, int_trigger_force, int_trigger_reset;
assign int_trigger_in     = pio_trig_int[`WIDTH_TRIGGER-1:0];
assign int_trigger_enable = pio_trig_int[`POS_TRIG_ENABLE];
assign int_trigger_force  = pio_trig_int[`POS_TRIG_FORCE];
assign int_trigger_reset  = pio_trig_int[`POS_TRIG_RESET];

// push-button trigger signals
logic [1:0] pb_trigger_in;
assign pb_trigger_in[0] = ~KEY[0]; // right button (further away from the GPIO connector, next to Ethernet port)
assign pb_trigger_in[1] = ~KEY[1]; // left button (closer to the GPIO connector)

// switch trigger control
// SW[0] is right-most (closest to the Ethernet port)
// SW is ON when it is 'up' (closer to the FPGA chip)
logic sw_trigger_enable, sw_trigger_force, sw_trigger_reset;
assign sw_trigger_enable = SW[0];
assign sw_trigger_force  = SW[1];
assign sw_trigger_reset  = SW[2];

// Trigger-source routing.
//
// Trigger information can come from several places:
// - software-controlled internal trigger PIO (`pio_trig_int`)
// - external trigger pins (`GPI0TRIG` + enable/force/reset GPIO inputs)
// - push buttons / switches on the board
// - optionally AUX inputs
//
// When `TRIGGER_COMBINER` is enabled, those sources are combined into one trigger word plus
// enable/force/reset controls for the streamer cores. If disabled, the internal software
// trigger path drives the streamers directly.

`define TRIGGER_COMBINER
`ifdef TRIGGER_COMBINER
   // Trigger combiner inputs:
   // - in1: software/internal trigger path
   // - in2: external trigger pins + external control bits
   // - in3: local board controls and fixed timing signals
   // - in4: optional AUX-derived trigger bits
   //
   // The combiner output becomes the single trigger/control interface seen by all streamer cores.
   assign combiner_trig_in_in1[`WIDTH_TRIGGER-1:0] = int_trigger_in[`WIDTH_TRIGGER-1:0];
   assign combiner_trig_in_in1[`POS_TRIG_ENABLE]   = int_trigger_enable;
   assign combiner_trig_in_in1[`POS_TRIG_FORCE]    = int_trigger_force;
   assign combiner_trig_in_in1[`POS_TRIG_RESET]    = int_trigger_reset;

   assign combiner_trig_in_in2[`WIDTH_TRIGGER-1:0] = ext_trigger_in[`WIDTH_TRIGGER-1:0];
   assign combiner_trig_in_in2[`POS_TRIG_ENABLE]   = ext_trigger_enable;
   assign combiner_trig_in_in2[`POS_TRIG_FORCE]    = ext_trigger_force;
   assign combiner_trig_in_in2[`POS_TRIG_RESET]    = ext_trigger_reset;

   assign combiner_trig_in_in3[1:0]                = pb_trigger_in[1:0];
   assign combiner_trig_in_in3[2]                  = PPS_IN;
   assign combiner_trig_in_in3[`WIDTH_TRIGGER-1:3] = '0;
   assign combiner_trig_in_in3[`POS_TRIG_ENABLE]   = sw_trigger_enable;
   assign combiner_trig_in_in3[`POS_TRIG_FORCE]    = sw_trigger_force;
   assign combiner_trig_in_in3[`POS_TRIG_RESET]    = sw_trigger_reset;

   `define TRIGGER_AUX
   `ifdef TRIGGER_AUX
      assign combiner_trig_in_in4[`WIDTH_TRIGGER-1:0] = pio_aux_in;
   `else
      assign combiner_trig_in_in4[`WIDTH_TRIGGER-1:0] = '0;
   `endif

   assign combiner_trig_in_in4[`POS_TRIG_ENABLE]   = '0;
   assign combiner_trig_in_in4[`POS_TRIG_FORCE]    = '0;
   assign combiner_trig_in_in4[`POS_TRIG_RESET]    = '0;

   assign streamer_trigger_in[`WIDTH_TRIGGER-1:0] = combiner_trig_out_o[`WIDTH_TRIGGER-1:0];
   assign streamer_trigger_enable  = combiner_trig_out_o[`POS_TRIG_ENABLE];
   assign streamer_trigger_force   = combiner_trig_out_o[`POS_TRIG_FORCE];
   assign streamer_trigger_reset   = combiner_trig_out_o[`POS_TRIG_RESET];
`else
   assign streamer_trigger_enable  = int_trigger_enable;
   assign streamer_trigger_force   = int_trigger_force;
   assign streamer_trigger_reset   = int_trigger_reset;
   assign streamer_trigger_in[`WIDTH_TRIGGER-1:0] = int_trigger_in[`WIDTH_TRIGGER-1:0];
`endif

assign combiner_qout_in_in1 = streamer1_qout;
assign combiner_qout_in_in2 = streamer2_qout;
assign combiner_qout_in_in3 = streamer3_qout;
assign combiner_qout_in_in4 = streamer4_qout;

`define QOUT_COMBINER
`ifdef QOUT_COMBINER
   // Qout combiner behavior.
   // The four streamer qout buses feed the qout combiner, which produces the final active output
   // word. Status bits such as valid/done/buffer_error are reduced across the four streamers.
   //
   // Note: in combiner mode, `streamer_qout_strobe` is synthesized locally from
   // `streamer_qout_valid && ~streamer_clk` rather than forwarded from one individual streamer.
   logic [3:0] streamer_done_vec;
   logic [3:0] streamer_armed_vec;
   logic [3:0] streamer_activated_vec;
   logic [3:0] streamer_done_d1;
   logic [3:0] streamer_armed_d1;
   logic [3:0] streamer_activated_d1;
   logic [3:0] streamer_active_mask_d1;
   logic [3:0] streamer_armed_live_mask_d1;
   logic [3:0] streamer_live_d1;

   assign streamer_done_vec      = {streamer4_done, streamer3_done, streamer2_done, streamer1_done};
   assign streamer_armed_vec     = {streamer4_trigger_armed, streamer3_trigger_armed,
                                    streamer2_trigger_armed, streamer1_trigger_armed};
   assign streamer_activated_vec = {streamer4_trigger_activated, streamer3_trigger_activated,
                                    streamer2_trigger_activated, streamer1_trigger_activated};
   assign streamer_live_d1       = streamer_activated_d1 | (streamer_armed_d1 & streamer_armed_live_mask_d1);

   always_ff @(posedge streamer_clk) begin
      streamer_done_d1            <= streamer_done_vec;
      streamer_armed_d1           <= streamer_armed_vec;
      streamer_activated_d1       <= streamer_activated_vec;
      streamer_active_mask_d1     <= streamer_active_mask;
      streamer_armed_live_mask_d1 <= streamer_armed_live_mask;

      streamer_done <= (streamer_active_mask_d1 != 4'b0000) &&
                       (|(streamer_done_d1 & streamer_active_mask_d1)) &&
                       (~|(streamer_live_d1 & streamer_active_mask_d1));
   end

   delay_or4 u_qout_valid        (.clk(streamer_clk), .in1(streamer1_qout_valid), .in2(streamer2_qout_valid),
                                  .in3(streamer3_qout_valid), .in4(streamer4_qout_valid), .dout(streamer_qout_valid));
   delay_or4 u_strobe_enable     (.clk(streamer_clk), .in1(streamer1_strobe_enable), .in2(streamer2_strobe_enable),
                                  .in3(streamer3_strobe_enable), .in4(streamer4_strobe_enable), .dout(streamer_strobe_enable));
   delay_or4 u_buffer_error      (.clk(streamer_clk), .in1(streamer1_buffer_error), .in2(streamer2_buffer_error),
                                  .in3(streamer3_buffer_error), .in4(streamer4_buffer_error), .dout(streamer_buffer_error));
   delay_or4 u_trigger_armed     (.clk(streamer_clk), .in1(streamer1_trigger_armed), .in2(streamer2_trigger_armed),
                                  .in3(streamer3_trigger_armed), .in4(streamer4_trigger_armed), .dout(streamer_trigger_armed));
   delay_or4 u_trigger_activated (.clk(streamer_clk), .in1(streamer1_trigger_activated), .in2(streamer2_trigger_activated),
                                   .in3(streamer3_trigger_activated), .in4(streamer4_trigger_activated),
                                  .dout(streamer_trigger_activated));
   assign streamer_qout_strobe = streamer_qout_valid && ~streamer_clk; // synthesized, not obtained from streamer signals!
   assign streamer_qout        = combiner_qout_out_o;
`else
   // Use streamer 0 (#1)
   assign streamer_qout              = streamer1_qout;
   assign streamer_qout_valid        = streamer1_qout_valid;
   assign streamer_qout_strobe       = streamer1_qout_strobe;
   assign streamer_strobe_enable     = streamer1_strobe_enable;
   assign streamer_done              = streamer1_done;
   assign streamer_buffer_error      = streamer1_buffer_error;
   assign streamer_trigger_armed     = streamer1_trigger_armed;
   assign streamer_trigger_activated = streamer1_trigger_activated;
`endif

// Trigger visibility exported back to software.
// The low half of `pio_trig_monitor` reports the raw external trigger/control inputs.
// The upper half reports the trigger/control signals after top-level routing/combining, i.e.
// as seen by the streamer fabric.

// Monitoring of trigger signals via pio_trig_monitor GPIO

assign pio_trig_monitor[`WIDTH_TRIGGER-1:0]                   = ext_trigger_in[`WIDTH_TRIGGER-1:0]; // external trigger signals on the FPGA pins
assign pio_trig_monitor[`POS_TRIG_ENABLE]                     = ext_trigger_enable;
assign pio_trig_monitor[`POS_TRIG_FORCE]                      = ext_trigger_force;
assign pio_trig_monitor[`POS_TRIG_RESET]                      = ext_trigger_reset;
assign pio_trig_monitor[15:11]                                = '0;

`define PIO_TRIG_OFFSET 16
assign pio_trig_monitor[`PIO_TRIG_OFFSET+`WIDTH_TRIGGER-1:16] = streamer_trigger_in; // trigger signals as seen by the streamer
assign pio_trig_monitor[`PIO_TRIG_OFFSET+`POS_TRIG_ENABLE]    = streamer_trigger_enable;
assign pio_trig_monitor[`PIO_TRIG_OFFSET+`POS_TRIG_FORCE]     = streamer_trigger_force;
assign pio_trig_monitor[`PIO_TRIG_OFFSET+`POS_TRIG_RESET]     = streamer_trigger_reset;
assign pio_trig_monitor[31:27]                                = '0;

logic PPS_XTAL; // not a true atomic-clock-derived PPS, just a divided crystal oscillator clock
tik #(.PERIOD(REF_CLK_FREQ_HZ)) tikpps (
 .clk(ref_clk),
 .reset(reset_ref),
 .tik(PPS_XTAL)
);

// Counts elapsed time in the ref_clk domain, once per PPS_XTAL assertion.
logic [31:0] elapsed;
logic PPS_XTAL_d;
always_ff @(posedge ref_clk) begin
  if (reset_ref) begin
    elapsed <= '0;
    PPS_XTAL_d <= 1'b0;
  end else begin
    PPS_XTAL_d <= PPS_XTAL;
    if (PPS_XTAL && !PPS_XTAL_d) begin
      elapsed <= elapsed + 1;
    end
  end
end
assign pio_elapsed = elapsed;

// Optional replicated debug header.
// A reduced set of output bits and clocks is mirrored to the Arduino header for probing during
// bring-up. This is a visibility aid only; it is not part of the main software-facing contract.

// Arduino port (replicated qout signals + clocks) for debugging purposes
`ifdef ARDUINO_DEBUG_PORT
   assign ARDUINO_IO[7:0]   = streamer_qout[7:0];
   assign ARDUINO_IO[8]     = streamer_clk;
   assign ARDUINO_IO[9]     = core_clk;
   assign ARDUINO_IO[10]    = int_clk;
   assign ARDUINO_IO[12:11] = streamer_qout[1:0];
   assign ARDUINO_IO[13]    = PPS_XTAL;
   assign ARDUINO_IO[15:14] = '0;
`endif

// All four generated timestamp sources use the same rising edge. Alternating
// toggle polarities can cross on different core clocks near a sampling edge.
logic pulse_1ms;
logic pulse_10ms;
logic pulse_100ms;
logic pulse_1s;
logic [3:0] pulse_ref;
logic [13:0] pulse_window;
logic [3:1] pulse_ref_mask;
(* preserve *) logic [3:1] pulse_mask_meta, pulse_mask_sync;
logic pulse_level;
wire [3:0] pulse_core;

pulse_gen_timebase #( .CLK_FREQ_HZ(REF_CLK_FREQ_HZ) ) pg_inst (
 .clk(ref_clk),
 .rst(reset_ref),
 .pulse_1ms(pulse_ref[0]),     // 0.001 s pulse (every 1 ms)
 .pulse_10ms(pulse_ref[1]),    // 0.01 s pulse (every 10 ms)
 .pulse_100ms(pulse_ref[2]),   // 0.1 s pulse (every 100 ms)
 .pulse_1s(pulse_ref[3])       // 1 s pulse (every 1000 ms)
);

// Hold the qualifiers for a full millisecond. Stretch the common strobe
// for 8192 reference clocks to measure the core/reference clock ratio.
always_ff @(posedge ref_clk) begin
  if (reset_ref) begin
    pulse_window <= '0;
    pulse_ref_mask <= '0;
  end else if (pulse_ref[0]) begin
    pulse_window <= 14'd8192;
    pulse_ref_mask <= pulse_ref[3:1];
  end else if (pulse_window[13]) begin
    pulse_window <= pulse_window + 1'b1;
  end
end

cdc_bit_sync sync_pulse_ref_to_core (
  .dst_clk(core_clk),
  .dst_reset(reset),
  .async_in(pulse_window[13]),
  .sync_out(pulse_level)
);

// The mask is only used on the third strobe synchronization edge.
// Bound its flight to the first sample in pulsepins.sdc.
always_ff @(posedge core_clk) begin
  if (reset) begin
    pulse_mask_meta <= '0;
    pulse_mask_sync <= '0;
  end else begin
    pulse_mask_meta <= pulse_ref_mask;
    pulse_mask_sync <= pulse_mask_meta;
  end
end

periodic_epoch timebase (
  .clk(core_clk), .reset(reset),
  .level(pulse_level), .qualifiers(pulse_mask_sync),
  .tick(pulse_core)
);

assign pulse_1ms = pulse_core[0];
assign pulse_10ms = pulse_core[1];
assign pulse_100ms = pulse_core[2];
assign pulse_1s = pulse_core[3];

// Timestamp subsystem routing.
//
// The timestamp core has two logical inputs:
// - PPS path: selects either the crystal-referenced core epoch or the external PPS pin
// - auxiliary `sigA` path: selects one of several internal timing/debug signals through `pio_cfg`
//
// This lets software timestamp both a reference timing signal and one user-selected internal
// or external event source at the same time.

// Time-stamping logic
logic ts_sel_pps; // Select PPS input signal: 0 = internal 1 Hz, 1 = PPS_IN
assign ts_sel_pps = pio_cfg[`CFG_TS_SEL_PPS];
// Sampling the raw crystal divider a second time can move the PPS edge
// by one core clock. Use the same epoch as the generated sigA sources.
assign ts_core_pps_sig = (ts_sel_pps ? PPS_IN : pulse_1s);

`define TS_SIGA_MUX
`ifdef TS_SIGA_MUX
  logic [TS_SIGA_MUX_WIDTH-1:0] ts_sel_sigA;
  assign ts_sel_sigA = pio_cfg[`CFG_TS_SEL_SIGA_MUX_OFFSET+TS_SIGA_MUX_WIDTH-1:`CFG_TS_SEL_SIGA_MUX_OFFSET];
  sig_mux #( .INPUTS(TS_SIGA_MUX_NR_IN) ) ts_mux_inst (
   .sel(ts_sel_sigA),
   .i( { pulse_1ms,
         pulse_10ms,
         pulse_100ms,
         pulse_1s,
         pio_aux_in[0],
         ext_trigger_in[0],
         streamer_trigger_in[0],
         streamer_trigger_activated } ),
   .o(ts_core_pps_sigA)
  );
`else
  assign ts_core_pps_sigA = streamer_trigger_activated;
`endif

endmodule : pulsepins

`default_nettype wire
