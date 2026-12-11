library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity keypad_interface is
    generic (
        SETTLE_CYCLES  : natural := 500;     -- 10 us  @ 50 MHz
        DEBOUNCE_LIMIT : natural := 875000   -- 17.5 ms @ 50 MHz
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;                       -- active high
        row_in    : in  std_logic_vector(3 downto 0);
        col_out   : out std_logic_vector(3 downto 0);
        led_out   : out std_logic_vector(3 downto 0);    -- Maps directly to FPGA built-in LEDs
        key_valid : out std_logic
    );
end entity;

architecture behavioral of keypad_interface is

    type state_t is (IDLE, SCAN_COL1, SCAN_COL2, SCAN_COL3, SCAN_COL4,
                     KEY_PRESS, DEBOUNCE, KEY_RELEASE);
    signal current_state, next_state : state_t;
    signal debounce_counter    : unsigned(19 downto 0);
    signal internal_key_value  : std_logic_vector(3 downto 0);

    -- synchroniser + latched scan result
    signal row_meta, row_sync  : std_logic_vector(3 downto 0);
    signal row_pat             : std_logic_vector(3 downto 0);  -- latched row pattern
    signal col_sel             : unsigned(1 downto 0);          -- latched column 0..3
    signal col_out_i           : std_logic_vector(3 downto 0);
    signal key_valid_i         : std_logic;

    -- helper flags / indices
    signal scan_idx            : natural range 0 to 3;
    signal settle_done         : boolean;
    signal debounce_done       : boolean;

    -- Table 10 : column scan patterns (index k = 0..3 -> Col 1..Col 4)
    type col_pat_t is array (0 to 3) of std_logic_vector(3 downto 0);
    constant PATTERN : col_pat_t := ("1110", "1101", "1011", "0111");

    -- Table 11 : key codes, indexed (row, column)
    type key_map_t is array (0 to 3, 0 to 3) of std_logic_vector(3 downto 0);
    constant KEY_CODE : key_map_t := (
        0 => ("0001", "0010", "0011", "1010"),   -- Row 1 :  1 2 3 A
        1 => ("0100", "0101", "0110", "1011"),   -- Row 2 :  4 5 6 B
        2 => ("0111", "1000", "1001", "1100"),   -- Row 3 :  7 8 9 C
        3 => ("1110", "0000", "1111", "1101")    -- Row 4 :  * 0 # D
    );

    constant SETTLE_TC   : unsigned(19 downto 0) := to_unsigned(SETTLE_CYCLES  - 1, 20);
    constant DEBOUNCE_TC : unsigned(19 downto 0) := to_unsigned(DEBOUNCE_LIMIT - 1, 20);

    -- exactly one '0' in x ?
    function one_cold(x : std_logic_vector(3 downto 0)) return boolean is
        variable n : natural := 0;
    begin
        for i in 0 to 3 loop
            if x(i) = '0' then
                n := n + 1;
            end if;
        end loop;
        return n = 1;
    end function;

    -- index of the (single) '0' in x
    function row_of(x : std_logic_vector(3 downto 0)) return natural is
    begin
        for i in 0 to 3 loop
            if x(i) = '0' then
                return i;
            end if;
        end loop;
        return 0;
    end function;

begin
    assert SETTLE_CYCLES >= 8
        report "SETTLE_CYCLES must be >= 8" severity failure;
    assert DEBOUNCE_LIMIT >= 2 and DEBOUNCE_LIMIT < 2**20
        report "DEBOUNCE_LIMIT does not fit the 20-bit counter" severity failure;

    -- Assign local register stream out to external physical visual array pins
    led_out   <= internal_key_value;
    col_out   <= col_out_i;
    key_valid <= key_valid_i;

    ---------------------------------------------------------------------------
    -- helper (combinational) signals
    ---------------------------------------------------------------------------
    with current_state select
        scan_idx <= 0 when SCAN_COL1,
                    1 when SCAN_COL2,
                    2 when SCAN_COL3,
                    3 when others;

    settle_done   <= (debounce_counter = SETTLE_TC);
    debounce_done <= (debounce_counter = DEBOUNCE_TC);

    ---------------------------------------------------------------------------
    -- Next-state logic (combinational)
    ---------------------------------------------------------------------------
    p_next : process(current_state, row_sync, row_pat, settle_done, debounce_done)
    begin
        next_state <= current_state;
        case current_state is

            when IDLE =>
                if row_sync /= "1111" then
                    next_state <= SCAN_COL1;
                end if;

            when SCAN_COL1 | SCAN_COL2 | SCAN_COL3 | SCAN_COL4 =>
                if settle_done then
                    if one_cold(row_sync) then          -- exactly one key found
                        next_state <= KEY_PRESS;
                    else                                -- nothing / >1 zero in this column
                        case current_state is
                            when SCAN_COL1 => next_state <= SCAN_COL2;
                            when SCAN_COL2 => next_state <= SCAN_COL3;
                            when SCAN_COL3 => next_state <= SCAN_COL4;
                            when others    => next_state <= IDLE;   -- glitch
                        end case;
                    end if;
                end if;

            when KEY_PRESS =>
                next_state <= DEBOUNCE;

            when DEBOUNCE =>
                if row_sync /= row_pat then             -- bounce / short press
                    next_state <= IDLE;
                elsif debounce_done then
                    next_state <= KEY_RELEASE;
                end if;

            when KEY_RELEASE =>
                if row_sync = "1111" and debounce_done then
                    next_state <= IDLE;
                end if;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Registers, counter, latches and outputs (synchronous, active-high reset)
    ---------------------------------------------------------------------------
    p_seq : process(clk)
    begin
        if rising_edge(clk) then
            if reset = '1' then
                current_state      <= IDLE;
                debounce_counter   <= (others => '0');
                internal_key_value <= "0000";
                key_valid_i        <= '0';
                col_out_i          <= "0000";
                row_meta           <= "1111";
                row_sync           <= "1111";
                row_pat            <= "1111";
                col_sel            <= (others => '0');
            else
                -- two-flop synchroniser for the asynchronous mechanical rows
                row_meta <= row_in;
                row_sync <= row_meta;

                -- defaults
                key_valid_i   <= '0';
                current_state <= next_state;

                case current_state is

                    when IDLE =>
                        col_out_i        <= "0000";
                        debounce_counter <= (others => '0');

                    when SCAN_COL1 | SCAN_COL2 | SCAN_COL3 | SCAN_COL4 =>
                        col_out_i <= PATTERN(scan_idx);
                        if settle_done then
                            debounce_counter <= (others => '0');
                            if one_cold(row_sync) then          -- latch row and column
                                col_sel <= to_unsigned(scan_idx, 2);
                                row_pat <= row_sync;
                            end if;
                        else
                            debounce_counter <= debounce_counter + 1;
                        end if;

                    when KEY_PRESS =>
                        col_out_i        <= PATTERN(to_integer(col_sel));  -- keep column driven
                        debounce_counter <= (others => '0');

                    when DEBOUNCE =>
                        col_out_i <= PATTERN(to_integer(col_sel));
                        if row_sync /= row_pat then
                            debounce_counter <= (others => '0');           -- abort
                        elsif debounce_done then
                            internal_key_value <= KEY_CODE(row_of(row_pat), to_integer(col_sel));
                            key_valid_i        <= '1';                     -- one-cycle pulse
                            debounce_counter   <= (others => '0');
                        else
                            debounce_counter <= debounce_counter + 1;
                        end if;

                    when KEY_RELEASE =>
                        col_out_i <= "0000";
                        if row_sync = "1111" then
                            if debounce_done then
                                debounce_counter <= (others => '0');
                            else
                                debounce_counter <= debounce_counter + 1;
                            end if;
                        else
                            debounce_counter <= (others => '0');           -- still held / bouncing
                        end if;
                end case;
            end if;
        end if;
    end process;

end architecture;