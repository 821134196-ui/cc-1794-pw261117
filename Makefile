IVERILOG ?= iverilog
VVP      ?= vvp
YOSYS    ?= yosys
PYTHON   ?= python3 -I

BUILD    := build
SIM      := $(BUILD)/rle_decoder_tb
SIGS     := seg_valid,seg_ready,seg_color,seg_len,pix_valid,pix_ready,pix_color,line_start,line_active,line_done,err_overflow,cur_valid,cur_rem,wait_valid,wait_len,x_cnt

.PHONY: all sim synth waves clean

all: sim synth

$(BUILD):
	mkdir -p $(BUILD)

sim: $(BUILD)
	$(IVERILOG) -g2005 -o $(SIM) rtl/rle_decoder.v tb/tb_rle_decoder.v
	$(VVP) $(SIM)

synth:
	$(YOSYS) -q -p "read_verilog rtl/rle_decoder.v; hierarchy -top rle_decoder; proc; check -assert"
	$(YOSYS) -q -p "read_verilog rtl/rle_decoder.v; synth -top rle_decoder; select -assert-none t:\$$dlatch t:\$$adlatch t:\$$_DLATCH_N_ t:\$$_DLATCH_P_"
	@echo "SYNTH PASS: no latches, check clean"

# waveform windows (cycle ranges from the testbench group banners)
waves: sim
	$(PYTHON) scripts/vcd_ascii.py $(BUILD)/rle_decoder_tb.vcd 6 33 $(SIGS)
	$(PYTHON) scripts/vcd_ascii.py $(BUILD)/rle_decoder_tb.vcd 34 62 $(SIGS)
	$(PYTHON) scripts/vcd_ascii.py $(BUILD)/rle_decoder_tb.vcd 63 80 $(SIGS)
	$(PYTHON) scripts/vcd_ascii.py $(BUILD)/rle_decoder_tb.vcd 81 125 $(SIGS)

clean:
	rm -rf $(BUILD)
