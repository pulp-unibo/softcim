// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Signed-range remapping (unsigned-to-signed, U2S) of the DW-bit operands.
//
// An unsigned operand u is mapped to the signed operand s = u - 2^(DW-1) by inverting its top bit,
// so every multiplier is a signed DW x DW. With c_x, c_w = 2^(DW-1) for an unsigned operand and 0 for
// a signed one, each output is corrected by
//   corr[o] = c_w * sum_i xs[i] + c_x * sum_i ws[i][o] + N_IN * c_x * c_w
// so that sum_i xs[i] * ws[i][o] + corr[o] = sum_i x[i] * w[i][o].

module softcim_u2s #(
  parameter  int unsigned N_IN  = 64,
  parameter  int unsigned N_OUT = 8,
  parameter  int unsigned DW    = 8,
  parameter  int unsigned Y_W   = 2 * DW + 1 + $clog2(N_IN),
  localparam int unsigned SUM_W = $clog2(N_IN) + DW
) (
  input  logic                               x_signed_i,
  input  logic                               w_signed_i,
  input  logic [N_IN-1:0][DW-1:0]            x_i,
  input  logic [N_IN-1:0][N_OUT-1:0][DW-1:0] w_i,
  output logic [N_IN-1:0][DW-1:0]            xs_o,
  output logic [N_IN-1:0][N_OUT-1:0][DW-1:0] ws_o,
  output logic [N_OUT-1:0][Y_W-1:0]          corr_o
);

  localparam logic [DW-1:0] TOP = DW'(1) << (DW - 1);

  // Remapping: invert the top bit of unsigned operands
  for (genvar i = 0; i < N_IN; i++) begin : g_in
    assign xs_o[i] = x_i[i] ^ (x_signed_i ? '0 : TOP);
    for (genvar o = 0; o < N_OUT; o++) begin : g_out
      assign ws_o[i][o] = w_i[i][o] ^ (w_signed_i ? '0 : TOP);
    end
  end

  // Correction terms; c_x and c_w are 0 or 2^(DW-1), so the products are shifts
  logic signed [SUM_W-1:0] sum_xs;
  logic signed [SUM_W-1:0] sum_ws [N_OUT];

  always_comb
  begin
    sum_xs = '0;
    for (int unsigned i = 0; i < N_IN; i++) begin
      sum_xs += SUM_W'($signed(xs_o[i]));
    end
  end

  always_comb
  begin
    for (int unsigned o = 0; o < N_OUT; o++) begin
      sum_ws[o] = '0;
      for (int unsigned i = 0; i < N_IN; i++) begin
        sum_ws[o] += SUM_W'($signed(ws_o[i][o]));
      end
    end
  end

  logic signed [Y_W-1:0] corr_xw;  // N_IN * c_x * c_w, the same for every output
  assign corr_xw = (!x_signed_i && !w_signed_i) ? Y_W'(N_IN) <<< (2 * (DW - 1)) : '0;

  always_comb
  begin
    for (int unsigned o = 0; o < N_OUT; o++) begin
      corr_o[o] = (w_signed_i ? '0 : Y_W'(sum_xs) <<< (DW - 1))
                + (x_signed_i ? '0 : Y_W'(sum_ws[o]) <<< (DW - 1))
                + corr_xw;
    end
  end

endmodule
