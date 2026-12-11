# EE214 Project — 4-Digit Decimal Calculator on an FPGA (VHDL)

Uddipta Talukdar (25B3917), IIT Bombay — EE214 Digital Circuits Laboratory, Autumn 2026

A decimal calculator written in VHDL for an Intel MAX 10 board (device
10M08SAE144C8G, 50 MHz clock). It reads a 4x4 matrix keypad and shows digits on
a multiplexed 4-digit seven-segment display. It was a three-week lab project
split into four Quartus projects, one per task, with separate evaluations.
The course handout asked for groups of two.

## Layout

| Folder | Task | Main files |
| --- | --- | --- |
| `task1a_scroll_bcd/` | Task 1 A: display controller that scrolls digits and outputs a 4-bit BCD code plus digit-select lines | `seven_seg_scroll_bcd.vhd`, `tb_seven_seg_scroll_bcd.vhd` |
| `task1b_decoder_scroll/` | Task 1 B: the same scroller with a 7-segment decoder | `seven_seg_scroll.vhd`, `seven_seg_decoder.vhd`, `Testbench.vhd` |
| `task2_keypad_interface/` | Task 2: 4x4 keypad scanner and debouncer, one FSM | `keypad_interface.vhd`, `keypad_interface_tb.vhd` |
| `task3_calculator/` | Task 3: integration with a central calculator FSM | `calculator.vhd`, `keypad_interface.vhd`, `seven_seg_scroll.vhd`, `seven_seg_decoder.vhd` |

## Design notes

- **Keypad:** `keypad_interface` is a state machine (IDLE, SCAN_COL1 to
  SCAN_COL4, KEY_PRESS, DEBOUNCE, KEY_RELEASE). Row inputs are passed through a
  two-stage synchroniser, and the debounce time is set by generics
  (`DEBOUNCE_LIMIT` is 875,000 cycles, about 17.5 ms at 50 MHz).
- **Calculator:** `calculator.vhd` is a state machine (INIT, GET_OP1, SAVE_OP,
  GET_OP2, EXECUTE, and further states) that collects operands and an
  operator, and its token buffer is sized for the largest product of two
  4-digit numbers.
- **Display:** the multiplexing clock (about 1 kHz) and the scroll clock
  (about 2 Hz) are derived from the board clock through generics, so the
  design adapts to another clock frequency.

## Opening the projects

Open the `.qpf` file in each task folder with Quartus Prime. Build output
(`db/`, `output_files/`, `simulation/`) is not included. Testbenches are
written for ModelSim.
