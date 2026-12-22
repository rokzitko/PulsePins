// Streaming CRC-32 (Ethernet/IEEE 802.3), one logical sample per clock.
//
// Conventions:
// - Reflected CRC32 (LSB-first), poly = 0xEDB88320.
// - init = 0xFFFFFFFF, xorout = 0xFFFFFFFF.
// - First byte in data_in[7:0].
//
// Behavior:
// - When data_en=1, consumes data_in and updates running CRC.
// - crc_valid is asserted one cycle after data_en (crc_out registered).
// - crc_out is the "final" CRC (xorout applied) corresponding to that input word.

module crc32 #(parameter int WIDTH = 32) (
  input  logic        clk,
  input  logic        reset,
  input  logic        data_en,    // qualify data_in
  input  logic [WIDTH-1:0] data_in,

  output logic [31:0] crc_out,    // crc (xorout applied)
  output logic        crc_valid
);

  localparam logic [31:0] CRC_INIT   = 32'hFFFF_FFFF;
  localparam logic [31:0] CRC_XOROUT = 32'hFFFF_FFFF;

  // Evaluate the LFSR on each basis vector at elaboration. Only the
  // resulting parallel parity trees are on the feedback path.
  localparam int N = WIDTH > 32 ? WIDTH : 32;
  function automatic logic [N-1:0] parity_mask(input integer bit_index);
    logic [N-1:0] state;
    for (integer i = 0; i < N; i++) begin
      state = N'(1) << i;
      for (integer j = 0; j < WIDTH; j++)
        state = (state >> 1) ^ (state[0] ? N'(32'hedb88320) : '0);
      parity_mask[i] = state[bit_index];
    end
  endfunction

  logic [31:0] crc_state;
  logic [31:0] crc_next;
  (* keep *) wire [N-1:0] mixed = N'(data_in) ^ N'(crc_state);
  genvar k;
  generate
    for (k = 0; k < 32; k = k+1) begin : gen_crc
      localparam logic [N-1:0] MASK = parity_mask(k);
      assign crc_next[k] = ^(mixed & MASK);
    end
  endgenerate

  // State update + registered output
  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      crc_state <= CRC_INIT;
      crc_out   <= 32'h0;
      crc_valid <= 1'b0;
    end else begin
      crc_valid <= data_en;
      if (data_en) begin
        crc_state <= crc_next;
        crc_out   <= crc_next ^ CRC_XOROUT; // "final" CRC
      end
    end
  end

endmodule
