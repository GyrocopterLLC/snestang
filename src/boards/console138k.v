
`define CONFIG_V

`define CHIP_DSPn
`define CONTROLLER_DS2

`define USB1
`define USB2

`define BSRAM_SAVE

// Fast ROM loading hardware (JTAG pin receiver, FIFO, debug counters, jtagsel control).
// Comment out for a build without it; then also switch the project to src/boards/console_nofastrom.cst
// and turn off Configuration > Dual-Purpose Pin > "Use JTAG as regular IO".
`define FASTROM_HW

// Fast ROM loading debug signals on PMOD0 instead of the LEDs (see snestang_top.v)
// `define FASTROM_DEBUG_PINS

`define LCD_DISPLAY
`define EXTERNAL_AUDIO

package configPackage;  

localparam SDRAM_DATA_WIDTH = 16;
localparam SDRAM_ROW_WIDTH = 13;

endpackage

