// SPDX-License-Identifier: MIT
// Avalon-MM register bank shared by the registered and combinational outputs.
// The control domain supplies o_clock/inN_clock (snapshots for the CDC version).
localparam logic [3:0] C_CFG = 0, C_INVo = 1, C_MASKo = 2, C_VALUEo = 3,
                       C_INV1 = 4, C_INV2 = 5, C_INV3 = 6, C_INV4 = 7,
                       C_MASK1 = 8, C_MASK2 = 9, C_MASK3 = 10, C_MASK4 = 11,
                       C_VALUE1 = 12, C_VALUE2 = 13, C_VALUE3 = 14, C_VALUE4 = 15;

// Only a low write commits the staged high word and publishes to the CDC.
wire [3:0] addr = avs_s0_address[3:0];
wire high_bank = (avs_s0_address >> 4) != 0;
logic [31:0] write_hi [0:15];
wire [WIDTH-1:0] write_data = WIDTH'({write_hi[addr], avs_s0_writedata});
always_ff @(posedge clock_clk) begin
  if (reset_reset) begin
    for (int i = 0; i < 16; i++) write_hi[i] <= 0;
  end else if (avs_s0_write && high_bank)
    write_hi[addr] <= avs_s0_writedata;
end

always_ff @(posedge clock_clk) begin
  if (reset_reset) begin
    cfg <= SEL1;
    {inverto, invert1, invert2, invert3, invert4} <= '0;
    {masko, mask1, mask2, mask3, mask4} <= '1;
    {valueo, value1, value2, value3, value4} <= '0;
    cfg_update <= 1'b0;
  end else begin
    cfg_update <= avs_s0_write && !high_bank;
    if (avs_s0_write && !high_bank) begin
      unique case (addr)
        C_CFG:    cfg     <= avs_s0_writedata;
        C_INVo:   inverto <= write_data;
        C_INV1:   invert1 <= write_data;
        C_INV2:   invert2 <= write_data;
        C_INV3:   invert3 <= write_data;
        C_INV4:   invert4 <= write_data;
        C_MASKo:  masko   <= write_data;
        C_MASK1:  mask1   <= write_data;
        C_MASK2:  mask2   <= write_data;
        C_MASK3:  mask3   <= write_data;
        C_MASK4:  mask4   <= write_data;
        C_VALUEo: valueo  <= write_data;
        C_VALUE1: value1  <= write_data;
        C_VALUE2: value2  <= write_data;
        C_VALUE3: value3  <= write_data;
        C_VALUE4: value4  <= write_data;
      endcase
    end
  end
end

// Freeze each upper half on a low read, even when the live port is changing.
logic [63:0] read_data;
logic [31:0] read_hi [0:15];
always_comb begin
  case (addr)
    C_CFG:    read_data = cfg;
    C_INVo:   read_data = inverto;
    C_INV1:   read_data = invert1;
    C_INV2:   read_data = invert2;
    C_INV3:   read_data = invert3;
    C_INV4:   read_data = invert4;
    C_MASKo:  read_data = masko;
    C_MASK1:  read_data = mask1;
    C_MASK2:  read_data = mask2;
    C_MASK3:  read_data = mask3;
    C_MASK4:  read_data = mask4;
    C_VALUEo: read_data = rbo ? o_clock : valueo;
    C_VALUE1: read_data = rb1 ? in1_clock : value1;
    C_VALUE2: read_data = rb2 ? in2_clock : value2;
    C_VALUE3: read_data = rb3 ? in3_clock : value3;
    C_VALUE4: read_data = rb4 ? in4_clock : value4;
  endcase
end

always_ff @(posedge clock_clk) begin
  if (reset_reset) begin
    avs_s0_readdata <= 0;
    for (int i = 0; i < 16; i++) read_hi[i] <= 0;
  end else if (avs_s0_read) begin
    avs_s0_readdata <= high_bank ? read_hi[addr] : read_data[31:0];
    if (!high_bank) read_hi[addr] <= read_data[63:32];
  end
end
