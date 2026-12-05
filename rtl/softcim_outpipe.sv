// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Output pipeline: N_PIPE register stages after the MAC array to enable retiming.

module softcim_outpipe #(
  parameter int unsigned N_OUT  = 8,
  parameter int unsigned Y_W    = 23,
  parameter int unsigned N_PIPE = 3
) (
  input  logic                        clk_i,
  input  logic                        rst_ni,
  input  logic                        valid_i,
  input  logic [N_OUT-1:0][Y_W-1:0]   y_i,
  output logic                        valid_o,
  output logic [N_OUT-1:0][Y_W-1:0]   y_o
);

  if (N_PIPE < 1) begin : g_check
    $error("softcim_outpipe: N_PIPE must be at least 1");
  end

  logic [N_PIPE-1:0]                     valid_q, valid_d;
  logic [N_PIPE-1:0][N_OUT-1:0][Y_W-1:0] y_q, y_d;

  if (N_PIPE > 1) begin : g_chain
    assign valid_d = {valid_q[N_PIPE-2:0], valid_i};
    assign y_d     = {y_q[N_PIPE-2:0], y_i};
  end
  else begin : g_single
    assign valid_d = valid_i;
    assign y_d     = y_i;
  end

  // Each stage loads only valid results, so the last one holds the last result
  always_ff @(posedge clk_i or negedge rst_ni)
  begin
    if (~rst_ni) begin
      valid_q <= '0;
      y_q     <= '0;
    end
    else begin
      valid_q <= valid_d;
      for (int unsigned s = 0; s < N_PIPE; s++) begin
        if (valid_d[s]) begin
          y_q[s] <= y_d[s];
        end
      end
    end
  end

  assign valid_o = valid_q[N_PIPE-1];
  assign y_o     = y_q[N_PIPE-1];

endmodule
