library std;
use std.textio.all;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity Testbench is
end entity;

architecture Behave of Testbench is

  -- scaled-down clocks: mux divider 4, scroll divider 32
  constant CLK_FREQ_T : integer := 4000;
  constant F_MUX_T    : integer := 1000;
  constant F_SCROLL_T : integer := 125;
  constant CLK_PERIOD : time    := 10 ns;
  constant STEP_TIME  : time    := CLK_PERIOD * (CLK_FREQ_T / F_SCROLL_T);

  constant SEG_LOW : boolean := true;    -- must match the DUT generics
  constant SEL_LOW : boolean := false;

  -- must match Display_Buffer in seven_seg_scroll.vhd ('-' = minus sign)
  constant STREAM     : string(1 to 9) := "2025-1220";
  constant STEPS_LOOP : integer := 13;
  constant LOOPS      : integer := 2;

  signal clk     : std_logic := '0';
  signal reset   : std_logic := '1';
  signal start   : std_logic := '0';
  signal seg_out : std_logic_vector(6 downto 0);
  signal dp_out  : std_logic;
  signal sel_out : std_logic_vector(3 downto 0);
  signal seg_ah  : std_logic_vector(6 downto 0);   -- active-high versions
  signal sel_ah  : std_logic_vector(3 downto 0);
  signal done    : boolean := false;

  signal dc_in   : std_logic_vector(3 downto 0) := "0000";
  signal dc_out  : std_logic_vector(6 downto 0);

  type seg_table_t is array (0 to 15) of std_logic_vector(6 downto 0);
  constant DEC_EXP : seg_table_t := (
    "1111110", "0110000", "1101101", "1111001", "0110011",
    "1011011", "1011111", "1110000", "1111111", "1111011",
    "0000001",
    "0000000", "0000000", "0000000", "0000000", "0000000");

  -- segment pattern (a..g, active high) -> character, '_' = blank
  function seg_to_char(s : std_logic_vector(6 downto 0)) return character is
  begin
    case s is
      when "1111110" => return '0';
      when "0110000" => return '1';
      when "1101101" => return '2';
      when "1111001" => return '3';
      when "0110011" => return '4';
      when "1011011" => return '5';
      when "1011111" => return '6';
      when "1110000" => return '7';
      when "1111111" => return '8';
      when "1111011" => return '9';
      when "0000001" => return '-';
      when "0000000" => return '_';
      when others    => return '?';
    end case;
  end function;

  -- expected display (S4 S3 S2 S1) at scroll step s (Table 8)
  function exp_win(s : integer) return string is
    variable r : string(1 to 4);
    variable p : integer;
  begin
    for j in 1 to 4 loop
      p := s - (4 - j);
      if p >= 1 and p <= 9 then
        r(j) := STREAM(p);
      else
        r(j) := '_';
      end if;
    end loop;
    return r;
  end function;

begin

  clk <= not clk after CLK_PERIOD / 2 when not done else '0';

  seg_ah <= not seg_out when SEG_LOW else seg_out;
  sel_ah <= not sel_out when SEL_LOW else sel_out;

  process
    variable err_flag : boolean := false;
    FILE OUTFILE : text open write_mode is "outputs.txt";

    variable OUTPUT_LINE : Line;
    variable win       : string(1 to 4) := "____";   -- S4 S3 S2 S1
    variable prev_win  : string(1 to 4) := "____";
    variable step_no   : integer := 0;
    variable n_checked : integer := 0;
  begin
    -- decoder: all 16 input codes
    for i in 0 to 15 loop
      dc_in <= std_logic_vector(to_unsigned(i, 4));
      wait for 5 ns;
      write(OUTPUT_LINE, string'("decoder "));
      write(OUTPUT_LINE, i);
      write(OUTPUT_LINE, string'(" "));
      write(OUTPUT_LINE, to_bitvector(dc_out));
      if dc_out /= DEC_EXP(i) then
        write(OUTPUT_LINE, string'("   <-- ERROR, expected "));
        write(OUTPUT_LINE, to_bitvector(DEC_EXP(i)));
        err_flag := true;
      end if;
      writeline(OUTFILE, OUTPUT_LINE);
    end loop;

    -- reset, then idle without start: display must stay blank
    reset <= '1';
    start <= '0';
    wait for 10 * CLK_PERIOD;
    reset <= '0';
    wait for 3 * STEP_TIME;

    wait until sel_ah = "0001";
    win(4) := seg_to_char(seg_ah);
    wait until sel_ah = "0010";
    win(3) := seg_to_char(seg_ah);
    wait until sel_ah = "0100";
    win(2) := seg_to_char(seg_ah);
    wait until sel_ah = "1000";
    win(1) := seg_to_char(seg_ah);

    write(OUTPUT_LINE, string'("idle  ") & win);
    writeline(OUTFILE, OUTPUT_LINE);
    if win /= "____" then
      write(OUTPUT_LINE, string'("ERROR: display not blank in idle state"));
      writeline(OUTFILE, OUTPUT_LINE);
      err_flag := true;
    end if;

    -- start, then compare every new window with Table 8
    start <= '1';
    wait for 2 * CLK_PERIOD;
    start <= '0';

    while n_checked < LOOPS * STEPS_LOOP loop
      wait until sel_ah = "0001";
      win(4) := seg_to_char(seg_ah);                 -- S1 (right)
      wait until sel_ah = "0010";
      win(3) := seg_to_char(seg_ah);                 -- S2
      wait until sel_ah = "0100";
      win(2) := seg_to_char(seg_ah);                 -- S3
      wait until sel_ah = "1000";
      win(1) := seg_to_char(seg_ah);                 -- S4 (left)

      if win /= prev_win then
        step_no := (step_no mod STEPS_LOOP) + 1;
        n_checked := n_checked + 1;

        write(OUTPUT_LINE, string'("step "));
        write(OUTPUT_LINE, step_no);
        write(OUTPUT_LINE, string'(" "));
        write(OUTPUT_LINE, win);
        if win /= exp_win(step_no) then
          write(OUTPUT_LINE, string'("   <-- ERROR, expected "));
          write(OUTPUT_LINE, exp_win(step_no));
          err_flag := true;
        end if;
        writeline(OUTFILE, OUTPUT_LINE);
        prev_win := win;
      end if;
    end loop;

    -- reset during operation: all digits off
    reset <= '1';
    wait for 5 * CLK_PERIOD;
    if sel_ah /= "0000" then
      write(OUTPUT_LINE, string'("ERROR: digits not turned off by reset"));
      writeline(OUTFILE, OUTPUT_LINE);
      err_flag := true;
    end if;
    reset <= '0';
    wait for CLK_PERIOD;

    assert (err_flag) report "SUCCESS, all tests passed." severity note;
    assert (not err_flag) report "FAILURE, some tests failed." severity error;

    done <= true;
    wait;
  end process;

  -- only one digit may be enabled at any time
  process (sel_ah)
  begin
    if not is_x(sel_ah) then
      assert sel_ah = "0000" or sel_ah = "0001" or sel_ah = "0010" or
             sel_ah = "0100" or sel_ah = "1000"
        report "More than one digit enabled at the same time!" severity error;
    end if;
  end process;

  -- decimal point must stay off
  process (dp_out)
  begin
    if not is_x(dp_out) then
      if SEG_LOW then
        assert dp_out = '1' report "Decimal point not off" severity error;
      else
        assert dp_out = '0' report "Decimal point not off" severity error;
      end if;
    end if;
  end process;

  -- watchdog: stop with an error if the design never finishes
  process
  begin
    wait until done for 500 us;
    assert done report "TIMEOUT: testbench did not finish" severity failure;
    wait;
  end process;

  decoder_instance : entity work.seven_seg_decoder
    port map (code_in => dc_in, seg_out => dc_out);

  dut_instance : entity work.seven_seg_scroll
    generic map (CLK_FREQ => CLK_FREQ_T, F_MUX => F_MUX_T, F_SCROLL => F_SCROLL_T,
                 SEG_ACTIVE_LOW => SEG_LOW, SEL_ACTIVE_LOW => SEL_LOW)
    port map (clk => clk, reset => reset, start => start,
              seg_out => seg_out, dp_out => dp_out, sel_out => sel_out);

end Behave;