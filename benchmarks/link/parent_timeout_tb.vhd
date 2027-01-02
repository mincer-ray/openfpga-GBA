-- From the repository root, with GHDL and Bash:
-- work=$(mktemp -d)
-- ghdl -a --std=08 --workdir="$work" src/fpga/gba/{proc_bus_gba,reggba_serial,gba_serial_normal,gba_serial_joybus,gba_serial}.vhd benchmarks/link/parent_timeout_tb.vhd
-- ghdl -r --std=08 --workdir="$work" parent_timeout_tb --ieee-asserts=disable-at-0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pProc_bus_gba.all;

entity parent_timeout_tb is
end entity;

architecture test of parent_timeout_tb is
   signal clk, clk1x, tick : std_logic := '0';
   signal io : proc_bus_gb_type := (
      Din => (others => '0'), Adr => (others => '0'), rnw => '1',
      ena => '0', acc => ACCESS_16BIT, bEna => "0011", rst => '1'
   );
   signal data : std_logic_vector(31 downto 0);
   signal si, peer_sd : std_logic := '1';
   signal sc, sd, sc_out, sd_out, sc_oe, sd_oe, irq : std_logic;
   signal starts, interrupts : natural := 0;
begin
   clk <= not clk after 5 ns;
   clk1x <= not clk1x after 30 ns;
   process
   begin
      wait for 40 ns;
      tick <= '1';
      wait for 10 ns;
      tick <= '0';
      wait for 10 ns;
   end process;

   sc <= sc_out when sc_oe = '1' else '1';
   sd <= sd_out when sd_oe = '1' else peer_sd;
   dut : entity work.gba_serial port map (
      clk1x => clk1x, clk100 => clk, gb_bus => io, new_exact_cycle => tick,
      wired_out => data, wired_done => open, IRP_Serial => irq,
      serial_so_in => '1', serial_si_in => si, serial_sc_in => sc, serial_sd_in => sd,
      serial_sc_out => sc_out, serial_sc_oe => sc_oe,
      serial_sd_out => sd_out, serial_sd_oe => sd_oe
   );

   process (sc)
   begin
      if falling_edge(sc) then starts <= starts + 1; end if;
   end process;
   process (clk)
   begin
      if rising_edge(clk) and irq = '1' then interrupts <= interrupts + 1; end if;
   end process;

   process
      procedure write_sio(value : std_logic_vector(31 downto 0);
                          lanes : std_logic_vector(3 downto 0) := "0011") is
      begin
         wait until rising_edge(tick);
         io.Adr <= std_logic_vector(to_unsigned(16#128#, proc_busadr));
         io.Din <= value; io.bEna <= lanes; io.rnw <= '0'; io.ena <= '1';
         wait until falling_edge(tick);
         io.ena <= '0'; io.rnw <= '1';
      end procedure;
      procedure check(address : natural; expected : std_logic_vector(31 downto 0)) is
      begin
         io.Adr <= std_logic_vector(to_unsigned(address, proc_busadr));
         wait for 200 ns;
         assert data = expected report "Expected " & to_hstring(expected) &
            " got " & to_hstring(data) severity failure;
      end procedure;
   begin
      wait for 300 ns;
      io.rst <= '0';
      write_sio(x"00006003"); -- Multiplayer, IRQ enabled, 115200 baud
      write_sio(x"95860000", "1100");
      write_sio(x"00006083");
      wait for 400 us;
      assert starts = 0 and interrupts = 0 report "Frame without a parent" severity failure;
      check(16#120#, x"00000000");

      -- The cable grounds SI, but a peer is holding SD low. Keep waiting.
      si <= '0'; peer_sd <= '0';
      wait for 40 us;
      assert starts = 0 and interrupts = 0 report "Frame while SD low" severity failure;

      -- SD floats high. The pending transfer starts and gets no reply.
      peer_sd <= '1';
      wait for 400 us;
      check(16#128#, x"9586600B"); -- Ready parent, no busy or error
      check(16#120#, x"FFFF9586");
      check(16#124#, x"FFFFFFFF");
      assert starts = 1 and interrupts = 1 report "Missing completion" severity failure;
      assert sc = '1' and sd_oe = '0' report "Bus still busy" severity failure;

      -- An immediate parent start with IRQ disabled must still complete.
      write_sio(x"12340000", "1100");
      write_sio(x"00002083");
      wait for 400 us;
      check(16#128#, x"1234200B");
      check(16#120#, x"FFFF1234");
      assert starts = 2 and interrupts = 1 report "IRQ mask or retry failed" severity failure;
      report "PASS parent timeout";
      std.env.finish;
   end process;
end architecture;
