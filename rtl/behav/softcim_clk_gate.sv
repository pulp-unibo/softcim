// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Behavioural model of an integrated clock gate. Implementation builds exclude this file and must provide
// softcim_clk_gate as a wrapper of the technology's clock-gating standard cell.

module softcim_clk_gate (
  input  logic clk_i,
  input  logic en_i,
  output logic clk_o
);

  logic en_q;

  always_latch
  begin
    if (~clk_i) begin
      en_q = en_i;
    end
  end

  assign clk_o = clk_i & en_q;

endmodule
