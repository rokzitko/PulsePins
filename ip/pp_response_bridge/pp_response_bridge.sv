// SPDX-License-Identifier: MIT
// Single-beat Avalon-MM bridge. Both interfaces use byte addresses and
// carry ordered read and write completions on a shared response channel.
module pp_response_bridge #(
  parameter int ADDRESS_WIDTH = 13
) (
  input  logic                     clk,
  input  logic                     reset,

  input  logic [ADDRESS_WIDTH-1:0] s0_address,
  input  logic [3:0]               s0_byteenable,
  input  logic                     s0_read,
  input  logic                     s0_write,
  input  logic [31:0]              s0_writedata,
  output logic                     s0_waitrequest,
  output logic [31:0]              s0_readdata,
  output logic                     s0_readdatavalid,
  output logic                     s0_writeresponsevalid,
  output logic [1:0]               s0_response,

  output logic [ADDRESS_WIDTH-1:0] m0_address,
  output logic [3:0]               m0_byteenable,
  output logic                     m0_read,
  output logic                     m0_write,
  output logic [31:0]              m0_writedata,
  input  logic                     m0_waitrequest,
  input  logic [31:0]              m0_readdata,
  input  logic                     m0_readdatavalid,
  input  logic                     m0_writeresponsevalid,
  input  logic [1:0]               m0_response
);
  typedef struct packed {
    logic [ADDRESS_WIDTH-1:0] address;
    logic [3:0]               byteenable;
    logic [31:0]              writedata;
  } payload_t;

  payload_t incoming, spare;
  logic spare_read, spare_write;
  wire spare_valid = spare_read || spare_write;
  wire stalled = (m0_read || m0_write) && m0_waitrequest;

  // The spare slot absorbs the request accepted as downstream stalls.
  // There is no combinational waitrequest path back through this bridge.
  assign s0_waitrequest = reset || spare_valid;
  assign incoming = {s0_address, s0_byteenable, s0_writedata};

  always_ff @(posedge clk) begin
    if (!spare_valid) spare <= incoming;
    if (!stalled)
      {m0_address, m0_byteenable, m0_writedata} <= spare_valid ? spare : incoming;
    s0_readdata <= m0_readdata;
    s0_response <= m0_response;
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      {m0_read, m0_write} <= 2'b00;
      {spare_read, spare_write} <= 2'b00;
      s0_readdatavalid <= 1'b0;
      s0_writeresponsevalid <= 1'b0;
    end else begin
      if (!stalled) begin
        {m0_read, m0_write} <= spare_valid ? {spare_read, spare_write} : {s0_read, s0_write};
        {spare_read, spare_write} <= 2'b00;
      end else if (!spare_valid) begin
        {spare_read, spare_write} <= {s0_read, s0_write};
      end

      // Only a downstream completion may acknowledge a command. Admission
      // to either queue slot (or to the next interconnect) is not completion.
      s0_readdatavalid <= m0_readdatavalid;
      s0_writeresponsevalid <= m0_writeresponsevalid;
    end
  end
endmodule
