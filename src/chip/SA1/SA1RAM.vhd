-- Plain replacements for MiSTer's Altera macros
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity sa1x_SA1MULT is port(dataa,datab:in std_logic_vector(15 downto 0); result:out std_logic_vector(31 downto 0)); end;
architecture r of sa1x_SA1MULT is begin result<=std_logic_vector(signed(dataa)*signed(datab)); end;
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity sa1x_spram is generic(addr_width:integer:=8; data_width:integer:=8);
port(clock:in std_logic; address:in std_logic_vector(addr_width-1 downto 0); data:in std_logic_vector(data_width-1 downto 0);
wren:in std_logic; q:out std_logic_vector(data_width-1 downto 0)); end;
architecture r of sa1x_spram is type t is array(0 to 2**addr_width-1) of std_logic_vector(data_width-1 downto 0); signal m:t;
attribute syn_ramstyle:string; attribute syn_ramstyle of m:signal is "block_ram";
begin process(clock) begin if rising_edge(clock) then if wren='1' then m(to_integer(unsigned(address)))<=data; q<=data; else q<=m(to_integer(unsigned(address))); end if; end if; end process; end;
