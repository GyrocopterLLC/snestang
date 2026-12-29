// Primer25K: 21.4844, 85.9375
// Console 138k: 21.505, 64.516

// console_138k.sdc without the internal oscillator used in fast ROM loading
// Keep in sync with console_138k.sdc

// set_multicycle_path: https://docs.xilinx.com/r/en-US/ug903-vivado-using-constraints/set_multicycle_path-Syntax

// input clock = 50 MHz
create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {sys_clk}] 
// internal oscillator / 100 = 2.1 MHz (jtagsel_timeout, fast ROM loading)
// create_clock -name oscclk -period 476.19 -waveform {0 238.095} [get_nets {oscclk}]

// main clock = sdram clock / 3 = 21.491 MHz (teeny bit faster than SNES 21.477)
create_generated_clock -name mclk -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 114 -multiply_by 49 [get_nets {mclk}]

// sdram clock = 64.474 MHz (mclk x3)
create_generated_clock -name fclk -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 38 -multiply_by 49 [get_nets {fclk}]


create_generated_clock -name clk27 -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 50 -multiply_by 27 [get_nets {clk27}]
// hdmi tmds clock = 371.25 MHz
create_generated_clock -name hclk5 -source [get_nets {clk27}] -master_clock clk27 -divide_by 4 -multiply_by 55 [get_nets {hclk5}]
// hdmi pixel clock = tmds / 5 = 74.25 MHz
create_generated_clock -name hclk -source [get_nets {clk27}] -master_clock clk27 -divide_by 20 -multiply_by 55 [get_nets {hclk}]

// see sdram_rom.v and rom_ctl.v (`RAM_IN_FPGA: the SDRAM only holds the ROM)
// SNES to sdram: only used on the fclk edge that is also an mclk edge, 3*fclk
set_multicycle_path 3 -setup -end -from [get_clocks {mclk}] -to [get_clocks {fclk}]
set_multicycle_path 2 -hold -end -from [get_clocks {mclk}] -to [get_clocks {fclk}]

// Except mref, which marks the mclk edges: it must be seen 1 fclk after them
set_multicycle_path 1 -setup -end -from [get_clocks {mclk}] -to [get_regs {sdram/mref_r_* sdram/ph_*}]
set_multicycle_path 0 -hold -end -from [get_clocks {mclk}] -to [get_regs {sdram/mref_r_* sdram/ph_*}]

// sdram to SNES
// The first word (snes_q, sa1_q0) is loaded 1 fclk after an mclk edge and has 2 fclk to the next
// one, the second word of an SA-1 read (sa1_q1) 1 fclk.
set_multicycle_path 2 -setup -start -from [get_clocks {fclk}] -to [get_clocks {mclk}]
set_multicycle_path 1 -hold -start -from [get_clocks {fclk}] -to [get_clocks {mclk}]
set_multicycle_path 1 -setup -start -from [get_regs {sdram/sa1_q1_*}] -to [get_clocks {mclk}]
set_multicycle_path 0 -hold -start -from [get_regs {sdram/sa1_q1_*}] -to [get_clocks {mclk}]

// Last constraint takes precedence: PPU to sdram is even longer at 6 fclk cycles
//set_multicycle_path 6 -setup -end -from [get_nets {main/SNES/PPU/BG*}] -to [get_clocks {fclk}]
//set_multicycle_path 5 -hold -end -from [get_nets {main/SNES/PPU/BG*}] -to [get_clocks {fclk}]

// false paths
// Toast settings (iosys, mclk) into the video clock domains: synchronized / quasi-static
set_false_path -from [get_regs {iosys/toast_cfg_*}] -to [get_regs {iosys/toast_xd_*}]
//set_false_path -from [get_regs {main/SNES/smp/CPUO*}] -to [get_regs {sdram/dq_out*}]


// ---------------- SDRAM I/O (Winbond W9825G6KH-6, CL2, 64.474 MHz) ----------------
// Datasheet: tAC (CL2) 6.0ns max, tOH 3.0ns min, input setup 1.5ns, input hold 0.8ns.
// fclk_p is PLL CLKOUT2 (13 coarse + 5 fine = 11.122ns = 258.2 degrees after fclk). It is defined
// at the PLL output, so the delays below also carry sys_clk -> PLL (no source latency is
// given to it, fclk has 5.367 slow / 2.594 fast) and PLL -> O_sdram_clk pad (global route + OBUF,
// 5.966 slow / 3.854 fast). Total 11.333ns slow corner, 6.448ns fast corner.
create_generated_clock -name fclk_p -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 38 -multiply_by 49 -phase 258.2 [get_pins {pll_snes/u_pll/PLL_inst/CLKOUT2}]
// Writes/commands: max = 1.5 - 11.333, min = -(0.8 + 6.448)
set_output_delay -clock fclk_p -max -9.833 [get_ports {O_sdram_addr[0] O_sdram_addr[1] O_sdram_addr[2] O_sdram_addr[3] O_sdram_addr[4] O_sdram_addr[5] O_sdram_addr[6] O_sdram_addr[7] O_sdram_addr[8] O_sdram_addr[9] O_sdram_addr[10] O_sdram_addr[11] O_sdram_addr[12] O_sdram_ba[0] O_sdram_ba[1] O_sdram_dqm[0] O_sdram_dqm[1] O_sdram_cs_n O_sdram_ras_n O_sdram_cas_n O_sdram_wen_n IO_sdram_dq[0] IO_sdram_dq[1] IO_sdram_dq[2] IO_sdram_dq[3] IO_sdram_dq[4] IO_sdram_dq[5] IO_sdram_dq[6] IO_sdram_dq[7] IO_sdram_dq[8] IO_sdram_dq[9] IO_sdram_dq[10] IO_sdram_dq[11] IO_sdram_dq[12] IO_sdram_dq[13] IO_sdram_dq[14] IO_sdram_dq[15]}]
set_output_delay -clock fclk_p -min -7.248 [get_ports {O_sdram_addr[0] O_sdram_addr[1] O_sdram_addr[2] O_sdram_addr[3] O_sdram_addr[4] O_sdram_addr[5] O_sdram_addr[6] O_sdram_addr[7] O_sdram_addr[8] O_sdram_addr[9] O_sdram_addr[10] O_sdram_addr[11] O_sdram_addr[12] O_sdram_ba[0] O_sdram_ba[1] O_sdram_dqm[0] O_sdram_dqm[1] O_sdram_cs_n O_sdram_ras_n O_sdram_cas_n O_sdram_wen_n IO_sdram_dq[0] IO_sdram_dq[1] IO_sdram_dq[2] IO_sdram_dq[3] IO_sdram_dq[4] IO_sdram_dq[5] IO_sdram_dq[6] IO_sdram_dq[7] IO_sdram_dq[8] IO_sdram_dq[9] IO_sdram_dq[10] IO_sdram_dq[11] IO_sdram_dq[12] IO_sdram_dq[13] IO_sdram_dq[14] IO_sdram_dq[15]}]
// Reads: max = 11.333 + tAC + 0.5 board round trip, min = 6.448 + tOH. Sampled at the second fclk
// edge after the launching SDRAM clock edge. The default hold for that is the real hazard.
set_input_delay -clock fclk_p -max 17.833 [get_ports {IO_sdram_dq[0] IO_sdram_dq[1] IO_sdram_dq[2] IO_sdram_dq[3] IO_sdram_dq[4] IO_sdram_dq[5] IO_sdram_dq[6] IO_sdram_dq[7] IO_sdram_dq[8] IO_sdram_dq[9] IO_sdram_dq[10] IO_sdram_dq[11] IO_sdram_dq[12] IO_sdram_dq[13] IO_sdram_dq[14] IO_sdram_dq[15]}]
set_input_delay -clock fclk_p -min 9.448 [get_ports {IO_sdram_dq[0] IO_sdram_dq[1] IO_sdram_dq[2] IO_sdram_dq[3] IO_sdram_dq[4] IO_sdram_dq[5] IO_sdram_dq[6] IO_sdram_dq[7] IO_sdram_dq[8] IO_sdram_dq[9] IO_sdram_dq[10] IO_sdram_dq[11] IO_sdram_dq[12] IO_sdram_dq[13] IO_sdram_dq[14] IO_sdram_dq[15]}]
set_multicycle_path 2 -setup -end -from [get_ports {IO_sdram_dq[0] IO_sdram_dq[1] IO_sdram_dq[2] IO_sdram_dq[3] IO_sdram_dq[4] IO_sdram_dq[5] IO_sdram_dq[6] IO_sdram_dq[7] IO_sdram_dq[8] IO_sdram_dq[9] IO_sdram_dq[10] IO_sdram_dq[11] IO_sdram_dq[12] IO_sdram_dq[13] IO_sdram_dq[14] IO_sdram_dq[15]}] -to [get_clocks {fclk}]
report_timing -setup -to_clock [get_clocks {fclk_p}] -max_paths 25
report_timing -hold -to_clock [get_clocks {fclk_p}] -max_paths 25
report_timing -setup -from_clock [get_clocks {fclk_p}] -max_paths 25
report_timing -hold -from_clock [get_clocks {fclk_p}] -max_paths 25
