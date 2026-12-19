-- Physical Flash state survives guest reset and Memory loads. Watch only
-- completed slot cycles. Never probe for Flash by writing to an unknown chip.
library ieee;
use ieee.std_logic_1164.all;

entity gba_cart_flash is
   port (
      clk, slot_loaded, guest_reset : in std_logic;
      guest_req, guest_rnw, guest_32 : in std_logic;
      guest_addr : in std_logic_vector(27 downto 0);
      guest_data : in std_logic_vector(7 downto 0);
      req, rnw, word_access : out std_logic;
      addr : out std_logic_vector(27 downto 0);
      wdata : out std_logic_vector(7 downto 0);
      done : in std_logic;
      rdata : in std_logic_vector(7 downto 0);
      bank, selected, identified, command_idle : out std_logic := '0';
      reselect, target : in std_logic;
      switching : out std_logic
   );
end entity;

architecture rtl of gba_cart_flash is
   type command_type is (READY, UNLOCK_AA, UNLOCK_55, BANK_NUMBER, PROGRAM_BYTE,
                         ERASE_AA, ERASE_55, ERASE_CONFIRM);
   signal command : command_type := READY;
   signal id_mode : std_logic := '0';
   signal manufacturer, device : std_logic_vector(7 downto 0) := x"00";
   signal polling : std_logic := '0';
   signal poll_addr : std_logic_vector(15 downto 0);
   signal poll_data : std_logic_vector(7 downto 0);
   signal pending, read_cycle : std_logic := '0';
   signal offset : std_logic_vector(15 downto 0);
   signal data : std_logic_vector(7 downto 0);
   type switch_type is (IDLE, SEND_AA, SEND_55, SEND_B0, SEND_BANK);
   signal step : switch_type := IDLE;
   signal desired : std_logic;
begin
   command_idle <= '1' when command = READY and id_mode = '0' and polling = '0' and
                            pending = '0' and step = IDLE else '0';
   switching <= '0' when step = IDLE else '1';

   -- Use the ordinary cartridge bus timings, including /WR hold and release.
   -- The native engine has paused and drained guest requests before this point.
   req <= guest_req when step = IDLE else slot_loaded and not pending and not guest_reset;
   rnw <= guest_rnw when step = IDLE else '0';
   word_access <= guest_32 when step = IDLE else '0';
   with step select addr <=
      guest_addr when IDLE,
      x"E002AAA" when SEND_55,
      x"E000000" when SEND_BANK,
      x"E005555" when others;
   with step select wdata <=
      guest_data when IDLE,
      x"AA" when SEND_AA,
      x"55" when SEND_55,
      x"B0" when SEND_B0,
      "0000000" & desired when SEND_BANK;

   process(clk)
   begin
      if rising_edge(clk) then
         if slot_loaded = '0' then
            pending <= '0';
            step <= IDLE;
            command <= READY;
            id_mode <= '0';
            polling <= '0';
            bank <= '0';
            selected <= '0';
            identified <= '0';
         else
            if req = '1' and addr(27 downto 25) = "111" and guest_reset = '0' then
               pending <= '1';
               offset <= addr(15 downto 0);
               data <= wdata;
               read_cycle <= rnw;
            end if;

            -- A menu reset leaves the chip powered. Record any in-flight
            -- completion, then finish the selector when the slot accepts
            -- requests again. Removing power discards the sequence above.
            if step = IDLE then
               if guest_reset = '0' and reselect = '1' and identified = '1' and command_idle = '1' and
                  (selected = '0' or target /= bank) then
                  desired <= target;
                  step <= SEND_AA;
               end if;
            elsif done = '1' and pending = '1' then
               case step is
                  when SEND_AA   => step <= SEND_55;
                  when SEND_55   => step <= SEND_B0;
                  when SEND_B0   => step <= SEND_BANK;
                  when others    => step <= IDLE;
               end case;
            end if;

            -- A byte following A0 is payload even at 5555. Consume the
            -- entire erase prefix too, so neither can fake a bank change.
            if done = '1' and pending = '1' then
               pending <= '0';
               if read_cycle = '1' then
                  if polling = '1' then
                     if offset = poll_addr and rdata = poll_data then polling <= '0'; end if;
                  elsif id_mode = '1' then
                     if offset = x"0000" then
                        manufacturer <= rdata;
                     elsif offset = x"0001" then
                        device <= rdata;
                     end if;
                  end if;
               else
                  command <= READY;
                  -- Accept either read order within a single ID session.
                  if id_mode = '1' and data = x"F0" then
                     if (manufacturer = x"62" and device = x"13") or
                        (manufacturer = x"C2" and device = x"09") then
                        identified <= '1';
                     else
                        identified <= '0';
                     end if;
                  end if;
                  case command is
                     when READY =>
                        if offset = x"5555" and data = x"AA" then
                           command <= UNLOCK_AA;
                        elsif data = x"F0" then
                           id_mode <= '0';
                           polling <= '0';
                        end if;
                     when UNLOCK_AA =>
                        if offset = x"2AAA" and data = x"55" then command <= UNLOCK_55; end if;
                     when UNLOCK_55 =>
                        if offset = x"5555" then
                           if data = x"F0" then
                              id_mode <= '0';
                              polling <= '0';
                           elsif data = x"90" then
                              id_mode <= '1';
                              manufacturer <= x"00";
                              device <= x"00";
                           elsif id_mode = '0' then
                              case data is
                                 when x"B0" => command <= BANK_NUMBER;
                                 when x"A0" => command <= PROGRAM_BYTE;
                                 when x"80" => command <= ERASE_AA;
                                 when others => null;
                              end case;
                           end if;
                        end if;
                     when BANK_NUMBER =>
                        if offset = x"0000" and (data = x"00" or data = x"01") then
                           bank <= data(0);
                           selected <= '1';
                        end if;
                     when ERASE_AA =>
                        if offset = x"5555" and data = x"AA" then command <= ERASE_55; end if;
                     when ERASE_55 =>
                        if offset = x"2AAA" and data = x"55" then command <= ERASE_CONFIRM; end if;
                     -- /WR completing does not mean the chip is ready
                     -- for another command. Wait for the driver's poll.
                     when PROGRAM_BYTE =>
                        polling <= '1';
                        poll_addr <= offset;
                        poll_data <= data;
                     when ERASE_CONFIRM =>
                        polling <= '1';
                        poll_data <= x"FF";
                        if data = x"10" then poll_addr <= x"0000";
                        else poll_addr <= offset; end if;
                  end case;
               end if;
            end if;
         end if;
      end if;
   end process;
end architecture;
