// Copyright 2026 University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// SoftCIM tile: N_IN x N_OUT matrix-vector unit with DW-bit operands and latch-based weight storage.
//
// Each valid cycle computes y[o] = sum_i x[i] * w[i][o] for all outputs, with x and w signed or unsigned
// (x_signed_i, w_signed_i). The weights are held in N_CTX contexts: one is read while the others are
// written, one bank of W_BANK_CTX x W_BANK_IN x W_BANK_OUT weights per write (see softcim_wmem.sv for the
// layout).
//
// INPUT_REG = 1 (R = 1) registers the operands and their signedness before the MAC array.
//
// Timing, for an event in cycle t:
//   - write (w_wr_en_i):            visible to computations issued in cycle t+1-R or later
//   - read context (w_rd_ctx_en_i): applies to computations issued from cycle t+1-R
//   - computation (x_valid_i):      y_valid_o and y_data_o in cycle t+R+N_PIPE; y_data_o holds otherwise
// A computation issued in cycle t must not read any of the contexts written in cycle t+R.

module softcim_tile #(
  parameter  int unsigned N_IN             = 64,
  parameter  int unsigned N_OUT            = 8,
  parameter  int unsigned DW               = 8,
  parameter  int unsigned N_CTX            = 2,
  parameter  int unsigned N_PIPE           = 3,
  parameter  bit          INPUT_REG        = 1'b0,
  parameter  int unsigned W_BANK_IN        = 2,
  parameter  int unsigned W_BANK_OUT       = N_OUT,
  parameter  int unsigned W_BANK_CTX       = 1,
  parameter  bit          W_BANK_OUT_MAJOR = 1'b0,
  localparam int unsigned W_IN_ADDR_W      = N_IN / W_BANK_IN > 1 ? $clog2(N_IN / W_BANK_IN) : 1,
  localparam int unsigned W_OUT_ADDR_W     = N_OUT / W_BANK_OUT > 1 ? $clog2(N_OUT / W_BANK_OUT) : 1,
  localparam int unsigned W_CTX_ADDR_W     = N_CTX / W_BANK_CTX > 1 ? $clog2(N_CTX / W_BANK_CTX) : 1,
  localparam int unsigned W_PORT_W         = W_BANK_CTX * W_BANK_IN * W_BANK_OUT * DW,
  localparam int unsigned CTX_W            = N_CTX > 1 ? $clog2(N_CTX) : 1,
  localparam int unsigned Y_W              = 2 * DW + 1 + $clog2(N_IN)
) (
  input  logic                          clk_i,
  input  logic                          rst_ni,
  // Global enable: low gates the clock of the whole tile
  input  logic                          en_i,
  // Weight write port
  input  logic                          w_wr_en_i,
  input  logic [W_IN_ADDR_W-1:0]        w_wr_in_addr_i,
  input  logic [W_OUT_ADDR_W-1:0]       w_wr_out_addr_i,
  input  logic [W_CTX_ADDR_W-1:0]       w_wr_ctx_addr_i,
  input  logic [W_PORT_W-1:0]           w_wr_data_i,
  // Weight read context
  input  logic                          w_rd_ctx_en_i,
  input  logic [CTX_W-1:0]              w_rd_ctx_i,
  // Operand signedness
  input  logic                          x_signed_i,
  input  logic                          w_signed_i,
  // Input vector
  input  logic                          x_valid_i,
  input  logic [N_IN-1:0][DW-1:0]       x_data_i,
  // Output vector
  output logic                          y_valid_o,
  output logic [N_OUT-1:0][Y_W-1:0]     y_data_o
);

  if (DW < 1) begin : g_check_dw
    $error("softcim_tile: DW must be at least 1");
  end

  logic                               clk_g;
  logic                               x_valid, x_signed, w_signed;
  logic [N_IN-1:0][DW-1:0]            x_data;
  logic [N_IN-1:0][N_OUT-1:0][DW-1:0] w;
  logic [N_IN-1:0][DW-1:0]            xs;
  logic [N_IN-1:0][N_OUT-1:0][DW-1:0] ws;
  logic [N_OUT-1:0][Y_W-1:0]          corr;
  logic [N_OUT-1:0][Y_W-1:0]          y;

  // Global clock gate
  softcim_clk_gate i_cg (
    .clk_i ( clk_i ),
    .en_i  ( en_i  ),
    .clk_o ( clk_g )
  );

  // Optional input registers; the operands load only with a valid input
  if (INPUT_REG) begin : g_input_reg
    always_ff @(posedge clk_g or negedge rst_ni)
    begin
      if (~rst_ni) begin
        x_valid  <= 1'b0;
        x_signed <= 1'b0;
        w_signed <= 1'b0;
        x_data   <= '0;
      end
      else begin
        x_valid <= x_valid_i;
        if (x_valid_i) begin
          x_signed <= x_signed_i;
          w_signed <= w_signed_i;
          x_data   <= x_data_i;
        end
      end
    end
  end
  else begin : g_input_comb
    assign x_valid  = x_valid_i;
    assign x_signed = x_signed_i;
    assign w_signed = w_signed_i;
    assign x_data   = x_data_i;
  end

  softcim_wmem #(
    .N_IN           ( N_IN             ),
    .N_OUT          ( N_OUT            ),
    .DW             ( DW               ),
    .N_CTX          ( N_CTX            ),
    .BANK_IN        ( W_BANK_IN        ),
    .BANK_OUT       ( W_BANK_OUT       ),
    .BANK_CTX       ( W_BANK_CTX       ),
    .BANK_OUT_MAJOR ( W_BANK_OUT_MAJOR )
  ) i_wmem (
    .clk_i         ( clk_g           ),
    .rst_ni        ( rst_ni          ),
    .wr_en_i       ( w_wr_en_i       ),
    .wr_in_addr_i  ( w_wr_in_addr_i  ),
    .wr_out_addr_i ( w_wr_out_addr_i ),
    .wr_ctx_addr_i ( w_wr_ctx_addr_i ),
    .wr_data_i     ( w_wr_data_i     ),
    .rd_ctx_en_i   ( w_rd_ctx_en_i   ),
    .rd_ctx_i      ( w_rd_ctx_i      ),
    .w_o           ( w               )
  );

  softcim_u2s #(
    .N_IN  ( N_IN  ),
    .N_OUT ( N_OUT ),
    .DW    ( DW    ),
    .Y_W   ( Y_W   )
  ) i_u2s (
    .x_signed_i ( x_signed ),
    .w_signed_i ( w_signed ),
    .x_i        ( x_data   ),
    .w_i        ( w        ),
    .xs_o       ( xs       ),
    .ws_o       ( ws       ),
    .corr_o     ( corr     )
  );

  softcim_mac #(
    .N_IN  ( N_IN  ),
    .N_OUT ( N_OUT ),
    .DW    ( DW    ),
    .Y_W   ( Y_W   )
  ) i_mac (
    .xs_i   ( xs   ),
    .ws_i   ( ws   ),
    .corr_i ( corr ),
    .y_o    ( y    )
  );

  softcim_outpipe #(
    .N_OUT  ( N_OUT  ),
    .Y_W    ( Y_W    ),
    .N_PIPE ( N_PIPE )
  ) i_outpipe (
    .clk_i   ( clk_g     ),
    .rst_ni  ( rst_ni    ),
    .valid_i ( x_valid   ),
    .y_i     ( y         ),
    .valid_o ( y_valid_o ),
    .y_o     ( y_data_o  )
  );

endmodule
