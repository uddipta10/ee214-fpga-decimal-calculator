library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity calculator is
    generic (
        CLK_FREQ       : integer := 50_000_000;
        F_MUX          : integer := 1000;
        F_SCROLL       : integer := 2;
        RIGHT_IS_SEL3  : boolean := true;   -- digit orientation, see seven_seg_scroll
        SETTLE_CYCLES  : natural := 500;
        DEBOUNCE_LIMIT : natural := 875000
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        row_in    : in  std_logic_vector(3 downto 0);
        col_out   : out std_logic_vector(3 downto 0);
        seg_out   : out std_logic_vector(6 downto 0);  -- Raw 7-segment outputs (a to g)
        dp_out    : out std_logic;                     -- Connects to DP
        sel_out   : out std_logic_vector(3 downto 0)   -- Connects to S1-S4
    );
end entity;

architecture rtl of calculator is

    constant MAX_TOK : integer := 8;   -- 9999 x 9999 = 99 980 001 -> 8 digits

    signal internal_key   : std_logic_vector(3 downto 0);
    signal internal_valid : std_logic;
    signal internal_leds  : std_logic_vector(3 downto 0);

    type calc_state_t is (INIT, GET_OP1, SAVE_OP, GET_OP2, EXECUTE,
                          ERASE_DIGIT, CLEAR_ALL, DISPLAY_RESULT);
    signal current_calc_state, next_calc_state : calc_state_t;

    -- key codes (Table 11 of the keypad task)
    constant K_A     : std_logic_vector(3 downto 0) := "1010";
    constant K_B     : std_logic_vector(3 downto 0) := "1011";
    constant K_C     : std_logic_vector(3 downto 0) := "1100";
    constant K_D     : std_logic_vector(3 downto 0) := "1101";
    constant K_STAR  : std_logic_vector(3 downto 0) := "1110";   -- erase
    constant K_HASH  : std_logic_vector(3 downto 0) := "1111";   -- clear all

    -- display tokens
    constant TOK_MINUS : std_logic_vector(3 downto 0) := "1010";
    constant TOK_BLANK : std_logic_vector(3 downto 0) := "1110";

    -- decoded key events (only '1' for the single clock of key_valid)
    signal key_digit, key_arith, key_eq, key_erase, key_clear : std_logic;

    -- datapath registers
    type op_t is (OP_NONE, OP_ADD, OP_SUB, OP_MUL);
    signal op_flag   : op_t;
    signal op1_buf   : std_logic_vector(15 downto 0);   -- 4 x BCD
    signal op2_buf   : std_logic_vector(15 downto 0);
    signal in_op2    : std_logic;                        -- '1' once the operator was stored
    signal neg_flag  : std_logic;
    signal ex_cnt    : integer range 0 to 31;
    signal ex_done   : std_logic;
    signal dd_bin    : unsigned(26 downto 0);            -- binary result / double-dabble shifter
    signal dd_bcd    : std_logic_vector(31 downto 0);    -- 8 x BCD
    signal rst_tok   : std_logic_vector(31 downto 0);    -- formatted result tokens
    signal rst_len   : std_logic_vector(3 downto 0);

    -- display interface
    signal act_buf    : std_logic_vector(15 downto 0);
    signal ent_tok    : std_logic_vector(31 downto 0);
    signal ent_len    : std_logic_vector(3 downto 0);
    signal disp_tok   : std_logic_vector(31 downto 0);
    signal disp_len   : std_logic_vector(3 downto 0);

    ---------------------------------------------------------------------------
    -- Leading-zero suppression / sign formatting.
    -- bcd: 8 digits (digit 0 = LSD). Result: tokens (token 0 = right-most) and
    -- the number of used tokens. A value of 0 still shows one "0".
    ---------------------------------------------------------------------------
    procedure format_tokens(
        bcd     : in  std_logic_vector(31 downto 0);
        neg     : in  std_logic;
        tokens  : out std_logic_vector(31 downto 0);
        len     : out std_logic_vector(3 downto 0)) is
        variable k : integer range 0 to 7 := 0;
        variable n : integer range 0 to 9;
    begin
        k := 0;
        for i in 7 downto 0 loop                       -- most significant non-zero digit
            if bcd(4*i+3 downto 4*i) /= "0000" then
                k := i;
                exit;
            end if;
        end loop;
        for i in 0 to 7 loop
            if i <= k then
                tokens(4*i+3 downto 4*i) := bcd(4*i+3 downto 4*i);
            elsif i = k + 1 and neg = '1' then
                tokens(4*i+3 downto 4*i) := TOK_MINUS;  -- directly left of the MSD
            else
                tokens(4*i+3 downto 4*i) := TOK_BLANK;
            end if;
        end loop;
        n := k + 1;
        if neg = '1' then
            n := n + 1;
        end if;
        len := std_logic_vector(to_unsigned(n, 4));
    end procedure;

    -- 4 packed BCD digits -> binary (0..9999)
    function bcd_to_bin(b : std_logic_vector(15 downto 0)) return unsigned is
        variable r : unsigned(13 downto 0);
    begin
        r := resize(unsigned(b(15 downto 12)) * to_unsigned(1000, 10), 14)
           + resize(unsigned(b(11 downto 8))  * to_unsigned(100, 7), 14)
           + resize(unsigned(b(7 downto 4))   * to_unsigned(10, 4), 14)
           + resize(unsigned(b(3 downto 0)), 14);
        return r;
    end function;

begin

    ---------------------------------------------------------------------------
    -- Sub-modules
    ---------------------------------------------------------------------------
    keypad_inst: entity work.keypad_interface
        generic map (
            SETTLE_CYCLES  => SETTLE_CYCLES,
            DEBOUNCE_LIMIT => DEBOUNCE_LIMIT
        )
        port map (
            clk       => clk,
            reset     => reset,
            row_in    => row_in,
            col_out   => col_out,
            led_out   => internal_leds,   -- latched key code (also visible on the LEDs)
            key_valid => internal_valid
        );

    internal_key <= internal_leds;        -- code that belongs to the current key_valid pulse

    display_inst: entity work.seven_seg_scroll
        generic map (
            CLK_FREQ => CLK_FREQ,
            F_MUX    => F_MUX,
            F_SCROLL => F_SCROLL,
            MAX_TOK  => MAX_TOK,
            RIGHT_IS_SEL3 => RIGHT_IS_SEL3
        )
        port map (
            clk       => clk,
            reset     => reset,
            tokens_in => disp_tok,
            len_in    => disp_len,
            seg_out   => seg_out,
            dp_out    => dp_out,
            sel_out   => sel_out
        );

    ---------------------------------------------------------------------------
    -- Key decoding (combinational)
    ---------------------------------------------------------------------------
    key_digit <= '1' when internal_valid = '1' and unsigned(internal_key) <= 9 else '0';
    key_arith <= '1' when internal_valid = '1' and
                          (internal_key = K_A or internal_key = K_B or internal_key = K_C) else '0';
    key_eq    <= '1' when internal_valid = '1' and internal_key = K_D    else '0';
    key_erase <= '1' when internal_valid = '1' and internal_key = K_STAR else '0';
    key_clear <= '1' when internal_valid = '1' and internal_key = K_HASH else '0';

    ---------------------------------------------------------------------------
    -- (1) State register
    ---------------------------------------------------------------------------
    state_reg_p : process (clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                current_calc_state <= INIT;
            else
                current_calc_state <= next_calc_state;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- (2) Next-state logic (combinational)
    ---------------------------------------------------------------------------
    next_state_p : process (current_calc_state, key_digit, key_arith, key_eq,
                            key_erase, key_clear, in_op2, ex_done)
    begin
        next_calc_state <= current_calc_state;
        case current_calc_state is

            when INIT =>
                next_calc_state <= GET_OP1;

            when GET_OP1 =>
                if    key_clear = '1' then next_calc_state <= CLEAR_ALL;
                elsif key_erase = '1' then next_calc_state <= ERASE_DIGIT;
                elsif key_arith = '1' then next_calc_state <= SAVE_OP;
                end if;                                  -- digits stay in GET_OP1

            when SAVE_OP =>
                next_calc_state <= GET_OP2;

            when GET_OP2 =>
                if    key_clear = '1' then next_calc_state <= CLEAR_ALL;
                elsif key_erase = '1' then next_calc_state <= ERASE_DIGIT;
                elsif key_eq    = '1' then next_calc_state <= EXECUTE;
                end if;

            when ERASE_DIGIT =>
                if in_op2 = '1' then next_calc_state <= GET_OP2;
                else                 next_calc_state <= GET_OP1;
                end if;

            when CLEAR_ALL =>
                next_calc_state <= INIT;

            when EXECUTE =>
                if ex_done = '1' then
                    next_calc_state <= DISPLAY_RESULT;
                end if;

            when DISPLAY_RESULT =>
                if    key_clear = '1' then next_calc_state <= CLEAR_ALL;
                elsif key_digit = '1' then next_calc_state <= GET_OP1;   -- start a new calculation
                end if;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- (3) Datapath: operand buffers, flags, ALU, binary -> BCD, formatting
    ---------------------------------------------------------------------------
    ex_done <= '1' when ex_cnt = 29 else '0';

    datapath_p : process (clk)
        variable a, b  : unsigned(13 downto 0);
        variable v_bcd : std_logic_vector(31 downto 0);
        variable v_tok : std_logic_vector(31 downto 0);
        variable v_len : std_logic_vector(3 downto 0);
    begin
        if rising_edge(clk) then
            ex_cnt <= 0;                                   -- default: only counts inside EXECUTE

            if reset = '1' then
                op1_buf  <= (others => '0');
                op2_buf  <= (others => '0');
                op_flag  <= OP_NONE;
                in_op2   <= '0';
                neg_flag <= '0';
                dd_bin   <= (others => '0');
                dd_bcd   <= (others => '0');
                rst_tok  <= (others => '1');
                rst_len  <= (others => '0');
            else
                case current_calc_state is

                    when INIT | CLEAR_ALL =>               -- flush everything
                        op1_buf  <= (others => '0');
                        op2_buf  <= (others => '0');
                        op_flag  <= OP_NONE;
                        in_op2   <= '0';
                        neg_flag <= '0';
                        dd_bin   <= (others => '0');
                        dd_bcd   <= (others => '0');

                    when GET_OP1 =>
                        if key_digit = '1' then            -- left shift + append (max 4 digits)
                            if op1_buf(15 downto 12) = "0000" then
                                op1_buf <= op1_buf(11 downto 0) & internal_key;
                            end if;
                        elsif key_arith = '1' then         -- lock in the operation
                            if    internal_key = K_A then op_flag <= OP_ADD;
                            elsif internal_key = K_B then op_flag <= OP_SUB;
                            else                          op_flag <= OP_MUL;
                            end if;
                        end if;

                    when SAVE_OP =>                        -- Op1 kept, workspace for Op2 cleared
                        op2_buf <= (others => '0');
                        in_op2  <= '1';

                    when GET_OP2 =>
                        if key_digit = '1' then
                            if op2_buf(15 downto 12) = "0000" then
                                op2_buf <= op2_buf(11 downto 0) & internal_key;
                            end if;
                        end if;

                    when ERASE_DIGIT =>                    -- right shift: drop last digit
                        if in_op2 = '1' then
                            op2_buf <= "0000" & op2_buf(15 downto 4);
                        else
                            op1_buf <= "0000" & op1_buf(15 downto 4);
                        end if;

                    when EXECUTE =>
                        if ex_cnt < 29 then
                            ex_cnt <= ex_cnt + 1;
                        else
                            ex_cnt <= 29;
                        end if;

                        if ex_cnt = 0 then                 -- ALU
                            a := bcd_to_bin(op1_buf);
                            b := bcd_to_bin(op2_buf);
                            neg_flag <= '0';
                            dd_bcd   <= (others => '0');
                            case op_flag is
                                when OP_ADD =>
                                    dd_bin <= resize(a, 27) + resize(b, 27);
                                when OP_SUB =>
                                    if a >= b then
                                        dd_bin <= resize(a - b, 27);
                                    else
                                        dd_bin   <= resize(b - a, 27);   -- magnitude
                                        neg_flag <= '1';                 -- negative sign flag
                                    end if;
                                when OP_MUL =>
                                    dd_bin <= resize(a * b, 27);
                                when others =>
                                    dd_bin <= resize(b, 27);
                            end case;

                        elsif ex_cnt <= 27 then            -- double dabble (27 iterations)
                            v_bcd := dd_bcd;
                            for i in 0 to 7 loop
                                if unsigned(v_bcd(4*i+3 downto 4*i)) > 4 then
                                    v_bcd(4*i+3 downto 4*i) :=
                                        std_logic_vector(unsigned(v_bcd(4*i+3 downto 4*i)) + 3);
                                end if;
                            end loop;
                            dd_bcd <= v_bcd(30 downto 0) & dd_bin(26);
                            dd_bin <= dd_bin(25 downto 0) & '0';

                        elsif ex_cnt = 28 then             -- zero suppression + minus token
                            format_tokens(dd_bcd, neg_flag, v_tok, v_len);
                            rst_tok <= v_tok;
                            rst_len <= v_len;
                        end if;

                    when DISPLAY_RESULT =>
                        if key_digit = '1' then            -- digit after a result: new calculation
                            op1_buf  <= "000000000000" & internal_key;
                            op2_buf  <= (others => '0');
                            op_flag  <= OP_NONE;
                            in_op2   <= '0';
                            neg_flag <= '0';
                        end if;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- (4) Output logic (combinational): what the display shows
    --     entry states  -> active operand buffer, leading zeros blanked
    --     DISPLAY_RESULT -> formatted result (static or scrolling)
    ---------------------------------------------------------------------------
    act_buf <= op2_buf when in_op2 = '1' else op1_buf;

    entry_fmt_p : process (act_buf)
        variable t : std_logic_vector(31 downto 0);
        variable l : std_logic_vector(3 downto 0);
    begin
        format_tokens(x"0000" & act_buf, '0', t, l);
        ent_tok <= t;
        ent_len <= l;
    end process;

    disp_tok <= rst_tok when current_calc_state = DISPLAY_RESULT else ent_tok;
    disp_len <= rst_len when current_calc_state = DISPLAY_RESULT else ent_len;

end architecture;