-- The link-less serial block must look exactly like the stock one with no
-- cable: same register reads, same interrupts, under random register traffic.
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use IEEE.math_real.all;
use std.env.all;
use work.pProc_bus_gba.all;

entity tb_serial_unplugged is generic (seed : positive := 1); end entity;

architecture sim of tb_serial_unplugged is
   signal clk6x, clk1x, tick, abort : std_logic := '0';
   signal b : proc_bus_gb_type := (Din => (others => '0'), Adr => (others => '0'), rnw => '1', ena => '0',
                                   acc => "10", bEna => "1111", rst => '1');
   signal q0, q1 : std_logic_vector(31 downto 0);
   signal d0, d1, i0, i1, w0, w1 : std_logic;
   signal oe : std_logic_vector(3 downto 0);
   signal act : std_logic;
   signal irqs, done_reads, diffs, pin_diffs : integer := 0;
begin
   clk6x <= not clk6x after 5 ns;
   process begin wait until rising_edge(clk6x); tick <= '1';
      wait until rising_edge(clk6x); tick <= '0';
      for i in 1 to 4 loop wait until rising_edge(clk6x); end loop; end process;
   clk1x <= transport tick after 0 ns;

   stock : entity work.gba_serial port map (clk1x, clk6x, b, q0, d0, tick, abort, i0, open,
      open, open, '1', open, open, '1', open, open, '1', open, open, '1', w0);
   -- pins driven low: the open connector must not depend on them
   cut : entity work.gba_serial generic map ('0') port map (clk1x, clk6x, b, q1, d1, tick, abort, i1, act,
      open, oe(0), '0', open, oe(1), '0', open, oe(2), '0', open, oe(3), '0', w1);

   process (clk6x) begin
      if rising_edge(clk6x) then
         if i0 /= i1 or w0 /= w1 then pin_diffs <= pin_diffs + 1; report "irq/wake differ" severity warning; end if;
         if i0 = '1' then irqs <= irqs + 1; end if;
         if oe /= "0000" or act /= '0' then pin_diffs <= pin_diffs + 1; report "link pins driven" severity warning; end if;
      end if;
   end process;

   process
      variable s1, s2 : positive := 77 * seed;
      variable r : real;
      type adr_t is array (0 to 12) of integer;
      constant adr : adr_t := (16#120#, 16#122#, 16#124#, 16#126#, 16#128#, 16#128#, 16#12A#, 16#134#, 16#134#, 16#140#, 16#150#, 16#154#, 16#158#);
      impure function rnd(n : integer) return integer is begin uniform(s1, s2, r); return integer(floor(r * real(n))); end;
      variable a, k : integer;
      variable started : boolean;
      variable d : std_logic_vector(31 downto 0);
      procedure put(a : integer; d : std_logic_vector(31 downto 0)) is begin
         wait until rising_edge(clk6x);
         b.Adr <= std_logic_vector(to_unsigned(a, b.Adr'length)); b.Din <= d; b.ena <= '1'; b.rnw <= '0';
         b.acc <= ACCESS_16BIT; b.bEna <= "0011";
         wait until rising_edge(clk6x);
         b.ena <= '0'; b.rnw <= '1';
         for i in 1 to 14 loop wait until rising_edge(clk6x); end loop;
      end;
   begin
      for i in 1 to 40 loop wait until rising_edge(clk6x); end loop;
      b.rst <= '0';
      for n in 1 to 2000 loop
         if n mod 50 = 0 then   -- a complete Normal transfer, 8 or 32 bits at 2 MHz
            put(16#134#, x"00000000");
            put(16#128#, x"00000003");
            if rnd(2) = 0 then put(16#128#, x"00004083"); else put(16#128#, x"00005083"); end if;
            for i in 1 to 2000 loop wait until rising_edge(clk6x); end loop;
         end if;
         k := rnd(13); a := adr(k);
         d := std_logic_vector(to_unsigned(rnd(65536), 16)) & std_logic_vector(to_unsigned(rnd(65536), 16));
         if a = 16#134# and rnd(3) /= 0 then d(15) := '0'; end if;     -- mostly SIOCNT modes
         if a = 16#128# and rnd(2) = 0 then d(14) := '1'; d(7) := '1'; d(0) := '1'; end if;
         started := a = 16#128# and d(7) = '1' and d(0) = '1';
         wait until rising_edge(clk6x);
         b.Adr <= std_logic_vector(to_unsigned(a, b.Adr'length)); b.Din <= d; b.ena <= '1';
         if rnd(2) = 0 then b.rnw <= '0'; else b.rnw <= '1'; end if;
         case rnd(3) is
            when 0 => b.acc <= ACCESS_32BIT; b.bEna <= "1111";
            when 1 => b.acc <= ACCESS_16BIT; b.bEna <= "0011";
            when others => b.acc <= ACCESS_8BIT; b.bEna <= "0001";
         end case;
         wait until rising_edge(clk6x);
         b.ena <= '0'; b.rnw <= '1';
         for i in 1 to 14 + rnd(10) loop wait until rising_edge(clk6x); end loop;
         if (started and rnd(2) = 0) or rnd(40) = 0 then for i in 1 to rnd(4000) loop wait until rising_edge(clk6x); end loop; end if;
         if rnd(400) = 0 then abort <= '1'; wait until rising_edge(clk6x); abort <= '0'; end if;
         for j in adr'range loop
            b.Adr <= std_logic_vector(to_unsigned(adr(j), b.Adr'length)); wait until falling_edge(clk6x);
            done_reads <= done_reads + 1;
            if q0 /= q1 or d0 /= d1 then
               diffs <= diffs + 1;
               if diffs < 10 then report "read " & to_hstring(to_unsigned(adr(j), 12)) & " stock " & to_hstring(q0) & " cut " & to_hstring(q1) severity warning; end if;
            end if;
         end loop;
      end loop;
      wait until rising_edge(clk6x);
      report "serial: " & integer'image(done_reads) & " reads, " & integer'image(irqs) & " interrupts" severity note;
      if diffs + pin_diffs = 0 and irqs >= 20 then report "DONE fails=0" severity note; else report "FAIL differences " & integer'image(diffs + pin_diffs) severity note; end if;
      finish;
   end process;
end architecture;
