// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Latch-based weight memory with N_CTX contexts: one is read by the MAC array while others are written.
//
// Each context holds N_IN x N_OUT weights of DW bits. A bank, the unit of one write, spans BANK_CTX contexts,
// BANK_IN inputs and BANK_OUT outputs, aligned in each dimension; wr_ctx_addr_i, wr_in_addr_i and
// wr_out_addr_i select it, counted in banks, and are ignored in a dimension with a single bank. Within the
// bank, the weight of context c, input i and output o (counted from the bank's first) is field k (DW bits) of
// the bank word:
//   BANK_OUT_MAJOR = 0, order [CTX, IN, OUT, DW]:  k = (c * BANK_IN  + i) * BANK_OUT + o
//   BANK_OUT_MAJOR = 1, order [CTX, OUT, IN, DW]:  k = (c * BANK_OUT + o) * BANK_IN  + i
//
// Write timing: a write requested in cycle t (wr_en_i high) is decoded into the enable of the clock gate
// of that bank, which opens its latches in the high phase of cycle t+1. The data is registered once to
// match. The written weights are visible to a computation issued in cycle t+1 or later.

module softcim_wmem #(
  parameter  int unsigned N_IN           = 64,
  parameter  int unsigned N_OUT          = 8,
  parameter  int unsigned DW             = 8,
  parameter  int unsigned N_CTX          = 2,
  parameter  int unsigned BANK_IN        = 2,
  parameter  int unsigned BANK_OUT       = N_OUT,
  parameter  int unsigned BANK_CTX       = 1,
  parameter  bit          BANK_OUT_MAJOR = 1'b0,
  localparam int unsigned N_BANK_IN      = N_IN / BANK_IN,
  localparam int unsigned N_BANK_OUT     = N_OUT / BANK_OUT,
  localparam int unsigned N_BANK_CTX     = N_CTX / BANK_CTX,
  localparam int unsigned IN_ADDR_W      = N_BANK_IN > 1 ? $clog2(N_BANK_IN) : 1,
  localparam int unsigned OUT_ADDR_W     = N_BANK_OUT > 1 ? $clog2(N_BANK_OUT) : 1,
  localparam int unsigned CTX_ADDR_W     = N_BANK_CTX > 1 ? $clog2(N_BANK_CTX) : 1,
  localparam int unsigned BANK_W         = BANK_CTX * BANK_IN * BANK_OUT * DW,
  localparam int unsigned CTX_W          = N_CTX > 1 ? $clog2(N_CTX) : 1
) (
  input  logic                               clk_i,
  input  logic                               rst_ni,
  // Write port: one bank per cycle
  input  logic                               wr_en_i,
  input  logic [IN_ADDR_W-1:0]               wr_in_addr_i,
  input  logic [OUT_ADDR_W-1:0]              wr_out_addr_i,
  input  logic [CTX_ADDR_W-1:0]              wr_ctx_addr_i,
  input  logic [BANK_W-1:0]                  wr_data_i,
  // Read context selection, registered: takes effect in the next cycle
  input  logic                               rd_ctx_en_i,
  input  logic [CTX_W-1:0]                   rd_ctx_i,
  // Weights of the read context
  output logic [N_IN-1:0][N_OUT-1:0][DW-1:0] w_o
);

  if (N_CTX < 1) begin : g_check_n_ctx
    $error("softcim_wmem: N_CTX must be at least 1");
  end
  if (BANK_IN < 1 || N_IN % BANK_IN != 0) begin : g_check_bank_in
    $error("softcim_wmem: BANK_IN must divide N_IN");
  end
  if (BANK_OUT < 1 || N_OUT % BANK_OUT != 0) begin : g_check_bank_out
    $error("softcim_wmem: BANK_OUT must divide N_OUT");
  end
  if (BANK_CTX < 1 || N_CTX % BANK_CTX != 0) begin : g_check_bank_ctx
    $error("softcim_wmem: BANK_CTX must divide N_CTX");
  end

  // Field of the bank word holding the weight of context c, input i and output o of the bank
  function automatic int unsigned field(int unsigned c, int unsigned i, int unsigned o);
    return BANK_OUT_MAJOR ? (c * BANK_OUT + o) * BANK_IN + i : (c * BANK_IN + i) * BANK_OUT + o;
  endfunction

  // Write: per-bank clock-gate enables, data registered once
  logic [N_BANK_CTX-1:0][N_BANK_IN-1:0][N_BANK_OUT-1:0] wr_en;
  logic [BANK_W-1:0]                                    wr_data_q;

  always_comb
  begin
    for (int unsigned bc = 0; bc < N_BANK_CTX; bc++) begin
      for (int unsigned bi = 0; bi < N_BANK_IN; bi++) begin
        for (int unsigned bo = 0; bo < N_BANK_OUT; bo++) begin
          wr_en[bc][bi][bo] = wr_en_i
                              && (N_BANK_CTX == 1 || wr_ctx_addr_i == CTX_ADDR_W'(bc))
                              && (N_BANK_IN  == 1 || wr_in_addr_i  == IN_ADDR_W'(bi))
                              && (N_BANK_OUT == 1 || wr_out_addr_i == OUT_ADDR_W'(bo));
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni)
  begin
    if (~rst_ni) begin
      wr_data_q <= '0;
    end
    else if (wr_en_i) begin
      wr_data_q <= wr_data_i;
    end
  end

  // Read context; a value of N_CTX or more selects no defined context
  logic [CTX_W-1:0] rd_ctx_q;

  always_ff @(posedge clk_i or negedge rst_ni)
  begin
    if (~rst_ni) begin
      rd_ctx_q <= '0;
    end
    else if (rd_ctx_en_i) begin
      rd_ctx_q <= rd_ctx_i;
    end
  end

  // Storage: one clock gate per bank, driving the latch enables of the bank word directly
  logic [N_BANK_CTX-1:0][N_BANK_IN-1:0][N_BANK_OUT-1:0][BANK_W-1:0] bank_q;

  for (genvar bc = 0; bc < N_BANK_CTX; bc++) begin : g_bank_ctx
    for (genvar bi = 0; bi < N_BANK_IN; bi++) begin : g_bank_in
      for (genvar bo = 0; bo < N_BANK_OUT; bo++) begin : g_bank_out
        logic              gclk;
        logic [BANK_W-1:0] data_q;

        softcim_clk_gate i_cg (
          .clk_i ( clk_i             ),
          .en_i  ( wr_en[bc][bi][bo] ),
          .clk_o ( gclk              )
        );

        always_latch
        begin
          if (gclk) begin
            data_q = wr_data_q;
          end
        end

        assign bank_q[bc][bi][bo] = data_q;
      end
    end
  end

  // Read: each weight from its field in every context, then the read context
  for (genvar i = 0; i < N_IN; i++) begin : g_rd_in
    for (genvar o = 0; o < N_OUT; o++) begin : g_rd_out
      logic [N_CTX-1:0][DW-1:0] ctx_w;

      for (genvar c = 0; c < N_CTX; c++) begin : g_ctx
        assign ctx_w[c] = bank_q[c / BANK_CTX][i / BANK_IN][o / BANK_OUT]
                                [field(c % BANK_CTX, i % BANK_IN, o % BANK_OUT) * DW +: DW];
      end

      if (N_CTX == 1) begin : g_rd_single
        assign w_o[i][o] = ctx_w[0];
      end
      else begin : g_rd_mux
        assign w_o[i][o] = ctx_w[rd_ctx_q];
      end
    end
  end

  if (N_CTX == 1) begin : g_rd_unused
    logic unused_rd_ctx;
    assign unused_rd_ctx = ^rd_ctx_q;  // a single context: nothing to select
  end

endmodule
