library std;
use std.textio.all;

library ieee;
use ieee.std_logic_1164.all;

entity Testbench is
end entity;

architecture Behave of Testbench is

  -- scaled-down timing: settle 10 cycles, debounce window 1000 cycles
  -- (real design: 500 cycles = 10 us, 875000 cycles = 17.5 ms @ 50 MHz)
  constant CLK_PERIOD : time    := 20 ns;
  constant SETTLE_T   : integer := 10;
  constant DEBOUNCE_T : integer := 1000;
  constant HOLD_T     : integer := 2 * DEBOUNCE_T;      -- clean long press
  constant RELEASE_T  : integer := DEBOUNCE_T + 100;    -- KEY_RELEASE -> IDLE

  constant KEY_NAME : string(1 to 16) := "123A456B789C*0#D";   -- index = row*4 + col + 1

  signal clk       : std_logic := '0';
  signal reset     : std_logic := '1';
  signal row_in    : std_logic_vector(3 downto 0) := "1111";
  signal col_out   : std_logic_vector(3 downto 0);
  signal led_out   : std_logic_vector(3 downto 0);
  signal key_valid : std_logic;
  signal done      : boolean := false;

  -- keypad model: key_down(row*4 + col) = '1' while that key is pressed
  signal key_down  : std_logic_vector(15 downto 0) := (others => '0');

  -- pulse bookkeeping (single driver: monitor process)
  signal pulse_cnt : integer := 0;
  signal mon_err   : integer := 0;

  -- key code (Table 11) for (row, col)
  type code_t is array (0 to 3, 0 to 3) of std_logic_vector(3 downto 0);
  constant EXP_CODE : code_t := (
    0 => ("0001", "0010", "0011", "1010"),
    1 => ("0100", "0101", "0110", "1011"),
    2 => ("0111", "1000", "1001", "1100"),
    3 => ("1110", "0000", "1111", "1101")
  );

  -- std_logic_vector -> string
  function slv_str(v : std_logic_vector(3 downto 0)) return string is
    variable r : string(1 to 4);
  begin
    for i in 0 to 3 loop
      if v(3 - i) = '1' then
        r(i + 1) := '1';
      elsif v(3 - i) = '0' then
        r(i + 1) := '0';
      else
        r(i + 1) := 'X';
      end if;
    end loop;
    return r;
  end function;

begin

  clk <= not clk after CLK_PERIOD / 2 when not done else '0';

  ---------------------------------------------------------------------------
  -- main stimulus + checking
  ---------------------------------------------------------------------------
  process
    variable err_flag : boolean := false;
    FILE OUTFILE : text open write_mode is "outputs.txt";

    variable OUTPUT_LINE : Line;
    variable before      : integer := 0;

    procedure wait_clk(n : integer) is
    begin
      for i in 1 to n loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

    procedure log(s : string) is
    begin
      write(OUTPUT_LINE, s);
      writeline(OUTFILE, OUTPUT_LINE);
    end procedure;

    -- report one check on the file; any failure raises err_flag
    procedure check(ok : boolean; s : string) is
    begin
      if ok then
        log("  ok     " & s);
      else
        log("  ERROR  " & s);
        err_flag := true;
      end if;
    end procedure;

    -- clean press and release of key (r,c); expect 1 pulse and its code
    procedure press_and_check(r, c : integer) is
    begin
      before := pulse_cnt;
      key_down(r * 4 + c) <= '1';
      wait_clk(HOLD_T);
      key_down(r * 4 + c) <= '0';
      wait_clk(RELEASE_T);
      write(OUTPUT_LINE, string'("key "));
      write(OUTPUT_LINE, KEY_NAME(r * 4 + c + 1));
      write(OUTPUT_LINE, string'("  led_out = ") );
      write(OUTPUT_LINE, slv_str(led_out));
      write(OUTPUT_LINE, string'("  pulses = "));
      write(OUTPUT_LINE, pulse_cnt - before);
      if led_out /= EXP_CODE(r, c) or pulse_cnt /= before + 1 then
        write(OUTPUT_LINE, string'("   <-- ERROR, expected "));
        write(OUTPUT_LINE, slv_str(EXP_CODE(r, c)));
        write(OUTPUT_LINE, string'(" and 1 pulse"));
        err_flag := true;
      end if;
      writeline(OUTFILE, OUTPUT_LINE);
    end procedure;

  begin
    -- reset
    reset <= '1';
    wait for 5 * CLK_PERIOD;
    reset <= '0';
    wait for 5 * CLK_PERIOD;

    log("reset  led_out = " & slv_str(led_out));
    check(led_out = "0000" and key_valid = '0', "after reset led_out = 0000, key_valid = 0");
    wait_clk(5 * SETTLE_T);
    check(pulse_cnt = 0, "no key_valid pulse while nothing is pressed");

    -- TEST 1: all keys in the order 1 2 3 A 4 5 6 B 7 8 9 C * 0 # D
    log("TEST 1: keys 1 2 3 A 4 5 6 B 7 8 9 C * 0 # D");
    for r in 0 to 3 loop
      for c in 0 to 3 loop
        press_and_check(r, c);
      end loop;
    end loop;

    -- TEST 2: bouncing contact on key 5 (press and release bounce)
    log("TEST 2: bouncing contact on key 5");
    before := pulse_cnt;
    for i in 1 to 4 loop
      key_down(5) <= '1'; wait_clk(12);
      key_down(5) <= '0'; wait_clk(12);
    end loop;
    key_down(5) <= '1';
    wait_clk(HOLD_T);
    for i in 1 to 3 loop
      key_down(5) <= '0'; wait_clk(10);
      key_down(5) <= '1'; wait_clk(10);
    end loop;
    key_down(5) <= '0';
    wait_clk(RELEASE_T);
    check(pulse_cnt = before + 1 and led_out = "0101",
          "bouncing press gives one pulse and led_out = 0101");

    -- TEST 3: press shorter than the debounce window (about 5 ms of 17.5 ms)
    log("TEST 3: short press on key 9");
    before := pulse_cnt;
    key_down(10) <= '1';
    wait_clk((DEBOUNCE_T * 5) / 17);
    key_down(10) <= '0';
    wait_clk(RELEASE_T);
    check(pulse_cnt = before and led_out = "0101",
          "short press gives no key_valid pulse and no LED change");

    -- TEST 4: long hold gives one pulse, press again after release gives another
    log("TEST 4: key 8 held for a long time");
    before := pulse_cnt;
    key_down(9) <= '1';
    wait_clk(10 * DEBOUNCE_T);
    check(pulse_cnt = before + 1 and led_out = "1000",
          "long hold gives exactly one pulse (no auto-repeat)");
    key_down(9) <= '0';
    wait_clk(RELEASE_T);
    before := pulse_cnt;
    key_down(9) <= '1';
    wait_clk(HOLD_T);
    key_down(9) <= '0';
    wait_clk(RELEASE_T);
    check(pulse_cnt = before + 1, "press again after a clean release gives a second pulse");

    -- TEST 5: two keys in the same column are ignored
    log("TEST 5: keys 1 and 4 (same column) together");
    before := pulse_cnt;
    key_down(0) <= '1';
    key_down(4) <= '1';
    wait_clk(6 * DEBOUNCE_T);
    check(pulse_cnt = before, "two keys in the same column are ignored");
    key_down(0) <= '0';
    key_down(4) <= '0';
    wait_clk(RELEASE_T);

    -- TEST 6: two keys in different columns, lowest column wins
    log("TEST 6: keys 4 (Col 1) and 6 (Col 3) together");
    before := pulse_cnt;
    key_down(4) <= '1';
    key_down(6) <= '1';
    wait_clk(4 * DEBOUNCE_T);
    check(pulse_cnt = before + 1 and led_out = "0100",
          "lowest column wins: key 4 = 0100");
    key_down(4) <= '0';                      -- key 6 still held
    wait_clk(4 * DEBOUNCE_T);
    check(pulse_cnt = before + 1, "other key ignored until all keys are released");
    key_down(6) <= '0';
    wait_clk(RELEASE_T);
    press_and_check(1, 2);                   -- key 6 alone now works

    -- TEST 7: reset in the middle of a press
    log("TEST 7: reset while key D is being debounced");
    key_down(15) <= '1';
    wait_clk(DEBOUNCE_T / 2);
    reset <= '1';
    wait_clk(3);
    reset <= '0';
    wait_clk(2);
    check(led_out = "0000" and key_valid = '0', "reset clears led_out and key_valid");
    wait_clk(HOLD_T);
    key_down(15) <= '0';
    wait_clk(RELEASE_T);
    check(led_out = "1101", "key D still held after reset is detected again");

    -- monitor result
    check(mon_err = 0, "monitor: key_valid single-cycle, led_out only changes with key_valid");

    assert (not err_flag) report "SUCCESS, all tests passed." severity note;
    assert (err_flag = false) report "FAILURE, some tests failed." severity error;
    if err_flag then
      log("RESULT: FAILURE, some tests failed.");
    else
      log("RESULT: SUCCESS, all tests passed.");
    end if;

    done <= true;
    wait;
  end process;

  ---------------------------------------------------------------------------
  -- keypad model: a pressed key connects its row to its column.
  -- Row reads '0' only while that column is driven low (pull-up gives '1').
  ---------------------------------------------------------------------------
  process (col_out, key_down)
    variable v : std_logic_vector(3 downto 0);
  begin
    v := "1111";
    for r in 0 to 3 loop
      for c in 0 to 3 loop
        if key_down(r * 4 + c) = '1' and col_out(c) = '0' then
          v(r) := '0';
        end if;
      end loop;
    end loop;
    row_in <= v;
  end process;

  ---------------------------------------------------------------------------
  -- monitor: counts key_valid pulses and checks the output rules every clock
  ---------------------------------------------------------------------------
  process (clk)
    variable prev_valid : std_logic := '0';
    variable prev_led   : std_logic_vector(3 downto 0) := "0000";
    variable err        : integer := 0;
  begin
    if rising_edge(clk) then
      if reset = '0' and not is_x(led_out) and not is_x(col_out) then
        if key_valid = '1' then
          pulse_cnt <= pulse_cnt + 1;
          if prev_valid = '1' then
            assert false report "key_valid longer than one clock cycle" severity error;
            err := err + 1;
          end if;
        end if;
        if led_out /= prev_led and key_valid = '0' then
          assert false report "led_out changed without key_valid" severity error;
          err := err + 1;
        end if;
        if not (col_out = "0000" or col_out = "1110" or col_out = "1101" or
                col_out = "1011" or col_out = "0111") then
          assert false report "illegal col_out pattern" severity error;
          err := err + 1;
        end if;
        mon_err <= err;
      end if;
      prev_valid := key_valid;
      prev_led   := led_out;
    end if;
  end process;

  -- watchdog: stop with an error if the testbench never finishes
  process
  begin
    wait until done for 6 ms;
    assert done report "TIMEOUT: testbench did not finish" severity failure;
    wait;
  end process;

  -- Design under test, instantiated directly (no DUT wrapper)
  dut_instance : entity work.keypad_interface
    generic map (SETTLE_CYCLES => SETTLE_T, DEBOUNCE_LIMIT => DEBOUNCE_T)
    port map (clk => clk, reset => reset, row_in => row_in,
              col_out => col_out, led_out => led_out, key_valid => key_valid);

end Behave;