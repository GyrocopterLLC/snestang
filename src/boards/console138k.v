
`define CONFIG_V

`define CHIP_DSPn
`define CONTROLLER_DS2

`define USB1
`define USB2

`define BSRAM_SAVE

// WRAM, ARAM and cartridge RAM (128 KB) in block RAM instead of SDRAM (src/snes_bram.v, 160 BSRAM blocks).
// SDRAM then only holds the ROM.
`define RAM_IN_FPGA
// SA-1 chip. Needs RAM_IN_FPGA.
`define CHIP_SA1
// SuperFX (GSU) chip. Needs RAM_IN_FPGA.
`define CHIP_GSU

// Fast ROM loading hardware (JTAG pin receiver, FIFO, debug counters, jtagsel control).
// Comment out for a build without it; then also switch the project to src/boards/console_nofastrom.cst
// and turn off Configuration > Dual-Purpose Pin > "Use JTAG as regular IO".
`define FASTROM_HW

// Full speed usb support developed by m1nl (https://github.com/m1nl/usb_hid_host)
`define USB_FULL_SPEED

// Fast ROM loading debug signals on PMOD0 instead of the LEDs (see snestang_top.v)
// `define FASTROM_DEBUG_PINS

// Switch to newer version of Gowin IDE generated PLLs.
// This should stop the "VCO frequency out of range" warning during PnR.
`define USE_PLL_INIT

`define LCD_DISPLAY
`define EXTERNAL_AUDIO

package configPackage;  

localparam SDRAM_DATA_WIDTH = 16;
localparam SDRAM_ROW_WIDTH = 13;

endpackage

