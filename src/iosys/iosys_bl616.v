// IOSys_bl616 - BL616-based IO system
// 
// This manages UART connection to the companion bl616 MCU, accepts ROM loading and other requests,
// and display the text overlay when needed.
// 
// Author: nand2mario, 2/2025

`define MCU_BL616

module iosys_bl616 #(
    parameter FREQ=21_477_000,
    parameter [14:0] COLOR_LOGO=15'b00000_10101_00000,
    parameter [15:0] CORE_ID=1,     // 1: nestang, 2: snestang
    parameter [7:0] LOADING_STATE=0
)
(
    input clk,                      // main logic clock
    // input clk50,                    // 50mhz clock for UART
    input hclk,                     // hdmi clock
    input resetn,

    // OSD display interface
    output overlay,
    input [7:0] overlay_x,          // 0-255
    input [7:0] overlay_y,          // 0-223
    output [14:0] overlay_color,    // BGR5
    output toast,                   // hclk: current line (overlay_y) is in the toast band
    output [1:0] toast_bg,          // hclk: toast background mode (see command 0x24)
    // OSD clone for LCD output
    input lcd_clk,
    output lcd_overlay,
    input [7:0] lcd_overlay_x,          // 0-255
    input [7:0] lcd_overlay_y,          // 0-223
    output [14:0] lcd_overlay_color,    // BGR5
    output lcd_toast,                   // lcd_clk: current line (lcd_overlay_y) is in the toast band
    output [1:0] lcd_toast_bg,          // lcd_clk: toast background mode
    input [11:0] joy1,              // DS2/SNES joystick 1: (R L X A RT LT DN UP START SELECT Y B)
    input [11:0] joy2,              // DS2/SNES joystick 2
    output reg [15:0] hid1,         // USB HID joystick 1
    output reg [15:0] hid2,         // USB HID joystick 2

    // ROM loading interface
    output [7:0] rom_loading,   // 0-to-1 loading starts, 1-to-0 loading is finished
    output reg [7:0] rom_do,        // first 64 bytes are snes header + 32 bytes after snes header 
    output reg rom_do_valid,        // strobe for rom_do
    output reg rom_rewind,          // 1-clk pulse: move the ROM load address back by rom_rewind_len bytes
    output reg [15:0] rom_rewind_len,

    // PCXT management interface
    output reg [15:0] mgmt_address,
    output reg        mgmt_read,
    input      [15:0] mgmt_readdata,
    output reg        mgmt_write,
    output reg [15:0] mgmt_writedata,
    input      [1:0]  fdd_request,      // [1]: write, [0]: read
`ifdef BSRAM_SAVE
    // BSRAM load/store interface
    input       [3:0] ram_size, // exponential, ram = 2^(ram_size) * 1kB
                                // from the snes developer manual:
                                // Stored in ROM header at offset 0xFFD8 (or 0x7FD8)
                                // 0x00 -> no ram
                                // 0x01 -> 16k bit =    2k Byte
                                // 0x03 -> 64k bit =    8k Byte
                                // 0x05 -> 256k bit =   32k Byte
                                // 0x06 -> 512k bit =   64k Byte (unusual size)
                                // 0x07 -> 1M bit =     128k Byte (unusual size)
    output     [15:0] bsram_block_num,
    output reg  [7:0] bsram_write_data,
    output reg        bsram_start_write,
    output reg        bsram_write_data_valid,
    // input             bsram_write_data_ack, // unused, assume every valid cycle is acknowledged
    output reg        bsram_start_read,
    input       [7:0] bsram_read_data,
    input             bsram_read_data_valid,
    output reg        bsram_read_data_ack,
    // BSRAM monitor
    input             bsram_mon_wr, // true when cpu writes to bsram
    input      [19:0] bsram_mon_addr, // byte address of that write
`endif
    // Keyboard interface
    output reg [7:0] kbd_data,
    output reg       kbd_data_valid,
    
    output reg [31:0] core_config,

    // UART interface
    input  uart_rx,
    output uart_tx,

    // JTAG io takeover
        // JTAG interface
    input  jtag_tms,
    input  jtag_tck,
    input  jtag_tdi,
    output jtag_tdo,
    output reg jtagsel_n_en_req,
    output reg jtagsel_n_dis_req,
    input  jtagsel_n_status,

    // Fast ROM debug outputs for a logic analyzer (see "Fast ROM debug" below)
    output [6:0] fastrom_dbg_pins
);

localparam integer STR_LEN = 73; // number of characters in the config string
localparam [8*STR_LEN-1:0] CONF_STR = "Tangcores;-;O12,OSD key,Right+Select,Select+Start,Select+RB;-;V,v20240101";

// Remove SPI parameters and add UART parameters
localparam CLK_FREQ = FREQ;
localparam BAUD_RATE = 2_000_000;

reg overlay_reg = 1;
assign overlay = overlay_reg;

assign lcd_overlay = overlay_reg;

// Toast: a band of text rows shown over the running game for a limited time, without
// taking the joypads like the full overlay does (see command 0x24).
// toast_cfg_* (mclk) are only read by the toast_xd_* registers in the video clock domains,
// and the SDC declares those paths false. toast_cfg_on goes through a 2-FF synchronizer; the
// row and background registers are written before toast_cfg_on rises and then stay stable.
localparam [20:0] TOAST_TICK = FREQ / 16;           // duration unit: 1/16 s
reg  [4:0] toast_cfg_first = 0, toast_cfg_last = 0; // text rows 0-27
reg  [1:0] toast_cfg_bg = 0;
reg        toast_cfg_on = 0;
reg  [7:0] toast_dur;                               // from the command
reg        toast_start, toast_cancel;               // pulses from the command parser
reg  [7:0] toast_left;
reg [20:0] toast_prescale;

always @(posedge clk) begin
    if (!resetn || toast_cancel) begin
        toast_cfg_on <= 0;
        toast_left <= 0;
    end else if (toast_start) begin
        toast_cfg_on <= toast_dur != 0;
        toast_left <= toast_dur;
        toast_prescale <= 0;
    end else if (toast_cfg_on) begin
        toast_prescale <= toast_prescale + 1'd1;
        if (toast_prescale == TOAST_TICK - 1) begin
            toast_prescale <= 0;
            toast_left <= toast_left - 1'd1;
            if (toast_left == 8'd1) toast_cfg_on <= 0;
        end
    end
end

// Per-line band in each video domain. y only changes between lines, so one register stage
// (one pixel of delay) is harmless.
reg [1:0] toast_xd_h_on = 0, toast_xd_l_on = 0;      // synchronizers
reg       toast_xd_h = 0, toast_xd_l = 0;
reg [1:0] toast_xd_h_bg = 0, toast_xd_l_bg = 0;
always @(posedge hclk) begin
    toast_xd_h_on <= {toast_xd_h_on[0], toast_cfg_on};
    toast_xd_h <= toast_xd_h_on[1] && overlay_y[7:3] >= toast_cfg_first && overlay_y[7:3] <= toast_cfg_last;
    toast_xd_h_bg <= toast_cfg_bg;
end
always @(posedge lcd_clk) begin
    toast_xd_l_on <= {toast_xd_l_on[0], toast_cfg_on};
    toast_xd_l <= toast_xd_l_on[1] && lcd_overlay_y[7:3] >= toast_cfg_first && lcd_overlay_y[7:3] <= toast_cfg_last;
    toast_xd_l_bg <= toast_cfg_bg;
end
assign toast = toast_xd_h;
assign toast_bg = toast_xd_h_bg;
assign lcd_toast = toast_xd_l;
assign lcd_toast_bg = toast_xd_l_bg;

reg [7:0] rom_loading_reg = LOADING_STATE;
assign rom_loading = rom_loading_reg;

// UART receiver signals
wire [7:0] rx_data;
wire rx_valid;

// UART transmitter signals
reg [7:0] tx_data;
reg tx_valid;
wire tx_ready;

// JTAG signals
reg fastrom_reset = 0;
wire inner_jtag_tdo;
wire [7:0] jtag_data_out;
wire jtag_data_strobe;

wire jtag_fifo_empty;
wire jtag_fifo_full;
wire jtag_dbg_take;
wire jtag_dbg_aligned;
wire [7:0] jtag_fifo_data;
reg jtag_fifo_pop = 0;
reg [15:0] fastrom_len = 0;
reg [15:0] fastrom_rx_bytes = 0;

// Fast ROM debug snapshot, returned by command 0x22 (layout at "Fast ROM debug" below)
localparam integer FDBG_BYTES = 25;
wire [8*FDBG_BYTES-1:0] fdbg_now;
reg  [8*FDBG_BYTES-1:0] fdbg_snap;

// synchronize uart_rx to clk
reg uart_rx_r = 1, uart_rx_rr = 1;
always @(posedge clk) begin
    uart_rx_r <= uart_rx;
    uart_rx_rr <= uart_rx_r;
end

// Instantiate UART modules
async_receiver #(
    .ClkFrequency(CLK_FREQ),
    .Baud(BAUD_RATE)
) uart_receiver (
    .clk(clk),
    .RxD(uart_rx_rr),
    .RxD_data(rx_data),
    .RxD_data_ready(rx_valid)
);

async_transmitter #(
    .ClkFrequency(CLK_FREQ),
    .Baud(BAUD_RATE)
) uart_transmitter (
    .clk(clk),
    .TxD(uart_tx),
    .TxD_data(tx_data),
    .TxD_start(tx_valid),
    .TxD_busy(tx_busy)
);
assign tx_ready = ~tx_busy;

// Command processing state machine
localparam RECV_IDLE         = 7'b0000001; // waiting for command
localparam RECV_LEN1         = 7'b0000010; // receiving length msb
localparam RECV_LEN2         = 7'b0000100; // receiving length lsb
localparam RECV_CMD          = 7'b0001000; // receiving command
localparam RECV_PARAM        = 7'b0010000; // receiving parameters
localparam RECV_RESPONSE_REQ = 7'b0100000; // sending response
localparam RECV_RESPONSE_ACK = 7'b1000000; // waiting for response sending to finish 
reg [6:0] recv_state = RECV_IDLE;

localparam FASTR_IDLE        = 2'b01;
localparam FASTR_RECV        = 2'b10;
reg [1:0] fastrom_state = FASTR_IDLE;

// UART command buffer
reg [7:0] cmd_reg;
reg [15:0] len_reg;
reg [31:0] data_reg;
reg [23:0] rom_remain;
reg [15:0] data_cnt;
reg [3:0] kbd_len;

// Add new registers for textdisp interface
reg [7:0] x_wr;
reg [7:0] y_wr;
reg [7:0] char_wr;
reg we;

// Add these registers for cursor management
reg [7:0] cursor_x;
reg [7:0] cursor_y;

reg [7:0] response_type;
reg response_req;
reg response_ack;               // only set when a reply was sent, so that other traffic can't drop one

// mgmt_* multiplex
reg mgmt_rx;
reg [15:0] mgmt_address_rx;
reg [15:0] mgmt_address_tx;
assign mgmt_address = mgmt_rx ? mgmt_address_rx : mgmt_address_tx;

localparam FDD_READY = 0;
localparam FDD_READ_WAIT = 1;
localparam FDD_DONE_WAIT = 2;

reg [1:0] fdd_state;
reg fdd_read_start, fdd_read_finish, fdd_write_finish;

`ifdef BSRAM_SAVE
reg [15:0] bsram_timer_psc;       // 21.5 MHz / 2^16 = 328 Hz
reg [11:0] bsram_delay_counter;   // uses only 8 bits of prescaler to make a /256 (84kHz) timer
localparam BSRAM_IDLE =         3'b000;
localparam BSRAM_FIND =         3'b001;     // look for the next block to save
localparam BSRAM_OPEN_FILE =    3'b010;
localparam BSRAM_WRITE =        3'b011;
localparam BSRAM_CLOSE_FILE =   3'b100;
localparam BSRAM_AFTER_OPEN_DELAY = 3'b101;
localparam BSRAM_AFTER_WRITE_DELAY = 3'b110;

reg [2:0]  bsram_state;
reg        bsram_cmd_finished;
reg        bsram_mark_all;        // pulse: save every block again (command 0x25)

reg  [7:0] bsram_find_idx;        // block being looked at or saved
reg [15:0] bsram_block_num_write; // block being restored (command 0x0e)
assign     bsram_block_num = bsram_state == BSRAM_WRITE ? {8'd0, bsram_find_idx} : bsram_block_num_write;
`endif
// The TangCore bl616-fpga UART protocol
//
// Since 0.9, we've introduce a data frame to avoid spurious messages:
//
//         0xAA frame_len[15:0] payload_of_frame_len_bytes
//
// Command payloads from BL616 to FPGA:
// 0x01                       get core ID (response type 0x01, see below), frame_len = 1
// 0x02                       get core config string (response type 0x02, see below)
// 0x03 x[31:0]               set core config status
// 0x04 x[7:0] y[7:0]         move overlay text cursor to (x, y)
// 0x05 <string>              display string from cursor (len implied by frame header, =frame_len-1)
// 0x06 loading_state[7:0]    set loading state (0: core running, non-0: loading)
// 0x07 <data>                load data to rom_do (len implied by frame header)
// 0x08 x[7:0]                x[0]: turn overlay on/off
// 0x09 hid1[15:0] hid2[15:0] send USB joystick state to FPGA
// 0x0a <data_sector>         send a sector (512 bytes) of data to floppy data FIFO
// 0x0b addr[15:0] data[15:0] write to disk management interface (mgmt_address and mgmt_writedata)
// 0x0c <scancode>            send PS/2 scancode (len specified by frame header)
// 0x0d <string>              debug printf. core ignores this.
// 0x0e blocknum[15:0] <data> receive a block (512 bytes) of data to BSRAM memory
// 0x20 <1=enable, 0=disable> (data_length[15:0])
            // enable/disable jtag as i/o. Enabling always times out eventually, can resend "enable" to keep it alive
            // First parameter enables jtag i/o as long as the value isn't zero
            // Second (two-byte) parameter sets the expected data length in bytes.
            // The second parameter can be skipped to just enable / disable jtag i/o.
            // Without the second parameter, the core will not load any bytes to SDRAM.
// 0x21                       request jtag i/o status
// 0x23 n[15:0]               rewind the ROM load address by n bytes (n even), so a fast ROM
//                            packet that failed verification can be sent again
// 0x22                       request fast ROM debug counters (response type 0x22, see "Fast ROM debug")
// 0x24 first[7:0] last[7:0] duration[7:0] (bg[7:0])
//                            toast: show text rows first..last (0-27) over the running game for
//                            duration/16 s (0 hides the current toast). The joypads stay with the
//                            game. Write the text first with 0x04/0x05. Optional bg (default 0):
//                            0 black, 1 none (font pixels only), 2 game dimmed 1/2, 3 dimmed 1/4.
//                            0x08 with x[0]=1 (overlay on) also hides any toast.
// 0x25 x[7:0]                save the whole BSRAM again (x is ignored). For when blocks of a save
//                            were lost on the UART or could not be written to the card.
//
// Response payloads from FPGA to BL616:
// 0x01 core_id[7:0]          core ID
// 0x02 <string>              core config string (len specified by frame header)
// 0x03 joy1[15:0] joy2[15:0] every 20ms, send DS2/SNES joypad state to BL616
// 0x04 lba[15:0] <data_512>  write a sector to disk
// 0x05 lba[15:0]             read a sector from disk (followed by command 0x0a)
// 0x06 bsram_file_state[7:0] open (1) or close (0) bsram save file on fatfs
// 0x07 blocknum[15:0] <data> send a block (512 bytes) of BSRAM data to bl616 for saving on fatfs

// First parameter byte of a 0x20 frame: resets the fast ROM receiver and aborts any unfinished packet
wire fastrom_abort = (recv_state == RECV_PARAM) && rx_valid && (cmd_reg == 8'h20) && (data_cnt == 0);

// UART RX: command processing
always @(posedge clk) begin
    if (!resetn) begin
        recv_state <= RECV_IDLE;
        cmd_reg <= 0;
        data_reg <= 0;
        rom_loading_reg <= 0;
        rom_remain <= 0;
        core_config <= 0;
        data_cnt <= 0;
        x_wr <= 0;
        y_wr <= 0;
        char_wr <= 0;
        we <= 0;
        cursor_x <= 0;
        cursor_y <= 0;
        jtagsel_n_en_req <= 0;
        jtagsel_n_dis_req <= 0;
        jtag_fifo_pop <= 0;
        fastrom_state <= FASTR_IDLE;
        fastrom_reset <= 0;
        fastrom_len <= 0;
        fastrom_rx_bytes <= 0;
        rom_rewind <= 0;
        toast_start <= 0;
        toast_cancel <= 0;
    end else begin
        rom_do_valid <= 0;
        rom_rewind <= 0;
        toast_start <= 0;
        toast_cancel <= 0;
        we <= 0;
        mgmt_write <= 0;
        fdd_read_finish <= 0;
        mgmt_rx <= 0;
        kbd_data_valid <= 0;
        jtagsel_n_en_req <= 0;
        jtagsel_n_dis_req <= 0;
        jtag_fifo_pop <= 0;
        fastrom_reset <= 0;

        bsram_start_write <= 0;
        bsram_write_data_valid <= 0;
`ifdef BSRAM_SAVE
        bsram_mark_all <= 0;
`endif

        case (recv_state)

            RECV_IDLE: if (rx_valid && rx_data == 8'hAA) begin
                recv_state <= RECV_LEN1;
            end

            RECV_LEN1: if (rx_valid) begin
                len_reg[15:8] <= rx_data;
                if (rx_data < 8)                      // max frame length 2047
                    recv_state <= RECV_LEN2;
                else
                    recv_state <= RECV_IDLE;
            end

            RECV_LEN2: if (rx_valid) begin
                len_reg[7:0] <= rx_data;
                recv_state <= RECV_CMD;
            end

            RECV_CMD: if (rx_valid) begin
                cmd_reg <= rx_data;
`ifdef FASTROM_HW
                if (rx_data == 1 || rx_data == 2 || rx_data == 8'h21 || rx_data == 8'h22)
`else
                if (rx_data == 1 || rx_data == 2)   // no 0x21 reply: firmware uses the UART load path
`endif
                    recv_state <= RECV_RESPONSE_REQ;    // request sending core id / config string
                else if (len_reg > 1)
                    recv_state <= RECV_PARAM;
                else
                    recv_state <= RECV_IDLE;
                data_cnt <= 0;
            end
            
            RECV_PARAM: if (rx_valid) begin
                data_reg <= {data_reg[23:0], rx_data};
                data_cnt <= data_cnt + 1;
                // e.g. set_overlay x[7:0], the 1st param byte is the last 
                //      (data_cnt == 0, len_reg == 2)
                if (data_cnt + 2 == len_reg)
                    recv_state <= RECV_IDLE;
                
                case (cmd_reg)
                    3: begin
                        if (data_cnt == 3) begin    // Received 4 bytes
                            core_config <= {data_reg[23:0], rx_data};
                        end
                    end
                    4: case (data_cnt)              // cursor
                        0: cursor_x <= rx_data;
                        1: cursor_y <= rx_data;
                        default: ;
                    endcase
                    5: begin                        // print
                        x_wr <= cursor_x;
                        y_wr <= cursor_y;
                        char_wr <= rx_data;
                        if (cursor_x < 32) begin
                            cursor_x <= cursor_x + 1;
                            we <= 1;
                        end
                    end
                    6: begin
                        rom_loading_reg <= rx_data;
                        recv_state <= RECV_IDLE;    // Single byte command
                    end
                    7: begin
                        rom_do <= rx_data;
                        rom_do_valid <= 1;      // pulse data valid
                    end
                    8: begin
                        overlay_reg <= rx_data[0];
                        toast_cancel <= rx_data[0]; // opening the menu replaces any toast
                                                    // (the firmware re-sends "off" every 5 s)
                    end
                    9: begin
                        case (data_cnt)
                            0: hid1[15:8] <= rx_data;
                            1: hid1[7:0] <= rx_data;
                            2: hid2[15:8] <= rx_data;
                            3: hid2[7:0] <= rx_data;
                            default: ;
                        endcase
                    end
                    'ha: begin                      // send read data to disk controller
                        mgmt_rx <= 1;
                        mgmt_address_rx <= 16'hf20f;
                        mgmt_writedata <= rx_data;
                        mgmt_write <= '1;
                        if (data_cnt == 511) 
                            fdd_read_finish <= 1;
                    end
                    'hb: begin                      // write disk controller register
                        mgmt_rx <= 1;
                        case (data_cnt)
                            0: mgmt_address_rx[15:8] <= rx_data;
                            1: mgmt_address_rx[7:0] <= rx_data;
                            2: mgmt_writedata[15:8] <= rx_data;
                            3: begin
                                mgmt_writedata[7:0] <= rx_data;
                                mgmt_write <= '1;
                            end
                            default: ;
                        endcase
                    end
                    'hc: begin                      // send PS/2 scancode to PCXT
                        kbd_data <= rx_data;
                        kbd_data_valid <= 1;
                    end
                    'he: begin
                        case (data_cnt)
                            0: bsram_block_num_write[15:8] <= rx_data;
                            1: begin
                                bsram_block_num_write[7:0] <= rx_data;
                                bsram_start_write <= 1;
                            end
                            default: begin
                                bsram_write_data_valid <= 1;
                                bsram_write_data <= rx_data;
                            end
                        endcase
                    end
`ifdef BSRAM_SAVE
                    'h25: bsram_mark_all <= 1;      // save everything again
`endif
                    'h24: begin                     // toast
                        case (data_cnt)
                            0: begin
                                toast_cfg_first <= rx_data[4:0];
                                toast_cfg_bg <= 2'd0;      // default when bg is left out
                            end
                            1: toast_cfg_last <= rx_data[4:0];
                            2: toast_dur <= rx_data;
                            3: toast_cfg_bg <= rx_data[1:0];
                            default: ;
                        endcase
                        if (data_cnt + 2 == len_reg && data_cnt >= 2)
                            toast_start <= 1;       // last byte: show it (toast_dur is written by now)
                    end
                    'h23: begin                     // rewind ROM load address
                        if (data_cnt == 0) rom_rewind_len[15:8] <= rx_data;
                        if (data_cnt == 1) begin
                            rom_rewind_len[7:0] <= rx_data;
                            rom_rewind <= 1'b1;
                        end
                    end
                    'h20: begin
                        if(data_cnt == 0) begin
                            if(rx_data == 8'h00) begin
                                jtagsel_n_dis_req <= 1'b1;
                            end else begin
                                jtagsel_n_en_req <= 1'b1;
                            end
                            fastrom_reset <= 1'b1; // single cycle reset, is synchronized in ddrio and fifo
                            fastrom_len <= 0;
                            fastrom_state <= FASTR_IDLE;    // abort an unfinished packet (e.g. before a resend)
                        end
                        if(data_cnt == 1) begin
                            // get the number of bytes in this transmission
                            fastrom_len[15:8] <= rx_data;
                        end
                        if(data_cnt == 2) begin
                            fastrom_len[7:0] <= rx_data;
                            fastrom_rx_bytes <= 0;  // restart the count even if a previous transfer never finished
                            fastrom_state <= FASTR_RECV;
                        end
                    end
                    default: begin
                        // unknown command: consume all data and return
                    end
                endcase
            end

            RECV_RESPONSE_REQ:                      // request to send config string
                case (cmd_reg)
`ifdef FASTROM_HW
                    1,2,8'h21,8'h22: begin                // 1: core ID, 2: config string, 0x21: jtag i/o status, 0x22: fast ROM debug
`else
                    1,2: begin
`endif
                        response_type <= cmd_reg;
                        response_req ^= 1;
                        recv_state <= RECV_RESPONSE_ACK;
                    end
                    default:
                        recv_state <= RECV_IDLE;
                endcase

            RECV_RESPONSE_ACK:                      // wait for TX to finish
                if (response_req == response_ack) begin
                    recv_state <= RECV_IDLE;
                end
        endcase
        
        case(fastrom_state)

            FASTR_IDLE: begin
                fastrom_rx_bytes <= 0;
            end
            FASTR_RECV: begin
                // jtag_fifo_pop is registered, so the FIFO only sees it one cycle later:
                // skip the cycle right after a pop, when empty/data still show the popped byte.
                // no pop in the cycle a 0x20 frame aborts the packet (it also resets the FIFO)
                if(!jtag_fifo_empty && !jtag_fifo_pop && !fastrom_abort) begin
                    jtag_fifo_pop <= 1'b1;
                    rom_do <= jtag_fifo_data;
                    rom_do_valid <= 1'b1;
                    fastrom_rx_bytes <= fastrom_rx_bytes + 1;
                    if(fastrom_rx_bytes == (fastrom_len - 1)) begin   // this was the last byte
                        fastrom_state <= FASTR_IDLE;
                    end
                end
            end
            default: begin
                fastrom_state <= FASTR_IDLE;
            end
        endcase
    end
end

localparam SEND_IDLE = 0;

localparam SEND_CORE_ID = 1;        // doubles as response type in message header
localparam SEND_CONFIG_STRING = 2;
localparam SEND_JOYPAD = 3;
localparam SEND_FDD_WRITE = 4;
localparam SEND_FDD_READ = 5;
localparam SEND_JTAG_STATE = 8'h21;
localparam SEND_FASTROM_DEBUG = 8'h22;

`ifdef BSRAM_SAVE
localparam SEND_SRM_FILESTATE = 6;
localparam SEND_SRM_DATA = 7;
localparam SEND_HEADER = 8;
localparam SEND_DONE = 9;

reg [7:0] send_state, send_state_next; // 8 bits: fast ROM states are the command bytes (0x21, 0x22)
`else
localparam SEND_HEADER = 6;
localparam SEND_DONE = 7;

reg [7:0] send_state, send_state_next; // 8 bits: fast ROM states are the command bytes (0x21, 0x22)
`endif

// reg [$clog2(STR_LEN+1)-1:0] send_idx;
reg [9:0]  send_idx;           // BSRAM blocks send 514 bytes
localparam JOY_UPDATE_INTERVAL = 50_000_000 / 50; // 20ms interval for 50Hz
reg [$clog2(JOY_UPDATE_INTERVAL+1)-1:0] joy_timer;
reg [15:0] joy1_reg;
reg [15:0] joy2_reg;
reg [15:0] resp_frame_len;

// UART TX: command responses, joystick updates and FDD requests
always @(posedge clk) begin
    if (!resetn) begin
        joy_timer <= 0;
        send_state <= 0;
    end else begin
        tx_valid <= 0;
        mgmt_read <= 0;
        fdd_read_start <= 0;
        fdd_write_finish <= 0;
        
        bsram_read_data_ack <= 0;
        bsram_cmd_finished <= 0;

        // Joypad state transmission logic
        joy_timer <= joy_timer == 0 ? 0 : joy_timer - 1;

        // UART transmission state machine
        case (send_state)
            SEND_IDLE: begin
                send_idx <= 0;
                if (joy_timer == 0 && (joy1 != joy1_reg || joy2 != joy2_reg)) begin
                    joy_timer <= JOY_UPDATE_INTERVAL;
                    joy1_reg <= joy1;
                    joy2_reg <= joy2;
                    send_state_next <= SEND_JOYPAD;
                    send_state <= SEND_HEADER;
                    resp_frame_len <= 5;
                end else if (fdd_request[1] && fdd_state == FDD_READY) begin
                    send_state_next <= SEND_FDD_WRITE;
                    send_state <= SEND_HEADER;
                    mgmt_address_tx <= 16'hf200;    // read {drive, sector}
                    resp_frame_len <= 515;
                end else if (fdd_request[0] && fdd_state == FDD_READY) begin
                    send_state_next <= SEND_FDD_READ;
                    send_state <= SEND_HEADER;
                    mgmt_address_tx <= 16'hf200;    // read {drive, sector}
                    resp_frame_len <= 3;
                end else if (response_req != response_ack) begin
                    if (response_type == 2) begin
                        send_state_next <= SEND_CONFIG_STRING;
                        send_state <= SEND_HEADER;
                        resp_frame_len <= STR_LEN + 1;
                    end else if (response_type == 1) begin
                        send_state_next <= SEND_CORE_ID;
                        send_state <= SEND_HEADER;
                        resp_frame_len <= 2;
                    end else if (response_type == 8'h21) begin
                        send_state_next <= SEND_JTAG_STATE;
                        send_state <= SEND_HEADER;
                        resp_frame_len <= 2;
                    end else if (response_type == 8'h22) begin
                        send_state_next <= SEND_FASTROM_DEBUG;
                        send_state <= SEND_HEADER;
                        resp_frame_len <= FDBG_BYTES + 1;
                        fdbg_snap <= fdbg_now;      // one consistent snapshot per response
                    end
                end
`ifdef BSRAM_SAVE
                else if(bsram_state == BSRAM_OPEN_FILE) begin
                    send_state_next <= SEND_SRM_FILESTATE;
                    send_state <= SEND_HEADER;
                    resp_frame_len <= 2;
                end
                else if(bsram_state == BSRAM_WRITE) begin
                    send_state_next <= SEND_SRM_DATA;
                    send_state <= SEND_HEADER;
                    resp_frame_len <= 515;
                end
                else if(bsram_state == BSRAM_CLOSE_FILE) begin
                    send_state_next <= SEND_SRM_FILESTATE;
                    send_state <= SEND_HEADER;
                    resp_frame_len <= 2;
                end
`endif
            end

            SEND_HEADER: begin              // 4 byte header: 0xAA, resp_frame_len[15:0], resp_type[7:0]
                if (tx_ready && ~tx_valid) begin
                    tx_valid <= 1;
                    send_idx <= send_idx + 1;
                    case (send_idx[1:0])
                        0: tx_data <= 8'hAA;
                        1: tx_data <= resp_frame_len[15:8];
                        2: tx_data <= resp_frame_len[7:0];
                        3: begin
                            tx_data <= send_state_next;
                            send_state <= send_state_next;
                            send_idx <= 0;
                        end
                        default: ;
                    endcase
                end
            end

            SEND_CORE_ID: begin
                if (tx_ready && ~tx_valid) begin
                    tx_data <= CORE_ID[7:0];
                    tx_valid <= 1;
                    send_state <= SEND_IDLE;
                    response_ack <= response_req;
                end
            end

            SEND_CONFIG_STRING: begin
                if (tx_ready && ~tx_valid) begin
                    tx_data <= CONF_STR[8*(STR_LEN - send_idx - 1) +: 8];
                    tx_valid <= 1;
                    send_idx <= send_idx + 1;
                    if (send_idx == STR_LEN-1) begin
                        send_state <= SEND_IDLE;
                        response_ack <= response_req;
                    end
                end
            end

            SEND_JTAG_STATE: begin
                if (tx_ready && ~tx_valid) begin
                    tx_data <= {7'd0, jtagsel_n_status};
                    tx_valid <= 1;
                    send_state <= SEND_IDLE;
                    response_ack <= response_req;
                end
            end

            SEND_FASTROM_DEBUG: begin       // fdbg_snap, most significant byte first
                if (tx_ready && ~tx_valid) begin
                    tx_data <= fdbg_snap[8*(FDBG_BYTES - 1 - send_idx) +: 8];
                    tx_valid <= 1;
                    send_idx <= send_idx + 1;
                    if (send_idx == FDBG_BYTES - 1) begin
                        send_state <= SEND_IDLE;
                        response_ack <= response_req;
                    end
                end
            end


            SEND_JOYPAD: begin
                if (tx_ready && ~tx_valid) begin
                    case (send_idx)
                        0: tx_data <= joy1_reg[15:8]; // Joy1 high byte
                        1: tx_data <= joy1_reg[7:0];  // Joy1 low byte
                        2: tx_data <= joy2_reg[15:8]; // Joy2 high byte
                        3: tx_data <= joy2_reg[7:0];  // Joy2 low byte
                        default: ;
                    endcase
                    tx_valid <= 1;
                    send_idx <= send_idx + 1;
                    if (send_idx == 3) begin
                        send_state <= SEND_IDLE;
                    end
                end
            end

            // fdd write. Send {drive, sector} followed by 512 bytes data to bl616
            SEND_FDD_WRITE: begin
                if (tx_ready && ~tx_valid) begin
                    case (send_idx)
                        0: tx_data <= mgmt_readdata[15:8];  // sector number
                        1: begin
                            tx_data <= mgmt_readdata[7:0];  // sector number
                            mgmt_address_tx <= 16'hf20f;    // start reading FIFO data
                        end
                        default: begin 
                            tx_data <= mgmt_readdata[7:0];  // send FIFO data
                            mgmt_read <= '1;                // advance FIFO pointer
                        end
                    endcase
                    tx_valid <= 1;
                    send_idx <= send_idx + 1;
                    if (send_idx == 511+2) begin
                        send_state <= SEND_DONE;
                        response_ack <= response_req;
                        fdd_write_finish <= 1;              // notify FDD state machine
                    end
                end
            end

            // FDD read. Just second the sector number. BL616 will send the data later via command 0x0b.
            SEND_FDD_READ: begin
                if (tx_ready && ~tx_valid) begin
                    case (send_idx)
                        0: tx_data <= mgmt_readdata[15:8];
                        1: tx_data <= mgmt_readdata[7:0];
                        default: ;
                    endcase
                    tx_valid <= 1;
                    send_idx <= send_idx + 1;
                    if (send_idx == 1) begin
                        send_state <= SEND_DONE;
                        response_ack <= response_req;
                        fdd_read_start <= 1;                // notify FDD state machine
                    end
                end
            end

            SEND_DONE: send_state <= SEND_IDLE;     // extra state for fdd_state to transition

`ifdef BSRAM_SAVE
            SEND_SRM_FILESTATE: begin
                if (tx_ready && ~tx_valid) begin
                    if(bsram_state == BSRAM_OPEN_FILE)
                        tx_data <= 8'h01;
                    if(bsram_state == BSRAM_CLOSE_FILE)
                        tx_data <= 8'h00;
                    tx_valid <= 1;
                    send_state <= SEND_DONE;
                    bsram_cmd_finished <= 1;
                end
            end
            SEND_SRM_DATA: begin
                if(tx_ready && ~tx_valid) begin
                    if(send_idx == 0) begin
                        tx_data <= bsram_block_num[15:8];
                        tx_valid <= 1;
                        send_idx <= send_idx + 1;
                    end else if(send_idx == 1) begin
                        tx_data <= bsram_block_num[7:0];
                        tx_valid <= 1;
                        send_idx <= send_idx + 1;
                    end else begin
                        if(bsram_read_data_valid) begin
                            tx_data <= bsram_read_data;
                            bsram_read_data_ack <= 1;
                            tx_valid <= 1;
                            send_idx <= send_idx + 1;
                            if(send_idx == 511+2) begin
                                send_state <= SEND_DONE;
                                bsram_cmd_finished <= 1;
                            end
                        end
                    end
                end
            end

            default: send_state <= SEND_IDLE;
            
`endif
        endcase
    end
end

// FDD state machine. UART TX only serves FDD requests when fdd_state == FDD_READY.
reg [3:0] fdd_cnt;
always @(posedge clk) begin
    if (!resetn) begin
        fdd_state <= FDD_READY;
    end else case (fdd_state)
        FDD_READY: begin
            if (fdd_read_start) begin
                fdd_state <= FDD_READ_WAIT;
            end else if (fdd_write_finish) begin
                fdd_state <= FDD_DONE_WAIT;
                fdd_cnt <= 15;
            end
        end
        FDD_READ_WAIT: begin
            if (fdd_read_finish) begin
                fdd_state <= FDD_DONE_WAIT;
                fdd_cnt <= 15;
            end
        end
        FDD_DONE_WAIT: begin            // delay 15 cycles before we serve floppy requests again
            fdd_cnt <= fdd_cnt - 1;
            if (fdd_cnt == 0) begin
                fdd_state <= FDD_READY;
            end
        end
    endcase
end

// BSRAM state machine: saves BSRAM to bl616, only the 512-byte blocks that changed
//
// Coprocessors use part of the BSRAM as work RAM and never stop writing to it, so every block has
// its own timer. A save (open, changed blocks, close) starts when
// - a block was written and then left alone for 5-6 seconds. Blocks that were left alone for at
//   least 4-5 seconds go along, the others stay for later.
// - the menu opens, or something has been waiting for 60 seconds. This takes all changed blocks,
//   also those that are still being written.
// Starting to load a ROM drops what has not been saved: from then on the BSRAM belongs to the new game.
// bl616 relies on the 10 ms pause after "open" and after every block.

`ifdef BSRAM_SAVE

// Age of each block: 0: unchanged since it was saved, 1: written in this second,
// 2-7: written, and then left alone for (age-2) to (age-1) seconds or more
localparam [2:0] AGE_START = 3'd7;          // starts a save
localparam [2:0] AGE_JOIN  = 3'd6;          // is included in a save
localparam [5:0] BSRAM_MAX_WAIT = 6'd60;    // seconds
localparam [8:0] BSRAM_SEC = 9'd328;        // one second of bsram_timer_psc wraps

reg  [2:0] bsram_age [0:255] /* synthesis syn_ramstyle="distributed_ram" */;

wire       bsram_loading = rom_loading_reg != 0;
wire [3:0] bsram_size = ram_size > 4'd7 ? 4'd7 : ram_size;          // 128 KB at most
reg  [7:0] bsram_last_blk;                  // kept during a save: ram_size changes when a ROM loads
reg        bsram_has_ram;

reg        bsram_mon_wr_r;                  // CPU write
reg  [7:0] bsram_mon_blk;

reg        bsram_fill;                      // set all ages to bsram_fill_age
reg  [2:0] bsram_fill_age;
reg  [7:0] bsram_fill_idx;
reg        bsram_drop;                      // a ROM load started: clear all ages once no save is running
reg        bsram_loading_r;

reg  [8:0] bsram_sec_cnt;
reg        bsram_aging;                     // going through the blocks, once per second
reg  [7:0] bsram_aging_idx;
reg        bsram_aging_start;               // found a block that starts a save
reg        bsram_aging_any;                 // found a changed block
reg  [5:0] bsram_wait_secs;

reg        bsram_start_req;                 // a block is due
reg        bsram_flush_req;                 // save all changed blocks
reg        bsram_flush;                     // ... in this save
reg        bsram_opened;                    // "open" was sent
reg        bsram_force;                     // "open" was sent for the block at bsram_find_idx: save it
reg        bsram_overlay_r = 1;

// One read and one write port. All updates are read and written in the same cycle, so none is lost.
wire [2:0] bsram_age_q = bsram_age[bsram_state == BSRAM_FIND ? bsram_find_idx : bsram_aging_idx];
wire       bsram_find_go = bsram_state == BSRAM_FIND && !bsram_mon_wr_r && !bsram_fill && !bsram_flush_req;
wire       bsram_find_hit = bsram_age_q != 0 && (bsram_flush || bsram_force || bsram_age_q >= AGE_JOIN);
wire       bsram_take = bsram_find_go && bsram_find_hit && bsram_opened;
wire       bsram_aging_go = bsram_aging && bsram_state != BSRAM_FIND && !bsram_mon_wr_r && !bsram_fill
                         && bsram_timer_psc != 0;   // a new second may start in that cycle
wire [2:0] bsram_age_next = (bsram_age_q == 0 || bsram_age_q == 3'd7) ? bsram_age_q : bsram_age_q + 3'd1;

wire       bsram_age_we = bsram_mon_wr_r | bsram_fill | bsram_take | bsram_aging_go;
wire [7:0] bsram_age_wa = bsram_mon_wr_r ? bsram_mon_blk :
                          bsram_fill     ? bsram_fill_idx :
                          bsram_take     ? bsram_find_idx : bsram_aging_idx;
wire [2:0] bsram_age_d  = bsram_mon_wr_r ? 3'd1 :
                          bsram_fill     ? bsram_fill_age :
                          bsram_take     ? 3'd0 : bsram_age_next;
always @(posedge clk)
    if (bsram_age_we) bsram_age[bsram_age_wa] <= bsram_age_d;

always @(posedge clk) begin
    if(!resetn) begin
        bsram_state <= BSRAM_IDLE;
        bsram_timer_psc <= 0;
        bsram_delay_counter <= 0;
        bsram_start_read <= 0;
        bsram_has_ram <= 0;
        bsram_last_blk <= 0;
        bsram_mon_wr_r <= 0;
        bsram_fill <= 1;
        bsram_fill_age <= 0;
        bsram_fill_idx <= 0;
        bsram_drop <= 0;
        bsram_loading_r <= 0;
        bsram_sec_cnt <= 0;
        bsram_aging <= 0;
        bsram_wait_secs <= 0;
        bsram_start_req <= 0;
        bsram_flush_req <= 0;
        bsram_flush <= 0;
        bsram_opened <= 0;
        bsram_force <= 0;
        bsram_find_idx <= 0;
    end
    else begin
        bsram_start_read <= 0;

        bsram_timer_psc <= bsram_timer_psc + 16'd1; // continuously running prescaler

        bsram_mon_wr_r <= bsram_mon_wr && !bsram_loading;
        bsram_mon_blk <= bsram_mon_addr[16:9];

        // age the blocks once per second
        if(bsram_timer_psc == 16'd0) begin
            if(bsram_sec_cnt == BSRAM_SEC - 1) begin
                bsram_sec_cnt <= 0;
                if(bsram_has_ram) begin
                    bsram_aging <= 1;
                    bsram_aging_idx <= 0;
                    bsram_aging_start <= 0;
                    bsram_aging_any <= 0;
                end
            end else
                bsram_sec_cnt <= bsram_sec_cnt + 1'd1;
        end else if(bsram_aging_go) begin
            bsram_aging_idx <= bsram_aging_idx + 1'd1;
            bsram_aging_start <= bsram_aging_start || bsram_age_next >= AGE_START;
            bsram_aging_any <= bsram_aging_any || bsram_age_q != 0;
            if(bsram_aging_idx == bsram_last_blk) begin
                bsram_aging <= 0;
                if(bsram_aging_start || bsram_age_next >= AGE_START)
                    bsram_start_req <= 1;
                if(!bsram_aging_any && bsram_age_q == 0)
                    bsram_wait_secs <= 0;
                else if(bsram_wait_secs == BSRAM_MAX_WAIT - 1)
                    bsram_flush_req <= 1;           // bsram_wait_secs starts again in BSRAM_FIND
                else
                    bsram_wait_secs <= bsram_wait_secs + 1'd1;
            end
        end

        // menu opens
        bsram_overlay_r <= overlay_reg;
        if(overlay_reg && !bsram_overlay_r)
            bsram_flush_req <= 1;

        if(bsram_fill) begin
            if(!bsram_mon_wr_r) begin
                bsram_fill_idx <= bsram_fill_idx + 1'd1;
                if(bsram_fill_idx == 8'd255)
                    bsram_fill <= 0;
            end
        end else if(bsram_mark_all && !bsram_loading && !bsram_drop) begin
            bsram_fill <= 1;
            bsram_fill_age <= 3'd1;
            bsram_fill_idx <= 0;
        end

        case(bsram_state)
        BSRAM_IDLE: begin
            bsram_opened <= 0;
            bsram_flush <= 0;
            bsram_force <= 0;
            bsram_find_idx <= 0;
            if(bsram_loading || bsram_drop) begin
                bsram_start_req <= 0;
                bsram_flush_req <= 0;
                bsram_aging <= 0;
                bsram_wait_secs <= 0;
                bsram_has_ram <= 0;
                if(bsram_drop) begin
                    bsram_drop <= 0;
                    bsram_fill <= 1;
                    bsram_fill_age <= 0;
                    bsram_fill_idx <= 0;
                end
            end else begin
                bsram_has_ram <= ram_size != 0;
                bsram_last_blk <= (9'd2 << bsram_size) - 9'd1;
                if(!bsram_has_ram) begin
                    bsram_start_req <= 0;
                    bsram_flush_req <= 0;
                end else if(bsram_start_req || bsram_flush_req) begin
                    bsram_start_req <= 0;
                    bsram_state <= BSRAM_FIND;
                end
            end
        end
        BSRAM_FIND: begin
            if(bsram_flush_req) begin               // now or while this save was running
                bsram_flush_req <= 0;
                bsram_flush <= 1;
                bsram_force <= 0;
                bsram_wait_secs <= 0;
                bsram_find_idx <= 0;
            end else if(bsram_find_go) begin
                if(bsram_find_hit) begin
                    if(!bsram_opened)
                        bsram_state <= BSRAM_OPEN_FILE;
                    else begin
                        // bsram_take marks the block as saved before it is read: the CPU may write
                        // to it from here on, which makes it a changed block again
                        bsram_force <= 0;
                        bsram_start_read <= 1;
                        bsram_state <= BSRAM_WRITE;
                    end
                end else if(bsram_find_idx == bsram_last_blk)
                    bsram_state <= bsram_opened ? BSRAM_CLOSE_FILE : BSRAM_IDLE;
                else
                    bsram_find_idx <= bsram_find_idx + 1'd1;
            end
        end
        BSRAM_OPEN_FILE: begin
            if(bsram_cmd_finished) begin
                bsram_opened <= 1;
                bsram_force <= 1;
                bsram_delay_counter <= 0;
                bsram_state <= BSRAM_AFTER_OPEN_DELAY;
            end
        end
        BSRAM_AFTER_OPEN_DELAY: begin
            // aiming for a 10ms delay
            // which is about 840 cycles at 84kHz
            if(bsram_delay_counter == 840)
                bsram_state <= BSRAM_FIND;
            else if(bsram_timer_psc[7:0] == 0)
                bsram_delay_counter <= bsram_delay_counter + 1;
        end
        BSRAM_WRITE: begin
            if(bsram_cmd_finished) begin
                bsram_delay_counter <= 0;
                bsram_state <= BSRAM_AFTER_WRITE_DELAY;
            end
        end
        BSRAM_AFTER_WRITE_DELAY: begin
            if(bsram_delay_counter == 840) begin
                if(bsram_find_idx == bsram_last_blk && !bsram_flush_req)
                    bsram_state <= BSRAM_CLOSE_FILE;
                else begin
                    bsram_find_idx <= bsram_find_idx + 1'd1;
                    bsram_state <= BSRAM_FIND;
                end
            end else if(bsram_timer_psc[7:0] == 0)
                bsram_delay_counter <= bsram_delay_counter + 1;
        end
        BSRAM_CLOSE_FILE: begin
            if(bsram_cmd_finished)
                bsram_state <= BSRAM_IDLE;
        end
        default: bsram_state <= BSRAM_IDLE;
        endcase

        // A save that is running when a ROM load starts is finished first (the BSRAM still has the
        // old game's data until bl616 restores the new one, and bl616 waits for the save)
        bsram_loading_r <= bsram_loading;
        if(bsram_loading && !bsram_loading_r)
            bsram_drop <= 1;
    end
end
`endif

// text display
`ifndef SIM
wire [31:0] reg_char_di = {8'b0, x_wr, y_wr, char_wr};
wire [3:0] reg_char_we = {4{we}};

textdisp #(.COLOR_LOGO(COLOR_LOGO)) disp (
    .clk(clk), .hclk(hclk), .resetn(resetn),
    .x(overlay_x), .y(overlay_y), .color(overlay_color),
    .reg_char_di(reg_char_di), .reg_char_we(reg_char_we)
);

textdisp_2cyc #(.COLOR_LOGO(COLOR_LOGO)) disp_lcd (
    .clk(clk), .hclk(lcd_clk), .resetn(resetn),
    .x(lcd_overlay_x), .y(lcd_overlay_y), .color(lcd_overlay_color),
    .reg_char_di(reg_char_di), .reg_char_we(reg_char_we)
);

`endif

// Maybe change TDO to be a  error notification or something later.
// But let's set it unused for now. Generally JTAG usage has a pull-down
// so asserting it to 1 allows us to see when we have I/O control.
assign inner_jtag_tdo = 1'b1;
assign jtag_tdo = inner_jtag_tdo;

`ifdef FASTROM_HW
// The JTAG pins have no IOLOGIC, so they are oversampled in fabric with hclk
// (74.25 MHz, free running). See fastrom_ddrio.sv for the timing budget.
fastrom_ddrio #(.START_BYTE(8'hB8), .SAMPLE_DELAY(1)) u_jtag_pins_ddr
(
    .resetn(!fastrom_reset),
    .clk(hclk),
    .tck(jtag_tck),
    .d0(jtag_tdi),
    .d1(jtag_tms),
    .byte_rx(jtag_data_out),
    .byte_strobe(jtag_data_strobe),
    .dbg_take(jtag_dbg_take),
    .dbg_aligned(jtag_dbg_aligned)
);

cdc_fifo_ssram #(
    .RD_D_SIZE(8),
    .WR_D_SIZE(8),
    .RD_DEPTH(32),
    .WR_DEPTH(32)
)
u_jtag_pins_fifo
(
    .Data(jtag_data_out),
    .WrClk(hclk),
    .RdClk(clk),
    .WrEn(jtag_data_strobe),
    .RdEn(jtag_fifo_pop),
    .Reset(fastrom_reset),
    .AlmostEmptySetTh(1),
    .AlmostEmptyClrTh(2),
    .AlmostFullSetTh(30),
    .AlmostFullClrTh(29),
    .Wnum(),
    .Rnum(),
    .Almost_Empty(),
    .Almost_Full(),
    .Q(jtag_fifo_data),
    .Empty(jtag_fifo_empty),
    .Full(jtag_fifo_full)
);
`else
// FASTROM_HW not defined: no receiver, no FIFO, no debug counters (bisect build)
assign jtag_data_out = 8'd0;
assign jtag_data_strobe = 1'b0;
assign jtag_dbg_take = 1'b0;
assign jtag_dbg_aligned = 1'b0;
assign jtag_fifo_data = 8'd0;
assign jtag_fifo_empty = 1'b1;
assign jtag_fifo_full = 1'b0;
`endif

// ---------------------------------------------------------------------------
// Fast ROM debug
// ---------------------------------------------------------------------------
// Command 0x22 returns a 25-byte snapshot (multi-byte fields big endian).
// "Packet" fields restart at every 0x20 frame (fastrom_reset); "load" fields
// restart when rom_loading goes from 0 to non-zero (command 0x06).
//   [0]      flags: bit0 jtagsel_n_status, bit1 start byte found, bit2 FIFO overflowed,
//                   bit3 fastrom_state == RECV, bit4 rom_loading != 0
//   [1:2]    packet: 2-bit samples taken (one per TCK edge)
//   [3:4]    packet: bytes written into the FIFO
//   [5:6]    packet: bytes popped from the FIFO to rom_do
//   [7:8]    packet: fastrom_len (from the 0x20 frame)
//   [9:12]   packet: CRC-32 of the popped bytes
//   [13:16]  load:   rom_do bytes (all paths: 0x07 UART and fast)
//   [17:20]  load:   CRC-32 of those rom_do bytes
//   [21:22]  load:   0x20 frames carrying a length
//   [23:24]  load:   0x23 rewinds
// CRC-32 is the zlib/IEEE one (reflected 0xEDB88320, init and final xor 0xFFFFFFFF).
// For a firmware packet of N bytes expect: samples 16 + 4N + 64, writes N + 16, pops N.
//
// fastrom_dbg_pins (toggles are used for events so a 50-100 MHz analyzer sees each one):
//   [0] toggles per sample taken (hclk) -- one per TCK edge, ~15-40 ns after it
//   [1] start byte found (hclk)
//   [2] toggles per byte written into the FIFO (hclk)
//   [3] FIFO overflowed since the last 0x20 frame (hclk)
//   [4] fastrom_reset, one clk pulse per 0x20 frame (clk)
//   [5] fastrom_state == RECV (clk)
//   [6] toggles per rom_do_valid strobe, any path (clk)

function [31:0] crc32_byte(input [31:0] crc, input [7:0] d);
    integer i;
    reg [31:0] c;
    begin
        c = crc ^ {24'd0, d};
        for (i = 0; i < 8; i = i + 1)
            c = c[0] ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
        crc32_byte = c;
    end
endfunction

function [15:0] bin2gray(input [15:0] b);
    bin2gray = b ^ (b >> 1);
endfunction

function [15:0] gray2bin(input [15:0] g);
    integer i;
    begin
        gray2bin[15] = g[15];
        for (i = 14; i >= 0; i = i - 1)
            gray2bin[i] = gray2bin[i+1] ^ g[i];
    end
endfunction

`ifdef FASTROM_HW
// hclk domain: counted where the events happen, passed to clk as Gray code
// (events are >= 3 hclk apart, so at most one bit changes per clk sample).
reg [1:0]  fdbg_hrst_sync = 2'b00;
always @(posedge hclk or posedge fastrom_reset)
    if (fastrom_reset) fdbg_hrst_sync <= 2'b11;
    else               fdbg_hrst_sync <= {fdbg_hrst_sync[0], 1'b0};
wire fdbg_hrst = fdbg_hrst_sync[1];

reg [15:0] fdbg_samples_h = 0, fdbg_samples_gray = 0;
reg [15:0] fdbg_writes_h = 0, fdbg_writes_gray = 0;
reg        fdbg_overflow_h = 0, fdbg_take_tgl = 0, fdbg_write_tgl = 0;
always @(posedge hclk or posedge fdbg_hrst) begin
    if (fdbg_hrst) begin
        fdbg_samples_h <= 0; fdbg_samples_gray <= 0;
        fdbg_writes_h <= 0;  fdbg_writes_gray <= 0;
        fdbg_overflow_h <= 0;
        fdbg_take_tgl <= 0;  fdbg_write_tgl <= 0;
    end else begin
        if (jtag_dbg_take) begin
            fdbg_samples_h <= fdbg_samples_h + 1'd1;
            fdbg_samples_gray <= bin2gray(fdbg_samples_h + 1'd1);
            fdbg_take_tgl <= ~fdbg_take_tgl;
        end
        if (jtag_data_strobe) begin
            fdbg_writes_h <= fdbg_writes_h + 1'd1;
            fdbg_writes_gray <= bin2gray(fdbg_writes_h + 1'd1);
            fdbg_write_tgl <= ~fdbg_write_tgl;
            if (jtag_fifo_full) fdbg_overflow_h <= 1'b1;
        end
    end
end

// clk domain
reg [15:0] fdbg_samples_s1 = 0, fdbg_samples_s2 = 0, fdbg_writes_s1 = 0, fdbg_writes_s2 = 0;
reg [1:0]  fdbg_aligned_s = 0, fdbg_overflow_s = 0;
reg [15:0] fdbg_pops = 0;
reg [31:0] fdbg_pkt_crc = 32'hFFFFFFFF;
reg [31:0] fdbg_load_bytes = 0;
reg [31:0] fdbg_load_crc = 32'hFFFFFFFF;
reg [15:0] fdbg_load_packets = 0;
reg [15:0] fdbg_load_rewinds = 0;
reg        fdbg_loading_r = 0;
reg        fdbg_rom_tgl = 0;
always @(posedge clk) begin
    fdbg_samples_s1 <= fdbg_samples_gray; fdbg_samples_s2 <= fdbg_samples_s1;
    fdbg_writes_s1 <= fdbg_writes_gray;   fdbg_writes_s2 <= fdbg_writes_s1;
    fdbg_aligned_s <= {fdbg_aligned_s[0], jtag_dbg_aligned};
    fdbg_overflow_s <= {fdbg_overflow_s[0], fdbg_overflow_h};

    // packet: bytes popped to rom_do (rom_do_valid and jtag_fifo_pop are set together)
    if (fastrom_reset) begin
        fdbg_pops <= 0;
        fdbg_pkt_crc <= 32'hFFFFFFFF;
    end else if (rom_do_valid && jtag_fifo_pop) begin
        fdbg_pops <= fdbg_pops + 1'd1;
        fdbg_pkt_crc <= crc32_byte(fdbg_pkt_crc, rom_do);
    end

    // load: everything on rom_do since loading started
    fdbg_loading_r <= |rom_loading_reg;
    if (|rom_loading_reg && !fdbg_loading_r) begin
        fdbg_load_bytes <= 0;
        fdbg_load_crc <= 32'hFFFFFFFF;
        fdbg_load_packets <= 0;
        fdbg_load_rewinds <= 0;
    end else begin
        if (rom_do_valid) begin
            fdbg_load_bytes <= fdbg_load_bytes + 1'd1;
            fdbg_load_crc <= crc32_byte(fdbg_load_crc, rom_do);
            fdbg_rom_tgl <= ~fdbg_rom_tgl;
        end
        if (recv_state == RECV_PARAM && cmd_reg == 8'h20 && rx_valid && data_cnt == 2)
            fdbg_load_packets <= fdbg_load_packets + 1'd1;
        if (rom_rewind)
            fdbg_load_rewinds <= fdbg_load_rewinds + 1'd1;
    end
end

assign fdbg_now = {
    {3'd0, |rom_loading_reg, fastrom_state == FASTR_RECV, fdbg_overflow_s[1], fdbg_aligned_s[1], jtagsel_n_status},
    gray2bin(fdbg_samples_s2),
    gray2bin(fdbg_writes_s2),
    fdbg_pops,
    fastrom_len,
    ~fdbg_pkt_crc,
    fdbg_load_bytes,
    ~fdbg_load_crc,
    fdbg_load_packets,
    fdbg_load_rewinds
};

assign fastrom_dbg_pins = {fdbg_rom_tgl, fastrom_state == FASTR_RECV, fastrom_reset,
                           fdbg_overflow_h, fdbg_write_tgl, jtag_dbg_aligned, fdbg_take_tgl};
`else
assign fdbg_now = 0;
assign fastrom_dbg_pins = 7'd0;
`endif


endmodule
