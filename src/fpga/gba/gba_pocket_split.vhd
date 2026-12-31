library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

use work.pProc_bus_gba.all;
use work.pReg_savestates.all;

entity gba_pocket_split is
   generic
   (
      Softmap_GBA_Gamerom_ADDR : integer := 524288;
      Softmap_GBA_FLASH_ADDR   : integer := 0;
      Softmap_GBA_EEPROM_ADDR  : integer := 0;
      is_simu                  : std_logic := '0';
      rtc_enable               : std_logic := '1'; -- '0' leaves out the cartridge RTC
      link_enable              : std_logic := '1'; -- '0' leaves out the link cable
      turbosound               : std_logic := '1'
   );
   port
   (
      clk1x                 : in  std_logic;
      clk6x                 : in  std_logic;
      ff_select             : in  std_logic;
      ff_phase_mask         : in  std_logic;
      ff_fill_inhibit       : in  std_logic;
      ff_pause              : in  std_logic;
      ff_paused             : out std_logic;
      ff_parked             : out std_logic;
      ff_cart_idle          : out std_logic;
      ff_wall_tick          : in  std_logic;
      ff_elapsed            : in  unsigned(7 downto 0);
      reset                 : in  std_logic;

      GBA_on                : in  std_logic;
      GBA_lockspeed         : in  std_logic;
      GBA_cputurbo          : in  std_logic;
      GBA_flash_1m          : in  std_logic;
      MaxPakAddr            : in  std_logic_vector(24 downto 0);
      SramFlashEnable       : in  std_logic;
      SaveDataLoaded        : in  std_logic;
      save_initializing     : in  std_logic; -- service clock, new game only
      save_boot_cache_valid : in  std_logic_vector(15 downto 0);
      save_boot_cache_data  : in  std_logic_vector(127 downto 0);
      memory_remap          : in  std_logic;
      specialmodule         : in  std_logic;
      shade_mode            : in  std_logic_vector(2 downto 0);
      rumble                : out std_logic;

      slot_live             : in  std_logic := '0';
      slot_loaded           : in  std_logic := '1';
      slot_req              : out std_logic;
      slot_addr             : out std_logic_vector(27 downto 0);
      slot_rnw              : out std_logic;
      slot_32               : out std_logic;
      slot_wdata            : out std_logic_vector(7 downto 0);
      slot_done             : in  std_logic := '0';
      slot_rdata            : in  std_logic_vector(31 downto 0) := (others => '0');
      slot_dma3             : out std_logic;

      -- EverDrive GBA PRO sensors for games loaded from SD (edgba_bridge).
      -- Service clock, except tilt_enable, which is static while a game runs.
      sensor_gpio           : in  std_logic := '0';
      sensor_window         : in  std_logic := '0';
      sensor_req            : out std_logic;
      sensor_rnw            : out std_logic;
      sensor_addr           : out std_logic_vector(7 downto 0);
      sensor_wdata          : out std_logic_vector(15 downto 0);
      sensor_done           : in  std_logic := '0';
      sensor_rdata          : in  std_logic_vector(15 downto 0) := (others => '0');
      tilt_enable           : in  std_logic := '0';
      tilt_x                : in  std_logic_vector(11 downto 0) := x"3A0";
      tilt_y                : in  std_logic_vector(11 downto 0) := x"3A0";

      state_save            : in std_logic := '0';
      state_load            : in std_logic := '0';
      state_pause           : in std_logic := '0';
      state_busy            : out std_logic := '0';
      state_din             : out std_logic_vector(63 downto 0);
      state_dout            : in std_logic_vector(63 downto 0) := (others => '0');
      state_addr            : out std_logic_vector(25 downto 0);
      state_rnw             : out std_logic;
      state_req             : out std_logic;
      state_be              : out std_logic_vector(7 downto 0);
      state_ack             : in std_logic := '0';
      state_ewram_idle       : in std_logic := '1'; -- service-clock status

      RTC_title_reset       : in  std_logic := '0';
      RTC_timestampNew      : in  std_logic;
      RTC_timestampIn       : in  std_logic_vector(31 downto 0);
      RTC_timestampSaved    : in  std_logic_vector(31 downto 0);
      RTC_savedtimeIn       : in  std_logic_vector(41 downto 0);
      RTC_saveLoaded        : in  std_logic;
      RTC_timestampOut      : out std_logic_vector(31 downto 0);
      RTC_savedtimeOut      : out std_logic_vector(41 downto 0);
      RTC_inuse             : out std_logic;

      bios_wraddr           : in  std_logic_vector(11 downto 0);
      bios_wrdata           : in  std_logic_vector(31 downto 0);
      bios_wr               : in  std_logic;

      serial_so_out         : out    std_logic;
      serial_so_oe          : out    std_logic;
      serial_so_in          : in     std_logic;
      serial_si_out         : out    std_logic;
      serial_si_oe          : out    std_logic;
      serial_si_in          : in     std_logic;
      serial_sd_out         : out    std_logic;
      serial_sd_oe          : out    std_logic;
      serial_sd_in          : in     std_logic;
      serial_sc_out         : out    std_logic;
      serial_sc_oe          : out    std_logic;
      serial_sc_in          : in     std_logic;
      serial_link_active    : out    std_logic;

      KeyA                  : in  std_logic;
      KeyB                  : in  std_logic;
      KeySelect             : in  std_logic;
      KeyStart              : in  std_logic;
      KeyRight              : in  std_logic;
      KeyLeft               : in  std_logic;
      KeyUp                 : in  std_logic;
      KeyDown               : in  std_logic;
      KeyR                  : in  std_logic;
      KeyL                  : in  std_logic;

      sdram_Din             : out std_logic_vector(31 downto 0);
      sdram_Adr             : out std_logic_vector(26 downto 0);
      sdram_rnw             : out std_logic;
      sdram_ena             : out std_logic;
      sdram_cancel          : out std_logic;
      sdram_refresh         : out std_logic;
      sdram_Dout            : in  std_logic_vector(31 downto 0);
      sdram_done16          : in  std_logic;
      sdram_done32          : in  std_logic;

      ewram_ena             : out std_logic;
      ewram_rnw             : out std_logic;
      ewram_addr            : out std_logic_vector(15 downto 0);
      ewram_din             : out std_logic_vector(31 downto 0);
      ewram_be              : out std_logic_vector(3 downto 0);
      ewram_dout            : in  std_logic_vector(31 downto 0);
      ewram_done            : in  std_logic;
      ewram_read_urgent     : in  std_logic;

      save_eeprom           : out std_logic;
      save_sram             : out std_logic;
      save_flash            : out std_logic;
      load_done             : out std_logic;

      pixel_out_addr        : out integer range 0 to 38399;
      pixel_out_data        : out std_logic_vector(17 downto 0);
      pixel_out_we          : out std_logic;

      sound_out_left        : out std_logic_vector(15 downto 0);
      sound_out_right       : out std_logic_vector(15 downto 0);

      CyclesMissing         : out std_logic_vector(31 downto 0);
      CyclesVsyncSpeed      : out std_logic_vector(31 downto 0);
      error_cpu             : out std_logic;
      error_memRequ_timeout : out std_logic;
      error_memResp_timeout : out std_logic;
      error_refresh         : out std_logic;
      cart_reset_out        : out std_logic;
      game_sleep            : out std_logic := '0'
   );
end entity;

architecture rtl of gba_pocket_split is
   signal state_sleep_i : std_logic;
   signal frontend_idle : std_logic;
   signal memory_idle_meta, memory_idle_sync, memory_idle_native : std_logic := '0';
   signal state_restore_latched : std_logic := '0';
   signal fill_inhibit : std_logic;
   signal clk1xToggle       : std_logic := '0';
   signal clk1xToggle6X     : std_logic := '0';
   signal clk1xToggle6X_1   : std_logic := '0';
   signal clk6xIndex        : unsigned(2 downto 0) := (others => '0');
   signal clk6xIndex_masked : unsigned(2 downto 0);

   signal ewram_fetch_pending : std_logic;
   signal cart_ena          : std_logic;
   signal cart_32           : std_logic;
   signal cart_rnw          : std_logic;
   signal cart_addr         : std_logic_vector(27 downto 0);
   signal cart_writedata    : std_logic_vector(7 downto 0);
   signal cart_writedata_hi : std_logic_vector(7 downto 0);
   signal cart_done         : std_logic;
   signal cart_readdata     : std_logic_vector(31 downto 0);
   signal cart_waitcnt      : std_logic_vector(15 downto 0);
   signal dma_eepromcount   : unsigned(16 downto 0);
   signal debug_dma         : std_logic_vector(31 downto 0);
   signal cart_reset        : std_logic;
   signal cart_reset_effective : std_logic;
   signal flash_busy        : std_logic;
   signal guest_req, guest_rnw, guest_32 : std_logic;
   signal guest_addr : std_logic_vector(27 downto 0);
   signal guest_data : std_logic_vector(7 downto 0);
   signal live_bank, bank_selected, bank_id, command_idle, switching : std_logic;
   signal banked, capture_safe, bank_header, can_reselect : std_logic;
   signal reselect, target : std_logic := '0';
   signal restore_data : std_logic_vector(63 downto 0);
   constant NATIVE_HEADER : std_logic_vector(63 downto 0) := x"4742413100000000";
   constant BANK0_TAG : std_logic_vector(15 downto 0) := x"4732";
   constant BANK1_TAG : std_logic_vector(15 downto 0) := x"4733";
   constant BEFORE_SELECT : std_logic_vector(15 downto 0) := x"4734";
   signal cart_tag : std_logic_vector(15 downto 0);

   signal MaxPakAddr_modified : std_logic_vector(24 downto 0);

   signal savestate_bus_ext : proc_bus_gb_type;
   signal ss_wired_out_ext  : std_logic_vector(proc_buswidth-1 downto 0) := (others => '0');
   signal ss_wired_done_ext : std_logic;
   type t_ss_wired_or is array(0 to 1) of std_logic_vector(31 downto 0);
   signal save_wired_or     : t_ss_wired_or := (others => (others => '0'));
   signal save_wired_done   : unsigned(0 to 1) := (others => '0');

   signal SAVE_out_Din      : std_logic_vector(63 downto 0);
   signal SAVE_out_Adr      : std_logic_vector(25 downto 0);
   signal SAVE_out_rnw      : std_logic;
   signal SAVE_out_ena      : std_logic;
   signal SAVE_out_be       : std_logic_vector(7 downto 0);

   signal GPIO_readable     : std_logic;
   signal rtc_detected      : std_logic;
   signal GPIO_done         : std_logic;
   signal GPIO_readEna      : std_logic;
   signal GPIO_Din          : std_logic_vector(3 downto 0);
   signal GPIO_Dout         : std_logic_vector(3 downto 0);
   signal GPIO_writeEna     : std_logic;
   signal GPIO_addr         : std_logic_vector(1 downto 0);

   signal pixel_core_x      : integer range 0 to 239;
   signal pixel_core_y      : integer range 0 to 159;
   signal pixel_core_data   : std_logic_vector(14 downto 0);
   signal pixel_core_we     : std_logic;
   signal cycles_missing_i  : std_logic_vector(31 downto 0);
   signal cycles_vsync_i    : std_logic_vector(31 downto 0);
begin
   process(clk1x) begin
      if rising_edge(clk1x) then
         memory_idle_meta <= frontend_idle and state_ewram_idle and not switching;
         memory_idle_sync <= memory_idle_meta;
         memory_idle_native <= memory_idle_sync;
         if reset = '1' then state_restore_latched <= '0';
         elsif state_load = '1' then state_restore_latched <= '1'; end if;
      end if;
   end process;
   -- Keep the CPU reservation on the dedicated veto register. Pause and
   -- state guards suppress speculative fills on the same service edge.
   fill_inhibit <= ewram_read_urgent or state_sleep_i or state_pause or ff_fill_inhibit;
   clk6xIndex_masked <= "111" when ff_phase_mask = '1' else clk6xIndex;
   -- All terms are service-facing levels. Wait for the GPIO completion tail
   -- as well as the frontend before changing execution cadence.
   ff_cart_idle <= frontend_idle and not GPIO_readEna and not GPIO_writeEna and not GPIO_done;
   RTC_inuse <= rtc_detected;
   -- The header is captured last and validated first, with the guest paused
   -- and the slot drained. Keep the selector outside the restorable body:
   -- an invalid image must never issue a cartridge write or change guest RAM.
   banked <= slot_live and (GBA_flash_1m or bank_id or bank_selected);
   -- A plain SRAM store can look like an unlock byte. Only banked
   -- cartridges depend on the Flash command decoder for state safety.
   capture_safe <= command_idle or not banked;
   cart_tag <= BEFORE_SELECT when bank_selected = '0' else
               BANK1_TAG when live_bank = '1' else BANK0_TAG;
   state_din <= cart_tag & x"000000000000" when banked = '1' and unsigned(SAVE_out_Adr) = 0 else SAVE_out_Din;
   bank_header <= '1' when state_dout(63 downto 48) = BANK0_TAG or
                           state_dout(63 downto 48) = BANK1_TAG else '0';
   can_reselect <= bank_id and (GBA_flash_1m or bank_selected);
   process(all)
   begin
      restore_data <= state_dout;
      if slot_live = '1' and unsigned(SAVE_out_Adr) = 0 then
         restore_data <= (others => '0');
         if capture_safe = '1' then
            if banked = '0' and state_dout(63 downto 32) = NATIVE_HEADER(63 downto 32) then
               restore_data <= state_dout;
            elsif banked = '1' and (state_dout(63 downto 48) = cart_tag or
                  (bank_header = '1' and can_reselect = '1')) then
               restore_data <= NATIVE_HEADER;
            end if;
         end if;
      end if;
   end process;

   -- The request spans a native clock. Even the first write takes longer
   -- than that. LOAD_DRAIN waits for the final slot completion before reset.
   process(clk1x)
   begin
      if rising_edge(clk1x) then
         reselect <= '0';
         if reset = '0' and slot_live = '1' and state_ack = '1' and SAVE_out_rnw = '1' and
            unsigned(SAVE_out_Adr) = 0 and bank_header = '1' and restore_data = NATIVE_HEADER and
            state_dout(63 downto 48) /= cart_tag then
            target <= state_dout(48);
            reselect <= '1';
         end if;
      end if;
   end process;

   physical_flash : entity work.gba_cart_flash
      port map (
         clk => clk6x, slot_loaded => slot_loaded, guest_reset => reset,
         guest_req => guest_req, guest_rnw => guest_rnw, guest_32 => guest_32,
         guest_addr => guest_addr, guest_data => guest_data,
         req => slot_req, rnw => slot_rnw, word_access => slot_32,
         addr => slot_addr, wdata => slot_wdata, done => slot_done, rdata => slot_rdata(7 downto 0),
         bank => live_bank, selected => bank_selected, identified => bank_id,
         command_idle => command_idle, reselect => reselect, target => target, switching => switching);
   state_addr <= SAVE_out_Adr;
   state_rnw <= SAVE_out_rnw;
   state_req <= SAVE_out_ena;
   state_be <= SAVE_out_be;

   process (clk1x)
   begin
      if rising_edge(clk1x) then
         clk1xToggle <= not clk1xToggle;
      end if;
   end process;

   process (clk6x)
   begin
      if rising_edge(clk6x) then
         clk1xToggle6x   <= clk1xToggle;
         clk1xToggle6X_1 <= clk1xToggle6X;

         if (clk1xToggle6x = '1' and clk1xToggle6X_1 = '0') then
            clk6xIndex <= "010";
         elsif ((ff_select = '0' and clk6xIndex = 5) or
                (ff_select = '1' and clk6xIndex = 2)) then
            clk6xIndex <= (others => '0');
         else
            clk6xIndex <= clk6xIndex + 1;
         end if;
      end if;
   end process;

   MaxPakAddr_modified <= (others => '1') when memory_remap = '1' else MaxPakAddr;
   cart_reset_effective <= cart_reset or reset;
   cart_reset_out <= cart_reset_effective;
   -- gba_dma exposes the DMA3 active level for the whole EEPROM bit train.
   slot_dma3 <= debug_dma(6);
   CyclesMissing <= cycles_missing_i;
   CyclesVsyncSpeed <= cycles_vsync_i;

   igba_top : entity work.gba_top
   generic map
   (
      Softmap_GBA_Gamerom_ADDR => Softmap_GBA_Gamerom_ADDR,
      Softmap_GBA_FLASH_ADDR   => Softmap_GBA_FLASH_ADDR,
      Softmap_GBA_EEPROM_ADDR  => Softmap_GBA_EEPROM_ADDR,
      Softmap_SaveState_ADDR   => 0,
      Softmap_Rewind_ADDR      => 0,
      is_simu                  => is_simu,
      link_enable              => link_enable,
      enable_cheats            => false,
      turbosound               => turbosound
   )
   port map
   (
      clk1x                => clk1x,
      clk6x                => clk6x,
      clk6xIndex           => clk6xIndex_masked,
      ff_select            => ff_select,
      ff_wall_tick         => ff_wall_tick,
      GBA_on               => GBA_on,
      pause                => state_pause,
      ff_pause             => ff_pause,
      ff_parked            => ff_parked,
      allowUnpause         => '1',
      inPause              => ff_paused,
      GBA_lockspeed        => GBA_lockspeed,
      GBA_cputurbo         => GBA_cputurbo,
      GBA_flash_1m         => GBA_flash_1m,
      Underclock           => "00",
      CyclesMissing        => cycles_missing_i,
      CyclesVsyncSpeed     => cycles_vsync_i,
      increaseSSHeaderCount=> '0',
      save_state           => state_save,
      load_state           => state_load,
      interframe_blend     => "00",
      shade_mode           => "000",
      rewind_on            => '0',
      rewind_active        => '0',
      savestate_number     => 0,
      error_cpu            => error_cpu,
      error_memRequ_timeout=> error_memRequ_timeout,
      error_memResp_timeout=> error_memResp_timeout,
      flash_busy           => flash_busy,
      cheat_clear          => '1',
      cheats_enabled       => '0',
      cheat_on             => '0',
      cheat_in             => (others => '0'),
      cheats_active        => open,
      cart_ena             => cart_ena,
      cart_idle            => open,
      cart_32              => cart_32,
      cart_rnw             => cart_rnw,
      cart_addr            => cart_addr,
      cart_writedata       => cart_writedata,
      cart_writedata_hi    => cart_writedata_hi,
      cart_done            => cart_done,
      cart_readdata        => cart_readdata,
      cart_waitcnt         => cart_waitcnt,
      dma_eepromcount      => dma_eepromcount,
      cart_reset           => cart_reset,
      ewram_ena            => ewram_ena,
      ewram_rnw            => ewram_rnw,
      ewram_addr           => ewram_addr,
      ewram_din            => ewram_din,
      ewram_be             => ewram_be,
      ewram_dout           => ewram_dout,
      ewram_done           => ewram_done,
      ewram_fetch_pending  => ewram_fetch_pending,
      SAVE_out_Din         => SAVE_out_Din,
      SAVE_out_Dout        => restore_data,
      SAVE_out_Adr         => SAVE_out_Adr,
      SAVE_out_rnw         => SAVE_out_rnw,
      SAVE_out_ena         => SAVE_out_ena,
      SAVE_out_active      => open,
      SAVE_out_be          => SAVE_out_be,
      SAVE_out_done        => state_ack,
      savestate_bus_ext    => savestate_bus_ext,
      ss_wired_out_ext     => ss_wired_out_ext,
      ss_wired_done_ext    => ss_wired_done_ext,
      bios_wraddr          => bios_wraddr,
      bios_wrdata          => bios_wrdata,
      bios_wr              => bios_wr,
      state_busy           => state_busy,
      state_sleep          => state_sleep_i,
      state_memory_idle    => memory_idle_native,
      state_capture_safe   => capture_safe,
      load_done            => load_done,

      serial_so_out          => serial_so_out,
      serial_so_oe           => serial_so_oe,
      serial_so_in           => serial_so_in,
      serial_si_out          => serial_si_out,
      serial_si_oe           => serial_si_oe,
      serial_si_in           => serial_si_in,
      serial_sd_out          => serial_sd_out,
      serial_sd_oe           => serial_sd_oe,
      serial_sd_in           => serial_sd_in,
      serial_sc_out          => serial_sc_out,
      serial_sc_oe           => serial_sc_oe,
      serial_sc_in           => serial_sc_in,
      serial_link_active     => serial_link_active,
      KeyA                 => KeyA,
      KeyB                 => KeyB,
      KeySelect            => KeySelect,
      KeyStart             => KeyStart,
      KeyRight             => KeyRight,
      KeyLeft              => KeyLeft,
      KeyUp                => KeyUp,
      KeyDown              => KeyDown,
      KeyR                 => KeyR,
      KeyL                 => KeyL,
      KeyPause             => '0',
      GBA_BusAddr          => (others => '0'),
      GBA_BusRnW           => '0',
      GBA_BusACC           => "00",
      GBA_BusWriteData     => (others => '0'),
      GBA_BusReadData      => open,
      GBA_Bus_written      => '0',
      pixel_out_x          => pixel_core_x,
      pixel_out_y          => pixel_core_y,
      pixel_out_addr       => open,
      pixel_out_data       => pixel_core_data,
      pixel_out_we         => pixel_core_we,
      game_sleep           => game_sleep,
      vblank_trigger       => open,
      sound_out_left       => sound_out_left,
      sound_out_right      => sound_out_right,
      debug_cpu_pc         => open,
      debug_cpu_mixed      => open,
      debug_irq            => open,
      debug_dma            => debug_dma,
      debug_mem            => open
   );

   process (save_wired_or)
      variable wired_or : std_logic_vector(31 downto 0);
   begin
      wired_or := save_wired_or(0);
      for i in 1 to (save_wired_or'length - 1) loop
         wired_or := wired_or or save_wired_or(i);
      end loop;
      ss_wired_out_ext <= wired_or;
   end process;
   ss_wired_done_ext <= '0' when save_wired_done = 0 else '1';

   imemorymux_extern : entity work.memorymux_extern
   generic map
   (
      is_simu                  => is_simu,
      Softmap_GBA_Gamerom_ADDR => Softmap_GBA_Gamerom_ADDR,
      Softmap_GBA_FLASH_ADDR   => Softmap_GBA_FLASH_ADDR,
      Softmap_GBA_EEPROM_ADDR  => Softmap_GBA_EEPROM_ADDR
   )
   port map
   (
      clk1x                => clk1x,
      clk6x                => clk6x,
      clk6xIndex           => clk6xIndex_masked,
      ff_select            => ff_select,
      reset                => cart_reset_effective,
      state_restore        => state_restore_latched,
      service_idle         => frontend_idle,
      SramFlashEnable      => SramFlashEnable,
      SaveDataLoaded       => SaveDataLoaded,
      save_initializing    => save_initializing,
      save_boot_cache_valid=> save_boot_cache_valid,
      save_boot_cache_data => save_boot_cache_data,
      error_refresh        => error_refresh,
      flash_busy           => flash_busy,
      savestate_bus        => savestate_bus_ext,
      ss_wired_out         => save_wired_or(0),
      ss_wired_done        => save_wired_done(0),
      cart_ena             => cart_ena,
      cart_32              => cart_32,
      cart_rnw             => cart_rnw,
      cart_addr            => cart_addr,
      cart_writedata       => cart_writedata,
      cart_done            => cart_done,
      cart_readdata        => cart_readdata,
      cart_waitcnt         => cart_waitcnt,
      slot_live            => slot_live,
      slot_bank            => live_bank,
      slot_req             => guest_req,
      slot_addr            => guest_addr,
      slot_rnw             => guest_rnw,
      slot_32              => guest_32,
      slot_wdata           => guest_data,
      slot_done            => slot_done,
      slot_rdata           => slot_rdata,
      cart_writedata_hi    => cart_writedata_hi,
      sensor_gpio          => sensor_gpio,
      sensor_window        => sensor_window,
      sensor_req           => sensor_req,
      sensor_rnw           => sensor_rnw,
      sensor_addr          => sensor_addr,
      sensor_wdata         => sensor_wdata,
      sensor_done          => sensor_done,
      sensor_rdata         => sensor_rdata,
      sdram_Din            => sdram_Din,
      sdram_Adr            => sdram_Adr,
      sdram_rnw            => sdram_rnw,
      sdram_ena            => sdram_ena,
      sdram_cancel         => sdram_cancel,
      sdram_refresh        => sdram_refresh,
      ewram_read_urgent    => fill_inhibit,
      ewram_fetch_pending  => ewram_fetch_pending,
      sdram_Dout           => sdram_Dout,
      sdram_done16         => sdram_done16,
      sdram_done32         => sdram_done32,
      specialmodule        => specialmodule,
      RTC_inuse            => rtc_detected,
      GPIO_readable        => GPIO_readable,
      GPIO_readEna         => GPIO_readEna,
      GPIO_done            => GPIO_done,
      GPIO_Din             => GPIO_Din,
      GPIO_Dout            => GPIO_Dout,
      GPIO_writeEna        => GPIO_writeEna,
      GPIO_addr            => GPIO_addr,
      dma_eepromcount      => dma_eepromcount,
      flash_1m             => GBA_flash_1m,
      MaxPakAddr           => MaxPakAddr_modified,
      memory_remap         => memory_remap,
      save_eeprom          => save_eeprom,
      save_sram            => save_sram,
      save_flash           => save_flash,
      tilt                 => tilt_enable,
      TiltX                => tilt_x,
      TiltY                => tilt_y
   );

   igba_gpioRTCSolarGyro : entity work.gba_gpioRTCSolarGyro
   generic map (rtc_enable => rtc_enable)
   port map
   (
      clk1x                => clk1x,
      ff_elapsed           => ff_elapsed,
      reset                => cart_reset_effective,
      GBA_on               => GBA_on,
      savestate_bus        => savestate_bus_ext,
      ss_wired_out         => save_wired_or(1),
      ss_wired_done        => save_wired_done(1),
      GPIO_readable        => GPIO_readable,
      GPIO_readEna         => GPIO_readEna,
      GPIO_done            => GPIO_done,
      GPIO_Din             => GPIO_Din,
      GPIO_Dout            => GPIO_Dout,
      GPIO_writeEna        => GPIO_writeEna,
      GPIO_addr            => GPIO_addr,
      RTC_title_reset      => RTC_title_reset,
      RTC_timestampNew     => RTC_timestampNew,
      RTC_timestampIn      => RTC_timestampIn,
      RTC_timestampSaved   => RTC_timestampSaved,
      RTC_savedtimeIn      => RTC_savedtimeIn,
      RTC_saveLoaded       => RTC_saveLoaded,
      RTC_timestampOut     => RTC_timestampOut,
      RTC_savedtimeOut     => RTC_savedtimeOut,
      RTC_inuse            => rtc_detected,
      rumble               => rumble,
      AnalogX              => to_signed(0, 8),
      solar_in             => "000"
   );

   igba_gpu_colorshade : entity work.gba_gpu_colorshade
   port map
   (
      clk100         => clk1x,
      shade_mode     => shade_mode,
      pixel_in_x     => pixel_core_x,
      pixel_in_2x    => 0,
      pixel_in_y     => pixel_core_y,
      pixel_in_addr  => pixel_core_y * 240 + pixel_core_x,
      pixel_in_data  => pixel_core_data,
      pixel_in_we    => pixel_core_we,
      pixel_out_x    => open,
      pixel_out_2x   => open,
      pixel_out_y    => open,
      pixel_out_addr => pixel_out_addr,
      pixel_out_data => pixel_out_data,
      pixel_out_we   => pixel_out_we
   );
end architecture;
