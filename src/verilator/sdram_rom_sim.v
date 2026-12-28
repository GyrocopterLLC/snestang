// mclk model of sdram_rom.v for Verilator: same latency, no pins
module sdram_rom_sim (
    input             mclk, resetn, start,
    input       [1:0] start_op,
    input      [22:1] start_addr,
    input      [15:0] start_din,
    output reg [15:0] snes_q, sa1_q0, sa1_q1,
    output            busy
);
reg [15:0] mem_cpu [4*1024*1024];
initial $readmemh("random_4m_words.hex", mem_cpu);
assign busy = 0;
reg f1 = 0; reg [1:0] op; reg [22:1] a;
always @(posedge mclk) begin
    f1 <= start; op <= start_op; a <= start_addr;
    if (start & f1) begin $display("sdram_rom_sim: access started too early"); $finish; end
    if (start & start_op == 2) mem_cpu[start_addr] <= start_din;
    if (f1 & op == 0) snes_q <= mem_cpu[a];
    if (f1 & op == 1) begin sa1_q0 <= mem_cpu[a]; sa1_q1 <= mem_cpu[{a[22:2], ~a[1]}]; end
end
endmodule
