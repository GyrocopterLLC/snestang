// Block RAM backed SNES VRAM implementation
// SNES VRAM is basically two 8-bit SRAMs
//
// The address comes straight from the PPU and the RAM reads every cycle, so
// data is valid one clock after the address changes. The PPU needs this:
// a Mode 7 pixel takes two dependent reads (tilemap byte from the low chip,
// then the character byte from the high chip at {tile, row, col}) within one
// 4-mclk dot. With an extra address register in front of the RAM (the old
// req/ack interface) the second read used the previous pixel's tile number,
// which drew wrong pixels along every Mode 7 tile edge.
//
// vram1_we/vram2_we are one-clock write strobes.

module vram (
    input clk,

    input [14:0] vram1_addr, // low byte
    input vram1_we,
    input [7:0] vram1_din,
    output [7:0] vram1_dout,

    input [14:0] vram2_addr, // high byte
    input vram2_we,
    input [7:0] vram2_din,
    output [7:0] vram2_dout
);

`ifndef VERILATOR

// Single-port BRAM version

vram_spb mem1(
    .clk(clk), .dout(vram1_dout), .oce(),
    .ce(1'b1), .reset(1'b0), .wre(vram1_we),
    .ad(vram1_addr), .din(vram1_din)
);
vram_spb mem2(
    .clk(clk), .dout(vram2_dout), .oce(),
    .ce(1'b1), .reset(1'b0), .wre(vram2_we),
    .ad(vram2_addr), .din(vram2_din)
);

`else
// Simulation model: two 32K x 8 memories. Like the Gowin SP primitive in
// normal write mode, the output keeps its value during a write.
reg [7:0] mema [0:32*1024-1];
reg [7:0] memb [0:32*1024-1];
reg [7:0] douta, doutb;
assign vram1_dout = douta;
assign vram2_dout = doutb;

always @(posedge clk) begin
    if (vram1_we)
        mema[vram1_addr] <= vram1_din;
    else
        douta <= mema[vram1_addr];
end

always @(posedge clk) begin
    if (vram2_we)
        memb[vram2_addr] <= vram2_din;
    else
        doutb <= memb[vram2_addr];
end

`endif

endmodule
