// SPDX-License-Identifier: MIT
// PulsePins 32-bit HPS peripheral bus, after the AXI3 channel buffers.
// The two sequencers can own distinct slaves. Release on every Avalon
// completion, before waiting for a stalled upstream B or R channel.
module pp_light_bus (
  input  wire              clk, reset,
  input  wire [11:0]       awid,
  input  wire [20:0]       awaddr,
  input  wire [3:0]        awlen,
  input  wire [2:0]        awsize,
  input  wire [1:0]        awburst,
  input  wire              awvalid,
  output wire              awready,
  input  wire [11:0]       wid,
  input  wire [31:0]       wdata,
  input  wire [3:0]        wstrb,
  input  wire              wlast, wvalid,
  output wire              wready,
  output logic [11:0]      bid,
  output logic [1:0]       bresp,
  output wire              bvalid,
  input  wire              bready,
  input  wire [11:0]       arid,
  input  wire [20:0]       araddr,
  input  wire [3:0]        arlen,
  input  wire [2:0]        arsize,
  input  wire [1:0]        arburst,
  input  wire              arvalid,
  output wire              arready,
  output logic [11:0]      rid,
  output logic [31:0]      rdata,
  output wire [1:0]        rresp,
  output wire              rlast, rvalid,
  input  wire              rready,
  output wire [12:0][9:0]  address,
  output wire [12:0]       read, write,
  output wire [3:0]        byteenable,
  output logic [31:0]      writedata,
  input  wire [12:0][31:0] readdata,
  input  wire              adc_wait, pll_wait, pll_valid
);
  // Match the generated low-11-bit router, including the default
  // destination for holes and writes to read-only peripherals.
  localparam int ADC = 0, PLL = 4;
  function automatic logic [12:0] target(input logic [10:0] a, input logic rd);
    casez (a)
      11'b0000000????: target = 13'b1 << (rd ? 7 : PLL);
      11'b0000001????: target = 13'b1 << (rd ? 6 : PLL);
      11'b0000010????: target = 13'b1 << 5;
      11'b00000110???: target = 13'b1 << (rd ? 1 : PLL);
      11'b00000111???: target = 13'b1 << (rd ? 2 : PLL);
      11'b000010?????: target = 13'b1 << ADC;
      11'b000011?????: target = 13'b1 << 8;
      11'b000100?????: target = 13'b1 << (rd ? 9 : PLL);
      11'b000101?????: target = 13'b1 << 10;
      11'b000110?????: target = 13'b1 << 11;
      11'b0011011????: target = 13'b1 << (rd ? 12 : PLL);
      11'b01000000???: target = 13'b1 << (rd ? 3 : PLL);
      default: target = 13'b1 << PLL;
    endcase
  endfunction

  typedef enum logic [2:0] {W_IDLE, W_DATA, W_SELECT, W_SEND, W_NEXT, W_REPLY} write_state_t;
  typedef enum logic [2:0] {R_IDLE, R_DECODE, R_SELECT, R_SEND, R_WAIT, R_COLLECT, R_REPLY} read_state_t;
  write_state_t ws;
  read_state_t rs;
  logic [12:0] wd, rd;
  wire [15:0] wa, ra;
  wire [3:0] rmask;
  logic [3:0] wmask;
  wire final_w;
  assign awready = !reset && ws == W_IDLE;
  assign wready = !reset && ws == W_DATA;
  assign arready = !reset && rs == R_IDLE;
  assign bvalid = ws == W_REPLY;
  assign rvalid = rs == R_REPLY;
  assign rresp = 2'b00;
  pp_burst_cursor write_cursor (
    .clk, .start(awvalid && awready), .start_addr(awaddr[15:0]),
    .length(awlen), .size(awsize), .burst(awburst),
    .advance(ws == W_NEXT), .whole_beat(1'b1),
    .addr(wa), .lane(), .read_mask(), .end_beat(), .last(final_w)
  );
  pp_burst_cursor read_cursor (
    .clk, .start(arvalid && arready), .start_addr(araddr[15:0]),
    .length(arlen), .size(arsize), .burst(arburst),
    .advance(rvalid && rready), .whole_beat(1'b1),
    .addr(ra), .lane(), .read_mask(rmask), .end_beat(), .last(rlast)
  );

  wire same = |(wd & rd);
  wire read_owner = rs == R_SEND || rs == R_WAIT;
  wire wstall = (wd[ADC] && adc_wait) || (wd[PLL] && pll_wait);
  wire rstall = (rd[ADC] && adc_wait) || (rd[PLL] && pll_wait);
  // Fixed-wait PIO and system ID reads assert their select for two
  // clocks. ADC completes on acceptance; the PLL bridge replies later.
  wire fixed_wait = !rd[ADC] && !rd[PLL];
  assign read = {13{rs == R_SEND || (rs == R_WAIT && fixed_wait)}} & rd;
  assign write = {13{ws == W_SEND}} & wd;
  assign byteenable = read[PLL] ? rmask : wmask;
  logic [12:0][31:0] captured;
  genvar port;
  generate
    for (port = 0; port < 13; port++) begin : endpoint
      assign address[port] = read[port] ? ra[9:0] : wa[9:0];
      always_ff @(posedge clk)
        if (read_owner && rd[port])
          captured[port] <= readdata[port];
    end
  endgenerate
  logic [31:0] selected;
  always_comb begin
    selected = 0;
    for (int i = 0; i < 13; i++)
      selected = selected | ({32{rd[i]}} & captured[i]);
  end

  always_ff @(posedge clk) begin
    if (awvalid && awready)
      bid <= awid;
    if (arvalid && arready)
      rid <= arid;
    if (wvalid && wready) begin
      wd <= target(wa[10:0], 1'b0);
      wmask <= wstrb;
      writedata <= wdata;
    end
    if (rs == R_DECODE)
      rd <= target(ra[10:0], 1'b1);
    if (rs == R_COLLECT)
      rdata <= selected;
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      ws <= W_IDLE;
      bresp <= 0;
    end else begin
      case (ws)
        W_IDLE: if (awvalid) begin
          ws <= W_DATA;
          bresp <= 0;
        end
        W_DATA: if (wvalid) begin
          if (wid != bid || wlast != final_w)
            bresp <= 2'b10;
          ws <= |wstrb ? W_SELECT : W_NEXT;
        end
        W_SELECT: if (!(same && read_owner))
          ws <= W_SEND;
        W_SEND: if (!wstall) ws <= W_NEXT;
        W_NEXT: ws <= final_w ? W_REPLY : W_DATA;
        W_REPLY: if (bready) ws <= W_IDLE;
        default: ws <= W_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rs <= R_IDLE;
    end else begin
      case (rs)
        R_IDLE: if (arvalid) rs <= R_DECODE;
        R_DECODE: rs <= R_SELECT;
        R_SELECT: if (!(same && (ws == W_SELECT || ws == W_SEND)))
          rs <= R_SEND;
        R_SEND: if (!rstall)
          rs <= rd[ADC] ? R_COLLECT : R_WAIT;
        R_WAIT: if (fixed_wait || pll_valid)
          rs <= R_COLLECT;
        R_COLLECT: rs <= R_REPLY;
        R_REPLY: if (rready) rs <= rlast ? R_IDLE : R_DECODE;
        default: rs <= R_IDLE;
      endcase
    end
  end
endmodule
