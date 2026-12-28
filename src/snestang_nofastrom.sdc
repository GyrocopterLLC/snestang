// Primer25K: 21.4844, 85.9375
// Console 138k: 21.505, 64.516

// set_multicycle_path: https://docs.xilinx.com/r/en-US/ug903-vivado-using-constraints/set_multicycle_path-Syntax

// input clock = 50 MHz
create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {sys_clk}] 
// sdram clock = 64.516 MHz (exactly 2000 / 31)
create_generated_clock -name fclk -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 31 -multiply_by 40 [get_nets {fclk}]
// main clock = sdram clock / 3 = 21.505 MHz (teeny bit faster than SNES 21.477)
create_generated_clock -name mclk -source [get_ports {sys_clk}] -master_clock sys_clk -divide_by 93 -multiply_by 40 [get_nets {mclk}]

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

// sdram to SNES
//set_multicycle_path 3 -setup -start -from [get_clocks {fclk}] -to [get_clocks {mclk}]
//set_multicycle_path 2 -hold -start -from [get_clocks {fclk}] -to [get_clocks {mclk}]

// Last constraint takes precedence: PPU to sdram is even longer at 6 fclk cycles
//set_multicycle_path 6 -setup -end -from [get_nets {main/SNES/PPU/BG*}] -to [get_clocks {fclk}]
//set_multicycle_path 5 -hold -end -from [get_nets {main/SNES/PPU/BG*}] -to [get_clocks {fclk}]

// false paths
//set_false_path -from [get_regs {main/SNES/smp/CPUO*}] -to [get_regs {sdram/dq_out*}]

