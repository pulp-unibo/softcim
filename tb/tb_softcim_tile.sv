// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Testbench for softcim_tile: random stimulus, every output cycle compared with a reference model.
//
// Phases (random writes, context switches and inputs in all of them):
//   signed     signed operands
//   all signs  signedness changes in 30 % of the cycles
//   extremes   as above, operands mostly corner values: 0, 2^(DW-1)-1, 2^(DW-1), 2^DW-1
//   corners    directed: all weights at one corner value, all inputs at one, every pair and signedness
//
// Plusargs (default):
//   +seed=<n>    random seed (1)
//   +cycles=<n>  cycles per random phase (20000)
//   +wr_pct=<n>  write probability per cycle, % (30)
//   +rd_pct=<n>  context-switch probability per cycle, % (5)
//   +off_pct=<n> probability per cycle of en_i low, % (10); all other inputs random in such cycles
//   +trace       write tb.fst (TRACE=1 build)
//   +hazard      break the rule below; expected to fail
//
// Rule: the MAC array must not read a context written in the same cycle (with INPUT_REG, the cycle after
// the computation is issued). Writes go to another group of W_BANK_CTX contexts; with a single group, the
// computation is skipped (without INPUT_REG) or the write is skipped (with INPUT_REG).

module tb_softcim_tile #(
  parameter int unsigned N_IN             = 64,
  parameter int unsigned N_OUT            = 8,
  parameter int unsigned DW               = 8,
  parameter int unsigned N_CTX            = 2,
  parameter int unsigned N_PIPE           = 3,
  parameter bit          INPUT_REG        = 1'b0,
  parameter int unsigned W_BANK_IN        = 2,
  parameter int unsigned W_BANK_OUT       = N_OUT,
  parameter int unsigned W_BANK_CTX       = 1,
  parameter bit          W_BANK_OUT_MAJOR = 1'b0
);

  localparam int unsigned N_BANK_IN    = N_IN / W_BANK_IN;
  localparam int unsigned N_BANK_OUT   = N_OUT / W_BANK_OUT;
  localparam int unsigned N_BANK_CTX   = N_CTX / W_BANK_CTX;
  localparam int unsigned N_FIELD      = W_BANK_CTX * W_BANK_IN * W_BANK_OUT;  // DW-bit fields per bank word
  localparam int unsigned W_IN_ADDR_W  = N_BANK_IN > 1 ? $clog2(N_BANK_IN) : 1;
  localparam int unsigned W_OUT_ADDR_W = N_BANK_OUT > 1 ? $clog2(N_BANK_OUT) : 1;
  localparam int unsigned W_CTX_ADDR_W = N_BANK_CTX > 1 ? $clog2(N_BANK_CTX) : 1;
  localparam int unsigned W_PORT_W     = DW * N_FIELD;
  localparam int unsigned CTX_W        = N_CTX > 1 ? $clog2(N_CTX) : 1;
  localparam int unsigned Y_W          = 2 * DW + 1 + $clog2(N_IN);
  localparam time         T_CLK        = 10ns;

  // ---- DUT ------------------------------------------------------------------------------------------

  logic                        clk;
  logic                        rst_n = 1'b0;
  logic                        en = 1'b1;
  logic                        w_wr_en = 1'b0;
  logic [W_IN_ADDR_W-1:0]      w_wr_in_addr = '0;
  logic [W_OUT_ADDR_W-1:0]     w_wr_out_addr = '0;
  logic [W_CTX_ADDR_W-1:0]     w_wr_ctx_addr = '0;
  logic [W_PORT_W-1:0]         w_wr_data = '0;
  logic                        w_rd_ctx_en = 1'b0;
  logic [CTX_W-1:0]            w_rd_ctx = '0;
  logic                        x_signed = 1'b1;
  logic                        w_signed = 1'b1;
  logic                        x_valid = 1'b0;
  logic [N_IN-1:0][DW-1:0]     x_data = '0;
  logic                        y_valid;
  logic [N_OUT-1:0][Y_W-1:0]   y_data;

  softcim_tile #(
    .N_IN             ( N_IN             ),
    .N_OUT            ( N_OUT            ),
    .DW               ( DW               ),
    .N_CTX            ( N_CTX            ),
    .N_PIPE           ( N_PIPE           ),
    .INPUT_REG        ( INPUT_REG        ),
    .W_BANK_IN        ( W_BANK_IN        ),
    .W_BANK_OUT       ( W_BANK_OUT       ),
    .W_BANK_CTX       ( W_BANK_CTX       ),
    .W_BANK_OUT_MAJOR ( W_BANK_OUT_MAJOR )
  ) i_dut (
    .clk_i           ( clk           ),
    .rst_ni          ( rst_n         ),
    .en_i            ( en            ),
    .w_wr_en_i       ( w_wr_en       ),
    .w_wr_in_addr_i  ( w_wr_in_addr  ),
    .w_wr_out_addr_i ( w_wr_out_addr ),
    .w_wr_ctx_addr_i ( w_wr_ctx_addr ),
    .w_wr_data_i     ( w_wr_data     ),
    .w_rd_ctx_en_i   ( w_rd_ctx_en   ),
    .w_rd_ctx_i      ( w_rd_ctx      ),
    .x_signed_i      ( x_signed      ),
    .w_signed_i      ( w_signed      ),
    .x_valid_i       ( x_valid       ),
    .x_data_i        ( x_data        ),
    .y_valid_o       ( y_valid       ),
    .y_data_o        ( y_data        )
  );

  initial
  begin
    clk = 1'b0;
    forever begin
      #(T_CLK / 2) clk = ~clk;
    end
  end

  // ---- Reference model ------------------------------------------------------------------------------

  typedef struct packed {
    longint unsigned         t;      // first cycle in which the write is visible
    logic [W_CTX_ADDR_W-1:0] ctx_addr;
    logic [W_IN_ADDR_W-1:0]  in_addr;
    logic [W_OUT_ADDR_W-1:0] out_addr;
    logic [W_PORT_W-1:0]     data;
  } wr_t;

  typedef struct packed {
    logic                          valid;
    logic [N_OUT-1:0][63:0]        y;
  } res_t;

  typedef struct packed {
    logic                          valid;
    logic                          x_signed;
    logic                          w_signed;
    logic [N_IN-1:0][DW-1:0]       x;
  } op_t;

  logic [DW-1:0]       m_w [N_CTX][N_IN][N_OUT];
  wr_t                 m_pending [$];
  res_t                m_pipe [$];       // N_PIPE - 1 entries between step() calls
  logic [CTX_W-1:0]    m_rd_ctx   = '0;
  res_t                m_out      = '0;    // expected outputs in the current cycle
  op_t                 m_in       = '0;    // with INPUT_REG: operands in the MAC array in the current cycle

  function automatic longint m_value(logic [DW-1:0] v, logic signed_op);
    longint u = longint'(v);
    if (signed_op && v[DW-1]) begin
      u -= longint'(1) << DW;
    end
    return u;
  endfunction

  // Field of the bank word holding the weight of context c, input i and output o of the bank
  function automatic int unsigned m_field(int unsigned c, int unsigned i, int unsigned o);
    if (W_BANK_OUT_MAJOR) begin
      return (c * W_BANK_OUT + o) * W_BANK_IN + i;
    end
    return (c * W_BANK_IN + i) * W_BANK_OUT + o;
  endfunction

  function automatic void m_write(logic [W_CTX_ADDR_W-1:0] ctx_addr, logic [W_IN_ADDR_W-1:0] in_addr,
                                   logic [W_OUT_ADDR_W-1:0] out_addr, logic [W_PORT_W-1:0] data);
    for (int unsigned c = 0; c < W_BANK_CTX; c++) begin
      for (int unsigned i = 0; i < W_BANK_IN; i++) begin
        for (int unsigned o = 0; o < W_BANK_OUT; o++) begin
          m_w[int'(ctx_addr) * W_BANK_CTX + c][int'(in_addr) * W_BANK_IN + i][int'(out_addr) * W_BANK_OUT + o] =
            data[m_field(c, i, o) * DW +: DW];
        end
      end
    end
  endfunction

  // Apply the inputs of cycle t and advance the model to cycle t+1.
  function automatic void m_step(longint unsigned t);
    res_t r = '0;
    op_t  op = '{valid: x_valid, x_signed: x_signed, w_signed: w_signed, x: x_data};
    op_t  mac = INPUT_REG ? m_in : op;
    m_in = op;
    while (m_pending.size() != 0 && m_pending[0].t <= t) begin
      m_write(m_pending[0].ctx_addr, m_pending[0].in_addr, m_pending[0].out_addr, m_pending[0].data);
      void'(m_pending.pop_front());
    end
    r.valid = mac.valid;
    if (mac.valid) begin
      for (int unsigned o = 0; o < N_OUT; o++) begin
        longint acc = 0;
        for (int unsigned i = 0; i < N_IN; i++) begin
          acc += m_value(mac.x[i], mac.x_signed) * m_value(m_w[m_rd_ctx][i][o], mac.w_signed);
        end
        r.y[o] = acc;
      end
    end
    m_pipe.push_back(r);
    r = m_pipe.pop_front();
    m_out.valid = r.valid;
    if (r.valid) begin
      m_out.y = r.y;
    end
    if (w_wr_en) begin
      m_pending.push_back('{t: t + 1, ctx_addr: N_BANK_CTX > 1 ? w_wr_ctx_addr : '0,
                            in_addr: N_BANK_IN > 1 ? w_wr_in_addr : '0,
                            out_addr: N_BANK_OUT > 1 ? w_wr_out_addr : '0, data: w_wr_data});
    end
    if (w_rd_ctx_en) begin
      m_rd_ctx = w_rd_ctx;
    end
  endfunction

  // ---- Checking -------------------------------------------------------------------------------------

  longint unsigned t = 0;       // cycle
  longint unsigned te = 0;      // enabled cycle
  longint unsigned n_checks = 0, n_valid = 0, n_errors = 0;

  function automatic longint y_dut(int unsigned o);
    return longint'($signed(y_data[o]));
  endfunction

  function automatic void check();
    logic bad = (y_valid != m_out.valid);
    n_checks++;
    if (y_valid) begin
      n_valid++;
    end
    for (int unsigned o = 0; o < N_OUT; o++) begin
      if (y_dut(o) != longint'(m_out.y[o])) begin
        bad = 1'b1;
      end
    end
    if (!bad) begin
      return;
    end
    if (n_errors < 10) begin
      $display("MISMATCH cycle %0d: y_valid dut=%0d ref=%0d", t, y_valid, m_out.valid);
      for (int unsigned o = 0; o < N_OUT; o++) begin
        $display("  y[%0d] dut=%0d ref=%0d", o, y_dut(o), longint'(m_out.y[o]));
      end
    end
    n_errors++;
  endfunction

  int unsigned seed = 1, cycles = 20000, wr_pct = 30, rd_pct = 5, off_pct = 10;
  longint unsigned n_off = 0;

  // A cycle with en_i low and all other inputs random: the tile and the model hold.
  task automatic off_cycle();
    logic                    s_wr_en = w_wr_en, s_rd_ctx_en = w_rd_ctx_en, s_x_signed = x_signed;
    logic                    s_w_signed = w_signed, s_x_valid = x_valid;
    logic [W_IN_ADDR_W-1:0]  s_wr_in_addr = w_wr_in_addr;
    logic [W_OUT_ADDR_W-1:0] s_wr_out_addr = w_wr_out_addr;
    logic [W_CTX_ADDR_W-1:0] s_wr_ctx_addr = w_wr_ctx_addr;
    logic [CTX_W-1:0]        s_rd_ctx = w_rd_ctx;
    logic [W_PORT_W-1:0]     s_wr_data = w_wr_data;
    logic [N_IN-1:0][DW-1:0] s_x_data = x_data;
    en          = 1'b0;
    w_wr_en       = 1'($urandom);
    w_wr_in_addr  = W_IN_ADDR_W'($urandom);
    w_wr_out_addr = W_OUT_ADDR_W'($urandom);
    w_wr_ctx_addr = W_CTX_ADDR_W'($urandom);
    w_rd_ctx_en   = 1'($urandom);
    w_rd_ctx    = CTX_W'($urandom);
    x_signed    = 1'($urandom);
    w_signed    = 1'($urandom);
    x_valid     = 1'($urandom);
    for (int unsigned k = 0; k < N_FIELD; k++) begin
      w_wr_data[k*DW +: DW] = DW'($urandom);
    end
    for (int unsigned i = 0; i < N_IN; i++) begin
      x_data[i] = DW'($urandom);
    end
    check();
    n_off++;
    t++;
    @(negedge clk);
    en          = 1'b1;
    w_wr_en       = s_wr_en;
    w_wr_in_addr  = s_wr_in_addr;
    w_wr_out_addr = s_wr_out_addr;
    w_wr_ctx_addr = s_wr_ctx_addr;
    w_wr_data     = s_wr_data;
    w_rd_ctx_en = s_rd_ctx_en;
    w_rd_ctx    = s_rd_ctx;
    x_signed    = s_x_signed;
    w_signed    = s_w_signed;
    x_valid     = s_x_valid;
    x_data      = s_x_data;
  endtask

  // Called in the low phase with the cycle's inputs set: after a random number of cycles with en_i low,
  // check, step the model, wait for the next low phase.
  task automatic cycle();
    while ($urandom_range(99) < off_pct) begin
      off_cycle();
    end
    check();
    m_step(te);
    t++;
    te++;
    @(negedge clk);
  endtask

  task automatic idle_inputs();
    w_wr_en       = 1'b0;
    w_wr_in_addr  = '0;
    w_wr_out_addr = '0;
    w_wr_ctx_addr = '0;
    w_wr_data     = '0;
    w_rd_ctx_en = 1'b0;
    w_rd_ctx    = '0;
    x_valid     = 1'b0;
    x_data      = '0;
  endtask

  // ---- Stimulus -------------------------------------------------------------------------------------

  bit hazard = 1'b0;

  function automatic bit chance(int unsigned pct);
    return $urandom_range(99) < pct;
  endfunction

  function automatic logic [DW-1:0] corner(int unsigned k);
    case (k % 4)
      0:       return '0;
      1:       return (DW'(1) << (DW - 1)) - DW'(1);         // 2^(DW-1) - 1
      2:       return DW'(1) << (DW - 1);                    // 2^(DW-1)
      default: return '1;                                    // 2^DW - 1
    endcase
  endfunction

  function automatic logic [DW-1:0] rand_val(bit extreme);
    if (extreme && $urandom_range(9) < 8) begin
      return corner($urandom_range(3));
    end
    return DW'($urandom);
  endfunction

  function automatic logic [CTX_W-1:0] rand_ctx();
    return CTX_W'($urandom_range(N_CTX - 1));
  endfunction

  // Context bank (group of W_BANK_CTX contexts) holding context c
  function automatic logic [W_CTX_ADDR_W-1:0] ctx_bank(logic [CTX_W-1:0] c);
    return W_CTX_ADDR_W'(int'(c) / W_BANK_CTX);
  endfunction

  // A random context bank other than the one holding c, or that one when it is the only one
  function automatic logic [W_CTX_ADDR_W-1:0] other_ctx_bank(logic [CTX_W-1:0] c);
    if (N_BANK_CTX == 1) begin
      return '0;
    end
    return W_CTX_ADDR_W'((int'(ctx_bank(c)) + 1 + $urandom_range(N_BANK_CTX - 2)) % N_BANK_CTX);
  endfunction

  task automatic write_bank(logic [W_CTX_ADDR_W-1:0] ctx_addr, logic [W_IN_ADDR_W-1:0] in_addr,
                            logic [W_OUT_ADDR_W-1:0] out_addr, logic [W_PORT_W-1:0] data);
    w_wr_en       = 1'b1;
    w_wr_ctx_addr = ctx_addr;
    w_wr_in_addr  = in_addr;
    w_wr_out_addr = out_addr;
    w_wr_data     = data;
  endtask

  task automatic random_phase(string name, bit all_signs, bit extreme);
    longint unsigned e0 = n_errors;
    for (int unsigned n = 0; n < cycles; n++) begin
      idle_inputs();
      if (all_signs && chance(30)) begin
        x_signed = 1'($urandom);
        w_signed = 1'($urandom);
      end
      w_rd_ctx = rand_ctx();  // ignored without w_rd_ctx_en
      if (chance(rd_pct)) begin
        w_rd_ctx_en = 1'b1;
      end
      // Without +hazard, write a context bank other than the one holding the context read in this cycle
      if (chance(wr_pct)) begin
        logic [W_PORT_W-1:0]     d;
        logic [W_CTX_ADDR_W-1:0] cb = hazard ? ctx_bank(rand_ctx()) : other_ctx_bank(m_rd_ctx);
        for (int unsigned k = 0; k < N_FIELD; k++) begin
          d[k*DW +: DW] = rand_val(extreme);
        end
        // With INPUT_REG, the MAC array already holds this cycle's computation: skip the write instead
        if (hazard || !(INPUT_REG && m_in.valid && cb == ctx_bank(m_rd_ctx))) begin
          write_bank(cb, W_IN_ADDR_W'($urandom_range(N_BANK_IN - 1)), W_OUT_ADDR_W'($urandom_range(N_BANK_OUT - 1)), d);
        end
      end
      // The MAC array does not read a context written in the same cycle.
      x_valid = chance(70) && (hazard || INPUT_REG || !(w_wr_en && w_wr_ctx_addr == ctx_bank(m_rd_ctx)));
      for (int unsigned i = 0; i < N_IN; i++) begin
        x_data[i] = rand_val(extreme);  // also when not valid
      end
      cycle();
    end
    $display("phase %-9s : %0d errors", name, n_errors - e0);
  endtask

  // Fill an unread context bank with corner value iw, switch to a random context of it with the last write,
  // then compute once with all inputs at corner value ix.
  task automatic corner_phase();
    longint unsigned e0 = n_errors;
    // With INPUT_REG, the last computation of the previous phase is in the MAC array now: no write
    if (INPUT_REG) begin
      idle_inputs();
      cycle();
    end
    for (int sx = 0; sx < 2; sx++) begin
      for (int sw = 0; sw < 2; sw++) begin
        for (int unsigned iw = 0; iw < 4; iw++) begin
          for (int unsigned ix = 0; ix < 4; ix++) begin
            logic [W_CTX_ADDR_W-1:0] cb = other_ctx_bank(m_rd_ctx);
            x_signed = 1'(sx);
            w_signed = 1'(sw);
            for (int unsigned b = 0; b < N_BANK_IN * N_BANK_OUT; b++) begin
              idle_inputs();
              write_bank(cb, W_IN_ADDR_W'(b / N_BANK_OUT), W_OUT_ADDR_W'(b % N_BANK_OUT), {N_FIELD{corner(iw)}});
              if (b == N_BANK_IN * N_BANK_OUT - 1) begin
                w_rd_ctx_en = 1'b1;
                w_rd_ctx    = CTX_W'(int'(cb) * W_BANK_CTX + $urandom_range(W_BANK_CTX - 1));
              end
              cycle();
            end
            idle_inputs();
            x_valid = 1'b1;
            x_data  = {N_IN{corner(ix)}};
            cycle();
            // With INPUT_REG, the computation is in the MAC array now: no write in this cycle
            if (INPUT_REG) begin
              idle_inputs();
              cycle();
            end
          end
        end
      end
    end
    $display("phase %-9s : %0d errors", "corners", n_errors - e0);
  endtask

  initial
  begin
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("cycles=%d", cycles));
    void'($value$plusargs("wr_pct=%d", wr_pct));
    void'($value$plusargs("rd_pct=%d", rd_pct));
    void'($value$plusargs("off_pct=%d", off_pct));
    hazard = $test$plusargs("hazard");
    if ($test$plusargs("trace")) begin
      $dumpfile("tb.fst");
      $dumpvars(0, tb_softcim_tile);
    end
    void'($urandom(seed));
    for (int i = 0; i < int'(N_PIPE) - 1; i++) begin
      m_pipe.push_back('0);
    end
    $display("softcim_tile: N_IN=%0d N_OUT=%0d DW=%0d N_CTX=%0d N_PIPE=%0d INPUT_REG=%0d Y_W=%0d seed=%0d cycles/phase=%0d",
             N_IN, N_OUT, DW, N_CTX, N_PIPE, INPUT_REG, Y_W, seed, cycles);
    $display("  weight banks: W_BANK_CTX=%0d W_BANK_IN=%0d W_BANK_OUT=%0d W_BANK_OUT_MAJOR=%0d, %0d-bit write port",
             W_BANK_CTX, W_BANK_IN, W_BANK_OUT, W_BANK_OUT_MAJOR, W_PORT_W);

    // Reset, released in a low phase
    idle_inputs();
    repeat (4) begin
      @(negedge clk);
    end
    rst_n = 1'b1;

    // Fill every bank before the first computation, so no unwritten latch is ever read
    for (int unsigned cb = 0; cb < N_BANK_CTX; cb++) begin
      for (int unsigned bi = 0; bi < N_BANK_IN; bi++) begin
        for (int unsigned bo = 0; bo < N_BANK_OUT; bo++) begin
          logic [W_PORT_W-1:0] d;
          idle_inputs();
          for (int unsigned k = 0; k < N_FIELD; k++) begin
            d[k*DW +: DW] = rand_val(1'b0);
          end
          write_bank(W_CTX_ADDR_W'(cb), W_IN_ADDR_W'(bi), W_OUT_ADDR_W'(bo), d);
          cycle();
        end
      end
    end

    x_signed = 1'b1;
    w_signed = 1'b1;
    random_phase("signed",    1'b0, 1'b0);
    random_phase("all signs", 1'b1, 1'b0);
    random_phase("extremes",  1'b1, 1'b1);
    corner_phase();

    // Drain the pipeline
    idle_inputs();
    repeat (N_PIPE + INPUT_REG + 1) begin
      cycle();
    end

    $display("%0d cycles checked (%0d with en_i low), %0d with valid outputs, %0d errors",
             n_checks, n_off, n_valid, n_errors);
    if (n_errors != 0) begin
      $fatal(1, "FAIL");
    end
    $display("PASS");
    $finish;
  end

endmodule
