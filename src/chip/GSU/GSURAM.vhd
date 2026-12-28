-- Code cache of the GSU, 512 bytes. Port A only reads. Two copies, so each is a simple dual port RAM.
library ieee; use ieee.std_logic_1164.all; use ieee.numeric_std.all;
entity gsu_cache_ram is port(
	clock0		: in std_logic;
	address_a	: in std_logic_vector(8 downto 0);
	q_a			: out std_logic_vector(7 downto 0);
	clock1		: in std_logic;
	address_b	: in std_logic_vector(8 downto 0);
	data_b		: in std_logic_vector(7 downto 0);
	wren_b		: in std_logic;
	q_b			: out std_logic_vector(7 downto 0));
end gsu_cache_ram;
architecture rtl of gsu_cache_ram is
	type ram_t is array(0 to 511) of std_logic_vector(7 downto 0);
	signal ma, mb : ram_t := (others => x"00");
	attribute syn_ramstyle : string;
	attribute syn_ramstyle of ma : signal is "block_ram";
	attribute syn_ramstyle of mb : signal is "block_ram";
begin
	process(clock1) begin
		if rising_edge(clock1) then
			if wren_b = '1' then ma(to_integer(unsigned(address_b))) <= data_b; end if;
		end if;
	end process;
	process(clock0) begin
		if rising_edge(clock0) then q_a <= ma(to_integer(unsigned(address_a))); end if;
	end process;
	process(clock1) begin
		if rising_edge(clock1) then
			if wren_b = '1' then mb(to_integer(unsigned(address_b))) <= data_b; q_b <= data_b;
			else q_b <= mb(to_integer(unsigned(address_b))); end if;
		end if;
	end process;
end rtl;
