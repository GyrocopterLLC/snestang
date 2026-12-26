// Block RAM backed SNES memories (`RAM_IN_FPGA): work RAM, audio RAM and cartridge RAM
//
// Reads run every clock: data is valid one mclk after the address changes. Writes are
// plain level write enables, sampled every mclk. No requests, no arbitration.
// While a port writes, its read output keeps its value ("normal" write mode).
//
// The Gowin primitives are instantiated directly, as 16K x 1 blocks. One BSRAM block is
// 2 KB, so 128 KB takes 64 of them. Decks of 16 KB are selected with their write enables
// and an output mux, not with BLKSEL: GowinSynthesis silently (EX0205) replaced a BLK_SEL
// parameter computed from the genvar by 0. Contents are zero after power-on and survive a reset
// or loading another ROM, like the SDRAM did.

// Single-port 8-bit RAM, 2^AW bytes, AW = 15 to 17
module bram_sp #(
    parameter AW = 16
) (
    input           clk,
    input  [AW-1:0] addr,
    input           we,
    input     [7:0] din,
    output    [7:0] dout
);

`ifndef VERILATOR

localparam DECKS = 1 << (AW - 14);

wire [2:0] deck = 3'(addr[AW-1:14]);
reg  [2:0] deck_r;                      // deck of the data on the outputs
always @(posedge clk) if (~we) deck_r <= deck;

wire [7:0] q [0:7];
assign dout = q[deck_r];

genvar d, b;
generate
for (d = 0; d < 8; d = d + 1) begin : g_deck
    if (d < DECKS) begin : g_used
        for (b = 0; b < 8; b = b + 1) begin : g_bit
            wire [30:0] unused;
            SP #(
                .READ_MODE(1'b0), .WRITE_MODE(2'b00), .BIT_WIDTH(1),
                .BLK_SEL(3'b000), .RESET_MODE("SYNC")
            ) sp (
                .DO({unused, q[d][b]}), .DI({31'b0, din[b]}), .AD(addr[13:0]),
                .BLKSEL(3'b000), .WRE(we && deck == d), .CE(1'b1), .OCE(1'b1), .RESET(1'b0), .CLK(clk)
            );
        end
    end else begin : g_none
        assign q[d] = 8'h00;
    end
end
endgenerate

`else

reg [7:0] mem [0:(1<<AW)-1];
reg [7:0] q;
assign dout = q;
always @(posedge clk) begin
    if (we) mem[addr] <= din;
    else    q <= mem[addr];
end

`endif

endmodule


// 64 KB x 1 bank of the cartridge RAM: true dual port, 8 bits on both sides
module bram_dp64k (
    input         clk,
    input  [15:0] a_addr,
    input         a_we,
    input   [7:0] a_din,
    output  [7:0] a_dout,
    input  [15:0] b_addr,
    input         b_we,
    input   [7:0] b_din,
    output  [7:0] b_dout
);

`ifndef VERILATOR

wire [1:0] a_deck = a_addr[15:14];
wire [1:0] b_deck = b_addr[15:14];
reg  [1:0] a_deck_r, b_deck_r;
always @(posedge clk) begin
    if (~a_we) a_deck_r <= a_deck;
    if (~b_we) b_deck_r <= b_deck;
end

wire [7:0] qa [0:3];
wire [7:0] qb [0:3];
assign a_dout = qa[a_deck_r];
assign b_dout = qb[b_deck_r];

genvar d, b;
generate
for (d = 0; d < 4; d = d + 1) begin : g_deck
    for (b = 0; b < 8; b = b + 1) begin : g_bit
        wire [14:0] unused_a, unused_b;
        DPB #(
            .READ_MODE0(1'b0), .READ_MODE1(1'b0), .WRITE_MODE0(2'b00), .WRITE_MODE1(2'b00),
            .BIT_WIDTH_0(1), .BIT_WIDTH_1(1), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000),
            .RESET_MODE("SYNC")
        ) dpb (
            .DOA({unused_a, qa[d][b]}), .DIA({15'b0, a_din[b]}), .ADA(a_addr[13:0]),
            .BLKSELA(3'b000), .WREA(a_we && a_deck == d), .CEA(1'b1), .OCEA(1'b1), .RESETA(1'b0), .CLKA(clk),
            .DOB({unused_b, qb[d][b]}), .DIB({15'b0, b_din[b]}), .ADB(b_addr[13:0]),
            .BLKSELB(3'b000), .WREB(b_we && b_deck == d), .CEB(1'b1), .OCEB(1'b1), .RESETB(1'b0), .CLKB(clk)
        );
    end
end
endgenerate

`else

reg [7:0] mem [0:65535] /*verilator public_flat_rw*/;
reg [7:0] qa, qb;
assign a_dout = qa;
assign b_dout = qb;
always @(posedge clk) begin
    if (a_we) mem[a_addr] <= a_din;
    else      qa <= mem[a_addr];
    if (b_we) mem[b_addr] <= b_din;
    else      qb <= mem[b_addr];
end

`endif

endmodule


// Cartridge (battery) RAM, 128 KB.
// Port A: SNES side, 8 bits. Port B: save load/store (bsram_interface), 16 bits, with the
// same req/ack toggle handshake as the SDRAM's rv port: a request is req != ack, and read
// data is available the mclk after ack is seen equal to req.
module cart_ram (
    input             clk,
    input             resetn,

    input      [16:0] addr,
    input             we,
    input       [7:0] din,
    output      [7:0] dout,

    input      [19:1] rv_addr,          // blocks above 128 KB: writes ignored, reads wrap
    input      [15:0] rv_din,
    input       [1:0] rv_ds,
    output     [15:0] rv_dout,
    input             rv_req,
    output reg        rv_req_ack,
    input             rv_we
);

reg a0_r;                               // byte on dout, held during writes like the RAM output
always @(posedge clk) if (~we) a0_r <= addr[0];

wire [7:0] dout_even, dout_odd;
assign dout = a0_r ? dout_odd : dout_even;

always @(posedge clk) begin
    if (~resetn) rv_req_ack <= 1'b0;
    else         rv_req_ack <= rv_req;
end
wire rv_wr = resetn && rv_req != rv_req_ack && rv_we && rv_addr[19:17] == 3'd0;

bram_dp64k even (
    .clk(clk),
    .a_addr(addr[16:1]), .a_we(we & ~addr[0]), .a_din(din), .a_dout(dout_even),
    .b_addr(rv_addr[16:1]), .b_we(rv_wr & rv_ds[0]), .b_din(rv_din[7:0]), .b_dout(rv_dout[7:0])
);
bram_dp64k odd (
    .clk(clk),
    .a_addr(addr[16:1]), .a_we(we & addr[0]), .a_din(din), .a_dout(dout_odd),
    .b_addr(rv_addr[16:1]), .b_we(rv_wr & rv_ds[1]), .b_din(rv_din[15:8]), .b_dout(rv_dout[15:8])
);

`ifdef VERILATOR
// Optional battery save preload: +sram=path/to/save.hex (16-bit little-endian words, one
// per line, as written by verilator/sfc2hex.py --srm)
string sram_file;
reg [15:0] preload [0:65535];
initial begin
    if ($value$plusargs("sram=%s", sram_file)) begin
        $display("cart_ram: preloading from %s", sram_file);
        for (int i = 0; i < 65536; i++) preload[i] = 16'h0;
        $readmemh(sram_file, preload);
        for (int i = 0; i < 65536; i++) begin
            even.mem[i] = preload[i][7:0];
            odd.mem[i] = preload[i][15:8];
        end
    end
end
`endif

endmodule
