CXXFLAGS=-std=c++17
-include ../../width.mk
DATA_WIDTH ?= 32
export DATA_WIDTH

all: rle32_to_vcd

.PHONY: rle32_to_vcd check
rle32_to_vcd: rle32_to_vcd.cc
	${CXX} ${CXXFLAGS} -DPP_DATA_WIDTH=$(DATA_WIDTH) $< -o $@

check: rle32_to_vcd
	bash test.sh

clean:
	rm -rf rle32_to_vcd test_rle.txt test_out.vcd

