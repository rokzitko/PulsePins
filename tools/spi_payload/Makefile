CXX = g++-13
CXXFLAGS ?= -std=c++20 -O2 -Wall -Wextra
-include ../../width.mk
DATA_WIDTH ?= 32
export DATA_WIDTH
CPPFLAGS += -DPP_DATA_WIDTH=$(DATA_WIDTH)

.PHONY: all clean check-ad9959 check-sweep1 check-sweep2 check-spi-update-rate

all: spi spi_ad9833 spi_ad9833_pga spi_ad9959
.PHONY: spi spi_ad9833 spi_ad9833_pga spi_ad9959

spi: spi.cc spi_rle_encoder.hh
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $< -o $@

spi_ad9833: spi_ad9833.cc ad9833.hh spi_rle_encoder.hh
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $< -o $@

spi_ad9833_pga: spi_ad9833_pga.cc ad9833.hh mcp41010.hh spi_rle_encoder.hh
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $< -o $@

spi_ad9959: spi_ad9959.cc ad9959.hh spi_rle_encoder.hh
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $< -o $@

check-ad9959: spi_ad9959
	python3 test_ad9959.py ./spi_ad9959

check-sweep1:
	python3 test_sweep1.py

check-sweep2: check-sweep1
	python3 test_sweep2.py

check-spi-update-rate: check-sweep2
	python3 test_spi_update_rate.py

clean:
	rm -f spi spi_ad9833 spi_ad9833_pga spi_ad9959
