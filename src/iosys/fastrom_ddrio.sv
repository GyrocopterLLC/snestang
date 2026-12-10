// Receives the rom data on two data pins, at both high and low
// edges of TCK (double data rate). 2 bits per edge, so a byte
// is received every 2 TCK cycles. Bit pairs arrive LS pair first:
// d0 carries the even bit, d1 the odd bit.
//
// Fabric-only implementation (the JTAG pins sit in a bank without
// IOLOGIC, so no IDDR/IODELAY): TCK, d0 and d1 are oversampled by a
// fast free-running clock. Each TCK edge, in either direction, is
// detected in the clk domain, and the data pins are sampled
// SAMPLE_DELAY clk cycles later, i.e. away from the edge where the
// sender changes them.
//
// Timing budget (sender changes data and TCK together, edge-aligned):
//   With T = clk period, all three pins go through identical 2-FF
//   synchronizers. Allowing one cycle of metastability slip on each,
//   the data is sampled between  SAMPLE_DELAY*T  and  (SAMPLE_DELAY+2)*T
//   after the real TCK edge. That window must fit inside one data
//   half-period (minus pin-to-pin skew):
//     clk = 74.25 MHz (T = 13.5 ns), SAMPLE_DELAY = 1 -> 13.5 .. 40.4 ns
//     TCK = 10 MHz -> half-period 50 ns -> ~13 ns / ~9.6 ns margin.
//   Rule of thumb: clk >= ~7.5x TCK frequency.
//
// Byte alignment is performed by waiting for a specific start byte,
// can be set at instantiation. Alignment will not restart unless
// resetn is asserted, so do that before receiving any packet.

module fastrom_ddrio
#(
    parameter bit [7:0] START_BYTE   = 8'hB8,
    parameter int       SAMPLE_DELAY = 1        // clk cycles from detected TCK edge to data sample
)
(
    input  logic resetn,        // asynchronous, active low (any width >= 1 clk period)
    input  logic clk,           // oversampling clock, free running
    input  logic tck,           // asynchronous pin inputs
    input  logic d0,
    input  logic d1,

    output logic [7:0] byte_rx,     // clk domain
    output logic       byte_strobe, // clk domain, 1-cycle pulse per byte

    // Debug (clk domain)
    output logic       dbg_take,    // 1-cycle pulse per 2-bit sample taken (one per TCK edge)
    output logic       dbg_aligned  // start byte found since the last reset
);

// ---------------------------------------------------------------------------
// Pin synchronizers. Not reset, so a reset cannot create a fake TCK edge.
// ---------------------------------------------------------------------------
logic [2:0] pins_s1 /* synthesis syn_preserve=1 */;
logic [2:0] pins_s2 /* synthesis syn_preserve=1 */;
logic       tck_s3;

always_ff @(posedge clk) begin
    pins_s1 <= {tck, d1, d0};
    pins_s2 <= pins_s1;
    tck_s3  <= pins_s2[2];
end

wire       tck_edge = pins_s2[2] ^ tck_s3;     // either edge
wire [1:0] sample   = pins_s2[1:0];            // {d1, d0}

// Delay the edge flag so data is taken SAMPLE_DELAY cycles after the edge.
logic take;
generate
    if (SAMPLE_DELAY == 0) begin : g_nodelay
        assign take = tck_edge;
    end else begin : g_delay
        logic [SAMPLE_DELAY-1:0] edge_pipe;
        always_ff @(posedge clk) edge_pipe <= {edge_pipe, tck_edge};
        assign take = edge_pipe[SAMPLE_DELAY-1];
    end
endgenerate

// ---------------------------------------------------------------------------
// Reset: asynchronous assert, synchronous release
// ---------------------------------------------------------------------------
logic [1:0] reset_reg;
logic       reset_internal;     // active low
always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) reset_reg <= 2'b00;
    else         reset_reg <= {reset_reg[0], 1'b1};
end
assign reset_internal = reset_reg[1];

// ---------------------------------------------------------------------------
// Byte assembly: shift in 2-bit samples, LS pair first
// ---------------------------------------------------------------------------
logic [7:0] shift;
logic [1:0] pair_cnt;
logic       byte_aligned;
wire  [7:0] shift_next = {sample, shift[7:2]};

always_ff @(posedge clk or negedge reset_internal) begin
    if (!reset_internal) begin
        shift        <= 8'b0;
        pair_cnt     <= 2'd0;
        byte_aligned <= 1'b0;
        byte_strobe  <= 1'b0;
        byte_rx      <= 8'b0;
    end else begin
        byte_strobe <= 1'b0;
        if (take) begin
            shift <= shift_next;
            if (!byte_aligned) begin
                if (shift_next == START_BYTE) begin
                    byte_aligned <= 1'b1;
                    pair_cnt     <= 2'd0;
                end
            end else begin
                pair_cnt <= pair_cnt + 2'd1;
                if (pair_cnt == 2'd3) begin
                    byte_rx     <= shift_next;
                    byte_strobe <= 1'b1;
                end
            end
        end
    end
end

assign dbg_take    = take & reset_internal;
assign dbg_aligned = byte_aligned;

endmodule
