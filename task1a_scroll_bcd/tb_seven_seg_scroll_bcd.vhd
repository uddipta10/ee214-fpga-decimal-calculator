library std;
use std.textio.all;

library ieee;
use ieee.std_logic_1164.all;

entity Testbench is
end entity;

architecture Behave of Testbench is

  -- scaled-down clocks: mux divider 4, scroll divider 32
  constant CLK_FREQ_T : integer := 4000;
  constant F_MUX_T    : integer := 1000;
  constant F_SCROLL_T : integer := 125;
  constant CLK_PERIOD : time    := 10 ns;
  constant STEP_TIME  : time    := CLK_PERIOD * (CLK_FREQ_T / F_SCROLL_T);

  constant STREAM      : string(1 to 10) := "1234567890";  -- scrolling stream
  constant STEPS_LOOP  : integer := 14;                      -- steps 1..14 per loop
  constant LOOPS       : integer := 2;                       -- loops to check

  signal clk     : std_logic := '0';
  signal reset   : std_logic := '1';
  signal start   : std_logic := '0';
  signal bcd_out : std_logic_vector(3 downto 0);
  signal sel_out : std_logic_vector(3 downto 0);
  signal done    : boolean := false;

  -- BCD code (Table 4) -> character, '_' = blank (1111)
  function bcd_to_char(v : std_logic_vector(3 downto 0)) return character is
  begin
    case v is
      when "0000" => return '0';
      when "0001" => return '1';
      when "0010" => return '2';
      when "0011" => return '3';
      when "0100" => return '4';
      when "0101" => return '5';
      when "0110" => return '6';
      when "0111" => return '7';
      when "1000" => return '8';
      when "1001" => return '9';
      when "1111" => return '_';
      when others => return '?';
    end case;
  end function;

  -- expected display (S4 S3 S2 S1) at scroll step s (Table 5)
  function exp_win(s : integer) return string is
    variable r : string(1 to 4);
    variable p : integer;
  begin
    for j in 1 to 4 loop
      p := s - (4 - j);
      if p >= 1 and p <= 10 then
        r(j) := STREAM(p);
      else
        r(j) := '_';
      end if;
    end loop;
    return r;
  end function;

begin

  clk <= not clk after CLK_PERIOD / 2 when not done else '0';

  process
    variable err_flag : boolean := false;
    FILE OUTFILE : text open write_mode is "outputs.txt";

    variable OUTPUT_LINE : Line;
    variable win      : string(1 to 4) := "____";   -- S4 S3 S2 S1
    variable prev_win : string(1 to 4) := "____";
    variable step_no  : integer := 0;               -- 1..14
    variable n_checked: integer := 0;
  begin
    reset <= '1';
    start <= '0';
    wait for 10 * CLK_PERIOD;
    reset <= '0';
    wait for 3 * STEP_TIME;

    wait until sel_out = "0001";
    win(4) := bcd_to_char(bcd_out);
    wait until sel_out = "0010";
    win(3) := bcd_to_char(bcd_out);
    wait until sel_out = "0100";
    win(2) := bcd_to_char(bcd_out);
    wait until sel_out = "1000";
    win(1) := bcd_to_char(bcd_out);

    write(OUTPUT_LINE, string'("idle  ") & win);
    writeline(OUTFILE, OUTPUT_LINE);
    if win /= "____" then
      write(OUTPUT_LINE, string'("ERROR: display not blank in idle state"));
      writeline(OUTFILE, OUTPUT_LINE);
      err_flag := true;
    end if;

    start <= '1';
    wait for 2 * CLK_PERIOD;
    start <= '0';

    while n_checked < LOOPS * STEPS_LOOP loop
      wait until sel_out = "0001";
      win(4) := bcd_to_char(bcd_out);                -- digit 1 = S1 (right)
      wait until sel_out = "0010";
      win(3) := bcd_to_char(bcd_out);                -- digit 2 = S2
      wait until sel_out = "0100";
      win(2) := bcd_to_char(bcd_out);                -- digit 3 = S3
      wait until sel_out = "1000";
      win(1) := bcd_to_char(bcd_out);                -- digit 4 = S4 (left)

      if win /= prev_win then                        -- display moved one step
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

    reset <= '1';
    wait for 5 * CLK_PERIOD;
    if sel_out /= "0000" or bcd_out /= "1111" then
      write(OUTPUT_LINE, string'("ERROR: outputs not cleared by reset"));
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
  process (sel_out)
  begin
    if not is_x(sel_out) then                        -- skip the 'U' at time 0
      assert sel_out = "0000" or sel_out = "0001" or sel_out = "0010" or
             sel_out = "0100" or sel_out = "1000"
        report "More than one digit enabled at the same time!" severity error;
    end if;
  end process;

  -- watchdog: stop with an error if the design never finishes
  process
  begin
    wait until done for 500 us;
    assert done report "TIMEOUT: testbench did not finish" severity failure;
    wait;
  end process;

  -- Design under test, instantiated directly (no DUT wrapper)
  dut_instance : entity work.seven_seg_scroll_bcd
    generic map (CLK_FREQ => CLK_FREQ_T, F_MUX => F_MUX_T, F_SCROLL => F_SCROLL_T)
    port map (clk => clk, reset => reset, start => start,
              bcd_out => bcd_out, sel_out => sel_out);

end Behave;