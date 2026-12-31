library IEEE;
use IEEE.std_logic_1164.all;  
use IEEE.numeric_std.all;     

library MEM;
use work.pProc_bus_gba.all;
use work.pReg_savestates.all;

entity memorymux_extern is
   generic
   (
      is_simu                  : std_logic;
      Softmap_GBA_Gamerom_ADDR : integer; -- count: 8388608  -- 32 Mbyte Data for GameRom   
      Softmap_GBA_FLASH_ADDR   : integer; -- count:  131072  -- 128/512 Kbyte Data for GBA Flash
      Softmap_GBA_EEPROM_ADDR  : integer  -- count:    8192  -- 8/32 Kbyte Data for GBA EEProm
   );
   port 
   (
      clk1x                : in     std_logic; 
      clk6x                : in     std_logic;
      clk6xIndex           : in     unsigned(2 downto 0);
      ff_select            : in     std_logic := '0';
      reset                : in     std_logic;
      
      SramFlashEnable      : in     std_logic;
      SaveDataLoaded       : in     std_logic;
      save_initializing    : in     std_logic := '0';
      state_restore        : in std_logic := '0';
      service_idle         : out std_logic := '0';
      save_boot_cache_valid: in     std_logic_vector(15 downto 0);
      save_boot_cache_data : in     std_logic_vector(127 downto 0);
      
      error_refresh        : out    std_logic := '0';
      flash_busy           : out    std_logic := '0';
      
      savestate_bus        : in     proc_bus_gb_type;
      ss_wired_out         : out    std_logic_vector(proc_buswidth-1 downto 0) := (others => '0');
      ss_wired_done        : out    std_logic;
      
      cart_ena             : in     std_logic := '0';
      cart_32              : in     std_logic := '0';
      cart_rnw             : in     std_logic := '0';
      cart_addr            : in     std_logic_vector(27 downto 0) := (others => '0');
      cart_writedata       : in     std_logic_vector(7 downto 0) := (others => '0');
      cart_done            : out    std_logic := '0';
      cart_readdata        : out    std_logic_vector(31 downto 0);
      
      cart_waitcnt         : in     std_logic_vector(15 downto 0);

      slot_live            : in     std_logic := '0';
      slot_bank            : in     std_logic := '0';
      slot_req             : out    std_logic := '0';
      slot_addr            : out    std_logic_vector(27 downto 0);
      slot_rnw             : out    std_logic;
      slot_32              : out    std_logic;
      slot_wdata           : out    std_logic_vector(7 downto 0);
      slot_done            : in     std_logic := '0';
      slot_rdata           : in     std_logic_vector(31 downto 0) := (others => '0');

      -- EverDrive GBA PRO sensors for games loaded from SD, served by
      -- edgba_bridge (clk6x). Unused in Play Cartridge mode.
      cart_writedata_hi    : in     std_logic_vector(7 downto 0) := (others => '0');
      sensor_gpio          : in     std_logic := '0'; -- GPIO port 0x80000C4..C8 goes to the cart
      sensor_window        : in     std_logic := '0'; -- diagnostic ROM: 0x8000080..AF to the cart once armed
      sensor_req           : out    std_logic := '0'; -- pulse, fields held until sensor_done
      sensor_rnw           : out    std_logic;
      sensor_addr          : out    std_logic_vector(7 downto 0);  -- ROM halfword index
      sensor_wdata         : out    std_logic_vector(15 downto 0);
      sensor_done          : in     std_logic := '0';
      sensor_rdata         : in     std_logic_vector(15 downto 0) := (others => '0');
                                    
      sdram_Din            : out    std_logic_vector(31 downto 0) := (others => '0');
      sdram_Adr            : buffer std_logic_vector(26 downto 0) := (others => '0');
      sdram_rnw            : out    std_logic := '0';                     
      sdram_ena            : out    std_logic := '0';       
      sdram_cancel         : out    std_logic;       
      ewram_read_urgent    : in     std_logic := '0'; -- phase-qualified 6x scheduling hint
      ewram_fetch_pending  : in     std_logic := '0'; -- sequential native EWRAM fetch intent
      sdram_refresh        : out    std_logic;              
      sdram_Dout           : in     std_logic_vector(31 downto 0);      
      sdram_done16         : in     std_logic;                     
      sdram_done32         : in     std_logic;                   
      
      specialmodule        : in     std_logic;
      RTC_inuse            : in     std_logic := '0';
      GPIO_readable        : in     std_logic;
      GPIO_readEna         : out    std_logic;
      GPIO_done            : in     std_logic;
      GPIO_Din             : in     std_logic_vector(3 downto 0);
      GPIO_Dout            : out    std_logic_vector(3 downto 0);
      GPIO_writeEna        : out    std_logic := '0';
      GPIO_addr            : out    std_logic_vector(1 downto 0);
      
      dma_eepromcount      : in     unsigned(16 downto 0);
      flash_1m             : in     std_logic;
      MaxPakAddr           : in     std_logic_vector(24 downto 0);
      memory_remap         : in     std_logic;
      
      save_eeprom          : out    std_logic := '0';
      save_sram            : out    std_logic := '0';
      save_flash           : out    std_logic := '0';
      
      tilt                 : in     std_logic;
      TiltX                : in     std_logic_vector(11 downto 0); -- cart sensor samples, clk6x
      TiltY                : in     std_logic_vector(11 downto 0)
   );
end entity;

architecture arch of memorymux_extern is
   
   constant busadr_bits   : integer := 27;
   
   type tState1X is
   (
      IDLE1X,
      WAITDATA
   );
   signal state1X : tState1X := IDLE1X;
   
   type tState is
   (
      IDLE,
      WAIT_PHYSICAL,
      WAIT_SENSOR,
      WAIT_SDRAM,
      READAFTERPAK,
      READ_GPIO,
      EEPROMREAD,
      EEPROM_WAITREAD,
      EEPROMWRITE,
      FLASHREAD,
      FLASH_WAITREAD,
      FLASHSRAMWRITEDECIDE1,
      FLASHSRAMWRITEDECIDE2,
      SRAMWRITE,
      FLASHWRITE,
      FLASH_WRITEBLOCK,
      FLASH_BLOCKWAIT
   );
   signal state : tState := IDLE;
   
   signal reset_service          : std_logic := '1';
   signal dma_eepromcount_sys    : unsigned(16 downto 0) := (others => '0');
   signal cart_after_pak_1       : std_logic := '0';
   signal cart_after_pak         : std_logic;
   signal cart_eeprom, cart_eeprom_1 : std_logic;
   signal cart_gpio              : std_logic;
   signal cart_region, cache_region : std_logic;
   signal cart_gpio_1            : std_logic := '0';
   signal slot_selected          : std_logic;
   signal slot_selected_1        : std_logic := '0';
   signal cart_ena_1             : std_logic := '0';
   signal cart_32_1              : std_logic := '0';
   signal cart_rnw_1             : std_logic := '0';
   signal cart_addr_1            : std_logic_vector(27 downto 0) := (others => '0');
   signal cart_writedata_1       : std_logic_vector(7 downto 0) := (others => '0');
   signal cart_writedata_hi_1    : std_logic_vector(7 downto 0) := (others => '0');
   
   signal cart_readdata_6x       : std_logic_vector(31 downto 0) := (others => '0');
   signal eeprom_data_reply      : std_logic := '0';
   signal cart_reply             : std_logic_vector(31 downto 0);
   signal local_done_pending     : std_logic := '0';
   signal local_readdata_pending : std_logic_vector(31 downto 0) := (others => '0');
   
   signal adr_save               : std_logic_vector(27 downto 0);
   signal Dout_save              : std_logic_vector(7 downto 0) := (others => '0');
   
   type tCacheState is
   (
      CACHE_IDLE,
      WAIT_CACHE16,
      WAIT_CACHE32
   );
   signal cacheState : tCacheState := CACHE_IDLE;
   signal main_cache_state : tCacheState := CACHE_IDLE;
   signal main_addr, fill_addr : std_logic_vector(26 downto 0) := (others => '0');
   signal main_ena, fill_candidate, fill_veto, fill_active : std_logic := '0';
   -- Keep the execution-domain reservation at a single service D input.
   -- The other registers here have no dependency on that late CPU decode.
   attribute preserve : boolean;
   attribute preserve of fill_veto : signal is true;
   
   signal cacheEnable            : std_logic:= '0';
   signal cache_valid            : std_logic_vector(0 to 7) := (others => '0');
   type t_cache_data is array(0 to 7) of std_logic_vector(15 downto 0);
   signal cache_data             : t_cache_data := (others => (others => '0'));
   signal cache_next             : unsigned(27 downto 0) := (others => '0');
   signal cart_step              : integer range 2 to 4;
   signal cachecount             : integer range 0 to 8;
   signal cache_fill_ready       : std_logic;
   -- Only the threshold matters to refresh arbitration. Two 4-input
   -- selectors and a combine avoid routing the full popcount to command.
   function at_least_two(bits : std_logic_vector(0 to 3)) return boolean is
   begin
      case bits is
         when "0000" | "0001" | "0010" | "0100" | "1000" => return false;
         when others => return true;
      end case;
   end function;
   signal refresh_has_data : boolean;
   signal refresh_slot, refresh_offer : std_logic;
   signal refresh_candidate : std_logic := '0';
   attribute keep : boolean;
   attribute keep of refresh_slot : signal is true;
   attribute keep of cache_fill_ready : signal is true;
   
   signal cache_index16          : integer range 0 to 7;
   signal cache_index32          : integer range 0 to 7;
   signal cache_hit16            : std_logic;
   signal cache_hit32            : std_logic;
   signal cache_remove           : std_logic := '0';
   signal cache_redirect_1       : std_logic := '0';
   constant CART_ROM_CACHE_ENABLE : std_logic := '1';
   signal gpio_read_enabled      : std_logic;
   signal gpio_read_selected     : std_logic;

   type t_save_cache_data is array(0 to 15) of std_logic_vector(7 downto 0);
   signal save_cache_valid       : std_logic_vector(0 to 15) := (others => '0');
   signal save_cache_data        : t_save_cache_data := (others => (others => '1'));
   signal save_cache_tag         : unsigned(16 downto 4) := (others => '0');
   signal save_cache_addr_1x     : unsigned(16 downto 0);
   signal save_cache_index_1x    : integer range 0 to 15;
   signal save_cache_hit         : std_logic;
   signal save_fill_pending      : std_logic := '0';
                                 
   signal refresh_timer          : unsigned(9 downto 0) := (others => '0');
   signal refresh_due            : boolean;
   
   -- EEPROM
   type tEEPROMSTATE is
   (
      EEPROM_IDLE,
      EEPROM_READADDRESS,
      EEPROM_READDATA,
      EEPROM_READDATA2,
      EEPROM_WRITEDATA
   );
   signal eepromMode : tEEPROMSTATE := EEPROM_IDLE;
   signal eepromBuffer  : std_logic_vector(7 downto 0) := (others => '0');
   signal eepromBits    : unsigned(7 downto 0) := (others => '0');
   signal eepromByte    : unsigned(5 downto 0) := (others => '0');
   signal eepromAddress : unsigned(9 downto 0) := (others => '0');
   signal eeprombitpos  : integer range 0 to 7 := 0;
   signal eeprom_rnw    : std_logic;
   
   -- FLASH
   signal flashDeviceID       : std_logic_vector(7 downto 0);
   signal flashManufacturerID : std_logic_vector(7 downto 0);
   
   type tFLASHSTATE is
   (
      FLASH_READ_ARRAY,
      FLASH_CMD_1,
      FLASH_CMD_2,
      FLASH_AUTOSELECT,
      FLASH_CMD_3,
      FLASH_CMD_4,
      FLASH_CMD_5,
      FLASH_ERASE_COMPLETE,
      FLASH_PROGRAM,
      FLASH_SETBANK
   );
   signal flashState      : tFLASHSTATE := FLASH_READ_ARRAY;
   signal flashReadState  : tFLASHSTATE := FLASH_READ_ARRAY;
   signal flashbank       : std_logic := '0';
   signal flashNotSRam    : std_logic := '0';
   signal flashSRamdecide : std_logic := '0';
   signal flash_addr_5555, flash_addr_2aaa, flash_addr_zero : boolean;
   signal save_touched_6x : std_logic := '0';
   signal save_touched_half : std_logic := '0';
   attribute preserve of save_touched_half : signal is true;
   signal save_touched_1x_meta : std_logic := '0';
   signal save_touched_1x : std_logic := '0';
   
   signal flash_saveaddr  : std_logic_vector(busadr_bits-1 downto 0);
   signal flash_savecount : integer range 0 to 131072;
   signal flash_savedata  : std_logic_vector(7 downto 0);
   
   -- tilt
   signal tilt_x : unsigned(11 downto 0);
   signal tilt_y : unsigned(11 downto 0);

   -- The diagnostic window opens after a 0x4544 write to 0x80000AE, so the
   -- BIOS header check still reads the ROM image.
   signal sensor_window_1 : std_logic := '0';
   signal window_armed    : std_logic := '0';
   signal save_readable   : std_logic := '0';
   
   -- savestate
   signal SAVESTATE_EEPROM  : std_logic_vector(31 downto 0);
   signal SAVESTATE_FLASH   : std_logic_vector(16 downto 0);
   
   signal SAVESTATE_EEPROM_BACK : std_logic_vector(31 downto 0);
   signal SAVESTATE_FLASH_BACK  : std_logic_vector(16 downto 0);
   
   type t_ss_wired_or is array(0 to 1) of std_logic_vector(31 downto 0);
   signal save_wired_or        : t_ss_wired_or;   
   signal save_wired_done      : unsigned(0 to 1);
   
   
begin 

   flashDeviceID       <= x"13" when flash_1m = '1' else x"1B"; -- 0x09; for 1m?
   flashManufacturerID <= x"62" when flash_1m = '1' else x"32"; -- 0xc2; for 1m?
   
   -- savestate
   iSAVESTATE_EEPROM : entity work.eProcReg_gba generic map (REG_SAVESTATE_EEPROM) port map (clk1x, savestate_bus, save_wired_or(0), save_wired_done(0), SAVESTATE_EEPROM_BACK, SAVESTATE_EEPROM);
   iSAVESTATE_FLASH  : entity work.eProcReg_gba generic map (REG_SAVESTATE_FLASH ) port map (clk1x, savestate_bus, save_wired_or(1), save_wired_done(1), SAVESTATE_FLASH_BACK , SAVESTATE_FLASH );
   
   process (save_wired_or)
      variable wired_or : std_logic_vector(31 downto 0);
   begin
      wired_or := save_wired_or(0);
      for i in 1 to (save_wired_or'length - 1) loop
         wired_or := wired_or or save_wired_or(i);
      end loop;
      ss_wired_out <= wired_or;
   end process;
   ss_wired_done <= '0' when (save_wired_done = 0) else '1';
   
   SAVESTATE_EEPROM_BACK(7 downto 0)   <= eepromBuffer; 
   SAVESTATE_EEPROM_BACK(15 downto 8)  <= std_logic_vector(eepromBits);   
   SAVESTATE_EEPROM_BACK(21 downto 16) <= std_logic_vector(eepromByte);   
   SAVESTATE_EEPROM_BACK(31 downto 22) <= std_logic_vector(eepromAddress);
   
   SAVESTATE_FLASH_BACK(2 downto 0)   <= std_logic_vector(to_unsigned(eeprombitpos, 3));
   SAVESTATE_FLASH_BACK(3)            <= slot_bank when slot_live = '1' else flashbank;
   SAVESTATE_FLASH_BACK(4)            <= flashNotSRam;   
   SAVESTATE_FLASH_BACK(5)            <= flashSRamdecide;
   SAVESTATE_FLASH_BACK(8  downto 6)  <= std_logic_vector(to_unsigned(tEEPROMSTATE'POS(eepromMode), 3));
   SAVESTATE_FLASH_BACK(12 downto 9)  <= std_logic_vector(to_unsigned(tFLASHSTATE'POS(flashState), 4));
   SAVESTATE_FLASH_BACK(16 downto 13) <= std_logic_vector(to_unsigned(tFLASHSTATE'POS(flashReadState), 4));
   
   -- The execution-domain request register holds the entire write until
   -- completion. GPIO samples its data only on the enabled execution edge.
   GPIO_Dout <= cart_writedata_1(3 downto 0);

   -- The ROM image lives in SDRAM. Keep Game Pak peripherals live, including
   -- the high byte of each GPIO register, even when the ROM was prefetched.
   cart_gpio <= '1' when cart_addr(27 downto 4) = x"80000C" and
      (cart_addr(3 downto 2) = "01" or cart_addr(3 downto 1) = "100") else '0';
   slot_selected <= '1' when slot_live = '1' and
      (cart_addr(27 downto 24) = x"D" or cart_addr(27 downto 25) = "111" or cart_gpio = '1') else '0';

   -- MaxPakAddr is the exclusive limit in DWORDs. Only the last 256
   -- bytes of WS2 select EEPROM on ROMs larger than 16 MiB. Smaller
   -- games and the 1 MiB remap can use the entire high half of WS2.
   cart_after_pak <= '1' when unsigned(cart_addr(24 downto 2)) >= unsigned(MaxPakAddr) else '0';
   cart_eeprom <= '1' when cart_addr(27 downto 24) = x"D" and
      (memory_remap = '1' or unsigned(MaxPakAddr) <= 16#400000# or
       cart_addr(23 downto 8) = x"FFFF") else '0';
   -- SDRAM fills increment linearly. The next byte after a ROM mirror
   -- boundary must instead be fetched from the start of the image.
   cart_region <= cart_addr(20) when memory_remap = '1' else cart_addr(25);

   -- WAITDATA holds the native request bank until the service FSM replies.
   slot_addr  <= cart_addr_1;
   slot_rnw   <= cart_rnw_1;
   slot_32    <= cart_32_1;
   slot_wdata <= cart_writedata_1;

   sensor_addr  <= cart_addr_1(8 downto 1);
   sensor_rnw   <= cart_rnw_1;
   -- The GPIO port is four bits wide.
   sensor_wdata <= x"000" & cart_writedata_1(3 downto 0) when cart_gpio_1 = '1' else
                   cart_writedata_hi_1 & cart_writedata_1;

   cache_index16 <= to_integer(unsigned(cart_addr(3 downto 1)));
   cache_index32 <= to_integer(unsigned(cart_addr(3 downto 1)) + 1);
   cart_step <= 4 when cart_32_1 = '1' else 2;

   -- Select the serial EEPROM bit after the existing response register.
   -- This keeps the 8:1 selector off the SDRAM input path. The bit index
   -- stays fixed until the next request, including on the final byte.
   cart_reply <= (0 => cart_readdata_6x(eeprombitpos), others => '0') when eeprom_data_reply = '1'
                 else cart_readdata_6x;

   -- RTC/GPIO can become readable after these ROM addresses were prefetched.
   -- The live overlay must reach the GPIO service path even on a cache hit.
   gpio_read_enabled <= (specialmodule or RTC_inuse) and GPIO_readable;
   gpio_read_selected <= gpio_read_enabled and cart_gpio;
   
   cache_hit16 <= '1' when (CART_ROM_CACHE_ENABLE = '1' and cache_valid(cache_index16) = '1' and unsigned(cart_addr(27 downto 1)) >= cache_next(27 downto 1) and unsigned(cart_addr(27 downto 1)) < (cache_next(27 downto 1) + 8)) else '0';
   cache_hit32 <= '1' when (CART_ROM_CACHE_ENABLE = '1' and cache_valid(cache_index32) = '1'                                                                 and unsigned(cart_addr(27 downto 1)) < (cache_next(27 downto 1) + 7)) else '0';

   save_cache_addr_1x  <= unsigned(flashBank & cart_addr(15 downto 0));
   save_cache_index_1x <= to_integer(save_cache_addr_1x(3 downto 0));
   save_cache_hit      <= '1' when (save_cache_valid(save_cache_index_1x) = '1' and save_cache_tag = save_cache_addr_1x(16 downto 4)) else '0';

   -- Execution and service rising edges coincide at both speeds. Sample
   -- the sticky flag on the intervening falling edge to avoid a short
   -- hold path while preserving the value seen on each execution edge.
   process (clk6x)
   begin
      if falling_edge(clk6x) then
         save_touched_half <= save_touched_6x;
      end if;
   end process;
   
   process (clk1x)
   begin
      if rising_edge(clk1x) then
         save_touched_1x_meta <= save_touched_half;
         save_touched_1x      <= save_touched_1x_meta;
         -- The tilt registers share the save area and answer without a save
         -- file. Decided here, off the critical path of the read decode.
         save_readable        <= SaveDataLoaded or tilt;
      
         cart_ena_1  <= '0';
         cart_done   <= '0';
         
         cache_remove <= '0';
      
         if (reset = '1') then  
            state1X            <= IDLE1X;
            local_done_pending <= '0';
         else
            if (local_done_pending = '1') then
               local_done_pending <= '0';
               cart_done          <= '1';
               cart_readdata      <= local_readdata_pending;
            end if;

            case (state1X) is
               when IDLE1X =>
                  if (cart_ena = '1') then
                     -- Capture the two wide address comparisons alongside
                     -- their request. Service still launches it on phase 0.
                     cart_after_pak_1 <= cart_after_pak;
                     cart_eeprom_1    <= cart_eeprom;
                     cart_gpio_1      <= cart_gpio;
                     -- cache_next changes only on service phase 0, after
                     -- this edge. Carry the redirect decision with the
                     -- request instead of comparing on the cancel path.
                     if cache_next /= unsigned(cart_addr) then
                        cache_redirect_1 <= '1';
                     else
                        cache_redirect_1 <= '0';
                     end if;
                     cart_addr_1      <= cart_addr;
                     cart_rnw_1       <= cart_rnw;      
                     cart_32_1        <= cart_32;      
                     cart_writedata_1 <= cart_writedata;                  
                     cart_writedata_hi_1 <= cart_writedata_hi;
                     if cart_addr(27 downto 8) = x"80000" and
                        (cart_addr(7 downto 5) = "100" or cart_addr(7 downto 4) = x"A") then
                        sensor_window_1 <= '1';
                     else
                        sensor_window_1 <= '0';
                     end if;
                     slot_selected_1  <= slot_selected;
                     if slot_selected = '1' then
                        state1X    <= WAITDATA;
                        cart_ena_1 <= '1';
                     -- Untouched saves are blank only while reading the array.
                     -- Flash ID commands do not dirty save data, but their
                     -- autoselect response must still reach the Flash engine.
                     elsif (cart_rnw = '1' and (cart_addr(27 downto 24) = x"E" or cart_addr(27 downto 24) = x"F") and
                         (SramFlashEnable = '0' or (save_readable = '0' and save_touched_1x = '0' and flashReadState = FLASH_READ_ARRAY))) then
                        local_done_pending     <= '1';
                        local_readdata_pending <= (others => '1');
                     elsif (cart_rnw = '1' and (cart_addr(27 downto 24) = x"E" or cart_addr(27 downto 24) = x"F") and
                            SramFlashEnable = '1' and flashReadState = FLASH_READ_ARRAY and save_cache_hit = '1') then
                        cart_done <= '1';
                        cart_readdata <= save_cache_data(save_cache_index_1x) &
                                         save_cache_data(save_cache_index_1x) &
                                         save_cache_data(save_cache_index_1x) &
                                         save_cache_data(save_cache_index_1x);
                     elsif (cart_rnw = '1' and gpio_read_selected = '0' and cart_eeprom = '0' and
                            cart_after_pak = '0' and cart_region = cache_region and
                            cache_hit16 = '1' and (cart_32 = '0' or cache_hit32 = '1')) then
                        cart_done        <= '1';
                        if (cart_32 = '1') then
                           cart_readdata <= cache_data(cache_index32) & cache_data(cache_index16);
                        elsif (cart_addr(1) = '1') then
                           cart_readdata <= cache_data(cache_index16) & x"0000";
                        else
                           cart_readdata <= x"0000" & cache_data(cache_index16);
                        end if;
                        cache_remove     <= '1';
                     else
                        state1X          <= WAITDATA;
                        cart_ena_1       <= '1';
                        if cart_rnw = '1' then
                           cache_region <= cart_region;
                        end if;
                     end if;
                  end if;
                  
               when WAITDATA =>
                  if (state = IDLE) then
                     state1X       <= IDLE1X;
                     cart_done     <= '1';
                     if (cart_32_1 = '0' and cart_addr_1(1) = '1') then
                        cart_readdata <= cart_reply(15 downto 0) & cart_reply(31 downto 16);
                     else
                        cart_readdata <= cart_reply;
                     end if;

                     
                  end if;
               
            end case;
         end if;
      end if;
   end process;
   
   process (all)
      variable cachecounter : integer range 0 to 8;
   begin
      cachecounter := 0;
      for i in 0 to 7 loop
         if (cache_valid(i) = '1') then
            cachecounter := cachecounter + 1;
         end if;
      end loop;
      cachecount <= cachecounter;
   end process;
   
   service_idle <= '1' when (state = IDLE and cacheState = CACHE_IDLE and
                             sdram_ena = '0' and cart_ena_1 = '0') else '0';
   refresh_has_data <= at_least_two(cache_valid(0 to 3)) or
                       at_least_two(cache_valid(4 to 7)) or
                       (cache_valid(0 to 3) /= "0000" and cache_valid(4 to 7) /= "0000");
   -- The controller can already be partway through its 780-clock interval
   -- when the guest starts. Offer idle slots from 128 service clocks on.
   -- Choose between a refresh and a speculative fill on phase 0. Both
   -- decisions use the same registered CPU reservation on phase 1, before
   -- the EWRAM bridge captures the request on phase 2. This keeps the
   -- combinational CPU fetch decode off the SDRAM command pins.
   refresh_due <= refresh_timer(9 downto 7) /= "000";
   refresh_slot <= '1' when refresh_due and state = IDLE and cacheState = CACHE_IDLE and
                            clk6xIndex = 0 and (cacheEnable = '0' or refresh_has_data) else '0';
   refresh_offer <= refresh_slot and not (cart_ena_1 or cart_done or cache_remove);
   sdram_refresh <= refresh_candidate and not fill_veto;
                    
   -- Observe eligibility and the CPU veto on the same phase-0 edge.
   -- Select the registered +2 address after that edge, so SDRAM sees
   -- the original request cycle without a CPU path into the address adder.
   fill_active <= '1' when fill_candidate = '1' and fill_veto = '0' else '0';
   sdram_ena   <= main_ena or fill_active;
   sdram_Adr   <= fill_addr when fill_active = '1' else main_addr;
   cacheState  <= WAIT_CACHE16 when fill_active = '1' else main_cache_state;

   -- A speculative request issued during the nine-clock refresh recovery
   -- can sit in the controller queue ahead of a branch target. Skip that
   -- fill opportunity. Foreground reads still launch without this guard.
   cache_fill_ready <= '1' when (cacheState = CACHE_IDLE and cacheEnable = '1' and
                                state = IDLE and clk6xIndex = 0 and cart_ena_1 = '0' and
                                refresh_timer >= 8 and refresh_offer = '0' and ewram_read_urgent = '0' and
                                cachecount <= 6 and (refresh_timer(8) = '0' or cachecount <= 3)) else '0';

   sdram_cancel  <= '1' when (state = IDLE and clk6xIndex = 0 and cart_ena_1 = '1') else 
                    '1' when (cacheState /= CACHE_IDLE and clk6xIndex = 0 and cache_remove = '1' and cache_redirect_1 = '1') else
                    '0';
   
   process (clk6x)
   begin
      if rising_edge(clk6x) then
      
         -- default pulse regs
         save_eeprom     <= '0';
         save_sram       <= '0';
         save_flash      <= '0';
         save_fill_pending <= '0';
         slot_req        <= '0';
         sensor_req      <= '0';
      
         -- Retain the effective state even immediately after a fill.
         -- Cancellation, completion and reset still have their usual priority.
         main_ena         <= '0';
         main_addr        <= sdram_Adr;
         main_cache_state <= cacheState;
         fill_candidate   <= '0';
         fill_veto        <= ewram_fetch_pending;
         refresh_candidate <= refresh_offer;
         fill_addr        <= std_logic_vector(unsigned(sdram_Adr) + 2);
         
         -- Clear on the service edge coincident with the following native
         -- edge: phase 5 at normal speed, phase 2 at double speed. The wrapper
         -- supplies phase 7 while clock switching is masked.
         if ((ff_select = '0' and clk6xIndex = 5) or
             (ff_select = '1' and clk6xIndex = 2)) then
            GPIO_readEna    <= '0';
            GPIO_writeEna   <= '0';
         end if;
         
         error_refresh <= refresh_timer(9);
         -- An urgent EWRAM read can veto the hint in the controller.
         -- Retry at the next idle slot instead of starting a new interval.
         if (reset = '1' or (sdram_refresh = '1' and ewram_read_urgent = '0') or state = FLASH_BLOCKWAIT) then
            refresh_timer <= (others => '0');
         elsif (refresh_timer(9) = '0') then
            refresh_timer <= refresh_timer + 1;
         end if;

         -- tilt
         tilt_x <= unsigned(TiltX);
         tilt_y <= unsigned(TiltY);
      
         -- EEPROMWRITE cannot consume the DMA count until the service
         -- cycle after launch. Keep the decoder and reset fanout local.
         reset_service <= reset;
         dma_eepromcount_sys <= dma_eepromcount;
         if (reset_service = '1' or sensor_window = '0') then
            window_armed <= '0';
         end if;
         if (reset_service = '1') then
            eeprom_data_reply <= '0';
            eepromBuffer      <= SAVESTATE_EEPROM(7 downto 0);
            eepromBits        <= unsigned(SAVESTATE_EEPROM(15 downto 8));
            eepromByte        <= unsigned(SAVESTATE_EEPROM(21 downto 16));
            eepromAddress     <= unsigned(SAVESTATE_EEPROM(31 downto 22));
            eeprombitpos      <= to_integer(unsigned(SAVESTATE_FLASH(2 downto 0)));
                              
            flashbank         <= SAVESTATE_FLASH(3);
            flashNotSRam      <= SAVESTATE_FLASH(4);
            flashSRamdecide   <= SAVESTATE_FLASH(5);
                              
            eepromMode        <= tEEPROMSTATE'VAL(to_integer(unsigned(SAVESTATE_FLASH(8 downto 6))));
            flashState        <= tFLASHSTATE'VAL(to_integer(unsigned(SAVESTATE_FLASH(12 downto 9))));
            flashReadState    <= tFLASHSTATE'VAL(to_integer(unsigned(SAVESTATE_FLASH(16 downto 13))));
            -- Battery saves outlive core resets and savestate restores.
            -- Only a new import makes the boot snapshot authoritative again.
            if save_initializing = '1' then
               save_touched_6x <= '0';
            end if;
                              
            state             <= IDLE;
            cacheEnable       <= '0';
            cache_valid       <= (others => '0');
            main_cache_state        <= CACHE_IDLE;
            save_cache_tag    <= (others => '0');
            for i in 0 to 15 loop
               if state_restore = '1' or save_touched_6x = '1' or tilt = '1' then save_cache_valid(i) <= '0';
               else save_cache_valid(i) <= save_boot_cache_valid(i); end if;
               save_cache_data(i)  <= save_boot_cache_data(i * 8 + 7 downto i * 8);
            end loop;
                              
            
         else
         
         
            -- Fan out the registered reply instead of the SDRAM input.
            -- WAITDATA must observe IDLE before it can issue a new access,
            -- so the bank and address still belong to the completed read.
            if save_fill_pending = '1' then
               if save_cache_tag /= unsigned(flashBank & adr_save(15 downto 4)) then
                  save_cache_valid <= (others => '0');
               end if;
               save_cache_tag <= unsigned(flashBank & adr_save(15 downto 4));
               save_cache_valid(to_integer(unsigned(adr_save(3 downto 0)))) <= '1';
               save_cache_data(to_integer(unsigned(adr_save(3 downto 0)))) <= cart_readdata_6x(7 downto 0);
            end if;

            fill_candidate <= cache_fill_ready;

            case (cacheState) is
               when CACHE_IDLE => null;

               when WAIT_CACHE16 =>
                  if (sdram_cancel = '1') then
                     main_cache_state <= CACHE_IDLE;
                     main_addr  <= std_logic_vector(unsigned(sdram_Adr) - 2);
                  elsif (sdram_done16 = '1') then
                     if (sdram_Adr(1) = '0') then
                        main_cache_state <= WAIT_CACHE32;
                        main_addr <= std_logic_vector(unsigned(sdram_Adr) + 2);
                     else
                        main_cache_state <= CACHE_IDLE;
                     end if;
                     cache_valid(to_integer(unsigned(sdram_Adr(3 downto 1)))) <= '1';
                     cache_data(to_integer(unsigned(sdram_Adr(3 downto 1))))  <= sdram_Dout(15 downto 0); 
                  end if;
                  
               when WAIT_CACHE32 =>
                  if (sdram_done32 = '1') then
                     main_cache_state <= CACHE_IDLE;
                     if (cache_valid /= x"FF") then -- prevent exceeding 8 cached words, rather drop it
                        cache_valid(to_integer(unsigned(sdram_Adr(3 downto 1)))) <= '1';
                        cache_data(to_integer(unsigned(sdram_Adr(3 downto 1))))  <= sdram_Dout(31 downto 16); 
                     end if;
                  end if;   
               
            end case;
            
            if (clk6xIndex = 0 and cache_remove = '1') then
               cache_next <= unsigned(cart_addr_1) + cart_step;
               cache_valid(to_integer(unsigned(cart_addr_1(3 downto 1)))) <= '0';
               if (cart_32_1 = '1') then
                  cache_valid(to_integer(unsigned(cart_addr_1(3 downto 1))) + 1) <= '0';
               end if;
               if (cache_redirect_1 = '1') then
                  -- A redirect takes precedence over any sequential fill.
                  -- It always issues, even when the CPU veto is asserted.
                  fill_candidate <= '0';
                  cache_valid <= (others => '0');
                  main_cache_state <= WAIT_CACHE16;
                  main_ena  <= '1';
   
                  -- Refill from the new head. Re-reading a consumed upper
                  -- halfword would alias the last slot of the next window.
                  if (memory_remap = '1') then
                     main_addr <= std_logic_vector(to_unsigned(Softmap_GBA_Gamerom_ADDR, busadr_bits) + unsigned(cart_addr_1(19 downto 0)) + cart_step);
                  else
                     main_addr <= std_logic_vector(to_unsigned(Softmap_GBA_Gamerom_ADDR, busadr_bits) + unsigned(cart_addr_1(24 downto 0)) + cart_step);
                  end if; 
               end if;
            end if;
            
            case state is
            
               when IDLE =>
               
                  flash_busy  <= '0';
               
                  if (cart_ena_1 = '1' and clk6xIndex = 0) then
                     eeprom_data_reply <= '0';
                  
                     main_cache_state  <= CACHE_IDLE;
                     
                     adr_save    <= cart_addr_1;
                     Dout_save   <= cart_writedata_1;
      
                     if slot_selected_1 = '1' then
                        cacheEnable <= '0';
                        cache_valid <= (others => '0');
                        slot_req    <= '1';
                        state       <= WAIT_PHYSICAL;
                     -- Never cached: only a read of 0x8000070..7F could
                     -- prefetch into the window, and the cache is dropped here.
                     elsif window_armed = '1' and sensor_window_1 = '1' then
                        cacheEnable <= '0';
                        cache_valid <= (others => '0');
                        sensor_req  <= '1';
                        state       <= WAIT_SENSOR;
                     elsif (cart_rnw_1 = '1') then  -- read
                     
                        cacheEnable <= '0';
                        sdram_rnw   <= '1';
                        cache_valid <= (others => '0');
                        cache_next  <= unsigned(cart_addr_1) + cart_step;
      
                        case (cart_addr_1(27 downto 24)) is
                        
                           when x"8" | x"9" | x"A" | x"B" | x"C" | x"D" =>
                              if cart_eeprom_1 = '1' then
                                 state <= EEPROMREAD;
                              elsif gpio_read_enabled = '1' and cart_gpio_1 = '1' and sensor_gpio = '1' then
                                 state        <= WAIT_SENSOR;
                                 sensor_req   <= '1';
                              elsif gpio_read_enabled = '1' and cart_gpio_1 = '1' then
                                 state        <= READ_GPIO;
                                 GPIO_readEna <= '1';
                                 GPIO_addr    <= std_logic_vector(unsigned(cart_addr_1(2 downto 1)) - 2);
                              elsif (cart_after_pak_1 = '1') then
                                 state <= READAFTERPAK;
                              else
                                 main_ena   <= '1';
                                 state       <= WAIT_SDRAM;
                                 cacheEnable <= CART_ROM_CACHE_ENABLE;
                              end if;
                              
                              if (memory_remap = '1') then
                                 main_addr <= std_logic_vector(to_unsigned(Softmap_GBA_Gamerom_ADDR, busadr_bits) + unsigned(cart_addr_1(19 downto 0)));
                              else
                                 main_addr <= std_logic_vector(to_unsigned(Softmap_GBA_Gamerom_ADDR, busadr_bits) + unsigned(cart_addr_1(24 downto 0)));
                              end if;  
                              
         
                           when x"E" | x"F" =>
                              state <= FLASHREAD; 
                           
                           when others => null;
                           
                        end case;
                        
                     else -- write
                     
                        case (cart_addr_1(27 downto 24)) is
                           when x"8" =>
                              state      <= IDLE; 
                              -- Observe commands even when a hack retains a
                              -- non-RTC game ID. Reads stay ROM until detected.
                              if (cart_gpio_1 = '1') then
                                 GPIO_writeEna <= '1';
                                 GPIO_addr     <= std_logic_vector(unsigned(cart_addr_1(2 downto 1)) - 2);
                                 -- The local port keeps the direction and
                                 -- read-enable state. The cart gets the write too.
                                 if sensor_gpio = '1' then
                                    sensor_req <= '1';
                                    state      <= WAIT_SENSOR;
                                 end if;
                              end if;
                              if sensor_window = '1' and sensor_window_1 = '1' and cart_addr_1(3 downto 0) = x"E" and
                                 cart_addr_1(5) = '1' and cart_writedata_hi_1 = x"45" and cart_writedata_1 = x"44" then
                                 window_armed <= '1';
                                 cacheEnable  <= '0';
                                 cache_valid  <= (others => '0');
                              end if;
                           
                           when x"D" => 
                              cacheEnable <= '0';
                              cache_valid <= (others => '0');
                              if cart_eeprom_1 = '1' then
                                 state <= EEPROMWRITE;
                              end if;
                              
                           when x"E" | x"F" => 
                              cacheEnable <= '0';
                              cache_valid <= (others => '0');
                              state       <= FLASHSRAMWRITEDECIDE1;
                              flash_busy  <= '1';
                              
                           when others => 
                              state <= IDLE;
      
                        end case;
                        
                     end if;
                  
                  end if;
                  
               when WAIT_PHYSICAL =>
                  if slot_done = '1' then
                     -- The usual WAITDATA swap places a single halfword
                     -- from bits 15:0 into the addressed lane.
                     cart_readdata_6x <= slot_rdata;
                     state <= IDLE;
                  end if;

               when WAIT_SENSOR =>
                  if sensor_done = '1' then
                     if cart_gpio_1 = '1' then
                        cart_readdata_6x <= x"0000000" & sensor_rdata(3 downto 0);
                     else
                        cart_readdata_6x <= x"0000" & sensor_rdata;
                     end if;
                     state <= IDLE;
                  end if;

               -- reading
               when WAIT_SDRAM =>
                  if (cart_32_1 = '1' and sdram_done32 = '1') then 
                     state            <= IDLE;
                     cart_readdata_6x <= sdram_Dout;
                     main_addr        <= std_logic_vector(unsigned(sdram_Adr) + 2);
                  elsif (cart_32_1 = '0' and sdram_done16 = '1') then
                     state      <= IDLE;
                     cart_readdata_6x <= x"0000" & sdram_Dout(15 downto 0); 
                     if (cacheEnable = '1' and sdram_Adr(1) = '0' and sdram_rnw = '1') then
                        main_cache_state <= WAIT_CACHE32;
                        main_addr  <= std_logic_vector(unsigned(sdram_Adr) + 2);
                     end if;
                  end if;
                  
               when READAFTERPAK =>
                  state             <= IDLE;
                  cart_readdata_6x  <= std_logic_vector(unsigned(adr_save(16 downto 1)) + 1) & adr_save(16 downto 1);
                  
               when READ_GPIO =>
                  if (GPIO_done = '1') then
                     state          <= IDLE; 
                     cart_readdata_6x  <= x"0000000" & GPIO_Din;
                  end if;
                  
               ----- writing
               when EEPROMREAD =>
                  case (eepromMode) is
                     when EEPROM_IDLE | EEPROM_READADDRESS | EEPROM_WRITEDATA =>
                        cart_readdata_6x <= x"00000001";
                        state            <= IDLE;  
                        
                     when EEPROM_READDATA =>
                           if (eepromBits < 3) then
                              eepromBits <= eepromBits + 1;
                           else
                              eepromMode <= EEPROM_READDATA2;
                              eepromBits <= (others => '0');
                              eepromByte <= (others => '0');
                           end if;
                           cart_readdata_6x <= (others => '0');
                           state            <= IDLE; 
                           
                     when EEPROM_READDATA2 =>
                        state        <= EEPROM_WAITREAD;
                        main_addr  <= std_logic_vector(to_unsigned(Softmap_GBA_EEPROM_ADDR, busadr_bits) + resize((eepromAddress * 8 + eepromByte) * 4, busadr_bits));
                        sdram_rnw  <= '1';
                        main_ena  <= '1';
                        eeprombitpos <= 7 - to_integer((eepromBits(2 downto 0)));
                        eepromBits <= eepromBits + 1;
                        if (eepromBits(2 downto 0) = "111") then
                           eepromByte <= eepromByte + 1;
                        end if;
                        if (eepromBits = x"3F") then
                           eepromMode <= EEPROM_IDLE;
                        end if;
   
                     when others => 
                        cart_readdata_6x <= (others => '0');
                        state            <= IDLE;  
                  end case;
                  
               when EEPROM_WAITREAD =>
                  if (sdram_done16 = '1') then
                     cart_readdata_6x <= x"000000" & sdram_Dout(7 downto 0);
                     eeprom_data_reply <= '1';
                     state <= IDLE;
                  end if;
               
               when EEPROMWRITE => 
                  if (dma_eepromcount_sys = 0) then
                     state <= IDLE;
                  else
                     case (eepromMode) is
                        when EEPROM_IDLE =>
                           eepromByte   <= (others => '0');
                           eepromBits   <= to_unsigned(1, eepromBits'length);
                           eepromBuffer <= "0000000" & Dout_save(0);
                           eepromMode   <= EEPROM_READADDRESS;
                           state        <= IDLE;
   
                        when EEPROM_READADDRESS =>
                           state        <= IDLE; 
                           eepromBuffer <= eepromBuffer(6 downto 0) & Dout_save(0);
                           eepromBits   <= eepromBits + 1;
                           if (eepromBits(2 downto 0) = "111") then
                              eepromByte <= eepromByte + 1;
                           end if;
                           
                           if (eepromBits = 1) then
                              eeprom_rnw <= Dout_save(0);
                           end if;
                        
                           if (dma_eepromcount_sys = 16#11# or dma_eepromcount_sys = 16#51#) then
                              if (eepromBits >= 2 and eepromBits <= 15) then
                                 eepromAddress <= eepromAddress(8 downto 0) & Dout_save(0);
                              end if;
                           else
                              if (eepromBits >= 2 and eepromBits <= 7) then
                                 eepromAddress <= "0000" & eepromAddress(4 downto 0) & Dout_save(0);
                              end if;
                           end if;
                           
                           if ((dma_eepromcount_sys = 16#11# or dma_eepromcount_sys = 16#51#) and eepromBits = 16) or 
                              ((dma_eepromcount_sys /= 16#11# and dma_eepromcount_sys /= 16#51#) and eepromBits = 8)
                           then
                              --eepromInUse = true;
                              if (eeprom_rnw = '0') then
                                 eepromBuffer <= "0000000" & Dout_save(0);
                                 eepromBits   <= to_unsigned(1, eepromBits'length);
                                 eepromByte   <= (others => '0');
                                 eepromMode   <= EEPROM_WRITEDATA;
                              else
                                 eepromMode <= EEPROM_READDATA;
                                 eepromByte <= (others => '0');
                                 eepromBits <= (others => '0');
                              end if;
                           end if;
   
                        when EEPROM_READDATA | EEPROM_READDATA2 =>
                           -- should we reset here?
                           eepromMode   <= EEPROM_IDLE;
                           state        <= IDLE; 
                           
                        when EEPROM_WRITEDATA =>
                           eepromBuffer <= eepromBuffer(6 downto 0) & Dout_save(0);
                           eepromBits   <= eepromBits + 1;
                           if (eepromBits(2 downto 0) = "000") then
                              eepromByte <= eepromByte + 1;
                              sdram_Din  <= x"000000" & eepromBuffer;
                              main_addr  <= std_logic_vector(to_unsigned(Softmap_GBA_EEPROM_ADDR, busadr_bits) + resize((eepromAddress * 8 + eepromByte) * 4, busadr_bits));
                              sdram_rnw  <= '0';
                              main_ena  <= '1';
                              save_eeprom  <= '1';
                              save_touched_6x <= '1';
                              state        <= WAIT_SDRAM;
                           else
                              state <= IDLE; 
                           end if;
                           
                           if (eepromBits = 16#40#) then
                              eepromMode <= EEPROM_IDLE;
                              eepromByte <= (others => '0');
                              eepromBits <= (others => '0');
                           end if;
   
                     end case;
                  end if;
               
               when FLASHREAD =>
                  state            <= IDLE; 
                  cart_readdata_6x <= (others => '0');
                  
                  if (tilt = '1') then
                  
                     if (adr_save = x"E008200") then cart_readdata_6x(7 downto 0) <= std_logic_vector(tilt_x( 7 downto 0)); end if;
                     if (adr_save = x"E008300") then cart_readdata_6x(3 downto 0) <= std_logic_vector(tilt_x(11 downto 8)); cart_readdata_6x(7) <= '1'; end if; -- bit 7 for sampling done
                     if (adr_save = x"E008400") then cart_readdata_6x(7 downto 0) <= std_logic_vector(tilt_y( 7 downto 0)); end if;
                     if (adr_save = x"E008500") then cart_readdata_6x(3 downto 0) <= std_logic_vector(tilt_y(11 downto 8)); end if;
                  
                  elsif (SramFlashEnable = '0') then
                     
                     cart_readdata_6x <= (others => '1');
                     
                  else
                  
                     case (flashReadState) is
                        when FLASH_READ_ARRAY =>
                           state        <= FLASH_WAITREAD;
                           main_addr  <= std_logic_vector(to_unsigned(Softmap_GBA_FLASH_ADDR, busadr_bits) + resize(4 * unsigned((flashBank & adr_save(15 downto 0))), busadr_bits));
                           sdram_rnw  <= '1';
                           main_ena  <= '1';
                           
                        when FLASH_AUTOSELECT => 
                           if (adr_save(7 downto 0) = x"00") then
                              cart_readdata_6x <= flashManufacturerID & flashManufacturerID & flashManufacturerID & flashManufacturerID;
                           elsif (adr_save(7 downto 0) = x"01") then
                              cart_readdata_6x <= flashDeviceID & flashDeviceID & flashDeviceID & flashDeviceID;
                           end if;
                           
                        when FLASH_ERASE_COMPLETE =>
                           flashState        <= FLASH_READ_ARRAY;
                           flashReadState    <= FLASH_READ_ARRAY;
                           cart_readdata_6x  <= (others => '1');
                           
                        when others => null;
                     end case;
                  
                  end if;
                  
               when FLASH_WAITREAD =>
                  if (sdram_done16 = '1') then
                     cart_readdata_6x <= sdram_Dout(15 downto 0) & sdram_Dout(15 downto 0);
                     save_fill_pending <= '1';
                     state            <= IDLE;
                  end if;
               
               when FLASHSRAMWRITEDECIDE1 =>
                  -- Tilt games save to EEPROM. Their writes here are the
                  -- sensor latch and must not reach the save file.
                  if (SramFlashEnable = '0' or tilt = '1') then
                     state           <= IDLE;
                  else
                     state           <= FLASHSRAMWRITEDECIDE2;
                     flashSRamdecide <= '1';
                     if (flashSRamdecide = '0' and adr_save = x"e005555") then
                        flashNotSRam <= '1';
                     end if;
                  end if;
                  
               when FLASHSRAMWRITEDECIDE2 =>
                  -- Decode in the existing decision cycle to keep the
                  -- wide address comparisons out of the flash state logic.
                  flash_addr_5555 <= adr_save(15 downto 0) = x"5555";
                  flash_addr_2aaa <= adr_save(15 downto 0) = x"2AAA";
                  flash_addr_zero <= adr_save(15 downto 0) = x"0000";
                  if (flashNotSRam = '1') then
                     state <= FLASHWRITE;
                  else
                     state <= SRAMWRITE;
                  end if;
               
               when SRAMWRITE => 
                  sdram_Din  <= x"000000" & Dout_save(7 downto 0);
                  main_addr  <= std_logic_vector(to_unsigned(Softmap_GBA_FLASH_ADDR, busadr_bits) + resize(4 * unsigned(adr_save(15 downto 0)), busadr_bits));
                  sdram_rnw  <= '0';
                  main_ena  <= '1';
                  save_sram    <= '1';
                  save_touched_6x <= '1';
                  if (save_cache_tag = unsigned(flashBank & adr_save(15 downto 4))) then
                     save_cache_valid(to_integer(unsigned(adr_save(3 downto 0)))) <= '1';
                     save_cache_data(to_integer(unsigned(adr_save(3 downto 0))))  <= Dout_save(7 downto 0);
                  end if;
                  state        <= WAIT_SDRAM;
               
               when FLASHWRITE =>
                  -- only default, maybe overwritten
                  state <= IDLE;
               
                  case (flashState) is
                     when FLASH_READ_ARRAY =>
                        if (flash_addr_5555 and Dout_save(7 downto 0) = x"AA") then
                              flashState <= FLASH_CMD_1;
                        end if;
                        
                     when FLASH_CMD_1 =>
                        if (flash_addr_2aaa and Dout_save(7 downto 0) = x"55") then
                           flashState <= FLASH_CMD_2;
                        else
                           flashState <= FLASH_READ_ARRAY;
                        end if;
                        
                     when FLASH_CMD_2 =>
                        if flash_addr_5555 then
                           if (Dout_save(7 downto 0) = x"90") then
                              flashState     <= FLASH_AUTOSELECT;
                              flashReadState <= FLASH_AUTOSELECT;
                           elsif (Dout_save(7 downto 0) = x"80") then
                              flashState <= FLASH_CMD_3;
                           elsif (Dout_save(7 downto 0) = x"F0") then
                              flashState     <= FLASH_READ_ARRAY;
                              flashReadState <= FLASH_READ_ARRAY;
                           elsif (Dout_save(7 downto 0) = x"A0") then
                              flashState <= FLASH_PROGRAM;
                           elsif (Dout_save(7 downto 0) = x"B0" and flash_1m = '1') then
                              flashState <= FLASH_SETBANK;
                           else
                              flashState     <= FLASH_READ_ARRAY;
                              flashReadState <= FLASH_READ_ARRAY;
                           end if;
                        else
                           flashState     <= FLASH_READ_ARRAY;
                           flashReadState <= FLASH_READ_ARRAY;
                        end if;
                        
                     when FLASH_CMD_3 =>
                        if (flash_addr_5555 and Dout_save(7 downto 0) = x"AA") then
                           flashState <= FLASH_CMD_4;
                        else
                           flashState     <= FLASH_READ_ARRAY;
                           flashReadState <= FLASH_READ_ARRAY;
                        end if;
                        
                     when FLASH_CMD_4 =>
                        if (flash_addr_2aaa and Dout_save(7 downto 0) = x"55") then
                           flashState <= FLASH_CMD_5;
                        else
                           flashState     <= FLASH_READ_ARRAY;
                           flashReadState <= FLASH_READ_ARRAY;
                        end if;
                     
                     when FLASH_CMD_5 => -- SECTOR ERASE
                        if (Dout_save(7 downto 0) = x"30") then
                           save_cache_valid <= (others => '0');
                           flash_saveaddr  <= std_logic_vector(to_unsigned(Softmap_GBA_FLASH_ADDR, busadr_bits));
                           flash_saveaddr(13 downto  0) <= (others => '0');
                           flash_saveaddr(17 downto 14) <= adr_save(15 downto 12);
                           flash_saveaddr(18) <= flashBank;
                           flash_savecount <= 4096;
                           flash_savedata  <= (others => '1');
                           state           <= FLASH_WRITEBLOCK;
                           flashReadState <= FLASH_ERASE_COMPLETE;
                        elsif (Dout_save(7 downto 0) = x"10") then -- CHIP ERASE
                           save_cache_valid <= (others => '0');
                           flash_saveaddr  <= std_logic_vector(to_unsigned(Softmap_GBA_FLASH_ADDR, busadr_bits));
                           -- A full imported save can be larger than the chip
                           -- visible to this ROM. Preserve any hidden bank.
                           if flash_1m = '1' then
                              flash_savecount <= 131072;
                           else
                              flash_savecount <= 65536;
                           end if;
                           flash_savedata  <= (others => '1');
                           state           <= FLASH_WRITEBLOCK;
                           flashReadState  <= FLASH_ERASE_COMPLETE;
                        else
                           flashState     <= FLASH_READ_ARRAY;
                           flashReadState <= FLASH_READ_ARRAY;
                        end if;
                        
                     when FLASH_AUTOSELECT =>
                        if (Dout_save(7 downto 0) = x"F0") then
                           flashState     <= FLASH_READ_ARRAY;
                           flashReadState <= FLASH_READ_ARRAY;
                        elsif (flash_addr_5555 and Dout_save(7 downto 0) = x"AA") then
                           flashState <= FLASH_CMD_1;
                        else
                           flashState     <= FLASH_READ_ARRAY;
                           flashReadState <= FLASH_READ_ARRAY;
                        end if;
                     
                     when FLASH_PROGRAM =>
                        flash_saveaddr  <= std_logic_vector(to_unsigned(Softmap_GBA_FLASH_ADDR, busadr_bits) + resize(4 * unsigned((flashBank & adr_save(15 downto 0))), busadr_bits));
                        flash_savecount <= 1;
                        flash_savedata  <= Dout_save(7 downto 0);
                        if (save_cache_tag = unsigned(flashBank & adr_save(15 downto 4))) then
                           save_cache_valid(to_integer(unsigned(adr_save(3 downto 0)))) <= '1';
                           save_cache_data(to_integer(unsigned(adr_save(3 downto 0))))  <= Dout_save(7 downto 0);
                        end if;
                        state           <= FLASH_WRITEBLOCK;
                        flashState      <= FLASH_READ_ARRAY;
                        flashReadState  <= FLASH_READ_ARRAY;
                        
                     when FLASH_SETBANK =>
                        if flash_addr_zero then
                           flashBank <= Dout_save(0);
                        end if;
                        flashState     <= FLASH_READ_ARRAY;
                        flashReadState <= FLASH_READ_ARRAY;
                     
                     when others => null;
                     
                  end case;
                  
               when FLASH_WRITEBLOCK =>
                  sdram_Din         <= x"000000" & flash_savedata;
                  main_addr         <= flash_saveaddr;
                  sdram_rnw         <= '0';
                  main_ena         <= '1';
                  save_flash        <= '1';               
                  save_touched_6x   <= '1';
                  state             <= FLASH_BLOCKWAIT;
                  flash_saveaddr    <= std_logic_vector(unsigned(flash_saveaddr) + 4);
                  flash_savecount   <= flash_savecount - 1;
               
               when FLASH_BLOCKWAIT =>
                  if (sdram_done16 = '1') then
                     if (flash_savecount = 0) then
                        state <= IDLE;
                     else
                        state <= FLASH_WRITEBLOCK;
                     end if;
                  end if;
                  
            end case;
            
         end if;
      
      end if;
   end process;
   

end architecture;
