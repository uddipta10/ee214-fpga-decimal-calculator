library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity seven_seg_scroll is
    generic (
        CLK_FREQ       : integer := 50_000_000;  -- board clock in Hz (CHANGE to your board's clock)
        F_MUX          : integer := 1000;        -- refresh clock  (~1 kHz)
        F_SCROLL       : integer := 2;           -- scroll clock   (~2 Hz)
        SEG_ACTIVE_LOW : boolean := true;        -- common anode: segment pin must be '0' to light
        SEL_ACTIVE_LOW : boolean := false        -- set true if the digit-select transistors need '0'
    );
    port (
        clk     : in  std_logic;
        reset   : in  std_logic;                       -- active high, synchronous
        start   : in  std_logic;                       -- '1' starts scrolling (latched until reset)
        seg_out : out std_logic_vector(6 downto 0);    -- Connects directly to segments a-g (a = bit 6)
        dp_out  : out std_logic;                       -- Connects to hardware DP (kept off)
        sel_out : out std_logic_vector(3 downto 0)     -- Connects to hardware S1-S4 (D1..D4)
    );
end entity;

architecture behavioral of seven_seg_scroll is

    constant MUX_DIV : integer := CLK_FREQ / F_MUX;      -- >= 2
    constant SCR_DIV : integer := CLK_FREQ / F_SCROLL;

    -- one-clock enable pulses derived from the master clock
    signal mux_clk    : std_logic := '0';
    signal scroll_clk : std_logic := '0';

    -- Internal display buffer storing 4-bit encoded values
    type display_buffer_t is array (0 to 3) of std_logic_vector(3 downto 0);
    signal current_digits : display_buffer_t := (others => "1111");   -- (0)=S1 right ... (3)=S4 left

    -- Scrolling stream: Display_Buffer(8) enters first from the right.
    -- Edit these 9 codes for your roll numbers. "1010" = minus sign.
    -- Current stream: 2 0 2 5 - 1 2 2 0
    type stream_t is array (8 downto 0) of std_logic_vector(3 downto 0);
    constant Display_Buffer : stream_t := (
        "0011",   -- [8] 3
        "1001",   -- [7] 9
        "0001",   -- [6] 1
        "0111",   -- [5] 7
        "1010",   -- [4] -
        "0011",   -- [3] 3
        "1001",   -- [2] 9
        "0001",   -- [1] 1
        "0110");  -- [0]6

    -- p = 1..9 : p-th symbol that entered; anything else : blank token
    function symbol(p : integer) return std_logic_vector is
    begin
        if p >= 1 and p <= 9 then
            return Display_Buffer(9 - p);
        else
            return "1111";
        end if;
    end function;

    signal mux_cnt   : integer range 0 to MUX_DIV - 1 := 0;
    signal scr_cnt   : integer range 0 to SCR_DIV - 1 := 0;
    signal step      : integer range 0 to 13 := 0;       -- Table 8 step (0 = idle)
    signal running   : std_logic := '0';
    signal load      : std_logic := '0';
    signal digit_idx : integer range 0 to 3 := 0;

    signal dec_code  : std_logic_vector(3 downto 0);
    signal seg_dec   : std_logic_vector(6 downto 0);     -- decoder output, active high
    signal seg_int   : std_logic_vector(6 downto 0) := (others => '0');
    signal sel_int   : std_logic_vector(3 downto 0) := (others => '0');  -- active high

begin

    ------------------------------------------------------------------
    -- Clock dividers -> mux_clk (~1 kHz) and scroll_clk (~2 Hz) pulses
    ------------------------------------------------------------------
    div_p : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                mux_cnt    <= 0;
                scr_cnt    <= 0;
                mux_clk    <= '0';
                scroll_clk <= '0';
                running    <= '0';
            else
                mux_clk    <= '0';
                scroll_clk <= '0';

                if mux_cnt = MUX_DIV - 1 then
                    mux_cnt <= 0;
                    mux_clk <= '1';
                else
                    mux_cnt <= mux_cnt + 1;
                end if;

                if start = '1' then
                    running <= '1';
                end if;

                if running = '1' then
                    if scr_cnt = SCR_DIV - 1 then
                        scr_cnt    <= 0;
                        scroll_clk <= '1';
                    else
                        scr_cnt <= scr_cnt + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- Display FSM step counter: 0 (idle) -> 1 ... 13 (blank) -> 1 ...
    ------------------------------------------------------------------
    step_p : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                step <= 0;
            elsif scroll_clk = '1' then
                if step = 13 then
                    step <= 1;                  -- step 14 == step 1 (loop restarts)
                else
                    step <= step + 1;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- Multiplexing: each refresh tick shows one digit.
    -- One clock of dead time (all digits off) between digits -> no ghosting.
    -- current_digits is refreshed only after digit 4, so all four digits
    -- of a refresh cycle belong to the same scroll step.
    ------------------------------------------------------------------
    dec_code <= current_digits(digit_idx);

    u_dec : entity work.seven_seg_decoder
        port map (
            code_in => dec_code,
            seg_out => seg_dec);

    mux_p : process (clk)
        variable v_sel : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            if reset = '1' then
                load           <= '0';
                digit_idx      <= 0;
                sel_int        <= (others => '0');
                seg_int        <= (others => '0');
                current_digits <= (others => "1111");
            else
                if mux_clk = '1' then
                    sel_int <= (others => '0');          -- dead time
                    load    <= '1';
                elsif load = '1' then
                    load <= '0';

                    v_sel := (others => '0');
                    v_sel(digit_idx) := '1';
                    sel_int <= v_sel;
                    seg_int <= seg_dec;                  -- code of the selected digit

                    if digit_idx = 3 then
                        digit_idx <= 0;
                        for i in 0 to 3 loop             -- S1 = symbol(step), S2 = symbol(step-1) ...
                            current_digits(i) <= symbol(step-(3 - i));
                        end loop;
                    else
                        digit_idx <= digit_idx + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Output polarity (display is common anode)
    seg_out <= not seg_int when SEG_ACTIVE_LOW else seg_int;
    sel_out <= not sel_int when SEL_ACTIVE_LOW else sel_int;
    dp_out  <= '1' when SEG_ACTIVE_LOW else '0';        -- decimal point always off

end architecture;
