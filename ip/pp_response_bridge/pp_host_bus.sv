// SPDX-License-Identifier: MIT
// Walk a single 128-bit AXI3 burst. The address, including its original
// lane, remains stable through every downstream wait and response cycle.
// The HPS route decoder uses bits 15:0; a legal burst cannot cross 4 KiB.
module pp_burst_cursor (
  input  wire        clk,
  input  wire        start,
  input  wire [15:0] start_addr,
  input  wire [3:0]  length,
  input  wire [2:0]  size,
  input  wire [1:0]  burst,
  input  wire        advance,
  input  wire        whole_beat,
  output wire [15:0] addr,
  output logic [1:0] lane,
  output wire [3:0]  read_mask,
  output wire        end_beat,
  output wire        last
);
  logic [15:0] base, change;
  logic [4:0] step;
  logic [3:0] remaining;
  wire [3:0] offset_mask = step[3:0] - 1'b1;
  wire [15:0] increment = (base & ~{12'b0, offset_mask}) + {11'b0, step};
  wire [15:0] following = (increment & change) | (base & ~change);
  wire [1:0] final_lane = base[3:2] | offset_mask[3:2];
  wire [1:0] first_byte = lane == base[3:2] ? base[1:0] : 2'b00;
  wire [1:0] last_byte = base[1:0] | offset_mask[1:0];
  assign addr = {base[15:4], lane, 2'b00};
  assign read_mask = (4'hf << first_byte) & (4'hf >> ~last_byte);
  assign end_beat = whole_beat || lane == final_lane;
  assign last = remaining == 0;

  always_ff @(posedge clk) begin
    if (start) begin
      base <= start_addr;
      lane <= start_addr[3:2];
      remaining <= length;
      step <= 5'd1 << size;
      case (burst)
        2'b00: change <= 0; // FIXED
        2'b10: change <= (({12'b0, length} + 1'b1) << size) - 1'b1; // WRAP
        default: change <= '1; // INCR
      endcase
    end else if (advance) begin
      if (end_beat) begin
        base <= following;
        lane <= following[3:2];
        remaining <= remaining - 1'b1;
      end else
        lane <= lane + 1'b1;
    end
  end
endmodule

// PulsePins full HPS link. The upstream AXI3 bridge buffers all five
// channels independently. The HPS emits write data in address order.
// Hold one transaction per direction here, using each slave's real
// completion event. Unrelated targets never share a waitrequest path.
module pp_host_bus (
  input  wire              clk, reset,
  input  wire [11:0]       awid,
  input  wire [29:0]       awaddr,
  input  wire [3:0]        awlen,
  input  wire [2:0]        awsize,
  input  wire [1:0]        awburst,
  input  wire              awvalid,
  output wire              awready,
  input  wire [11:0]       wid,
  input  wire [127:0]      wdata,
  input  wire [15:0]       wstrb,
  input  wire              wlast, wvalid,
  output wire              wready,
  output logic [11:0]      bid,
  output logic [1:0]       bresp,
  output wire              bvalid,
  input  wire              bready,
  input  wire [11:0]       arid,
  input  wire [29:0]       araddr,
  input  wire [3:0]        arlen,
  input  wire [2:0]        arsize,
  input  wire [1:0]        arburst,
  input  wire              arvalid,
  output wire              arready,
  output logic [11:0]      rid,
  output logic [127:0]     rdata,
  output logic [1:0]       rresp,
  output logic             rlast,
  output wire              rvalid,
  input  wire              rready,
  output wire [3:0][13:0]  address,
  output wire [3:0]        read, write,
  output wire [3:0][3:0]   byteenable,
  output wire [3:0][31:0]  writedata,
  input  wire [3:0]        waitrequest,
  input  wire [3:0][31:0]  readdata,
  input  wire [3:0]        readdatavalid, writeresponsevalid,
  input  wire [3:0][1:0]   response,
  output wire              descriptor_write,
  output logic [127:0]     descriptor_writedata,
  output logic [15:0]      descriptor_byteenable,
  input  wire              descriptor_waitrequest
);
  // Match the generated router, including its default (capture) target.
  function automatic logic [1:0] branch(input logic [15:0] a);
    case (a[15:13])
      3'b000: branch = 0;
      3'b010: branch = 1;
      3'b011: branch = 2;
      default: branch = 3;
    endcase
  endfunction

  typedef enum logic [2:0] {W_IDLE, W_DATA, W_SELECT, W_SEND, W_WAIT, W_NEXT, W_REPLY} write_state_t;
  typedef enum logic [2:0] {R_IDLE, R_SELECT, R_SEND, R_WAIT, R_NEXT, R_REPLY} read_state_t;
  write_state_t ws;
  read_state_t rs;
  wire [15:0] wa, ra;
  wire [1:0] wl, rl;
  wire [3:0] rmask;
  wire wend, rend, final_w, final_r;
  wire descriptor = wa[15:4] == 12'h200;
  wire [1:0] wd = branch(wa);
  wire [1:0] rd = branch(ra);
  wire [3:0] wmask = descriptor_byteenable[4*wl +: 4];
  wire [31:0] word = descriptor_writedata[32*wl +: 32];
  wire no_write = descriptor ? !(|descriptor_byteenable) : !(|wmask);
  wire common = !descriptor && wd == rd;

  assign awready = !reset && ws == W_IDLE;
  assign wready = !reset && ws == W_DATA;
  assign arready = !reset && rs == R_IDLE;
  assign bvalid = ws == W_REPLY;
  assign rvalid = rs == R_REPLY;

  pp_burst_cursor write_cursor (
    .clk, .start(awvalid && awready), .start_addr(awaddr[15:0]),
    .length(awlen), .size(awsize), .burst(awburst),
    .advance(ws == W_NEXT), .whole_beat(descriptor),
    .addr(wa), .lane(wl), .read_mask(), .end_beat(wend), .last(final_w)
  );
  pp_burst_cursor read_cursor (
    .clk, .start(arvalid && arready), .start_addr(araddr[15:0]),
    .length(arlen), .size(arsize), .burst(arburst),
    .advance(rs == R_NEXT), .whole_beat(1'b0),
    .addr(ra), .lane(rl), .read_mask(rmask), .end_beat(rend), .last(final_r)
  );

  // Resolve a same-target tie before asserting either strobe. The owner
  // cannot change during a stall. NEXT releases the branch for the peer
  // before requesting it again, including in the middle of a wide beat.
  wire read_owner = rs == R_SEND || rs == R_WAIT;
  wire write_owner = ws == W_SEND || ws == W_WAIT;
  assign descriptor_write = ws == W_SEND && descriptor;
  genvar port;
  generate
    for (port = 0; port < 4; port++) begin : gen_port
      assign write[port] = ws == W_SEND && !descriptor && wd == port;
      assign read[port] = rs == R_SEND && rd == port;
      assign address[port] = read[port] ? ra[13:0] : wa[13:0];
      assign byteenable[port] = read[port] ? rmask : wmask;
      assign writedata[port] = word;
    end
  endgenerate

  always_ff @(posedge clk) begin
    if (awvalid && awready)
      bid <= awid;
    if (wvalid && wready) begin
      descriptor_writedata <= wdata;
      descriptor_byteenable <= wstrb;
    end
    if (arvalid && arready)
      rid <= arid;
    if (rs == R_WAIT && readdatavalid[rd])
      rdata[32*rl +: 32] <= readdata[rd];
    if (rs == R_NEXT)
      rlast <= final_r;
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      ws <= W_IDLE;
      bresp <= 0;
    end else begin
      case (ws)
        W_IDLE: if (awvalid) begin
          bresp <= 0;
          ws <= W_DATA;
        end
        W_DATA: if (wvalid) begin
          if (wid != bid || wlast != final_w)
            bresp <= 2'b10;
          ws <= W_SELECT;
        end
        W_SELECT: begin
          if (no_write)
            ws <= W_NEXT;
          else if (!(common && read_owner))
            ws <= W_SEND;
        end
        W_SEND: begin
          if (descriptor) begin
            if (!descriptor_waitrequest)
              ws <= W_NEXT;
          end else if (!waitrequest[wd])
            ws <= W_WAIT;
        end
        W_WAIT: if (writeresponsevalid[wd]) begin
          bresp <= bresp | response[wd];
          ws <= W_NEXT;
        end
        W_NEXT: ws <= !wend ? W_SELECT : final_w ? W_REPLY : W_DATA;
        W_REPLY: if (bready) ws <= W_IDLE;
        default: ws <= W_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk or posedge reset) begin
    if (reset) begin
      rs <= R_IDLE;
      rresp <= 0;
    end else begin
      case (rs)
        R_IDLE: if (arvalid) begin
          rresp <= 0;
          rs <= R_SELECT;
        end
        R_SELECT: if (!(common && (write_owner || ws == W_SELECT)))
          rs <= R_SEND;
        R_SEND: if (!waitrequest[rd]) rs <= R_WAIT;
        R_WAIT: if (readdatavalid[rd]) begin
          rresp <= rresp | response[rd];
          rs <= R_NEXT;
        end
        R_NEXT: rs <= rend ? R_REPLY : R_SELECT;
        R_REPLY: if (rready) begin
          rresp <= 0;
          rs <= rlast ? R_IDLE : R_SELECT;
        end
        default: rs <= R_IDLE;
      endcase
    end
  end
endmodule
