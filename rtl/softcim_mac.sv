// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Combinational MAC array: N_IN x N_OUT signed DW x DW multipliers and one N_IN-input adder tree
// per output, plus the U2S correction (see softcim_u2s.sv).

module softcim_mac #(
  parameter int unsigned N_IN  = 64,
  parameter int unsigned N_OUT = 8,
  parameter int unsigned DW    = 8,
  parameter int unsigned Y_W   = 2 * DW + 1 + $clog2(N_IN)
) (
  input  logic [N_IN-1:0][DW-1:0]            xs_i,
  input  logic [N_IN-1:0][N_OUT-1:0][DW-1:0] ws_i,
  input  logic [N_OUT-1:0][Y_W-1:0]          corr_i,
  output logic [N_OUT-1:0][Y_W-1:0]          y_o
);

  always_comb
  begin
    for (int unsigned o = 0; o < N_OUT; o++) begin
      logic signed [Y_W-1:0] acc;
      acc = $signed(corr_i[o]);
      for (int unsigned i = 0; i < N_IN; i++) begin
        acc += Y_W'($signed(xs_i[i]) * $signed(ws_i[i][o]));
      end
      y_o[o] = acc;
    end
  end

endmodule
