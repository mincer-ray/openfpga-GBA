library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

use work.pProc_bus_gba.all;
use work.pReg_gba_keypad.all;

entity gba_joypad is
   port
   (
      clk100     : in    std_logic;
      gb_bus     : in    proc_bus_gb_type;
      wired_out  : out   std_logic_vector(proc_buswidth-1 downto 0) := (others => '0');
      wired_done : out   std_logic;
      IRP_Joypad : out   std_logic := '0';

      KeyA       : in std_logic;
      KeyB       : in std_logic;
      KeySelect  : in std_logic;
      KeyStart   : in std_logic;
      KeyRight   : in std_logic;
      KeyLeft    : in std_logic;
      KeyUp      : in std_logic;
      KeyDown    : in std_logic;
      KeyR       : in std_logic;
      KeyL       : in std_logic;
      stop_wake  : out std_logic := '0'
   );
end entity;

architecture arch of gba_joypad is

   signal REG_KEYINPUT  : std_logic_vector(KEYINPUT.upper downto KEYINPUT.lower) := (others => '0');
   signal REG_KEYCNT    : std_logic_vector(KEYCNT  .upper downto KEYCNT  .lower) := (others => '0');

   type t_reg_wired_or is array(0 to 1) of std_logic_vector(31 downto 0);
   signal reg_wired_or    : t_reg_wired_or;
   signal reg_wired_done  : unsigned(0 to 1);

   signal selected_pressed : std_logic_vector(9 downto 0);
   signal key_match : std_logic;

   signal Keys    : std_logic_vector(KEYINPUT.upper downto KEYINPUT.lower) := (others => '0');
   signal Keys_1  : std_logic_vector(KEYINPUT.upper downto KEYINPUT.lower) := (others => '0');

   signal REG_KEYCNT_1 : std_logic_vector(KEYCNT  .upper downto KEYCNT  .lower) := (others => '0');

begin

   iReg_KEYINPUT  : entity work.eProcReg_gba generic map (KEYINPUT) port map  (clk100, gb_bus, reg_wired_or(0), reg_wired_done(0), REG_KEYINPUT);
   iReg_KEYCNT    : entity work.eProcReg_gba generic map (KEYCNT  ) port map  (clk100, gb_bus, reg_wired_or(1), reg_wired_done(1), REG_KEYCNT and x"C3FF", REG_KEYCNT);

   wired_out <= reg_wired_or(0) or reg_wired_or(1);
   wired_done <= reg_wired_done(0) or reg_wired_done(1);

   -- Only selected buttons participate in either KEYCNT condition.
   selected_pressed <= (not Keys(9 downto 0)) and REG_KEYCNT(25 downto 16);
   key_match <= '1' when
      (REG_KEYCNT(31) = '1' and selected_pressed = REG_KEYCNT(25 downto 16)) or
      (REG_KEYCNT(31) = '0' and unsigned(selected_pressed) /= 0) else '0';
   REG_KEYINPUT <= Keys;

   process (clk100)
   begin
      if rising_edge(clk100) then

         IRP_Joypad <= '0';

         Keys_1       <= Keys;
         REG_KEYCNT_1 <= REG_KEYCNT and x"C3FF";

         Keys(0) <= not KeyA;
         Keys(1) <= not KeyB;
         Keys(2) <= not KeySelect;
         Keys(3) <= not KeyStart;
         Keys(4) <= not KeyRight;
         Keys(5) <= not KeyLeft;
         Keys(6) <= not KeyUp;
         Keys(7) <= not KeyDown;
         Keys(8) <= not KeyR;
         Keys(9) <= not KeyL;
         Keys(KEYINPUT.upper downto 10) <= (others => '0');

         -- STOP uses the button condition even with KEYCNT bit 14 clear.
         -- IE.KEYPAD gates wake in gba_top. Bit 14 enables normal IRQs only.
         stop_wake <= key_match;
         if Keys_1 /= Keys or REG_KEYCNT_1 /= (REG_KEYCNT and x"C3FF") then
            IRP_Joypad <= key_match and REG_KEYCNT(30);
         end if;
      end if;
   end process;
end architecture;
