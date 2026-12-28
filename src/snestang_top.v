/* 
 * Top level for snestang
 * nand2mario, 2023.6
 */

//`define STEP_TRACE

`ifndef CONFIG_V
`error "config.v must be read before snestang_top.v"
`endif

import configPackage::*;

module snestang_top (
    input sys_clk,
    input s0,

    // UART
    input UART_RXD,
    output UART_TXD,

    // HDMI TX
    output       tmds_clk_p,
    output       tmds_clk_n,
    output [2:0] tmds_d_p,
    output [2:0] tmds_d_n,

`ifdef LCD_DISPLAY
    // LCD output
`ifdef VERILATOR
    input        lcd_clk,
`else
    output       lcd_clk,
`endif
    // output       vde,
    // output       hde,
    output       lcd_vsync,
    output       lcd_hsync,
    output       lcd_de,
    // output [23:0] lcd_data,
    output [7:0] lcd_red,
    output [7:0] lcd_green,
    output [7:0] lcd_blue,
`endif
    // LED
    output [7:0] led,

`ifdef EXTERNAL_AUDIO
    output i2s_en,
    output i2s_bclk,
    output i2s_lrclk,
    output i2s_dout,
`endif

    // MicroSD
    // output sd_clk,
    // inout  sd_cmd,      // MOSI
    // input  sd_dat0,     // MISO
    // output sd_dat1,
    // output sd_dat2,
    // output sd_dat3,

    // SPI flash
    // output flash_spi_cs_n,          // chip select
    // input flash_spi_miso,           // master in slave out
    // output flash_spi_mosi,          // mster out slave in
    // output flash_spi_clk,           // spi clock
    // output flash_spi_wp_n,          // write protect
    // output flash_spi_hold_n,        // hold operations

`ifdef CONTROLLER_SNES
    // snes controllers
    output joy1_strb,
    output joy1_clk,
    input joy1_data,
    output joy2_strb,
    output joy2_clk,
    input joy2_data,
`endif

`ifdef CONTROLLER_DS2
    // dualshock controllers
    output ds_clk,
    input ds_miso,
    output ds_mosi,
    output ds_cs,
    output ds_clk2,
    input ds_miso2,
    output ds_mosi2,
    output ds_cs2,
`endif

    // USB1 and USB2
`ifdef USB1
    inout usb1_dp,
    inout usb1_dn,
`endif
`ifdef USB2
    inout usb2_dp,
    inout usb2_dn,
`endif
    // SDRAM
    output O_sdram_clk,
//    output O_sdram_cke,
    output O_sdram_cs_n,            // chip select
    output O_sdram_cas_n,           // columns address select
    output O_sdram_ras_n,           // row address select
    output O_sdram_wen_n,           // write enable
    inout [SDRAM_DATA_WIDTH-1:0] IO_sdram_dq,       // 31 bit bidirectional data bus
    output [SDRAM_ROW_WIDTH-1:0] O_sdram_addr,     // 11 bit multiplexed address bus
    output [SDRAM_DATA_WIDTH/8-1:0] O_sdram_dqm,       // 
    output [1:0] O_sdram_ba         // 4 banks

`ifdef FASTROM_HW
    // JTAG i/o for fast rom loading
,   input   JTAG_TCK,
    input   JTAG_TMS,
    input   JTAG_TDI,
    output  JTAG_TDO
`endif
);

// Clock signals
wire mclk;                      // SNES master clock at 21.5054Mhz (~21.477)
wire fclk;                      // Fast clock for sdram for SDRAM
wire fclk_p;                    // 180-degree shifted fclk
wire clk27;                     // 27Mhz for hdmi clock generation
wire hclk5, hclk;               // 720p pixel clock at 74.25Mhz, and 5x high-speed

reg resetn = 1'b0;              // reset is cleared after 4 cycles
wire pause;

reg [15:0] resetcnt = 16'hffff;
always @(posedge mclk) begin
    resetcnt <= resetcnt == 0 ? 0 : resetcnt - 1;
     if (resetcnt == 0)
//  if (resetcnt == 0 && s0)   // primer25k, nano20k
//     if (resetcnt == 0 && ~s0)   // mega138k
        resetn <= 1'b1;
end

// rPLL for Tang Nano 20K
`ifdef PLL_R

// Clocks for Nano 20K
assign clk27 = sys_clk;
gowin_pll_hdmi pll_hdmi (
    .clkin(sys_clk),            // 27 Mhz input
    .clkout(hclk5)              // 371.25Mhz
);

CLKDIV #(.DIV_MODE(5)) div5 (
    .CLKOUT(hclk),              // 74.25Mhz
    .HCLKIN(hclk5),
    .RESETN(resetn),
    .CALIB(1'b0)
);

gowin_pll_snes pll_snes (
    .clkin(sys_clk),
    .clkout(fclk),              // 86.4
    .clkoutp(fclk_p),           // 225-degrees shifted
    .clkoutd(mclk)              // 21.6
);

`elsif VERILATOR
// Simulated clocks for verilator
reg [2:0] clk_cnt = 3'b0;       // 0 1 2 3 4 5
reg mclk_buf;                   // 0 0 0 1 1 1
assign fclk = clk_cnt[0];       // 0 1 0 1 0 1
assign mclk = mclk_buf;
always @(posedge sys_clk) begin
    clk_cnt <= clk_cnt + 3'b1; 
    if (clk_cnt == 3'd5) begin
        clk_cnt <= 0;
        mclk_buf <= 0;
    end
    if (clk_cnt == 3'd2)
        mclk_buf <= 1;
end

`else
// Mega 138K: mclk=21.5054, fclk=64.5161
// Primer 25K: mclk=21.4844, fclk=85.9375
gowin_pll_snes pll_snes (
    .clkout0(mclk),             // 21.4844
    .clkout1(fclk),
    .clkout2(fclk_p),
`ifdef USE_PLL_INIT
    .init_clk(sys_clk),
`endif
    .clkin(sys_clk)             // 50 Mhz input
);

// HDMI clocks
gowin_pll_27 pll_27 (
    .clkin(sys_clk),
`ifdef USE_PLL_INIT
    .init_clk(sys_clk),
`endif
    .clkout0(clk27)
);
gowin_pll_hdmi pll_hdmi (
    .clkin(clk27),              // 27 Mhz input
`ifdef USE_PLL_INIT
    .init_clk(sys_clk),
`endif
    .clkout0(hclk5), .clkout1(hclk)
);

// LCD clock
`ifdef LCD_DISPLAY
gowin_pll_lcd pll_lcd (
    .clkout0(lcd_clk),          // 31.2 MHz
    .init_clk(sys_clk),
    .clkin(sys_clk)
);
`endif

`endif

wire [23:0] ROM_ADDR;
wire ROM_CE_N, ROM_OE_N, ROM_WE_N, ROM_WORD;
wire [15:0] ROM_D;
wire [15:0] ROM_Q;
assign      ROM_Q = (ROM_WORD || ~ROM_ADDR[0]) ? cpu_port0 : { cpu_port0[7:0], cpu_port0[15:8] };

wire [22:0] SA1_ROM_ADDR;
wire        SA1_ROM_REQ, SA1_ROM_RDY, SA1_ROM_CE;
wire [15:0] SA1_ROM_Q;

wire [16:0] WRAM_ADDR;
wire        WRAM_CE_N;
wire        WRAM_OE_N;
wire        WRAM_RD_N;
wire        WRAM_WE_N;
`ifdef RAM_IN_FPGA
wire  [7:0] WRAM_SD_Q;                  // from block RAM
`else
wire  [7:0] WRAM_SD_Q = WRAM_ADDR[0] ? cpu_port1[15:8] : cpu_port1[7:0];
`endif
wire  [7:0] WRAM_Q;
wire  [7:0] WRAM_D;
wire        wram_rd = ~WRAM_CE_N & ~WRAM_RD_N;
wire        wram_wr = ~WRAM_CE_N & ~WRAM_WE_N;

wire [19:0] BSRAM_ADDR;
wire        BSRAM_CE_N;
wire        BSRAM_OE_N;
wire        BSRAM_WE_N;
wire        BSRAM_RD_N;
wire  [7:0] BSRAM_Q = bsram_dout;
wire  [7:0] BSRAM_D;

wire [15:0] VRAM1_ADDR;
wire        VRAM1_WE_N;
wire  [7:0] VRAM1_D, VRAM1_Q;
wire [15:0] VRAM2_ADDR;
wire        VRAM2_WE_N;
wire  [7:0] VRAM2_D, VRAM2_Q;
wire        VRAM_OE_N;

wire [15:0] ARAM_ADDR;
wire        ARAM_CE_N;
wire        ARAM_OE_N;
wire        ARAM_WE_N;
wire [15:0] aram_dout;
`ifdef RAM_IN_FPGA
wire  [7:0] ARAM_Q;                     // from block RAM
`else
wire  [7:0] ARAM_Q = ARAM_ADDR[0] ? aram_dout[15:8] : aram_dout[7:0];
`endif
wire  [7:0] ARAM_D;
wire        aram_16 = 0;

wire BLEND = 1'b0;
reg        PAL;
wire       dotclk  /*verilator public*/;
wire [14:0] rgb_out  /*verilator public*/;
wire [8:0] x_out /*verilator public*/, y_out /*verilator public*/;
wire       hblankn,vblankn;

wire [9:0] lcd_x_out /*verilator public*/, lcd_y_out /*verilator public*/;
wire lcd_de_int /*verilator public*/;
wire [23:0] lcd_data_int /*verilator public*/;

wire [15:0] audio_l /*verilator public*/, audio_r /*verilator public*/;
wire audio_ready /*verilator public*/;
wire audio_en /*XXX synthesis syn_keep=1 */;

wire snes_joy_strb;
wire snes_joy1_clk, snes_joy2_clk;
wire [1:0] snes_joy1_di, snes_joy2_di;

// OR together when both SNES and DS2 controllers are connected (right now only nano20k supports both simultaneously)
wire [11:0] joy1_btns_ds2, joy2_btns_ds2;
wire [11:0] joy1_btns_snes, joy2_btns_snes;
wire [11:0] joy1_usb, joy2_usb;
wire [11:0] hid1, hid2;

wire [5:0] ph;
reg snes_start = 1'b0;
wire pause_snes_for_frame_sync;

wire [7:0] loader_do;
wire loader_do_valid, loading, header_finished;
wire loader_rewind;            // from iosys (0x23): move loader_addr back to resend a fast ROM packet
wire [15:0] loader_rewind_len;

reg [22:0] loader_addr = 0;

reg [7:0] dbg_reg, dbg_sel; 
wire [7:0] dbg_dat_out, dbg_dat_in;
reg dbg_reg_wr = 0;
reg dbg_break = 0;

wire [7:0] rom_type;
wire [3:0] rom_size, ram_size;
wire [23:0] rom_mask, ram_mask;

wire sdram_busy;
wire refresh;
reg enable; // && ~dbg_break && ~pause;
reg loaded;

always @(posedge mclk) begin        // wait until memory initialize to start SNES
    if (~sdram_busy && ~pause_snes_for_frame_sync && loaded)
        enable <= 1;
    else 
        enable <= 0;
end

wire sysclkf_ce, sysclkr_ce;
wire overlay;

`ifdef CHIP_DSPn
parameter USE_DSPn=1;
`else
parameter USE_DSPn=0;
`endif
`ifdef CHIP_SA1
parameter USE_SA1=1;
`else
parameter USE_SA1=0;
`endif
`ifdef CHIP_GSU
parameter USE_GSU=1;
`else
parameter USE_GSU=0;
`endif

// `ifdef VERILATOR
// parameter USE_DSPn=1;
// parameter USE_GSU=1;
// `endif


// SDRAM for SNES ROM. Also WRAM, BSRAM and ARAM, unless `RAM_IN_FPGA puts them in block RAM
wire [15:0] cpu_port0;
wire [15:0] cpu_port1;
reg         cpu_port;

reg         cpu_req;
reg  [1:0]  cpu_ds;
reg [15:0]  cpu_din;
reg [22:0]  cpu_addr; 
reg         cpu_we;

wire [22:0] rom_addr = loading ? loader_addr : ROM_ADDR[22:0];
reg [22:0]  rom_addr_sd;

reg [16:0]  wram_addr_sd;
reg         wram_wr_r, wram_rd_r;

reg         bsram_req, bsram_we;
reg [19:0]  bsram_addr;
reg [7:0]   bsram_din;
wire [7:0]  bsram_dout;
wire        bsram_rd = ~BSRAM_CE_N & (~BSRAM_RD_N || rom_type[7:4] == 4'hC);
wire        bsram_wr = ~BSRAM_CE_N & ~BSRAM_WE_N;
reg         bsram_rd_r, bsram_wr_r;

wire        aram_rd = ~ARAM_CE_N & ~ARAM_OE_N;
wire        aram_wr = ~ARAM_CE_N & ~ARAM_WE_N;
reg [15:0]  aram_addr_sd;
reg         aram_rd_r, aram_wr_r;
reg         aram_req;

wire        DOT_CLK_CE;
assign      O_sdram_clk = fclk_p;

`ifndef DISABLE_SNES
main #(.USE_DSPn(USE_DSPn), .USE_GSU(USE_GSU), .USE_SA1(USE_SA1)) main (
    .MCLK(mclk), .RESET_N(resetn & ~loading), .ENABLE(enable), 
    .SYSCLKF_CE(sysclkf_ce), .SYSCLKR_CE(sysclkr_ce), .REFRESH(refresh),

    .ROM_TYPE(rom_type), .ROM_MASK(rom_mask), .RAM_MASK(ram_mask),

    .ROM_ADDR(ROM_ADDR), .ROM_D(ROM_D), .ROM_Q(ROM_Q),
    .ROM_CE_N(ROM_CE_N), .ROM_OE_N(ROM_OE_N), .ROM_WE_N(ROM_WE_N),
    .ROM_WORD(ROM_WORD),

    .SA1_ROM_ADDR(SA1_ROM_ADDR), .SA1_ROM_REQ(SA1_ROM_REQ), .SA1_ROM_RDY(SA1_ROM_RDY),
    .SA1_ROM_Q(SA1_ROM_Q), .SA1_ROM_CE(SA1_ROM_CE),

    .BSRAM_ADDR(BSRAM_ADDR), .BSRAM_D(BSRAM_D),	.BSRAM_Q(BSRAM_Q),
    .BSRAM_CE_N(BSRAM_CE_N), .BSRAM_OE_N(BSRAM_OE_N), .BSRAM_WE_N(BSRAM_WE_N),
    .BSRAM_RD_N(BSRAM_RD_N),

    .WRAM_ADDR(WRAM_ADDR), .WRAM_D(WRAM_D),	.WRAM_Q(WRAM_SD_Q),
    .WRAM_CE_N(WRAM_CE_N), .WRAM_OE_N(WRAM_OE_N), .WRAM_WE_N(WRAM_WE_N),
    .WRAM_RD_N(WRAM_RD_N),

    .VRAM1_ADDR(VRAM1_ADDR), .VRAM1_DI(VRAM1_Q), .VRAM1_DO(VRAM1_D),
    .VRAM1_WE_N(VRAM1_WE_N), .VRAM2_ADDR(VRAM2_ADDR), .VRAM2_DI(VRAM2_Q),
    .VRAM2_DO(VRAM2_D), .VRAM2_WE_N(VRAM2_WE_N), .VRAM_OE_N(VRAM_OE_N),

    .ARAM_ADDR(ARAM_ADDR), .ARAM_Q(ARAM_Q), .ARAM_D(ARAM_D), 
    .ARAM_CE_N(ARAM_CE_N), .ARAM_OE_N(ARAM_OE_N), .ARAM_WE_N(ARAM_WE_N),

    .BLEND(BLEND), .PAL(PAL), .HIGH_RES(), .FIELD(), .INTERLACE(), .DIS_SHORTLINE(),
    .DOTCLK(dotclk), .RGB_OUT(rgb_out), .HBLANKn(hblankn),
    .VBLANKn(vblankn), .X_OUT(x_out), .Y_OUT(y_out),

    .JOY1_DI(overlay?2'b11:snes_joy1_di), .JOY2_DI(overlay?2'b11:snes_joy2_di), .JOY_STRB(snes_joy_strb), 
    .JOY1_CLK(snes_joy1_clk), .JOY2_CLK(snes_joy2_clk), 

    .AUDIO_L(audio_l), .AUDIO_R(audio_r), .AUDIO_READY(audio_ready), .AUDIO_EN(audio_en),

    .JOY1_P6(), .JOY2_P6(), .JOY2_P6_in(), .DOT_CLK_CE(DOT_CLK_CE), .EXT_RTC(),
    .SPC_MODE(), .IO_ADDR(), .IO_DAT(), .IO_WR(), 

    .DBG_SEL(dbg_sel), .DBG_REG(dbg_reg), .DBG_REG_WR(dbg_reg_wr), .DBG_DAT_IN(dbg_dat_in), 
    .DBG_DAT_OUT(dbg_dat_out), .DBG_BREAK(dbg_break)
);
`endif

`ifdef RAM_IN_FPGA
// The SDRAM only holds the ROM: rom_ctl decides on mclk what it does, sdram_rom does it on fclk
wire        rom_load = loading & loader_do_valid & header_finished & loader_addr[0];
reg         rom_valid;                  // cpu_port0 is (or will be) the word at rom_addr_sd
wire        rom_read = ~loading & ~ROM_CE_N & (~rom_valid | rom_addr_sd[22:1] != rom_addr[22:1]);
always @(posedge mclk) begin
    if (~resetn | loading)
        rom_valid <= 0;
    else if (rom_read) begin
        rom_valid <= 1;
        rom_addr_sd <= rom_addr;
    end
end

wire        sd_start;
wire  [1:0] sd_op;
wire [22:1] sd_addr;
wire [15:0] sd_din, sa1_q0, sa1_q1;
rom_ctl #(.USE_SA1(USE_SA1 | USE_GSU)) rom_ctl (   // the GSU uses the SA-1's port and cache
    .mclk(mclk), .resetn(resetn), .loading(loading),
    .snes_new(rom_load | rom_read), .snes_we(rom_load), .snes_addr(rom_addr[22:1]),
    .snes_din({loader_do, loader_do_r}),
    .sa1_addr(SA1_ROM_ADDR[22:1]), .sa1_req(SA1_ROM_REQ), .sa1_rdy(SA1_ROM_RDY), .sa1_q(SA1_ROM_Q),
    .sdram_busy(sdram_busy), .start(sd_start), .start_op(sd_op), .start_addr(sd_addr),
    .start_din(sd_din), .sdram_q0(sa1_q0), .sdram_q1(sa1_q1)
);

`ifdef VERILATOR
sdram_rom_sim sdram (
`else
sdram_rom sdram (
    .SDRAM_DQ(IO_sdram_dq), .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba),
    .SDRAM_nCS(O_sdram_cs_n), .SDRAM_nWE(O_sdram_wen_n), .SDRAM_nRAS(O_sdram_ras_n),
    .SDRAM_nCAS(O_sdram_cas_n), .SDRAM_CKE(), .SDRAM_DQM(O_sdram_dqm),
    .clk(fclk),
`endif
    .mclk(mclk), .resetn(resetn), .busy(sdram_busy),
    .start(sd_start), .start_op(sd_op), .start_addr(sd_addr), .start_din(sd_din),
    .snes_q(cpu_port0), .sa1_q0(sa1_q0), .sa1_q1(sa1_q1)
);
assign cpu_port1 = 0;
`else
assign SA1_ROM_RDY = 1'b0;              // no SA-1 without RAM_IN_FPGA
assign SA1_ROM_Q = 16'd0;

// Generate SDRAM signals
always @(posedge mclk) begin
    if (~resetn) begin
    end else begin
        
        // ROM read and load
        if (loading && loader_do_valid && header_finished && loader_addr[0] 
            || ~loading && ~ROM_CE_N && rom_addr_sd != rom_addr) begin
            rom_addr_sd <= rom_addr;
            cpu_addr <= rom_addr;
            cpu_req <= ~cpu_req;
            cpu_we <= loading;
            cpu_din <= {loader_do, loader_do_r};    // write 16 bits on odd addresses
            cpu_ds <= 2'b11;
            cpu_port <= 0;
        end

        // WRAM read/write
        wram_rd_r <= wram_rd; wram_wr_r <= wram_wr;
        if ((wram_rd && WRAM_ADDR[16:1] != wram_addr_sd[16:1]) || (wram_rd & ~wram_rd_r) || (wram_wr & ~wram_wr_r)) begin
            wram_addr_sd <= WRAM_ADDR;
            cpu_req <= ~cpu_req;
            cpu_addr <= {6'b111_111, WRAM_ADDR[16:0]};  // 7E,7F:0000-FFFF, total 128KB
            cpu_we <= wram_wr;
            cpu_ds <= {WRAM_ADDR[0], ~WRAM_ADDR[0]};
            cpu_din <= {WRAM_D, WRAM_D};        
            cpu_port <= 1;
        end 

        // BSRAM read/write
        bsram_rd_r <= bsram_rd; bsram_wr_r <= bsram_wr;
        if (bsram_rd && BSRAM_ADDR != bsram_addr || (bsram_wr & ~bsram_wr_r) || (bsram_rd & ~bsram_rd_r)) begin
            bsram_addr <= BSRAM_ADDR;
            bsram_req <= ~bsram_req;
            bsram_din <= BSRAM_D;
        end

        // ARAM read/write
        aram_rd_r <= aram_rd; aram_wr_r <= aram_wr;
        if (aram_rd && aram_addr_sd != ARAM_ADDR || (aram_wr && aram_addr_sd != ARAM_ADDR) || (aram_rd & ~aram_rd_r) || (aram_wr & ~aram_wr_r)) begin
            aram_req <= ~aram_req;
            aram_addr_sd <= ARAM_ADDR;
        end
    end
end
`endif
`ifdef BSRAM_SAVE
wire [22:1] rv_addr;
wire [15:0] rv_din;
wire  [1:0] rv_ds;
wire [15:0] rv_dout;
wire        rv_req;
wire        rv_req_ack;
wire        rv_we;

wire [15:0] bsram_block_num;
wire  [7:0] bsram_write_data;
wire        bsram_start_write;
wire        bsram_write_data_valid;
wire        bsram_start_read;
wire  [7:0] bsram_read_data;
wire        bsram_read_data_valid;
wire        bsram_read_data_ack;
`else
localparam RV_IDLE_REQ0 = 3'd0;
localparam RV_WAIT0_REQ1 = 3'd1;
localparam RV_DATA0 = 3'd2;
localparam RV_WAIT1 = 3'd3;
localparam RV_DATA1 = 3'd4;
reg [2:0]   rvst;

wire        rv_valid;
reg         rv_ready;
wire [22:0] rv_addr;
wire [31:0] rv_wdata;
wire [3:0]  rv_wstrb;
reg  [15:0] rv_dout0;
wire [31:0] rv_rdata = {rv_dout, rv_dout0};
reg         rv_valid_r;
reg         rv_word;           // which word
reg         rv_req;
wire        rv_req_ack;
wire [15:0] rv_dout;
reg [1:0]   rv_ds;
reg         rv_new_req;
`endif

reg [14:0] vram1_addr_sd, vram2_addr_sd;
reg vram1_we_n_old, vram2_we_n_old;
reg vram1_req /* synthesis syn_keep=1 */; 
reg vram2_req /* synthesis syn_keep=1 */;
reg [7:0] vram1_din, vram2_din;

always @(posedge mclk) begin
    vram1_we_n_old <= VRAM1_WE_N;
    if ((~VRAM1_WE_N & vram1_we_n_old) || (VRAM1_ADDR[14:0] != vram1_addr_sd && ~VRAM_OE_N)) begin
        vram1_addr_sd <= VRAM1_ADDR[14:0];
        vram1_din <= VRAM1_D;
        vram1_req <= ~vram1_req;
    end

    vram2_we_n_old <= VRAM2_WE_N;
    if ((~VRAM2_WE_N & vram2_we_n_old) || (VRAM2_ADDR[14:0] != vram2_addr_sd && ~VRAM_OE_N)) begin
        vram2_addr_sd <= VRAM2_ADDR[14:0];
        vram2_din <= VRAM2_D;
        vram2_req <= ~vram2_req;
    end
end

`ifndef RAM_IN_FPGA
sdram_snes sdram(
    .clk(fclk), .mclk(mclk), .clkref(DOT_CLK_CE), .resetn(resetn), .busy(sdram_busy),

    // SDRAM pins
    .SDRAM_DQ(IO_sdram_dq), .SDRAM_A(O_sdram_addr), .SDRAM_BA(O_sdram_ba), 
    .SDRAM_nCS(O_sdram_cs_n), .SDRAM_nWE(O_sdram_wen_n), .SDRAM_nRAS(O_sdram_ras_n), 
    .SDRAM_nCAS(O_sdram_cas_n), .SDRAM_CKE(/*O_sdram_cke*/), .SDRAM_DQM(O_sdram_dqm), 

    // CPU accesses
    .cpu_addr(cpu_addr[22:1]), .cpu_din(cpu_din), .cpu_port(cpu_port), 
    .cpu_port0(cpu_port0), .cpu_port1(cpu_port1), .cpu_req(cpu_req), .cpu_req_ack(),
    .cpu_we(cpu_we), .cpu_ds(cpu_ds),

    // BSRAM accesses
    .bsram_addr(bsram_addr), .bsram_dout(bsram_dout), .bsram_din(bsram_din),
    .bsram_req(bsram_req), .bsram_req_ack(), .bsram_we(bsram_wr),

    // ARAM accesses
    .aram_16(aram_16), .aram_addr(ARAM_ADDR), .aram_din({ARAM_D, ARAM_D}), 
    .aram_dout(aram_dout), .aram_req(aram_req), .aram_req_ack(), .aram_we(aram_wr),

`ifdef SDRAM_3CH
    // VRAM accesses
    .vram1_addr(vram1_addr_sd), .vram1_req(vram1_req), .vram1_ack(), 
    .vram1_we(~vram1_we_n_old), .vram1_din(vram1_din), .vram1_dout(VRAM1_Q), 
    .vram2_addr(vram2_addr_sd), .vram2_req(vram2_req), .vram2_ack(),
    .vram2_we(~vram2_we_n_old),  .vram2_din(vram2_din), .vram2_dout(VRAM2_Q),
`endif

`ifdef MCU_BL616
`ifdef BSRAM_SAVE
    .rv_addr(rv_addr), .rv_din(rv_din), 
    .rv_ds(rv_ds), .rv_dout(rv_dout), .rv_req(rv_req), .rv_req_ack(rv_req_ack), .rv_we(rv_we)
`else
    .rv_addr(), .rv_din(), 
    .rv_ds(), .rv_dout(), .rv_req(), .rv_req_ack(), .rv_we()
`endif
`else
    // IOSys risc-v softcore
    .rv_addr({rv_addr[22:2], rv_word}), .rv_din(rv_word ? rv_wdata[31:16] : rv_wdata[15:0]), 
    .rv_ds(rv_ds), .rv_dout(rv_dout), .rv_req(rv_req), .rv_req_ack(rv_req_ack), .rv_we(rv_wstrb != 0)
`endif
);
`endif

`ifndef SDRAM_3CH
// FPGA block RAM for SNES VRAM 
// Address goes straight to the RAM (no vram*_addr_sd stage) so a read takes
// one mclk, which Mode 7's two dependent reads per dot need. See vram.v.
// Writes last as long as WE_N is low, so the last value counts: a DMA from the SA-1's
// BW-RAM has its data ready only a few mclk into the write.
vram vram(
    .clk(mclk), 
    .vram1_addr(VRAM1_ADDR[14:0]), .vram1_we(~VRAM1_WE_N),
    .vram1_din(VRAM1_D), .vram1_dout(VRAM1_Q), 
    .vram2_addr(VRAM2_ADDR[14:0]), .vram2_we(~VRAM2_WE_N),
    .vram2_din(VRAM2_D), .vram2_dout(VRAM2_Q)
);
`endif

`ifdef RAM_IN_FPGA
// WRAM, ARAM and cartridge RAM in block RAM, with the addresses straight from the SNES.
// Saves use the second port of the cartridge RAM.
bram_sp #(.AW(17)) wram (
    .clk(mclk), .addr(WRAM_ADDR), .we(wram_wr), .din(WRAM_D), .dout(WRAM_SD_Q)
);
bram_sp #(.AW(16)) aram (
    .clk(mclk), .addr(ARAM_ADDR), .we(aram_wr), .din(ARAM_D), .dout(ARAM_Q)
);
cart_ram cart_ram (
    .clk(mclk), .resetn(resetn),
    .addr(BSRAM_ADDR[16:0]), .we(bsram_wr), .din(BSRAM_D), .dout(bsram_dout),
`ifdef BSRAM_SAVE
    .rv_addr(rv_addr[19:1]), .rv_din(rv_din), .rv_ds(rv_ds), .rv_dout(rv_dout),
    .rv_req(rv_req), .rv_req_ack(rv_req_ack), .rv_we(rv_we)
`else
    .rv_addr(19'd0), .rv_din(16'd0), .rv_ds(2'b00), .rv_dout(),
    .rv_req(1'b0), .rv_req_ack(), .rv_we(1'b0)
`endif
);
`endif

// Parse 64-byte rom header into rom_type and etc
smc_parser smc (
    .clk(mclk), .resetn(resetn & ~(loading & ~loading_r)),
    .rom_d(loader_do), .rom_strb(loader_do_valid), 
    .rom_type(rom_type), .rom_mask(rom_mask), .ram_mask(ram_mask),
    .rom_size(rom_size), .ram_size(ram_size),
    .header_finished(header_finished)
);

reg [7:0] loader_do_r;
reg loading_r;
always @(posedge mclk) begin
    if (~resetn) begin
        loading_r <= 0;
        loaded <= 0;
    end else begin
        loading_r <= loading;
        if (loader_do_valid && header_finished) begin
            loader_addr <= loader_addr + 23'd1; 
            loader_do_r <= loader_do;
        end
        // Resend of a fast ROM packet: the firmware rewinds by the (even) packet length,
        // only between packets, so this never coincides with a byte strobe.
        if (loading && loader_rewind)
            loader_addr <= loader_addr - {7'd0, loader_rewind_len};
        if (loading & ~loading_r) begin
            loader_addr <= 0;
            loaded <= 0;
        end
        if (~loading & loading_r)
            loaded <= 1;
    end
end

`ifndef VERILATOR

// Controller input
`ifdef CONTROLLER_SNES
controller_snes joy1_snes (
    .clk(mclk), .resetn(resetn), .buttons(joy1_btns_snes),
    .joy_strb(joy1_strb), .joy_clk(joy1_clk), .joy_data(joy1_data)
);
controller_snes joy2_snes (
    .clk(mclk), .resetn(resetn), .buttons(joy2_btns_snes),
    .joy_strb(joy2_strb), .joy_clk(joy2_clk), .joy_data(joy2_data)
);
`else
assign joy1_btns_snes = 12'h0;
assign joy2_btns_snes = 12'h0;
`endif

`ifdef CONTROLLER_DS2
controller_ds2 joy1_ds2 (
    .clk(mclk), .snes_buttons(joy1_btns_ds2),
    .ds_clk(ds_clk), .ds_miso(ds_miso), .ds_mosi(ds_mosi), .ds_cs(ds_cs) 
);
controller_ds2 joy2_ds2 (
   .clk(mclk), .snes_buttons(joy2_btns_ds2),
   .ds_clk(ds_clk2), .ds_miso(ds_miso2), .ds_mosi(ds_mosi2), .ds_cs(ds_cs2) 
);
`else
assign joy1_btns_ds2 = 12'h0;
assign joy2_btns_ds2 = 12'h0;
`endif

`ifdef USB1
`ifdef USB_FULL_SPEED
wire clk60;
    wire pll_lock_60;
    reg [1:0] usb_reset_sync;
    wire usb_reset;
    
    pll_60 pll60(.init_clk(sys_clk), .clkin(sys_clk), .clkout0(clk60), .lock(pll_lock_60));

    always @(posedge clk60 or negedge pll_lock_60) begin
        if(!pll_lock_60) begin
            usb_reset_sync <= 2'b11;
        end else begin
            usb_reset_sync <= {usb_reset_sync[0], 1'b0};
        end
    end

    assign usb_reset = usb_reset_sync[1];

    wire usb_conerr;
    wire [1:0] usb_type;
    wire usb1_oe;
    wire usb1_dm_o, usb1_dp_o;
    wire [9:0] usb1_rom_addr;
    wire [3:0] usb1_rom_dout;
    wire usb1_rom_en;
    wire game1_l, game1_r, game1_u, game1_d, game1_a, game1_b, game1_x, game1_y, game1_sel, game1_sta;
    wire [3:0] game1_extra; // {L2, L1, R2, R1}

    assign usb1_dn = usb1_oe ? usb1_dm_o : 1'bz;
    assign usb1_dp = usb1_oe ? usb1_dp_o : 1'bz;

    usb_hid_host #(.FULL_SPEED(1)) usb_hid_host (
        .clk(clk60), .reset(usb_reset), .cs(1'b1),
        .usb_dm_i(usb1_dn), .usb_dp_i(usb1_dp),
        .usb_dm_o(usb1_dm_o), .usb_dp_o(usb1_dp_o), .usb_oe(usb1_oe),
        .typ(usb_type), .full_report(),
        .connerr(usb_conerr), .busy(),
        .key_modifiers(),
        .key_0(), .key_1(), .key_2(),
        .key_3(), .key_4(), .key_5(),
        .mouse_btn(), .mouse_dx(), .mouse_dy(),
        .game_l(game1_l), .game_r(game1_r), .game_u(game1_u), .game_d(game1_d),
        .game_a(game1_a), .game_b(game1_b), .game_x(game1_x), .game_y(game1_y),
        .game_sel(game1_sel), .game_sta(game1_sta), .game_extra(game1_extra),
        .dbg_hid_report(), .dbg_hid_regs(),
        .rom_addr(usb1_rom_addr), .rom_dout(usb1_rom_dout), .rom_en(usb1_rom_en)
    );

    usb_hid_host_rom usb_rom_1 (
        .clk(clk60), .addr(usb1_rom_addr), .dout(usb1_rom_dout), .en(usb1_rom_en)
    );
    // Rb Lb X A R L D U Sel Sta Y B
    assign joy1_usb = {game1_extra[0], game1_extra[2], game1_x, game1_a, game1_r, game1_l, game1_d, game1_u, game1_sta, game1_sel, game1_y, game1_b};

`else
    wire clk12;
    wire pll_lock_12;
    wire usb_conerr;
    wire [1:0] usb_type;
    pll_12 pll12(.clkin(sys_clk), .clkout0(clk12), .lock(pll_lock_12));
    usb_hid_host usb_hid_host (
        .usbclk(clk12), .usbrst_n(pll_lock_12),
        .usb_dm(usb1_dn), .usb_dp(usb1_dp),
        .typ(usb_type), .conerr(usb_conerr),
        .game_snes(joy1_usb)
    );
`endif
`else
assign joy1_usb = 12'h0;
`endif

`ifdef USB2
`ifdef USB_FULL_SPEED

    wire usb_conerr2;
    wire [1:0] usb_type2;
    wire usb2_oe;
    wire usb2_dm_o, usb2_dp_o;
    wire [9:0] usb2_rom_addr;
    wire [3:0] usb2_rom_dout;
    wire usb2_rom_en;
    wire game2_l, game2_r, game2_u, game2_d, game2_a, game2_b, game2_x, game2_y, game2_sel, game2_sta;
    wire [3:0] game2_extra; // {L2, L1, R2, R1}

    assign usb2_dn = usb2_oe ? usb2_dm_o : 1'bz;
    assign usb2_dp = usb2_oe ? usb2_dp_o : 1'bz;

    usb_hid_host #(.FULL_SPEED(1)) usb_hid_host2 (
        .clk(clk60), .reset(usb_reset), .cs(1'b1),
        .usb_dm_i(usb2_dn), .usb_dp_i(usb2_dp),
        .usb_dm_o(usb2_dm_o), .usb_dp_o(usb2_dp_o), .usb_oe(usb2_oe),
        .typ(usb_type2), .full_report(),
        .connerr(usb_conerr2), .busy(),
        .key_modifiers(),
        .key_0(), .key_1(), .key_2(),
        .key_3(), .key_4(), .key_5(),
        .mouse_btn(), .mouse_dx(), .mouse_dy(),
        .game_l(game2_l), .game_r(game2_r), .game_u(game2_u), .game_d(game2_d),
        .game_a(game2_a), .game_b(game2_b), .game_x(game2_x), .game_y(game2_y),
        .game_sel(game2_sel), .game_sta(game2_sta), .game_extra(game2_extra),
        .dbg_hid_report(), .dbg_hid_regs(),
        .rom_addr(usb2_rom_addr), .rom_dout(usb2_rom_dout), .rom_en(usb2_rom_en)
    );

    usb_hid_host_rom usb_rom_2 (
        .clk(clk60), .addr(usb2_rom_addr), .dout(usb2_rom_dout), .en(usb2_rom_en)
    );
    // Rb Lb X A R L D U Sel Sta Y B
    assign joy2_usb = {game2_extra[0], game2_extra[2], game2_x, game2_a, game2_r, game2_l, game2_d, game2_u, game2_sta, game2_sel, game2_y, game2_b};
`else
    wire usb_conerr2;
    wire [1:0] usb_type2;   
    usb_hid_host usb_hid_host2 (
        .usbclk(clk12), .usbrst_n(pll_lock_12),
        .usb_dm(usb2_dn), .usb_dp(usb2_dp),
        .game_snes(joy2_usb), .typ(usb_type2), .conerr(usb_conerr2)
    );
`endif
`ifndef FASTROM_DEBUG_PINS
assign led = ~{joy2_usb[1:0], usb_type2, usb_conerr2, usb_type, usb_conerr};
`endif
`else
assign joy2_usb = 12'h0;
`endif

// output button presses to SNES
controller_adapter joy1_adapter (
    .clk(mclk), .snes_joy_strb(snes_joy_strb), 
    .snes_buttons(joy1_btns_ds2 | joy1_btns_snes | hid1 | joy1_usb), .snes_joy_clk(snes_joy1_clk), .snes_joy_di(snes_joy1_di[0])
);
controller_adapter joy2_adapter (
    .clk(mclk), .snes_joy_strb(snes_joy_strb), 
    .snes_buttons(joy2_btns_ds2 | joy2_btns_snes | hid2 | joy2_usb), .snes_joy_clk(snes_joy2_clk), .snes_joy_di(snes_joy2_di[0])
);
assign snes_joy1_di[1] = 0;  // P3
assign snes_joy2_di[1] = 0;  // P4

wire [14:0] overlay_color;
wire [7:0] overlay_x;
wire [7:0] overlay_y;

wire [14:0] lcd_overlay_color;
wire [7:0] lcd_overlay_x;
wire [7:0] lcd_overlay_y;

wire       toast;               // from iosys (0x24): this line is in the toast band (hclk)
wire       lcd_toast;           // same for the LCD (lcd_clk)
wire [1:0] toast_bg;            // toast background mode (hclk)
wire [1:0] lcd_toast_bg;        // same (lcd_clk)

wire [7:0] dbg_dat_out_loader;
`ifdef EXTERNAL_AUDIO
wire audio_clock_hdmi;
wire [31:0] audio_sample_hdmi;
`endif
snes2hdmi s2h(
    .clk(mclk), .resetn(resetn), .snes_refresh(refresh),
    .pause_snes_for_frame_sync(pause_snes_for_frame_sync),
    .dotclk(dotclk), .hblank(~hblankn),.vblank(~vblankn),.rgb5(rgb_out),
    .xs(x_out), .ys(y_out), 
    .overlay(overlay), .overlay_x(overlay_x), .overlay_y(overlay_y),
    .overlay_color(overlay_color), .toast(toast), .toast_bg(toast_bg),
    .audio_l(audio_l), .audio_r(audio_r), .audio_ready(audio_ready), .audio_en(audio_en),
    .clk_pixel(hclk),.clk_5x_pixel(hclk5),.locked(1'b1),
    .tmds_clk_n(tmds_clk_n), .tmds_clk_p(tmds_clk_p),
    .tmds_d_n(tmds_d_n), .tmds_d_p(tmds_d_p)

`ifdef EXTERNAL_AUDIO
,   .audio_clk_o(audio_clock_hdmi), .audio_sample_o(audio_sample_hdmi)
`endif
);

// JTAG i/o
wire oscclk; // Internal (210 MHz) oscillator, divided by 10 to 2.1 MHz

wire jtagsel_n_en_req; // MCLK domain
wire jtagsel_n_dis_req; // MCLK domain

wire jtagsel_n_en_req_cdc; // oscclk domain
wire jtagsel_n_dis_req_cdc; // oscclk domain

wire jtagsel_n /*synthesis syn_keep=1*/; // oscclk domain
wire jtagsel_n_status; // MCLK domain
wire [6:0] fastrom_dbg_pins;

`ifdef FASTROM_HW

OSC
#(
    .FREQ_DIV(100) // 210 MHz / 100 = 2.1 MHz
)
internal_osc
(
    .OSCOUT(oscclk)
);

cdc_pulse jtagsel_en_cdc
(
    .rstn_i(resetn),
    .clk_src_i(mclk),
    .clk_dest_i(oscclk),
    .pulse_src_i(jtagsel_n_en_req),
    .pulse_dest_o(jtagsel_n_en_req_cdc)
);

cdc_pulse jtagsel_dis_cdc
(
    .rstn_i(resetn),
    .clk_src_i(mclk),
    .clk_dest_i(oscclk),
    .pulse_src_i(jtagsel_n_dis_req),
    .pulse_dest_o(jtagsel_n_dis_req_cdc)
);

jtagsel_timeout
#(.TIMEOUT_MS(500))
u_jtagsel_timeout
(
    .internal_osc_clk(oscclk),
    .resetn(resetn),
    .jtagsel_n_en_req(jtagsel_n_en_req_cdc),
    .jtagsel_n_dis_req(jtagsel_n_dis_req_cdc),
    .jtagsel_n(jtagsel_n)
);

cdc_dualff jtagsel_status_cdc
(
    .rstn_i(resetn),
    .sig_src_i(jtagsel_n),
    .clk_dest_i(mclk),
    .sig_dest_o(jtagsel_n_status)
);
`else
// FASTROM_HW not defined (bisect build): no internal oscillator, no jtagsel control, JTAG pins stay JTAG.
// Also use src/boards/console_nofastrom.cst and turn off "Use JTAG as regular IO".
assign jtagsel_n = 1'b1;
assign jtagsel_n_status = 1'b0;
wire JTAG_TCK = 1'b0, JTAG_TMS = 1'b0, JTAG_TDI = 1'b0;
wire JTAG_TDO;
`endif

iosys_bl616 #(.CORE_ID(2), .FREQ(21_484_000)) iosys (
    .clk(mclk), .hclk(hclk), .resetn(resetn),
    .overlay(overlay), .overlay_x(overlay_x), .overlay_y(overlay_y),
    .overlay_color(overlay_color), .toast(toast), .toast_bg(toast_bg),
    .joy1(joy1_btns_ds2 | joy1_btns_snes | joy1_usb), .joy2(joy2_btns_ds2 | joy2_btns_snes | joy2_usb), .hid1(hid1), .hid2(hid2),
    .uart_tx(UART_TXD), .uart_rx(UART_RXD),
    .rom_loading(loading), .rom_do(loader_do), .rom_do_valid(loader_do_valid),
    .rom_rewind(loader_rewind), .rom_rewind_len(loader_rewind_len),
    .jtag_tms(JTAG_TMS),
    .jtag_tck(JTAG_TCK),
    .jtag_tdi(JTAG_TDI),
    .jtag_tdo(JTAG_TDO),
    .jtagsel_n_en_req(jtagsel_n_en_req),
    .jtagsel_n_dis_req(jtagsel_n_dis_req),
    .jtagsel_n_status(jtagsel_n_status),
    .fastrom_dbg_pins(fastrom_dbg_pins)


`ifdef LCD_DISPLAY
,   .lcd_clk(lcd_clk),
    .lcd_overlay(lcd_overlay),
    .lcd_overlay_x(lcd_overlay_x),
    .lcd_overlay_y(lcd_overlay_y),
    .lcd_overlay_color(lcd_overlay_color),
    .lcd_toast(lcd_toast),
    .lcd_toast_bg(lcd_toast_bg)
`endif

`ifdef BSRAM_SAVE
,   .ram_size(ram_size),
    .bsram_block_num(bsram_block_num),
    .bsram_write_data(bsram_write_data),
    .bsram_start_write(bsram_start_write),
    .bsram_write_data_valid(bsram_write_data_valid),
    .bsram_start_read(bsram_start_read),
    .bsram_read_data(bsram_read_data),
    .bsram_read_data_valid(bsram_read_data_valid),
    .bsram_read_data_ack(bsram_read_data_ack),
    .bsram_mon_wr(bsram_wr),
    .bsram_mon_addr(BSRAM_ADDR)
`endif
);

`ifdef FASTROM_DEBUG_PINS
// Fast ROM debug on the PMOD0 header instead of the LEDs (bit meanings in iosys_bl616.v):
//   led[0] PMOD0_IO7  sample toggle (one per TCK edge)     led[4] PMOD0_IO3  fastrom_reset pulse
//   led[1] PMOD0_IO6  start byte found                     led[5] PMOD0_IO2  fastrom_state == RECV
//   led[2] PMOD0_IO5  FIFO write toggle                    led[6] PMOD0_IO1  rom_do_valid toggle
//   led[3] PMOD0_IO4  FIFO overflowed                      led[7] PMOD0_IO0  cpu_req (toggles per SDRAM request)
assign led = {cpu_req, fastrom_dbg_pins};
`endif

`ifdef LCD_DISPLAY

snes2lcd lcd(
    .CLK(mclk), // snes clock, ~21.5 MHz
    .RESETN(resetn),
    .DOTCLK(dotclk), // roughly CLK / 4
    .HDE(hblankn),
    .VDE(vblankn),
    .RGB5(rgb_out),
    .XS(x_out), // {OUT_X[7:0], DOTCLK}
    .YS(y_out), // {FIELD, OUT_Y[7:0]}
    .LCD_PIXELCLK(lcd_clk), // 800x480 lcd pixel clock, 31.2 MHz
    .LCD_VSYNC(lcd_vsync),
    .LCD_HSYNC(lcd_hsync),
    .LCD_DE(lcd_de),
    .LCD_DATA({lcd_red, lcd_green, lcd_blue}),
    .OVERLAY(lcd_overlay),
    .OVERLAY_X(lcd_overlay_x),
    .OVERLAY_Y(lcd_overlay_y),
    .OVERLAY_COLOR(lcd_overlay_color),
    .TOAST(lcd_toast),
    .TOAST_BG(lcd_toast_bg)
);
    
`endif


`ifdef BSRAM_SAVE
bsram_interface u_bsram(
.   CLK(mclk),
.   RESETN(resetn),
.   START_READ(bsram_start_read),
.   BSRAM_BLOCK_NUM(bsram_block_num),
.   DATA_OUT(bsram_read_data),
.   DATA_OUT_READY(bsram_read_data_valid),
.   DATA_OUT_ACK(bsram_read_data_ack),
.   START_WRITE(bsram_start_write),
.   DATA_IN(bsram_write_data),
.   DATA_IN_READY(bsram_write_data_valid),
.   RV_ADDR(rv_addr),
.   RV_DIN(rv_din),
.   RV_DS(rv_ds),
.   RV_DOUT(rv_dout),
.   RV_REQ(rv_req),
.   RV_REQ_ACK(rv_req_ack),
.   RV_WE(rv_we)
);
`endif

`else       // VERILATOR

// Joypad 1 driven from sim_main.cpp (R L X A RT LT DN UP START SELECT Y B).
// The real controller adapters are in the `ifndef VERILATOR part above.
reg [11:0] sim_joy1 /*verilator public_flat_rw*/ = 12'h0;   // written from C++
controller_adapter joy1_adapter (
    .clk(mclk), .snes_joy_strb(snes_joy_strb), 
    .snes_buttons({4'b0, sim_joy1}), .snes_joy_clk(snes_joy1_clk), .snes_joy_di(snes_joy1_di[0])
);
assign snes_joy1_di[1] = 0;
assign snes_joy2_di = 2'b11;    // no controller 2
assign overlay = 1'b0;          // no OSD in the sim (iosys drives it on hardware)

assign loader_rewind = 1'b0;
assign loader_rewind_len = 16'd0;

// test loader with embedded rom
test_loader test_loader (
    .clk(mclk), .resetn(resetn),
    .dout(loader_do), .dout_valid(loader_do_valid),
    .loading(loading), .fail()
);

// test audio sink: FIFO-like rate limiting to sound sample generation
reg [3:0] sample_counter = 0;
always @(posedge mclk) begin
    if (audio_ready)
        sample_counter <= 0;
    else
        sample_counter <= sample_counter == 15 ? 15 : sample_counter + 1;
end
assign audio_en = sample_counter == 15;


// test video sync by turning on pause_snes_for_frame_sync periodically
reg test_halt_snes, test_sync_done;
reg [3:0] test_halt_cnt = 0;
assign pause_snes_for_frame_sync = test_halt_snes;

always @(posedge mclk) begin    // halt SNES during snes dram refresh on line 2
    if (~resetn) begin
        test_halt_cnt <= 0;
        test_halt_snes <= 0;
        test_sync_done <= 0;
    end else begin
        if (~test_sync_done) begin
            if (~test_halt_snes) begin
                if (y_out[7:0] == 2 && refresh) begin
                    test_halt_snes <= 1;
                    test_halt_cnt <= 4'd12;        // halt snes for 13 cycles
                end
            end else begin
                if (test_halt_cnt != 0) begin
                    test_halt_cnt <= test_halt_cnt - 4'd1;
                end else begin
                    test_halt_snes <= 0;
                    test_sync_done <= 1;
                end                            
            end
        end else if (y_out[7:0] == 8'd200)
            test_sync_done <= 0;
    end
end

// The LCD model is out of date with snes2lcd.v (no LCD_X_OUT/LCD_Y_OUT any
// more), so it is only built when LCD_DISPLAY is defined for the sim.
`ifdef LCD_DISPLAY
snes2lcd lcd(
    .CLK(mclk), // snes clock, ~21.5 MHz
    .RESETN(resetn),
    .DOTCLK(dotclk), // roughly CLK / 4
    .HDE(hblankn),
    .VDE(vblankn),
    .RGB5(rgb_out),
    .XS(x_out), // {OUT_X[7:0], DOTCLK}
    .YS(y_out), // {FIELD, OUT_Y[7:0]}
    .LCD_PIXELCLK(lcd_clk), // 800x480 lcd pixel clock, ~31.2 MHz
    .LCD_VSYNC(lcd_vsync),
    .LCD_HSYNC(lcd_hsync),
    .LCD_DE(lcd_de_int),
    .LCD_DATA(lcd_data_int),
    .LCD_X_OUT(lcd_x_out),
    .LCD_Y_OUT(lcd_y_out)
);

assign lcd_de = lcd_de_int;
assign lcd_data = lcd_data_int;
`endif  // LCD_DISPLAY

`endif

`ifndef VERILATOR

reg [19:0] timer;           // 21 times per second

// status display on LED

reg [9:0] status;
//assign led = s0 == 1'b0 ? ~status[9:5] : ~status[4:0];        // s0==0 when pressed, for mega138k
// assign led = UART_TXD;
//assign led = joy1_btns[1:0];        // Y and B

always @(posedge mclk) begin
    if (loading && ~loading_r)
        status <= 0;
    if (loaded) begin
        case (rom_addr)
        23'h00_000A: status[1] <= 1;
        23'h00_00A1: status[2] <= 1;        // Clear_WRAM
        23'h00_0645: status[3] <= 1;        // Main
        23'h00_0111: status[4] <= 1;        // DMA_Palette
        
        23'h00_06AB: status[5] <= 1;        // Draw_Map
        23'h00_072A: status[6] <= 1;        // Init_Music
        23'h00_075F: status[7] <= 1;        // Infinite_loop
        23'h00_0787: status[8] <= 1;        // left button
        default: ;
        endcase
    end
end

`endif

`ifdef EXTERNAL_AUDIO
audio_i2s u_audio(
    .HDMICLK(hclk),
    .AUDIOCLK(audio_clock_hdmi),
    .RESETN(resetn),
    .LEFT_SAMPLE_IN(audio_sample_hdmi[31:16]),
    .RIGHT_SAMPLE_IN(audio_sample_hdmi[15:0]),
    .PA_EN(i2s_en),
    .I2S_BCLK(i2s_bclk),
    .I2S_LRCLK(i2s_lrclk),
    .I2S_DOUT(i2s_dout)
);

`endif

endmodule
