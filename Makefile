# Copyright 2026 University of Bologna.
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# Verilator simulation of softcim_tile. Sources come from Bender.yml.
# Load the tools first: module load verilator bender
#
#   make sim                      build and run (SEED, CYCLES)
#   make sim TRACE=1              also write tb.fst
#   make lint                     Verilator lint of the RTL
#   make N_IN=32 N_OUT=4 sim      other tile sizes
#   make DW=4 N_CTX=32 sim        other operand width and number of weight contexts
#   make INPUT_REG=1 sim          registered operand inputs
#   make W_BANK_IN=32 W_BANK_OUT=1 W_BANK_OUT_MAJOR=1 sim   other weight bank shape and layout

VERILATOR ?= verilator
BENDER    ?= bender
N_IN      ?= 64
N_OUT     ?= 8
DW        ?= 8
N_CTX     ?= 2
N_PIPE    ?= 3
INPUT_REG ?= 0
W_BANK_IN        ?= 2
W_BANK_OUT       ?= $(N_OUT)
W_BANK_CTX       ?= 1
W_BANK_OUT_MAJOR ?= 0
SEED      ?= 1
CYCLES    ?= 20000
TRACE     ?= 0

TRACE_ON := $(filter 1,$(TRACE))
BANK     := $(W_BANK_CTX)x$(W_BANK_IN)x$(W_BANK_OUT)$(if $(filter 1,$(W_BANK_OUT_MAJOR)),o,i)
BUILD    := build/softcim_tile_$(N_IN)x$(N_OUT)_dw$(DW)_c$(N_CTX)_p$(N_PIPE)_r$(INPUT_REG)_b$(BANK)$(if $(TRACE_ON),_trace)
PARAMS   := -GN_IN=$(N_IN) -GN_OUT=$(N_OUT) -GDW=$(DW) -GN_CTX=$(N_CTX) -GN_PIPE=$(N_PIPE) -GINPUT_REG=$(INPUT_REG) \
            -GW_BANK_IN=$(W_BANK_IN) -GW_BANK_OUT=$(W_BANK_OUT) -GW_BANK_CTX=$(W_BANK_CTX) \
            -GW_BANK_OUT_MAJOR=$(W_BANK_OUT_MAJOR)
SOURCES  := $(shell find rtl tb -name '*.sv')

# --output-split 0: Verilator v5.052-95 (module verilator/v5.052) crashes at start-up when the
# variable-reset function lands in a split-off source file: it hashes the still-null scope name.
# Which sizes hit it depends on the generated code size. Keeping one output file avoids it.
VSPLIT   := --output-split 0

.PHONY: sim lint clean

sim: $(BUILD)/Vtb_softcim_tile
	$< +seed=$(SEED) +cycles=$(CYCLES) $(if $(TRACE_ON),+trace)

build/sim.f: Bender.yml $(SOURCES)
	mkdir -p $(@D)
	$(BENDER) script verilator -t test > $@

build/rtl.f: Bender.yml $(SOURCES)
	mkdir -p $(@D)
	$(BENDER) script verilator > $@

$(BUILD)/Vtb_softcim_tile: build/sim.f Makefile
	mkdir -p $(BUILD)
	$(VERILATOR) --binary --timing -j 0 -O3 -Wall $(VSPLIT) --top-module tb_softcim_tile $(PARAMS) \
	  $(if $(TRACE_ON),--trace-fst) --Mdir $(BUILD) -f build/sim.f

lint: build/rtl.f
	$(VERILATOR) --lint-only -Wall --top-module softcim_tile $(PARAMS) -f build/rtl.f

clean:
	rm -rf build tb.fst
