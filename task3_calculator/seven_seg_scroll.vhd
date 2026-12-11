library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity seven_seg_scroll is
    generic (
        CLK_FREQ       : integer := 50_000_000;  -- board clock in Hz
        F_MUX          : integer := 1000;        -- refresh clock  (~1 kHz)
        F_SCROLL       : integer := 2;           -- scroll clock   (~2 Hz)
        MAX_TOK        : integer := 8;           -- longest result (digits + sign)
        RIGHT_IS_SEL3  : boolean := true;        -- true : right-most digit (S1 position) is driven by sel_out(3)
                                                 --        (orientation of the final Task 1 file)
                                                 -- false: right-most digit is sel_out(0)
        SEG_ACTIVE_LOW : boolean := true;        -- common anode
        SEL_ACTIVE_LOW : boolean := false
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;                                   -- active high, synchronous
        tokens_in : in  std_logic_vector(4*MAX_TOK-1 downto 0);      -- display tokens (LSB token first)
        len_in    : in  std_logic_vector(3 downto 0);                -- number of valid tokens
        seg_out   : out std_logic_vector(6 downto 0);                -- segments a-g (a = bit 6)
        dp_out    : out std_logic;                                   -- decimal point (kept off)
        sel_out   : out std_logic_vector(3 downto 0)                 -- S1-S4
    );
end entity;

architecture behavioral of seven_seg_scroll is

    constant MUX_DIV : integer := CLK_FREQ / F_MUX;
    constant SCR_DIV : integer := CLK_FREQ / F_SCROLL;
    constant BLANK   : std_logic_vector(3 downto 0) := "1110";

    signal mux_clk    : std_logic := '0';
    signal scroll_clk : std_logic := '0';

    type display_buffer_t is array (0 to 3) of std_logic_vector(3 downto 0);
    signal current_digits : display_buffer_t := (others => BLANK);  -- indexed by sel_out bit

    signal mux_cnt   : integer range 0 to MUX_DIV - 1 := 0;
    signal scr_cnt   : integer range 0 to SCR_DIV - 1 := 0;
    signal step      : integer range 0 to MAX_TOK + 4 := 0;   -- scroll step (0 = blank start)
    signal load      : std_logic := '0';
    signal digit_idx : integer range 0 to 3 := 0;

    signal n_tok       : integer range 0 to 15;
    signal scroll_mode : std_logic;

    signal dec_code  : std_logic_vector(3 downto 0);
    signal seg_dec   : std_logic_vector(6 downto 0);
    signal seg_int   : std_logic_vector(6 downto 0) := (others => '0');
    signal sel_int   : std_logic_vector(3 downto 0) := (others => '0');

    -- tokens as an array: tok_arr(i) = token i (0 = least significant / right-most)
    type tok_arr_t is array (0 to MAX_TOK - 1) of std_logic_vector(3 downto 0);
    signal tok_arr : tok_arr_t;

begin

    tok_gen : for i in 0 to MAX_TOK - 1 generate
        tok_arr(i) <= tokens_in(4*i+3 downto 4*i);
    end generate;

    n_tok       <= to_integer(unsigned(len_in));
    scroll_mode <= '1' when n_tok > 4 else '0';

    ------------------------------------------------------------------
    -- Clock dividers: mux_clk always, scroll_clk only in scroll mode
    ------------------------------------------------------------------
    div_p : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                mux_cnt    <= 0;
                scr_cnt    <= 0;
                mux_clk    <= '0';
                scroll_clk <= '0';
            else
                mux_clk    <= '0';
                scroll_clk <= '0';

                if mux_cnt = MUX_DIV - 1 then
                    mux_cnt <= 0;
                    mux_clk <= '1';
                else
                    mux_cnt <= mux_cnt + 1;
                end if;

                if scroll_mode = '1' then
                    if scr_cnt = SCR_DIV - 1 then
                        scr_cnt    <= 0;
                        scroll_clk <= '1';
                    else
                        scr_cnt <= scr_cnt + 1;
                    end if;
                else
                    scr_cnt <= 0;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- Scroll step counter: 0 (blank) -> 1 ... n+4 (blank) -> 1 ...
    -- Held at 0 whenever the content is static.
    ------------------------------------------------------------------
    step_p : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' or scroll_mode = '0' then
                step <= 0;
            elsif scroll_clk = '1' then
                if step >= n_tok + 4 then
                    step <= 1;
                else
                    step <= step + 1;
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- Multiplexing (same scheme as Task 1: dead time between digits,
    -- window refreshed once per full 4-digit refresh cycle)
    ------------------------------------------------------------------
    dec_code <= current_digits(digit_idx);

    u_dec : entity work.seven_seg_decoder
        port map (code_in => dec_code, seg_out => seg_dec);

    mux_p : process (clk)
        variable v_sel : std_logic_vector(3 downto 0);
        variable p     : integer;
        variable idx   : integer range 0 to 3;
    begin
        if rising_edge(clk) then
            if reset = '1' then
                load           <= '0';
                digit_idx      <= 0;
                sel_int        <= (others => '0');
                seg_int        <= (others => '0');
                current_digits <= (others => BLANK);
            else
                if mux_clk = '1' then
                    sel_int <= (others => '0');          -- dead time
                    load    <= '1';
                elsif load = '1' then
                    load <= '0';

                    v_sel := (others => '0');
                    v_sel(digit_idx) := '1';
                    sel_int <= v_sel;
                    seg_int <= seg_dec;

                    if digit_idx = 3 then
                        digit_idx <= 0;
                        for j in 0 to 3 loop             -- j = 0 : right-most position
                            if RIGHT_IS_SEL3 then
                                idx := 3 - j;
                            else
                                idx := j;
                            end if;
                            if scroll_mode = '1' then
                                -- position j shows stream symbol p = step - j;
                                -- symbol p (1 = first to enter) = token n-p
                                p := step - j;
                                if p >= 1 and p <= n_tok and (n_tok - p) < MAX_TOK then
                                    current_digits(idx) <= tok_arr(n_tok - p);
                                else
                                    current_digits(idx) <= BLANK;
                                end if;
                            else
                                current_digits(idx) <= tok_arr(j);
                            end if;
                        end loop;
                    else
                        digit_idx <= digit_idx + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    seg_out <= not seg_int when SEG_ACTIVE_LOW else seg_int;
    sel_out <= not sel_int when SEL_ACTIVE_LOW else sel_int;
    dp_out  <= '1' when SEG_ACTIVE_LOW else '0';

end architecture;