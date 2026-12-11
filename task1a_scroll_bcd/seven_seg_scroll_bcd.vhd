library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity seven_seg_scroll_bcd is
    generic (
        CLK_FREQ : integer := 50_000_000;  -- board clock in Hz (CHANGE to your board's clock)
        F_MUX    : integer := 1000;        -- digit refresh clock  (~1 kHz)
        F_SCROLL : integer := 2            -- scroll clock         (~2 Hz)
    );
    port (
        clk      : in  std_logic;
        reset    : in  std_logic;                      -- active high, synchronous
        start    : in  std_logic;                      -- '1' starts scrolling (latched until reset)
        bcd_out  : out std_logic_vector(3 downto 0);   -- J1 pins A,B,C,D (LSB = A)
        sel_out  : out std_logic_vector(3 downto 0)    -- J1 pins D1..D4
    );
end entity;

architecture rtl of seven_seg_scroll_bcd is

    constant MUX_DIV : integer := CLK_FREQ / F_MUX;      -- must be >= 3
    constant SCR_DIV : integer := CLK_FREQ / F_SCROLL;

    -- BCD token for stream position k:
    --   k = 1..9 -> digit k, k = 10 -> digit 0, anything else -> blank "1111"
    function symbol(k : integer) return std_logic_vector is
    begin
        if k >= 1 and k <= 9 then
            return std_logic_vector(to_unsigned(k, 4));
        elsif k = 10 then
            return "0000";
        else
            return "1111";
        end if;
    end function;

    signal mux_cnt   : integer range 0 to MUX_DIV - 1 := 0;
    signal scr_cnt   : integer range 0 to SCR_DIV - 1 := 0;
    signal step      : integer range 0 to 14 := 0;   -- Table 5 step (0 = idle)
    signal step_l    : integer range 0 to 14 := 0;   -- step snapshot for one full mux cycle
    signal running   : std_logic := '0';
    signal load      : std_logic := '0';
    signal digit_idx : integer range 0 to 3 := 0;     -- 0 = digit1 (rightmost) ... 3 = digit4 (leftmost)

begin

    ------------------------------------------------------------------
    -- Scroll clock: advances the step counter at ~2 Hz
    -- Sequence: 0 (idle) -> 1 -> 2 -> ... -> 14 (all blank) -> 1 -> ...
    ------------------------------------------------------------------
    scroll_p : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                scr_cnt <= 0;
                step    <= 0;
                running <= '0';
            else
                if start = '1' then
                    running <= '1';
                end if;

                if running = '1' then
                    if scr_cnt = SCR_DIV - 1 then
                        scr_cnt <= 0;
                        if step = 14 then
                            step <= 1;            -- step 15 == step 1 (loop restarts)
                        else
                            step <= step + 1;
                        end if;
                    else
                        scr_cnt <= scr_cnt + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- Multiplexing clock: one digit at a time, ~1 kHz refresh.
    -- A one-clock dead time (sel_out = "0000") is inserted between
    -- digits so BCD and select never change together -> no ghosting.
    ------------------------------------------------------------------
    mux_p : process (clk)
        variable v_step : integer range 0 to 14;
        variable v_sel  : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            if reset = '1' then
                mux_cnt   <= 0;
                digit_idx <= 0;
                load      <= '0';
                step_l    <= 0;
                sel_out   <= "0000";
                bcd_out   <= "1111";
            else
                if mux_cnt = MUX_DIV - 1 then
                    mux_cnt <= 0;
                    sel_out <= "0000";          -- all digits off (dead time)
                    load    <= '1';
                else
                    mux_cnt <= mux_cnt + 1;

                    if load = '1' then
                        load <= '0';

                        -- take a new snapshot only at the start of a mux cycle,
                        -- so all 4 digits belong to the same scroll step
                        if digit_idx = 0 then
                            v_step := step;
                            step_l <= step;
                        else
                            v_step := step_l;
                        end if;

                        v_sel := (others => '0');
                        v_sel(digit_idx) := '1';
                        sel_out <= v_sel;

                        -- digit1 (right) shows stream(step), digit2 shows stream(step-1), ...
                     bcd_out <= symbol(v_step - (3 - digit_idx));

                        if digit_idx = 3 then
                            digit_idx <= 0;
                        else
                            digit_idx <= digit_idx + 1;
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture;
