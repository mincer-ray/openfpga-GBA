library IEEE;
use IEEE.std_logic_1164.all;  
use IEEE.numeric_std.all;     

library MEM;

use work.pProc_bus_gba.all;
use work.pReg_savestates.all;

entity gba_savestates is
   generic
   (
      Softmap_GBA_FLASH_ADDR   : integer; -- count:  131072  -- 128/512 Kbyte Data for GBA Flash
      Softmap_GBA_EEPROM_ADDR  : integer; -- count:    8192  -- 8/32 Kbyte Data for GBA EEProm 
      is_simu                  : std_logic := '0'
   );
   port 
   (
      clk                    : in     std_logic;  
      gb_on                  : in     std_logic;
      reset                  : out    std_logic := '0';
      register_reset         : out    std_logic := '0';

      load_done              : out    std_logic := '0';
      
      increaseSSHeaderCount  : in     std_logic;  
      save                   : in     std_logic;  
      load                   : in     std_logic;
      multiboot              : in     std_logic := '0'; -- start in EWRAM at the first gb_on rise
      savestate_address      : in     integer;
      savestate_busy         : out    std_logic;
      
      internal_bus_out       : buffer proc_bus_gb_type := ((others => '0'), (others => '0'), '0', '0', "00", "0000", '0'); 
      wired_out              : in     std_logic_vector(proc_buswidth-1 downto 0) := (others => '0');
      wired_done             : in     std_logic;     
      
      loading_savestate      : out    std_logic := '0';
      saving_savestate       : out    std_logic := '0';
      sleep_savestate        : out    std_logic := '0';
      pause_active           : in     std_logic;
      memory_idle            : in     std_logic := '1';
      
      gb_bus                 : in      proc_bus_gb_type;      
       
      SAVE_BusAddr           : buffer std_logic_vector(27 downto 0);
      SAVE_BusRnW            : out    std_logic;
      SAVE_BusACC            : out    std_logic_vector(1 downto 0);
      SAVE_BusWriteData      : out    std_logic_vector(31 downto 0);
      SAVE_Bus_ena           : out    std_logic := '0';
      
      SAVE_BusReadData       : in     std_logic_vector(31 downto 0);
      SAVE_BusReadDone       : in     std_logic;
      
      bus_out_Din            : out    std_logic_vector(63 downto 0) := (others => '0');
      bus_out_Dout           : in     std_logic_vector(63 downto 0);
      bus_out_Adr            : buffer std_logic_vector(25 downto 0) := (others => '0');
      bus_out_rnw            : out    std_logic := '0';
      bus_out_ena            : out    std_logic := '0';
      bus_out_active         : out    std_logic := '0'; 
      bus_out_be             : out    std_logic_vector(7 downto 0) := (others => '0');
      bus_out_done           : in     std_logic;
      capture_safe           : in     std_logic := '1'
   );
end entity;

architecture arch of gba_savestates is

   constant STATESIZE      : integer := 16#18346#;
   -- Pocket accuracy state v1. The byte count matches master, but timer
   -- prescaler state does not. A distinct header also makes master reject
   -- these images instead of silently treating them as its own format.
   constant STATE_FORMAT   : std_logic_vector(31 downto 0) := x"47424131";
   constant MASTER_FORMAT  : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(STATESIZE, 32));
   
   constant HEADERCOUNT    : integer := 2;
   constant INTERNALSCOUNT : integer := 68;
   constant REGISTERCOUNT  : integer := 256;

   -- Master and GBA1 share the body layout. Read ahead in the staged image
   -- only on legacy loads, so every destination still gets one write.
   constant TIMER_CONTROL  : natural := INTERNALSCOUNT + 16#100# / 4;
   constant LIVE_SPSR      : natural := REG_SAVESTATE_REGS.Adr + 17;
   signal legacy           : boolean := false;
   signal spsr_bank        : natural range 0 to 63;
   signal active_spsr      : std_logic_vector(31 downto 0);
   signal timer_pair       : natural range 0 to 1;
   signal divisor_lo, divisor_hi, best_divisor : unsigned(1 downto 0);
   signal shared_phase     : std_logic_vector(9 downto 0);

   -- Master wrote the live SPSR back to its bank on exception exit.
   -- GBA1 uses the bank directly. User and System have no SPSR to replace.
   function exception_bank(mode : std_logic_vector(3 downto 0)) return natural is
   begin
      case mode is
         when x"1" => return REG_SAVESTATE_REGS_1_17.Adr; -- FIQ
         when x"2" => return REG_SAVESTATE_REGS_2_17.Adr; -- IRQ
         when x"3" => return REG_SAVESTATE_REGS_3_17.Adr; -- Supervisor
         when x"7" => return REG_SAVESTATE_REGS_4_17.Adr; -- Abort
         when x"B" => return REG_SAVESTATE_REGS_5_17.Adr; -- Undefined
         when others => return LIVE_SPSR;
      end case;
   end function;

   function import_word(index : natural; data, spsr : std_logic_vector(31 downto 0);
                        bank : natural; phase : std_logic_vector(9 downto 0)) return std_logic_vector is
      variable result : std_logic_vector(31 downto 0) := data;
   begin
      if index = bank and bank /= LIVE_SPSR then
         result := spsr;
      elsif index = REG_SAVESTATE_CPUMIXED.Adr then
         result(REG_SAVESTATE_STOP.lower) := '0'; -- Master saved HALT only.
      elsif index >= REG_SAVESTATE_TIMER.Adr and index < REG_SAVESTATE_TIMER.Adr + 4 then
         -- Master applies timer_on_next (bit 1) on the next cycle batch.
         result := (others => '0');
         result(0) := data(1);
         result(17 downto 2) := data(17 downto 2);
         if index = REG_SAVESTATE_TIMER.Adr then
            result(28 downto 19) := phase;
         end if;
      end if;
      return result;
   end function;
   
   constant SAVETYPESCOUNT : integer := 5;
   signal savetype_counter : integer range 0 to SAVETYPESCOUNT;
   type t_savetype is record
      addr  : std_logic_vector(27 downto 0);
      count : integer;
   end record;
   type t_savetypes is array(0 to SAVETYPESCOUNT - 1) of t_savetype;
   constant savetypes : t_savetypes := 
   (
      (x"2000000", 65536),
      (x"3000000", 8192),
      (x"5000000", 256),
      (x"6000000", 24576),
      (x"7000000", 256)
   );
   
   -- CPU state as the BIOS leaves it when it jumps to a multiboot image (BIOS 0x0B4-0x0DC).
   constant MULTIBOOTCOUNT : integer := 6;
   type t_multibootreg is record
      adr : integer range 0 to INTERNALSCOUNT - 1;
      val : std_logic_vector(31 downto 0);
   end record;
   type t_multibootregs is array(0 to MULTIBOOTCOUNT - 1) of t_multibootreg;
   constant multibootregs : t_multibootregs :=
   (
      (REG_SAVESTATE_PC.Adr       , x"020000C0"),
      (REG_SAVESTATE_REGS.Adr + 13, x"03007F00"), -- SP, System
      (REG_SAVESTATE_REGS.Adr + 14, x"02000000"), -- LR, System
      (REG_SAVESTATE_REGS_2_13.Adr, x"03007FA0"), -- SP, IRQ
      (REG_SAVESTATE_REGS_3_13.Adr, x"03007FE0"), -- SP, Supervisor
      (REG_SAVESTATE_CPUMIXED.Adr , x"000003C0")  -- System mode, interrupts enabled
   );

   -- RAM contents survive a game reset. Rebuild the entire shadow, including
   -- registers the next game may only partially write before taking a state.
   signal regdefault_counter : integer range 0 to REGISTERCOUNT;

   -- The payload changes EWRAM as it runs, so start it once per load.
   signal multiboot_started : std_logic := '0';
   function register_default(word_index : natural) return std_logic_vector is
   begin
      case word_index * 4 is
         when 16#00#           => return x"00000080"; -- DISPCNT
         when 16#20# | 16#30# => return x"00000100"; -- BG2PA, BG3PA
         when 16#24# | 16#34# => return x"01000000"; -- BG2PD, BG3PD
         when 16#88#           => return x"00000200"; -- SOUNDBIAS
         when others           => return x"00000000";
      end case;
   end function;

   type tstate is
   (
      IDLE,
      RESET_CLEAR,
      RESET_REGISTER,
      RESET_CORE,
      MULTIBOOT_WAITPAUSE,
      MULTIBOOT_REGISTER,
      MULTIBOOT_POSTFLG,
      MULTIBOOT_BIOS,
      MULTIBOOT_CLEARNEXT,
      MULTIBOOT_CLEAR,
      SAVE_WAITPAUSE,
      SAVE_WAITSETTLE,
      SAVEINTERNALS_WAIT,
      SAVEINTERNALS_READ,
      SAVEINTERNALS_WRITE,
      SAVEREGISTER_READ,
      SAVEREGISTER_WRITE,
      SAVEMEMORY_NEXT,
      SAVEMEMORY_READ,
      SAVEMEMORY_WRITE,
      SAVESIZEAMOUNT,
      LOAD_WAITSETTLE,
      LOAD_HEADERAMOUNTCHECK,
      LOAD_MASTER_MODE,
      LOAD_MASTER_CONTROL,
      LOAD_MASTER_TIMERS,
      LOADINTERNALS_READ,
      LOADINTERNALS_WRITEFIRST,
      LOADINTERNALS_WRITE,
      LOADREGISTER_READ,
      LOADREGISTER_WRITEFIRST,
      LOADREGISTER_WRITE,
      LOADMEMORY_NEXT,
      LOADMEMORY_READ,
      LOADMEMORY_WRITEFIRST,
      LOADMEMORY_WRITE,
      LOAD_DRAIN
   );
   signal state : tstate := RESET_CLEAR;
   
   signal count    : integer range 0 to 131072 := 0;
   signal maxcount : integer range 0 to 131072;
   
   signal gb_on_1  : std_logic := '0';
   
   signal registerram_addr_r    : integer range 0 to 255 := 0;
   signal registerram_addr_w    : integer range 0 to 255 := 0;
   signal registerram_DataOut   : std_logic_vector(31 downto 0) := (others => '0');
   signal registerram_DataIn    : std_logic_vector(31 downto 0) := (others => '0');
   signal registerram_we        : std_logic_vector(3 downto 0) := (others => '0');
   
   signal registerram_readen    : std_logic;
   signal registerram_readvalid : std_logic;
   
   signal internal_databuffer   : std_logic_vector(63 downto 0) := (others => '0');
   signal first_dword           : std_logic := '0';
   
   signal header_amount         : unsigned(31 downto 0) := (others => '0');

begin 

   SAVE_BusACC          <= ACCESS_32BIT;
   internal_bus_out.acc <= ACCESS_32BIT;
   
   internal_bus_out.bEna <= x"F";
   
   gregisterram : for i in 0 to 3 generate
      signal registerram_dout_single : std_logic_vector(7 downto 0);
      signal registerram_din_single  : std_logic_vector(7 downto 0);
   begin
      iregisterram: entity MEM.SyncRamDual
      generic map
      (
         DATA_WIDTH => 8,
         ADDR_WIDTH => 8
      )
      port map
      (
         clk        => clk,
         
         addr_a     => registerram_addr_r,
         datain_a   => x"00",
         dataout_a  => registerram_dout_single,
         we_a       => '0',
         re_a       => '1',
                  
         addr_b     => registerram_addr_w,
         datain_b   => registerram_din_single,
         dataout_b  => open,
         we_b       => registerram_we(i),
         re_b       => '0' 
      );
      
      registerram_din_single <= registerram_DataIn(((i+1) * 8) - 1 downto (i * 8));
      registerram_DataOut(((i+1) * 8) - 1 downto (i * 8)) <= registerram_dout_single;
   end generate;
   
   savestate_busy <= '0' when state = IDLE else '1';

   process (clk)
      procedure read_body(index : natural; next_state : tstate) is
      begin
         bus_out_Adr    <= std_logic_vector(to_unsigned(savestate_address + HEADERCOUNT + index, 26));
         bus_out_ena    <= '1';
         bus_out_active <= '1';
         state          <= next_state;
      end procedure;

      procedure start_restore(sequence_number : std_logic_vector(31 downto 0)) is
      begin
         header_amount        <= unsigned(sequence_number);
         SAVE_BusRnW          <= '0';
         internal_bus_out.adr <= (others => '0');
         internal_bus_out.rnw <= '0';
         count                <= 2;
         loading_savestate    <= '1';
         read_body(0, LOADINTERNALS_READ);
      end procedure;
   begin
      if rising_edge(clk) then
   
         SAVE_Bus_ena         <= '0';
         bus_out_ena          <= '0';
         internal_bus_out.ena <= '0';
         internal_bus_out.rst <= '0';
         reset                <= '0';
         register_reset       <= '0';
         registerram_we       <= "0000";
         registerram_readen   <= '0';
         load_done            <= '0';
         
         bus_out_be    <= x"FF";

         gb_on_1 <= gb_on;
         
         registerram_readvalid <= registerram_readen;

         -- The host clears multiboot while it loads the next image.
         if (multiboot = '0') then
            multiboot_started <= '0';
         end if;

         if (gb_on = '1' and gb_on_1 = '0') then
            register_reset <= '1';
         end if;

         -- The CPU can still write registers on the request edge and
         -- while waiting for a safe pause. Never consume a one-cycle state
         -- command in place of its simultaneous byte-enabled shadow write.
         if (state = IDLE or state = SAVE_WAITPAUSE) and gb_on = '1' and
             gb_bus.ena = '1' and gb_bus.rnw = '0' then
            registerram_DataIn <= gb_bus.Din;
            registerram_addr_w <= to_integer(unsigned(gb_bus.adr(9 downto 2)));
            registerram_we     <= gb_bus.bEna;
         end if;

         case state is
         
            when IDLE =>
               savetype_counter <= 0;
               if (gb_on = '0' and gb_on_1 = '1') then
                  state                <= RESET_CLEAR;
               elsif (gb_on = '1' and gb_on_1 = '0' and multiboot = '1' and multiboot_started = '0') then
                  multiboot_started    <= '1';
                  -- Hold the CPU in its post-reset pause so the BIOS never runs.
                  state                <= MULTIBOOT_WAITPAUSE;
                  sleep_savestate      <= '1';
                  loading_savestate    <= '1';
               else
                  if (save = '1') then
                     state                <= SAVE_WAITPAUSE;
                     header_amount        <= header_amount + 1;
                     sleep_savestate      <= '1';
                  elsif (load = '1') then
                     state                <= LOAD_WAITSETTLE;
                     sleep_savestate      <= '1';
                  end if;
               end if;
               
            -- #################
            -- Reset
            -- #################   
               
            when RESET_CLEAR =>
               -- A short host reset can re-enable execution before the
               -- shadow RAM has been cleared. Hold the guest throughout.
               reset                <= '1';
               state                <= RESET_REGISTER;
               internal_bus_out.rst <= '1';
               regdefault_counter   <= 0;
               
            when RESET_REGISTER =>
               reset <= '1';
               if (regdefault_counter < REGISTERCOUNT) then
                  registerram_DataIn   <= register_default(regdefault_counter);
                  registerram_addr_w   <= regdefault_counter;
                  registerram_we       <= "1111";
                  regdefault_counter   <= regdefault_counter + 1;
               else
                  state <= RESET_CORE;
                  count <= 100;
               end if;
               
            when RESET_CORE =>
               reset <= '1';
               if (count > 0) then
                  count <= count - 1;
               else
                  state <= IDLE;
               end if;

            -- #################
            -- Multiboot
            -- #################

            when MULTIBOOT_WAITPAUSE =>
               if (pause_active = '1' and memory_idle = '1') then
                  state <= MULTIBOOT_REGISTER;
                  count <= 0;
               end if;

            when MULTIBOOT_REGISTER =>
               if (count < MULTIBOOTCOUNT) then
                  internal_bus_out.adr <= std_logic_vector(to_unsigned(multibootregs(count).adr, internal_bus_out.adr'length));
                  internal_bus_out.Din <= multibootregs(count).val;
                  internal_bus_out.rnw <= '0';
                  internal_bus_out.ena <= '1';
                  count                <= count + 1;
               else
                  -- POSTFLG = 1, in the register shadow too.
                  state              <= MULTIBOOT_POSTFLG;
                  SAVE_BusAddr       <= x"4000300";
                  SAVE_BusRnW        <= '0';
                  SAVE_BusWriteData  <= x"00000001";
                  SAVE_Bus_ena       <= '1';
                  registerram_addr_w <= 16#300# / 4;
                  registerram_DataIn <= x"00000001";
                  registerram_we     <= "1111";
               end if;

            when MULTIBOOT_POSTFLG =>
               if (SAVE_BusReadDone = '1') then
                  -- BIOS read protection returns the last fetch, 0x0E4 after the boot.
                  state        <= MULTIBOOT_BIOS;
                  SAVE_BusAddr <= x"00000E4";
                  SAVE_BusRnW  <= '1';
                  SAVE_Bus_ena <= '1';
               end if;

            when MULTIBOOT_BIOS =>
               if (SAVE_BusReadDone = '1') then
                  state             <= MULTIBOOT_CLEARNEXT;
                  SAVE_BusRnW       <= '0';
                  SAVE_BusWriteData <= (others => '0');
                  savetype_counter  <= 1; -- skip EWRAM
               end if;

            when MULTIBOOT_CLEARNEXT =>
               if (savetype_counter < SAVETYPESCOUNT) then
                  state        <= MULTIBOOT_CLEAR;
                  count        <= 1;
                  maxcount     <= savetypes(savetype_counter).count;
                  SAVE_BusAddr <= savetypes(savetype_counter).addr;
                  SAVE_Bus_ena <= '1';
               else
                  state             <= RESET_CORE;
                  count             <= 100;
                  loading_savestate <= '0';
                  sleep_savestate   <= '0';
               end if;

            when MULTIBOOT_CLEAR =>
               if (SAVE_BusReadDone = '1') then
                  if (count < maxcount) then
                     count        <= count + 1;
                     SAVE_BusAddr <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                     SAVE_Bus_ena <= '1';
                  else
                     savetype_counter <= savetype_counter + 1;
                     state            <= MULTIBOOT_CLEARNEXT;
                  end if;
               end if;

            -- #################
            -- SAVE
            -- #################
            
            when SAVE_WAITPAUSE =>
               if (pause_active = '1' and memory_idle = '1') then
                  if capture_safe = '0' then
                     -- A partial physical Flash command cannot be replayed
                     -- safely. Abort before issuing the first storage word.
                     state <= IDLE;
                     sleep_savestate <= '0';
                  else
                     count <= 100;
                     state <= SAVE_WAITSETTLE;
                  end if;
               end if;
            
            when SAVE_WAITSETTLE =>
               if (count > 0) then
                  count <= count - 1;
               elsif (pause_active = '1' and memory_idle = '1') then
                  state                <= SAVEINTERNALS_WAIT;
                  first_dword          <= '1';
                  SAVE_BusRnW          <= '1';
                  bus_out_Adr          <= std_logic_vector(to_unsigned(savestate_address + HEADERCOUNT, 26));
                  bus_out_rnw          <= '0';
                  internal_bus_out.adr <= (others => '0');
                  internal_bus_out.rnw <= '1';
                  internal_bus_out.ena <= '1';
                  count                <= 2;
                  saving_savestate     <= '1';
               end if;            
            
            when SAVEINTERNALS_WAIT =>
               if (wired_done = '1') then
                  if (first_dword = '1') then
                     first_dword          <= '0';
                     internal_bus_out.adr <= std_logic_vector(unsigned(internal_bus_out.adr) + 1);
                     internal_bus_out.ena <= '1';
                     if (is_simu = '0') then
                        internal_databuffer(31 downto 0) <= wired_out;
                     else
                        for i in 0 to 31 loop
                           if (wired_out(i) = '0') then internal_databuffer(i) <= '0'; else internal_databuffer(i) <= '1'; end if;
                        end loop;
                     end if;
                  else
                     if (is_simu = '0') then
                        internal_databuffer(63 downto 32) <= wired_out;
                     else
                        for i in 0 to 31 loop
                           if (wired_out(i) = '0') then internal_databuffer(32 + i) <= '0'; else internal_databuffer(32 + i) <= '1'; end if;
                        end loop;
                     end if;
                     state       <= SAVEINTERNALS_READ;
                  end if;
               end if;
              
            when SAVEINTERNALS_READ =>
               if (wired_done = '1') then
                  state          <= SAVEINTERNALS_WRITE;
                  bus_out_Din    <= internal_databuffer;
                  bus_out_ena    <= '1';
                  bus_out_active <= '1';
               end if;
            
            when SAVEINTERNALS_WRITE => 
               if (bus_out_done = '1') then
                  bus_out_active <= '0';
                  bus_out_Adr <= std_logic_vector(unsigned(bus_out_Adr) + 2);
                  if (count < INTERNALSCOUNT) then
                     state                <= SAVEINTERNALS_WAIT;
                     first_dword          <= '1';
                     count                <= count + 2;
                     internal_bus_out.adr <= std_logic_vector(unsigned(internal_bus_out.adr) + 1);
                     internal_bus_out.ena <= '1';
                  else 
                     state              <= SAVEREGISTER_READ;
                     first_dword        <= '1';
                     registerram_addr_r <= 0;
                     registerram_readen <= '1';
                     count              <= 2;
                  end if;
               end if;
            
             when SAVEREGISTER_READ =>
               if (registerram_readvalid = '1') then
                  if (first_dword = '1') then
                     first_dword              <= '0';
                     registerram_addr_r       <= registerram_addr_r + 1;
                     registerram_readen       <= '1';
                     bus_out_Din(31 downto 0) <= registerram_DataOut;
                  else
                     state                     <= SAVEREGISTER_WRITE;
                     bus_out_Din(63 downto 32) <= registerram_DataOut;
                     bus_out_ena               <= '1';
                     bus_out_active            <= '1';
                  end if;
               end if;
            
            when SAVEREGISTER_WRITE => 
               if (bus_out_done = '1') then
                  bus_out_active <= '0';
                  bus_out_Adr <= std_logic_vector(unsigned(bus_out_Adr) + 2);
                  if (count < REGISTERCOUNT) then
                     state                <= SAVEREGISTER_READ;
                     first_dword          <= '1';
                     count                <= count + 2;
                     registerram_addr_r   <= registerram_addr_r + 1;
                     registerram_readen   <= '1';
                  else 
                     state <= SAVEMEMORY_NEXT;
                  end if;
               end if;
            
            when SAVEMEMORY_NEXT =>
               if (savetype_counter < SAVETYPESCOUNT) then
                  state        <= SAVEMEMORY_READ;
                  first_dword  <= '1';
                  count        <= 2;
                  maxcount     <= savetypes(savetype_counter).count;
                  SAVE_BusAddr <= savetypes(savetype_counter).addr;
                  SAVE_Bus_ena <= '1';
               else
                  state          <= SAVESIZEAMOUNT;
                  bus_out_Adr    <= std_logic_vector(to_unsigned(savestate_address, 26));
                  bus_out_Din    <= STATE_FORMAT & std_logic_vector(header_amount);
                  bus_out_ena    <= '1';
                  bus_out_active <= '1';
                  if (increaseSSHeaderCount = '0') then
                     bus_out_be  <= x"F0";
                  end if;
               end if;
            
            when SAVEMEMORY_READ =>
               if (SAVE_BusReadDone = '1') then
                  if (first_dword = '1') then
                     first_dword               <= '0';
                     bus_out_Din(31 downto 0)  <= SAVE_BusReadData;
                     SAVE_BusAddr              <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                     SAVE_Bus_ena              <= '1';
                  else
                     state                      <= SAVEMEMORY_WRITE;
                     bus_out_Din(63 downto 32)  <= SAVE_BusReadData;
                     bus_out_ena                <= '1';
                     bus_out_active             <= '1';
                  end if;
               end if;
               
            when SAVEMEMORY_WRITE =>
               if (bus_out_done = '1') then
                  bus_out_active <= '0';
                  bus_out_Adr <= std_logic_vector(unsigned(bus_out_Adr) + 2);
                  if (count < maxcount) then
                     state        <= SAVEMEMORY_READ;
                     first_dword  <= '1';
                     count        <= count + 2;
                     SAVE_BusAddr <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                     SAVE_Bus_ena <= '1';
                  else 
                     savetype_counter <= savetype_counter + 1;
                     state            <= SAVEMEMORY_NEXT;
                  end if;
               end if;
            
            when SAVESIZEAMOUNT =>
               if (bus_out_done = '1') then
                  state            <= IDLE;
                  saving_savestate <= '0';
                  sleep_savestate  <= '0';
                  bus_out_active   <= '0';
               end if;
            
            
            -- #################
            -- LOAD
            -- #################
            
            when LOAD_WAITSETTLE =>
               if (pause_active = '1' and memory_idle = '1') then
                  state                <= LOAD_HEADERAMOUNTCHECK;
                  bus_out_Adr          <= std_logic_vector(to_unsigned(savestate_address, 26));
                  bus_out_rnw          <= '1';
                  bus_out_ena          <= '1';
                  bus_out_active       <= '1';
               end if;
               
            when LOAD_HEADERAMOUNTCHECK =>
               if (bus_out_done = '1') then
                  bus_out_active       <= '0';
                  legacy <= bus_out_Dout(63 downto 32) = MASTER_FORMAT;
                  if (bus_out_Dout(63 downto 32) = STATE_FORMAT) then
                     start_restore(bus_out_Dout(31 downto 0));
                  elsif bus_out_Dout(63 downto 32) = MASTER_FORMAT then
                     internal_databuffer(31 downto 0) <= bus_out_Dout(31 downto 0);
                     read_body(REG_SAVESTATE_CPUMIXED.Adr, LOAD_MASTER_MODE);
                  else
                     state                <= IDLE;
                     sleep_savestate      <= '0';
                  end if;
               end if;

            when LOAD_MASTER_MODE =>
               if bus_out_done = '1' then
                  spsr_bank    <= exception_bank(bus_out_Dout(9 downto 6));
                  timer_pair   <= 0;
                  best_divisor <= "00";
                  shared_phase <= (others => '0');
                  read_body(TIMER_CONTROL, LOAD_MASTER_CONTROL);
               end if;

            when LOAD_MASTER_CONTROL =>
               if bus_out_done = '1' then
                  -- Cascaded timers have no divider. TM0 ignores count-up.
                  divisor_lo <= unsigned(bus_out_Dout(17 downto 16));
                  divisor_hi <= unsigned(bus_out_Dout(49 downto 48));
                  if timer_pair = 1 and bus_out_Dout(18) = '1' then divisor_lo <= "00"; end if;
                  if bus_out_Dout(50) = '1' then divisor_hi <= "00"; end if;
                  read_body(REG_SAVESTATE_TIMER.Adr + 2 * timer_pair, LOAD_MASTER_TIMERS);
               end if;

            when LOAD_MASTER_TIMERS =>
               if bus_out_done = '1' then
                  -- The largest active divisor determines every compatible
                  -- lower phase. On a conflict keep it, breaking ties by
                  -- lowest timer number. Disabled and /1 timers never win.
                  if bus_out_Dout(1) = '1' and divisor_lo > best_divisor and
                     (bus_out_Dout(33) = '0' or divisor_lo >= divisor_hi) then
                     best_divisor <= divisor_lo;
                     shared_phase <= bus_out_Dout(28 downto 19);
                  elsif bus_out_Dout(33) = '1' and divisor_hi > best_divisor then
                     best_divisor <= divisor_hi;
                     shared_phase <= bus_out_Dout(60 downto 51);
                  end if;

                  -- Master normally drains overflows before capture. Never
                  -- silently lose an outstanding reload, IRQ or cascade.
                  if (bus_out_Dout(1) = '1' and bus_out_Dout(18) = '1') or
                     (bus_out_Dout(33) = '1' and bus_out_Dout(50) = '1') then
                     bus_out_active  <= '0';
                     sleep_savestate <= '0';
                     state           <= IDLE;
                  elsif timer_pair = 0 then
                     timer_pair <= 1;
                     read_body(TIMER_CONTROL + 2, LOAD_MASTER_CONTROL);
                  else
                     start_restore(internal_databuffer(31 downto 0));
                  end if;
               end if;
            
            when LOADINTERNALS_READ =>
               if (bus_out_done = '1') then
                  bus_out_active       <= '0';
                  state                <= LOADINTERNALS_WRITEFIRST;
                  internal_bus_out.Din <= bus_out_Dout(31 downto 0);
                  if legacy then
                     if count - 2 = LIVE_SPSR then active_spsr <= bus_out_Dout(31 downto 0); end if;
                     internal_bus_out.Din <= import_word(count - 2, bus_out_Dout(31 downto 0), active_spsr, spsr_bank, shared_phase);
                  end if;
                  internal_bus_out.ena <= '1';
               end if;
               
            when LOADINTERNALS_WRITEFIRST =>
               if (wired_done = '1') then
                  state                <= LOADINTERNALS_WRITE;
                  internal_bus_out.adr <= std_logic_vector(unsigned(internal_bus_out.adr) + 1);
                  internal_bus_out.Din <= bus_out_Dout(63 downto 32);
                  if legacy then
                     internal_bus_out.Din <= import_word(count - 1, bus_out_Dout(63 downto 32), active_spsr, spsr_bank, shared_phase);
                  end if;
                  internal_bus_out.ena <= '1';
               end if;
            
            when LOADINTERNALS_WRITE => 
               if (wired_done = '1') then
                  bus_out_Adr <= std_logic_vector(unsigned(bus_out_Adr) + 2);
                  if (count < INTERNALSCOUNT) then
                     state          <= LOADINTERNALS_READ;
                     count          <= count + 2;
                     bus_out_ena    <= '1';
                     bus_out_active <= '1';
                     internal_bus_out.adr <= std_logic_vector(unsigned(internal_bus_out.adr) + 1);
                  else 
                     state              <= LOADREGISTER_READ;
                     SAVE_BusAddr       <= x"4000000";
                     registerram_addr_w <= 0;
                     count              <= 2;
                     bus_out_ena        <= '1';
                     bus_out_active     <= '1';
                  end if;
               end if;
               
            when LOADREGISTER_READ =>
               if (bus_out_done = '1') then
                  bus_out_active       <= '0';
                  state                <= LOADREGISTER_WRITEFIRST;
                  SAVE_BusWriteData    <= bus_out_Dout(31 downto 0);
                  SAVE_Bus_ena         <= '1';
                  registerram_DataIn   <= bus_out_Dout(31 downto 0);
                  registerram_we       <= "1111";
               end if;
               
            when LOADREGISTER_WRITEFIRST => 
               if (SAVE_BusReadDone = '1') then
                  state                <= LOADREGISTER_WRITE;
                  SAVE_BusAddr         <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                  SAVE_BusWriteData    <= bus_out_Dout(63 downto 32);
                  SAVE_Bus_ena         <= '1';
                  registerram_DataIn   <= bus_out_Dout(63 downto 32);
                  registerram_we       <= "1111";
                  registerram_addr_w   <= registerram_addr_w + 1;
               end if;
            
            when LOADREGISTER_WRITE => 
               if (SAVE_BusReadDone = '1') then
                  SAVE_BusAddr <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                  bus_out_Adr <= std_logic_vector(unsigned(bus_out_Adr) + 2);
                  if (count < REGISTERCOUNT) then
                     state              <= LOADREGISTER_READ;
                     count              <= count + 2;
                     bus_out_ena        <= '1';
                     bus_out_active     <= '1';
                     registerram_addr_w <= registerram_addr_w + 1;
                  else 
                     state       <= LOADMEMORY_NEXT;
                  end if;
               end if;
            
            when LOADMEMORY_NEXT =>
               if (savetype_counter < SAVETYPESCOUNT) then
                  state          <= LOADMEMORY_READ;
                  count          <= 2;
                  maxcount       <= savetypes(savetype_counter).count;
                  SAVE_BusAddr   <= savetypes(savetype_counter).addr;
                  bus_out_ena    <= '1';
                  bus_out_active <= '1';
               else
                  state <= LOAD_DRAIN;
                  count <= 4; -- let the synchronized drain status catch the last enqueue
               end if;

            when LOAD_DRAIN =>
               if count > 0 then
                  count <= count - 1;
               elsif (memory_idle = '1') then
                  state             <= RESET_CORE;
                  count             <= 100;
                  loading_savestate <= '0';
                  sleep_savestate   <= '0';
                  load_done         <= '1';
               end if;

            when LOADMEMORY_READ =>
               if (bus_out_done = '1') then
                  bus_out_active    <= '0';
                  state             <= LOADMEMORY_WRITEFIRST;
                  SAVE_BusWriteData <= bus_out_Dout(31 downto 0);
                  SAVE_Bus_ena      <= '1';
               end if;
               
            when LOADMEMORY_WRITEFIRST =>
               if (SAVE_BusReadDone = '1') then
                  state             <= LOADMEMORY_WRITE;
                  SAVE_BusAddr      <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                  SAVE_BusWriteData <= bus_out_Dout(63 downto 32);
                  SAVE_Bus_ena      <= '1';
               end if;
               
            when LOADMEMORY_WRITE =>
               if (SAVE_BusReadDone = '1') then
                  SAVE_BusAddr <= std_logic_vector(unsigned(SAVE_BusAddr) + 4);
                  bus_out_Adr  <= std_logic_vector(unsigned(bus_out_Adr) + 2);
                  if (count < maxcount) then
                     state          <= LOADMEMORY_READ;
                     count          <= count + 2;
                     bus_out_ena    <= '1';
                     bus_out_active <= '1';
                  else 
                     savetype_counter <= savetype_counter + 1;
                     state            <= LOADMEMORY_NEXT;
                  end if;
               end if;
         
         
         end case;
         -- Reset/abort must also work while waiting for a transport response.
         if (gb_on = '0' and gb_on_1 = '1') then
            state <= RESET_CLEAR;
            sleep_savestate <= '0';
            saving_savestate <= '0';
            loading_savestate <= '0';
            bus_out_active <= '0';
            bus_out_ena <= '0';
            SAVE_Bus_ena <= '0';
            internal_bus_out.ena <= '0';
            load_done <= '0';
         end if;

         
      end if;
   end process;
   

end architecture;




