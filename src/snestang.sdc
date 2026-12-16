// Primer25K: 21.4844, 85.9375
// Console 138k: 21.505, 64.516

// set_multicycle_path: https://docs.xilinx.com/r/en-US/ug903-vivado-using-constraints/set_multicycle_path-Syntax

// input clock = 50 MHz
create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {sys_clk}] 
// internal oscillator / 100 = 2.1 MHz (jtagsel_timeout, fast ROM loading)
create_clock -name oscclk -period 476.19 -waveform {0 238.095} [get_nets {oscclk}]

// main clock = sdram clock / 3 = 21.491 MHz (teeny bit faster than SNES 21.477)
create_generated_clock -name mclk -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 114 -multiply_by 49 [get_nets {mclk}]

// sdram clock = 64.474 MHz (mclk x3)
create_generated_clock -name fclk -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 38 -multiply_by 49 [get_nets {fclk}]


create_generated_clock -name clk27 -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 50 -multiply_by 27 [get_nets {clk27}]
// hdmi tmds clock = 371.25 MHz
create_generated_clock -name hclk5 -source [get_nets {clk27}] -master_clock clk27 -divide_by 4 -multiply_by 55 [get_nets {hclk5}]
// hdmi pixel clock = tmds / 5 = 74.25 MHz
create_generated_clock -name hclk -source [get_nets {clk27}] -master_clock clk27 -divide_by 20 -multiply_by 55 [get_nets {hclk}]

// see start of sdram_snes.v for detailed timing of sdram
// SNES to sdram, 3*fclk
set_multicycle_path 3 -setup -end -from [get_clocks {mclk}] -to [get_clocks {fclk}]
set_multicycle_path 2 -hold -end -from [get_clocks {mclk}] -to [get_clocks {fclk}]
// Except vram?_req for refresh
set_multicycle_path 1 -setup -end -from [get_nets {vram?_req}] -to [get_clocks {fclk}]

// Except clkref (DOT_CLK_CE): it must be seen 1 fclk after the mclk edge, or the whole
// slot loop shifts by one fclk and every budget below and above breaks.
set_multicycle_path 1 -setup -end -from [get_clocks {mclk}] -to [get_regs {sdram/clkref_r_* sdram/cycle_*}]
set_multicycle_path 0 -hold -end -from [get_clocks {mclk}] -to [get_regs {sdram/clkref_r_* sdram/cycle_*}]

// Except ARAM requests: aram_req, ARAM_ADDR, ARAM_D and aram_wr are sampled at the end of
// cycle[2], which is 2 fclk after an mclk edge. These are the registers loaded there.
// cmd/a are shared with bank 0/1, for which 2 is merely conservative.
// port[1] and total_refresh are also loaded there but are optimized out (unused). Don't
// list them: Gowin rejects the whole constraint (TA2003) if any pattern matches nothing.
set_multicycle_path 2 -setup -end -from [get_clocks {mclk}] -to [get_regs {sdram/we_latch_1_* sdram/oe_latch_1_* sdram/addr_latch?1?_* sdram/din_latch?1?_* sdram/ds?1?_* sdram/aram_req_ack_* sdram/a_* sdram/cmd_* sdram/refresh_owed_*}]
set_multicycle_path 1 -hold -end -from [get_clocks {mclk}] -to [get_regs {sdram/we_latch_1_* sdram/oe_latch_1_* sdram/addr_latch?1?_* sdram/din_latch?1?_* sdram/ds?1?_* sdram/aram_req_ack_* sdram/a_* sdram/cmd_* sdram/refresh_owed_*}]

// sdram to SNES
// The controller's 6-fclk loop is locked to clkref so that cycle[1] and cycle[4] start on an
// mclk edge. Read data (cpu_port0/1, bsram_dout, rv_dout at end of cycle[4]; aram_dout at
// end of cycle[1]) and the cpu/bsram/rv acks (end of cycle[1]) are all loaded 1 fclk after
// an mclk edge, so they have 2 fclk (31 ns) to reach the next mclk edge. 3 was too loose.
// Only aram_req_ack (end of cycle[2]) has 1 fclk, and it is unconnected in snestang_top.
set_multicycle_path 2 -setup -start -from [get_clocks {fclk}] -to [get_clocks {mclk}]
set_multicycle_path 1 -hold -start -from [get_clocks {fclk}] -to [get_clocks {mclk}]

// Last constraint takes precedence: PPU to sdram is even longer at 6 fclk cycles
//set_multicycle_path 6 -setup -end -from [get_nets {main/SNES/PPU/BG*}] -to [get_clocks {fclk}]
//set_multicycle_path 5 -hold -end -from [get_nets {main/SNES/PPU/BG*}] -to [get_clocks {fclk}]

// false paths
// Toast settings (iosys, mclk) into the video clock domains: synchronized / quasi-static
set_false_path -from [get_regs {iosys/toast_cfg_*}] -to [get_regs {iosys/toast_xd_*}]
//set_false_path -from [get_regs {main/SNES/smp/CPUO*}] -to [get_regs {sdram/dq_out*}]

