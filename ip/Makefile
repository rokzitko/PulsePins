SUBDIRS := combiner combiner_comb combiner_trig counter freq_meter misc rl_encoder_if st_mux streamer ts_core
-include ../width.mk
DATA_WIDTH ?= 32
export DATA_WIDTH
ICARUS_TESTDIRS := counter/tb_autocorrelation counter/tb_basic_counter counter/tb_counter_if \
	counter/tb_crosscorrelation counter/tb_packet_stats counter/tb_runs_counter \
	counter/tb_seq_counter counter/tb_time_counter misc/tb_activity_monitor \
	misc/tb_pulse_gen misc/tb_rand_signal_gen misc/tb_sig_mux misc/tb_tik ts_core/tb
ICARUS_TESTDIRS += combiner/tb_combiner combiner_comb/tb_combiner combiner_trig/tb_combiner \
	freq_meter/tb st_mux/tb_mux misc/tb_cdc misc/tb_cdc_mailbox misc/tb_crc32 streamer/tb_and_trigger

.PHONY: test test-icarus clean $(SUBDIRS) $(ICARUS_TESTDIRS:%=%-icarus) decoder-icarus preprocessor-icarus

test: $(SUBDIRS)
	@echo "$(GREEN) SUCCESS $(RESET)"

$(SUBDIRS):
	$(MAKE) -C $@

test-icarus: $(ICARUS_TESTDIRS:%=%-icarus) decoder-icarus preprocessor-icarus

$(ICARUS_TESTDIRS:%=%-icarus):
	$(MAKE) -C $(@:%-icarus=%) SIM=icarus

# Only the standalone decoder scenario in this directory is vendor-independent.
decoder-icarus:
	$(MAKE) -C streamer/tb_streamer SIM=icarus test13 test14

preprocessor-icarus:
	$(MAKE) -C streamer/tb_preprocessor SIM=icarus

.PHONY: test-icarus-fifo
test-icarus-fifo:
	$(MAKE) -C streamer/tb_chain_trigger SIM=icarus
	$(MAKE) -C streamer/tb_input_fifo SIM=icarus
	$(MAKE) -C streamer/tb_input_fifo+preprocessor SIM=icarus
	$(MAKE) -C streamer/tb_st_interface SIM=icarus
	$(MAKE) -C streamer/tb_streamer SIM=icarus
	$(MAKE) -C rl_encoder_if/tb_rl_encoder SIM=icarus
	$(MAKE) -C rl_encoder_if/tb_rl_encoder_if SIM=icarus test1 test2

clean: $(SUBDIRS:%=%-clean)

$(SUBDIRS:%=%-clean):
	$(MAKE) -C $(@:-clean=) clean
