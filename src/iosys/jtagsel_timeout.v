// Implements a timeout on the JTAGSEL_N signal.
// If this signal is high, the FPGA will not respond on JTAG
// and cannot be reprogrammed.
// So we slap a timer on it, clock it from the built-in oscillator
// which should never quit ticking (if it does we got bigger
// problems), and return to regular JTAG mode after it times out.
// The enable request can be retriggered even while JTAGSEL_N is high.
// It will restart the timer.
// Disable request will immediately set JTAGSEL_N low, skipping the timeout.

module jtagsel_timeout
#(
    parameter TIMEOUT_MS = 500,
    parameter CLK_FREQ  = 2_100_000
)
(

    input  internal_osc_clk,
    input  resetn,
    input  jtagsel_n_en_req,
    input  jtagsel_n_dis_req,
    output jtagsel_n
);

localparam TIMEOUT_TICKS = CLK_FREQ * TIMEOUT_MS / 1000;
localparam TIMEOUT_BITS = $clog2(TIMEOUT_TICKS);


reg timed_jtagsel_n /*synthesis syn_keep=1*/;

reg [TIMEOUT_BITS-1:0] timeout_cnt;

always @(posedge internal_osc_clk) begin
    if(!resetn) begin
        timeout_cnt <= 0;
        timed_jtagsel_n <= 1'b0;
    end else begin
        // Disable request - immediately return to JTAG mode
        // Enable request - change to IO mode, start timer
        // Both requests - disable takes precedence
        // Timeout - return to JTAG mode
        if(jtagsel_n_dis_req == 1'b1) begin
            timed_jtagsel_n <= 1'b0;
            timeout_cnt <= 0;
        end else if(jtagsel_n_en_req == 1'b1) begin
            timeout_cnt <= TIMEOUT_TICKS-1;
            timed_jtagsel_n <= 1'b1;
        end else if(timeout_cnt != 0) begin
            timeout_cnt <= timeout_cnt - 1;
        end else begin
            timed_jtagsel_n <= 1'b0;
        end
    end
end

assign jtagsel_n = timed_jtagsel_n;

endmodule
