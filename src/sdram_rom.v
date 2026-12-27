// SDRAM pin side for builds where the SDRAM only holds the game ROM (`RAM_IN_FPGA).
// All decisions (what to do, and when) are made in rom_ctl.v on mclk. This module turns them
// into SDRAM commands on fclk = 3 x mclk.
//
// An access takes 6 fclk = 2 mclk and can begin at any mclk edge, 2 mclk or more after the
// previous one. There is no fixed slot schedule and no relation to the dot clock.
//
//   mclk edge   S                       S+1                     S+2
//   fclk edge   0       1       2       3       4       5       6 = 0 of the next access
//   loaded into ACT     READ a  READ a^1                        ACT
//   the pins    ACT     WRITE   (write: no second command)      ACT
//               REFRESH                                         ACT
//   data                                        q0=a    q1=a^1
//
// - start, start_op, start_addr, start_din are only looked at on the fclk edge that coincides
//   with an mclk edge, so they have all of an mclk (3 fclk).
// - q0 (loaded 1 fclk after S+1) has 2 fclk to the mclk edge S+2, q1 has 1 fclk.
// - Both words come from the same row: the second READ is free. It has auto precharge, which
//   starts 1 clock after it, so the bank is ready (tRP) well before edge 6. tRC 93 ns.
//
// The register names cmd, a, SDRAM_BA, SDRAM_DQM and dq_out are used in the .cst (INS_LOC, they
// sit in the I/O blocks). To stay there they have to load a value on every clock.
//
// Tang SDRAM v1.2 - Winbond W9825G6KH-6. 8K rows, 512 words per row, 16 bits per word

module sdram_rom #(
    parameter FREQ = 64_500_000
) (
    inout      [15:0] SDRAM_DQ,
    output     [12:0] SDRAM_A,
    output reg [1:0]  SDRAM_DQM /* synthesis syn_preserve=1 */,
    output reg [1:0]  SDRAM_BA /* synthesis syn_preserve=1 */,
    output            SDRAM_nCS,
    output            SDRAM_nWE,
    output            SDRAM_nRAS,
    output            SDRAM_nCAS,
    output            SDRAM_CKE,

    input             clk,              // fclk
    input             mclk,
    input             resetn,

    input             start,            // begin an access at the coming mclk edge
    input      [1:0]  start_op,
    input      [22:1] start_addr,
    input      [15:0] start_din,

    output reg [15:0] snes_q,           // SNES read: word start_addr
    output reg [15:0] sa1_q0,           // SA-1 read: word start_addr
    output reg [15:0] sa1_q1,           // SA-1 read: the other word of the pair
    output reg        busy              // initializing
);

localparam OP_SNES = 2'd0, OP_SA1 = 2'd1, OP_WRITE = 2'd2, OP_REFRESH = 2'd3;

// CS# RAS# CAS# WE#
localparam CMD_NOP=4'b1111;
localparam CMD_SetModeReg=4'b0000;
localparam CMD_BankActivate=4'b0011;
localparam CMD_Write=4'b0100;
localparam CMD_Read=4'b0101;
localparam CMD_AutoRefresh=4'b0001;
localparam CMD_PreCharge=4'b0010;
localparam [12:0] MODE_REG = 13'b000_0_00_010_0_000;    // CL2, sequential, burst length 1

reg        dq_oen;                      // 0 means output
reg [15:0] dq_out;
reg  [3:0] cmd;
reg [12:0] a;
assign SDRAM_DQ = dq_oen ? {16{1'bz}} : dq_out;
wire [15:0] dq_in = SDRAM_DQ;
assign {SDRAM_nCS, SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} = cmd;
assign SDRAM_A = a;
assign SDRAM_CKE = 1'b1;

// Find the mclk edges: mref changes at each of them. ph is the fclk number within the mclk, so the
// fclk edge that ends ph==2 is also an mclk edge.
reg       mref = 0;
reg       mref_r = 0;
reg [1:0] ph = 0;
always @(posedge mclk) mref <= ~mref;
always @(posedge clk) begin
    mref_r <= mref;
    if (mref != mref_r) ph <= 2'd1;
    else                ph <= ph == 2'd2 ? 2'd0 : ph + 2'd1;
end

// Power-on: 200 us wait, precharge all, 2 refreshes, mode register
localparam INIT_WAIT = FREQ / 5000 + 200;
reg [14:0] init_cnt = 0;
reg        normal = 0;
always @(posedge clk) begin
    if (~resetn) begin
        init_cnt <= 0;
        normal <= 0;
        busy <= 1;
    end else begin
        if (~normal) init_cnt <= init_cnt + 15'd1;
        if (init_cnt == INIT_WAIT + 31) begin
            normal <= 1;
            busy <= 0;
        end
    end
end

reg  [5:1] s;                           // one-hot, s[n]: the clock before fclk edge n
reg  [1:0] op;
reg [24:1] addr;                        // bank, row, column
wire       go = normal & ph == 2'd2 & start;
wire       rd = op == OP_SNES | op == OP_SA1;

always @(posedge clk) begin
    if (~resetn) begin
        s <= 0;
        cmd <= CMD_NOP;
        dq_oen <= 1;
        SDRAM_DQM <= 2'b11;
    end else begin
        s <= {s[4:1], go};
        cmd <= CMD_NOP;
        dq_oen <= 1;
        SDRAM_DQM <= 2'b11;
        if (~normal) begin
            case (init_cnt)
            INIT_WAIT:      cmd <= CMD_PreCharge;
            INIT_WAIT + 4:  cmd <= CMD_AutoRefresh;
            INIT_WAIT + 12: cmd <= CMD_AutoRefresh;
            INIT_WAIT + 20: cmd <= CMD_SetModeReg;
            default: ;
            endcase
        end
        if (go)
            cmd <= start_op == OP_REFRESH ? CMD_AutoRefresh : CMD_BankActivate;
        if (s[1] & rd | s[2] & op == OP_SA1) begin
            cmd <= CMD_Read;
            SDRAM_DQM <= 2'b00;
        end
        if (s[1] & op == OP_WRITE) begin
            cmd <= CMD_Write;
            SDRAM_DQM <= 2'b00;
            dq_oen <= 0;
        end
    end
end

always @(posedge clk) begin
    if (go) begin
        op <= start_op;
        addr <= {2'b00, start_addr};
    end
    if (ph == 2'd2) dq_out <= start_din;

    // A SA-1 read closes the row with its second READ, everything else with the first command
    if (~normal)   a <= init_cnt == INIT_WAIT + 20 ? MODE_REG : 13'h400;   // A10: precharge all
    else if (s[1]) a <= {2'b00, op != OP_SA1, 1'b0, addr[9:1]};
    else if (s[2]) a <= {2'b00, 1'b1, 1'b0, addr[9:2], ~addr[1]};
    else           a <= start_addr[22:10];
    SDRAM_BA <= normal & (s[1] | s[2]) ? addr[24:23] : 2'b00;

    if (s[4] & op == OP_SNES) snes_q <= dq_in;
    if (s[4] & op == OP_SA1)  sa1_q0 <= dq_in;
    if (s[5] & op == OP_SA1)  sa1_q1 <= dq_in;
end

endmodule
