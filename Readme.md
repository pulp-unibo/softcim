# softcim

`softcim_tile`: a matrix-vector unit with `DW`-bit operands, built from standard cells, with latch-based weight
storage.
Each valid cycle computes, for all `N_OUT` outputs,

```
y[o] = sum_{i < N_IN} x[i] * w[i][o]
```

with `x` and `w` both `DW` bits, signed or unsigned. The default tile is 64 x 8 at `DW = 8`: 512 INT8
multiply-accumulates per cycle. Combining narrow results into a wider operation (e.g. INT8 from INT4) is left to
the logic around the tile.

## RTL

| File | Content |
|---|---|
| `rtl/softcim_tile.sv` | Top level |
| `rtl/softcim_wmem.sv` | Weight memory: `N_CTX` contexts of latches, one clock gate per bank |
| `rtl/softcim_u2s.sv` | Signed-range remapping of unsigned operands and the output correction |
| `rtl/softcim_mac.sv` | Combinational array of signed `DW` x `DW` multipliers and one adder tree per output |
| `rtl/softcim_outpipe.sv` | `N_PIPE` output registers (retiming targets); the last one holds the last result |
| `rtl/behav/softcim_clk_gate.sv` | Behavioural clock gate, for simulation and lint only |

`Bender.yml` lists the sources in compilation order and has no dependencies; the testbench is added with
`-t test` (for example `bender script verilator -t test`).

The clock gates must be the technology's clock-gating standard cell in any implementation. With `-t asic`,
Bender leaves out the behavioural `softcim_clk_gate`, and the build must supply a module of that name
(ports `clk_i`, `en_i`, `clk_o`) wrapping the standard cell; the implementation flow in
`softcim-pd` generates it from its kit setup. Without the wrapper, elaboration fails.

Parameters: `N_IN` (default 64), `N_OUT` (default 8), `DW` (operand width, at least 1, default 8), `N_CTX`
(weight contexts, at least 1, default 2), `N_PIPE` (at least 1, default 3), `INPUT_REG` (0 or 1, default 0:
register `x_valid_i`, `x_data_i`, `x_signed_i` and `w_signed_i` before the MAC array, so no input port drives
the adder trees), and the weight bank shape and layout (see [Weight banks](#weight-banks)): `W_BANK_IN`
(divides `N_IN`, default 2), `W_BANK_OUT` (divides `N_OUT`, default `N_OUT`), `W_BANK_CTX` (divides `N_CTX`,
default 1), `W_BANK_OUT_MAJOR` (0 or 1, default 0).
Derived: `W_IN_ADDR_W = max(1, clog2(N_IN/W_BANK_IN))`, `W_OUT_ADDR_W = max(1, clog2(N_OUT/W_BANK_OUT))`,
`W_CTX_ADDR_W = max(1, clog2(N_CTX/W_BANK_CTX))`, `W_PORT_W = W_BANK_CTX * W_BANK_IN * W_BANK_OUT * DW`,
`CTX_W = max(1, clog2(N_CTX))`, `Y_W = 2 * DW + 1 + clog2(N_IN)`.

### Ports

| Port | Width | |
|---|---|---|
| `en_i` | 1 | Global enable: low gates the clock of the whole tile |
| `w_wr_en_i`, `w_wr_in_addr_i`, `w_wr_out_addr_i`, `w_wr_ctx_addr_i`, `w_wr_data_i` | 1, `W_IN_ADDR_W`, `W_OUT_ADDR_W`, `W_CTX_ADDR_W`, `W_PORT_W` | Write one weight bank |
| `w_rd_ctx_en_i`, `w_rd_ctx_i` | 1, `CTX_W` | Select the context read by the MAC array (below `N_CTX`) |
| `x_signed_i`, `w_signed_i` | 1, 1 | Operand signedness (1 = signed) |
| `x_valid_i`, `x_data_i` | 1, `DW * N_IN` | Input vector, field `i` (`DW` bits) is `x[i]` |
| `y_valid_o`, `y_data_o` | 1, `Y_W * N_OUT` | Output vector, field `o` is `y[o]` (two's complement) |

### Weight banks

The weights form a three-dimensional array: context `c`, input `i`, output `o`, each weight `DW` bits.
A write fills one bank, a block of `W_BANK_CTX` contexts x `W_BANK_IN` inputs x `W_BANK_OUT` outputs aligned
to its size in each dimension. The address ports select it, counted in banks:

- `w_wr_ctx_addr_i = c / W_BANK_CTX`, `w_wr_in_addr_i = i / W_BANK_IN`, `w_wr_out_addr_i = o / W_BANK_OUT`;
- in a dimension with a single bank, the address port is 1 bit wide and ignored;
- an address beyond the last bank writes nothing.

Within the bank, with `c`, `i` and `o` counted from the bank's first context, input and output, the weight is
field `k` of `w_wr_data_i` (bits `k*DW+DW-1 : k*DW`). Each weight's `DW` bits stay together; `W_BANK_OUT_MAJOR`
sets the order of the other dimensions, context always the slowest:

| `W_BANK_OUT_MAJOR` | Order, slowest to fastest | Field `k` |
|---|---|---|
| 0 (default) | [CTX, IN, OUT, DW] | `(c * W_BANK_IN + i) * W_BANK_OUT + o` |
| 1 | [CTX, OUT, IN, DW] | `(c * W_BANK_OUT + o) * W_BANK_IN + i` |

With `W_BANK_OUT_MAJOR = 1` the weights of each output are a contiguous slice of the word; with
`W_BANK_OUT = 1` the two orders are the same.

Every bank has its own clock gate, so there are `(N_CTX/W_BANK_CTX) * (N_IN/W_BANK_IN) * (N_OUT/W_BANK_OUT)`
of them: larger banks mean fewer clock gates and a wider write port.

Examples, with `N_IN = 64`, `N_OUT = 8`, `DW = 8`; `w[i][o]` is a weight of the context being written.

Default, `W_BANK_CTX = 1`, `W_BANK_IN = 2`, `W_BANK_OUT = 8`, `W_BANK_OUT_MAJOR = 0`: bank `b`
(`w_wr_in_addr_i = b`) holds inputs `2b` and `2b+1` for all outputs, 128 bits:

| Bits | 7:0 | 15:8 | ... | 63:56 | 71:64 | ... | 127:120 |
|---|---|---|---|---|---|---|---|
| Weight | `w[2b][0]` | `w[2b][1]` | ... | `w[2b][7]` | `w[2b+1][0]` | ... | `w[2b+1][7]` |

The same bank with `W_BANK_OUT_MAJOR = 1`:

| Bits | 7:0 | 15:8 | 23:16 | 31:24 | ... | 119:112 | 127:120 |
|---|---|---|---|---|---|---|---|
| Weight | `w[2b][0]` | `w[2b+1][0]` | `w[2b][1]` | `w[2b+1][1]` | ... | `w[2b][7]` | `w[2b+1][7]` |

`W_BANK_IN = 32`, `W_BANK_OUT = 1`: bank (`w_wr_in_addr_i = a`, `w_wr_out_addr_i = o`) holds inputs `32a` to
`32a+31` of output `o`, 256 bits:

| Bits | 7:0 | 15:8 | ... | 255:248 |
|---|---|---|---|---|
| Weight | `w[32a][o]` | `w[32a+1][o]` | ... | `w[32a+31][o]` |

`N_CTX = 4`, `W_BANK_CTX = 2`, otherwise default: one write (`w_wr_ctx_addr_i = g`) fills inputs `2b` and
`2b+1` of contexts `2g` and `2g+1`, 256 bits: bits 127:0 as in the first table for context `2g`, bits 255:128
for context `2g+1`.

### Timing

`en_i` drives one clock gate above every other clock gate and register: in a cycle with `en_i` low, every
flip-flop and latch holds and all other inputs are ignored. Such cycles do not count in the timing below; the
outputs, `y_valid_o` included, hold their values.

A computation issued in cycle `t` runs in the MAC array in cycle `t+R`, with `R = INPUT_REG`, against the
weights and read context of that cycle. For an event in cycle `t`:

- a weight write is visible to computations issued in cycle `t+1-R` or later;
- a read-context change applies to computations issued from cycle `t+1-R`;
- the signedness (`x_signed_i`, `w_signed_i`) applies to the computation issued in cycle `t`;
- a computation (`x_valid_i`) appears on `y_valid_o` / `y_data_o` in cycle `t+R+N_PIPE`; `y_data_o` holds the
  last result otherwise.

Protocol: a computation issued in cycle `t` must not read any of the `W_BANK_CTX` contexts written in cycle
`t+R`. The contexts are meant as a multiple buffer: write one group while computing with a context of another,
then switch. With a single group (`W_BANK_CTX = N_CTX`), no write may fall in the cycle in which a computation
is in the MAC array.

## Simulation

Verilator 5 and Bender (`module load verilator bender`). The Makefile takes the file list from
`bender script verilator -t test` and builds `tb/tb_softcim_tile.sv` with `verilator --binary --timing`:

```bash
make sim                        # build and run, SEED=1 CYCLES=20000 per phase
make sim SEED=7 CYCLES=100000
make sim TRACE=1                # also writes tb.fst
make sim N_IN=16 N_OUT=4 N_PIPE=1
make sim DW=4 N_IN=128 N_CTX=4   # other operand width and number of contexts
make sim INPUT_REG=1            # registered operand inputs
make sim W_BANK_IN=32 W_BANK_OUT=1 W_BANK_OUT_MAJOR=1   # other weight bank shape and layout
make lint                       # RTL only, -Wall
```

`tb/tb_softcim_tile.sv` compares every output cycle with a reference model, under random writes, context
switches and inputs, then directed corner values; its header lists the phases and plusargs. `+off_pct=<n>` sets
the share of cycles with `en_i` low (10 %), with all other inputs random in them. `+hazard` breaks the rule that
the MAC array must not read a context written in the same cycle, and is expected to fail.

The Makefile passes `--output-split 0`: with the `verilator/v5.052` module (a v5.052-95 development snapshot)
some tile sizes otherwise crash at start-up in Verilator's generated variable-reset code.

## Licence

Solderpad Hardware License 0.51 (SHL-0.51), see `LICENSE`.
