// ROM access for `RAM_IN_FPGA builds, all on mclk: decides which SDRAM access starts when
// (sdram_rom.v carries it out), and holds the cache for the SA-1's ROM port.
//
// Order: SNES or ROM loading, refresh, SA-1 miss, SA-1 prefetch. An access takes 2 mclk and can
// start at any mclk edge.
//
// SNES: the word is in snes_q 4 mclk after the edge where the address changed, or 5 if another
// access had just started. The fastest SNES access is 6 mclk.
//
// SA-1: runs at mclk/2, so it changes its address at an edge T and wants the word at T+2.
//   T+1  address registered, cache and tags read
//   T+2  hit: used by the SA-1. Miss: SDRAM access starts
//   T+4  SDRAM data goes to the SA-1 directly, so a miss costs one SA-1 cycle
// A line is 2 words, which is what one access brings in. While the SA-1 works on a line, the next
// line is looked up as well and fetched if it is missing.

module rom_ctl #(
    parameter USE_SA1 = 1,
    parameter IW = 11                   // log2 of the cache lines (4 bytes each)
) (
    input             mclk,
    input             resetn,
    input             loading,          // ROM is being written, cache is cleared

    // SNES side, and ROM loading
    input             snes_new,         // new address/data this mclk
    input             snes_we,
    input      [22:1] snes_addr,
    input      [15:0] snes_din,

    // SA-1 side
    input      [22:1] sa1_addr,
    input             sa1_req,
    output            sa1_rdy,          // sa1_q is the word for the address of the previous mclk
    output     [15:0] sa1_q,

    // to and from sdram_rom
    input             sdram_busy,
    output            start,
    output reg [1:0]  start_op,
    output reg [22:1] start_addr,
    output     [15:0] start_din,
    input      [15:0] sdram_q0,
    input      [15:0] sdram_q1
);

localparam OP_SNES = 2'd0, OP_SA1 = 2'd1, OP_WRITE = 2'd2, OP_REFRESH = 2'd3;

// ---------------- SNES request ----------------
reg         snes_pend = 0;
reg         snes_we_r;
reg  [22:1] snes_addr_r;
reg  [15:0] snes_din_r;
wire        snes_go;
assign      start_din = snes_din_r;
always @(posedge mclk) begin
    if (~resetn)        snes_pend <= 0;
    else if (snes_new)  snes_pend <= 1;
    else if (snes_go)   snes_pend <= 0;
    if (snes_new) begin
        snes_we_r <= snes_we;
        snes_addr_r <= snes_addr;
        snes_din_r <= snes_din;
    end
end

// ---------------- Refresh ----------------
// 8192 rows in 64 ms: one every 7.8 us = 167.9 mclk. Each period adds one owed refresh, so a
// late one is made up and none is lost.
localparam RFRSH = 167;
reg  [7:0]  rf_cnt = 0;
reg  [3:0]  rf_owed = 0;
wire        rf_tick = rf_cnt == RFRSH - 1;
wire        rf_go;
always @(posedge mclk) begin
    if (~resetn | sdram_busy) begin
        rf_cnt <= 0;
        rf_owed <= 0;
    end else begin
        rf_cnt <= rf_tick ? 8'd0 : rf_cnt + 8'd1;
        if (rf_tick & ~rf_go & ~&rf_owed) rf_owed <= rf_owed + 4'd1;
        else if (rf_go & ~rf_tick)        rf_owed <= rf_owed - 4'd1;
    end
end

// ---------------- Arbiter ----------------
wire        sa1_miss, sa1_pf;           // wanted by the cache
wire [22:1] sa1_miss_a;
wire [22:2] sa1_pf_line;
reg         slot1 = 0;                  // first mclk of an access, the next can't start yet
wire        free = ~slot1 & ~sdram_busy;
assign      snes_go = free & snes_pend;
assign      rf_go   = free & ~snes_pend & rf_owed != 0;
wire        sa1_go  = free & ~snes_pend & rf_owed == 0 & (sa1_miss | sa1_pf);
assign      start   = snes_go | rf_go | sa1_go;
always @* begin
    if (snes_pend)          start_op = snes_we_r ? OP_WRITE : OP_SNES;
    else if (rf_owed != 0)  start_op = OP_REFRESH;
    else                    start_op = OP_SA1;
    if (snes_pend)          start_addr = snes_addr_r;
    else if (sa1_miss)      start_addr = sa1_miss_a;
    else                    start_addr = {sa1_pf_line, 1'b0};
end
always @(posedge mclk) slot1 <= start & resetn;

// ---------------- SA-1 cache ----------------
generate if (USE_SA1) begin : sa1

localparam TW = 21 - IW;                // tag bits

// lookup: this line and the next one
wire [22:2] la = sa1_addr[22:2];
wire [22:2] nla = la + 21'd1;
reg  [22:1] a_r;                        // address the RAM outputs belong to
reg  [22:2] nl_r;
reg         req_r = 0;

// fill
reg         f1 = 0, f2 = 0;             // SA-1 access in its first, second mclk
reg  [22:1] f_a;                        // its address (word that comes first)
reg         fb_v = 0;                   // fill buffer: the last line fetched
reg  [22:2] fb_line;
reg  [31:0] fb_d;
reg         fb_new = 0;                 // write the fill buffer into the cache this mclk

// after a ROM load all lines are invalid
reg  [IW:0] clr = 0;
wire        clearing = ~clr[IW];
wire        ram_we = clearing | fb_new;
wire [IW-1:0] ram_wa = clearing ? clr[IW-1:0] : fb_line[IW+1:2];
wire [TW:0] tag_wd = {~clearing, fb_line[22:IW+2]};

reg  [31:0] data [0:(1<<IW)-1] /* synthesis syn_ramstyle="block_ram" */;
reg  [TW:0] tag0 [0:(1<<IW)-1] /* synthesis syn_ramstyle="block_ram" */;
reg  [TW:0] tag1 [0:(1<<IW)-1] /* synthesis syn_ramstyle="block_ram" */;
reg  [31:0] d_r;
reg  [TW:0] t0_r, t1_r;
always @(posedge mclk) if (ram_we) data[ram_wa] <= fb_d;
always @(posedge mclk) if (ram_we) tag0[ram_wa] <= tag_wd;
always @(posedge mclk) if (ram_we) tag1[ram_wa] <= tag_wd;
always @(posedge mclk) d_r  <= data[la[IW+1:2]];
always @(posedge mclk) t0_r <= tag0[la[IW+1:2]];
always @(posedge mclk) t1_r <= tag1[nla[IW+1:2]];
// A read of the address being written returns nothing useful in block RAM. Not a loss: the
// line being written is also in the fill buffer.
reg         c0, c1;

wire        hit_ram = t0_r == {1'b1, a_r[22:IW+2]} & ~c0;
wire        hit_fb  = fb_v & fb_line == a_r[22:2];
wire        hit_fwd = f2 & f_a == a_r;  // first word, straight from the SDRAM register
wire        coming  = (f1 | f2) & f_a[22:2] == a_r[22:2];

assign      sa1_rdy = hit_ram | hit_fb | hit_fwd;
wire [31:0] d_line  = hit_fb ? fb_d : d_r;
assign      sa1_q   = hit_fwd ? sdram_q0 : a_r[1] ? d_line[31:16] : d_line[15:0];

assign      sa1_miss   = req_r & ~hit_ram & ~hit_fb & ~coming & ~clearing;
assign      sa1_miss_a = a_r;
assign      sa1_pf     = req_r & ~sa1_miss & ~clearing & ~(t1_r == {1'b1, nl_r[22:IW+2]} & ~c1)
                         & ~(fb_v & fb_line == nl_r) & ~((f1 | f2) & f_a[22:2] == nl_r);
assign      sa1_pf_line = nl_r;

always @(posedge mclk) begin
    a_r   <= sa1_addr;
    nl_r  <= nla;
    req_r <= sa1_req;
    c0    <= ram_we & ram_wa == la[IW+1:2];
    c1    <= ram_we & ram_wa == nla[IW+1:2];

    f1 <= sa1_go;
    f2 <= f1;
    if (sa1_go) f_a <= start_addr;
    fb_new <= f2;
    if (f2) begin
        fb_v <= 1;
        fb_line <= f_a[22:2];
        fb_d <= f_a[1] ? {sdram_q0, sdram_q1} : {sdram_q1, sdram_q0};
    end
    if (~resetn | loading) begin
        fb_v <= 0;
        fb_new <= 0;
        f1 <= 0;
        f2 <= 0;
        req_r <= 0;
    end
end
reg loading_r = 0;
always @(posedge mclk) begin
    loading_r <= loading;
    if (~resetn | loading & ~loading_r) clr <= 0;
    else if (clearing) clr <= clr + 1'd1;
end

end else begin : nosa1
    assign sa1_rdy = 0;
    assign sa1_q = 0;
    assign sa1_miss = 0;
    assign sa1_miss_a = 0;
    assign sa1_pf = 0;
    assign sa1_pf_line = 0;
end endgenerate

endmodule
