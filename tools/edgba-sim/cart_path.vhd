-- The core's cart service path as wired in gba_pocket_split: memorymux_extern,
-- the GPIO/RTC block and the 6x phase counter, with flat ports so that GHDL
-- can export it to Verilog for tb_cart_path.sv.
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.pProc_bus_gba.all;

entity cart_path is
   generic (rtc_enable : std_logic := '1');
   port
   (
      clk1x, clk6x, reset, ff_select : in std_logic;
      specialmodule, tilt, SaveDataLoaded : in std_logic;
      cart_ena, cart_32, cart_rnw : in std_logic;
      cart_addr      : in std_logic_vector(27 downto 0);
      cart_writedata : in std_logic_vector(15 downto 0);
      cart_done      : out std_logic;
      cart_readdata  : out std_logic_vector(31 downto 0);
      slot_live      : in std_logic;
      slot_req       : out std_logic;
      slot_done      : in std_logic;
      slot_rdata     : in std_logic_vector(31 downto 0);
      sensor_gpio, sensor_window : in std_logic;
      sensor_req, sensor_rnw : out std_logic;
      sensor_addr    : out std_logic_vector(7 downto 0);
      sensor_wdata   : out std_logic_vector(15 downto 0);
      sensor_done    : in std_logic;
      sensor_rdata   : in std_logic_vector(15 downto 0);
      tilt_x, tilt_y : in std_logic_vector(11 downto 0);
      sdram_Adr      : out std_logic_vector(26 downto 0);
      sdram_rnw, sdram_ena, sdram_cancel : out std_logic;
      sdram_Dout     : in std_logic_vector(31 downto 0);
      sdram_done16, sdram_done32 : in std_logic;
      rumble         : out std_logic
   );
end entity;

architecture rtl of cart_path is
   signal toggle, toggle6, toggle6_1 : std_logic := '0';
   signal index : unsigned(2 downto 0) := (others => '0');
   signal bus_idle : proc_bus_gb_type := (Din => (others => '0'), Adr => (others => '0'), rnw => '1',
                                          ena => '0', acc => "00", bEna => "0000", rst => '0');
   signal GPIO_readable, GPIO_readEna, GPIO_done, GPIO_writeEna, RTC_inuse : std_logic;
   signal GPIO_Din, GPIO_Dout : std_logic_vector(3 downto 0);
   signal GPIO_addr : std_logic_vector(1 downto 0);
begin
   process (clk1x) begin
      if rising_edge(clk1x) then toggle <= not toggle; end if;
   end process;
   process (clk6x) begin
      if rising_edge(clk6x) then
         toggle6 <= toggle;
         toggle6_1 <= toggle6;
         if toggle6 = '1' and toggle6_1 = '0' then index <= "010";
         elsif (ff_select = '0' and index = 5) or (ff_select = '1' and index = 2) then index <= (others => '0');
         else index <= index + 1; end if;
      end if;
   end process;

   mux : entity work.memorymux_extern
   generic map (is_simu => '0', Softmap_GBA_Gamerom_ADDR => 524288, Softmap_GBA_FLASH_ADDR => 0, Softmap_GBA_EEPROM_ADDR => 0)
   port map
   (
      clk1x => clk1x, clk6x => clk6x, clk6xIndex => index, ff_select => ff_select, reset => reset,
      SramFlashEnable => '1', SaveDataLoaded => SaveDataLoaded,
      save_boot_cache_valid => (others => tilt), save_boot_cache_data => (others => '0'),
      savestate_bus => bus_idle, ss_wired_out => open, ss_wired_done => open,
      cart_ena => cart_ena, cart_32 => cart_32, cart_rnw => cart_rnw, cart_addr => cart_addr,
      cart_writedata => cart_writedata(7 downto 0), cart_writedata_hi => cart_writedata(15 downto 8),
      cart_done => cart_done, cart_readdata => cart_readdata, cart_waitcnt => (others => '0'),
      slot_live => slot_live, slot_req => slot_req, slot_addr => open, slot_rnw => open, slot_32 => open,
      slot_wdata => open, slot_done => slot_done, slot_rdata => slot_rdata,
      sensor_gpio => sensor_gpio, sensor_window => sensor_window, sensor_req => sensor_req,
      sensor_rnw => sensor_rnw, sensor_addr => sensor_addr, sensor_wdata => sensor_wdata,
      sensor_done => sensor_done, sensor_rdata => sensor_rdata,
      sdram_Din => open, sdram_Adr => sdram_Adr, sdram_rnw => sdram_rnw, sdram_ena => sdram_ena,
      sdram_cancel => sdram_cancel, sdram_refresh => open, sdram_Dout => sdram_Dout,
      sdram_done16 => sdram_done16, sdram_done32 => sdram_done32,
      specialmodule => specialmodule, RTC_inuse => RTC_inuse, GPIO_readable => GPIO_readable,
      GPIO_readEna => GPIO_readEna, GPIO_done => GPIO_done, GPIO_Din => GPIO_Din, GPIO_Dout => GPIO_Dout,
      GPIO_writeEna => GPIO_writeEna, GPIO_addr => GPIO_addr,
      dma_eepromcount => (others => '0'), flash_1m => '0', MaxPakAddr => '0' & x"400000", memory_remap => '0',
      tilt => tilt, TiltX => tilt_x, TiltY => tilt_y
   );

   gpio : entity work.gba_gpioRTCSolarGyro
   generic map (rtc_enable => rtc_enable)
   port map
   (
      clk1x => clk1x, reset => reset, GBA_on => '1', savestate_bus => bus_idle,
      ss_wired_out => open, ss_wired_done => open,
      GPIO_readEna => GPIO_readEna, GPIO_done => GPIO_done, GPIO_Din => GPIO_Din, GPIO_Dout => GPIO_Dout,
      GPIO_writeEna => GPIO_writeEna, GPIO_addr => GPIO_addr, GPIO_readable => GPIO_readable,
      RTC_timestampNew => '0', RTC_timestampIn => (others => '0'), RTC_timestampSaved => (others => '0'),
      RTC_savedtimeIn => (others => '0'), RTC_saveLoaded => '0', RTC_timestampOut => open,
      RTC_savedtimeOut => open, RTC_inuse => RTC_inuse, rumble => rumble,
      AnalogX => (others => '0'), solar_in => "000"
   );
end architecture;
