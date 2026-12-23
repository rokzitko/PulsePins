// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko
//
// SCPI server entry point for controlling PulsePins over Ethernet.

#include <iostream>
#include <iomanip>
#include <memory>
#include <optional>
#include <sstream>
#include <string>
#include <utility>

#include "scpi_server.hh"
#include "host_runtime.hh"
#include "network_warning.hh"
#include "ppmisc.hh"
#include "ppversion.hh"
#include "ppworkflow.hh"
#include "verbosity.hh"
#include "basic_multi_dma.hh"

class PPSession : public ScpiSessionBase {
public:
  explicit PPSession(tcp::socket socket, const InputParser &_input, FPGA &_fpga, const Verbosity &_v) :
    ScpiSessionBase(std::move(socket)),
    input(_input),
    fpga(_fpga),
    v(_v),
    ctr(input, fpga)
    {
      build_tree();
    }
private:
  const InputParser &input;
  FPGA &fpga;
  const Verbosity &v;
  std::optional<streamer> s;
  std::optional<readback> rb;
  counter ctr;
  bool check = false;
  Sequence elements;
  bool force_trigger_p = false;

  void push_rc_failure(const char *context, const PlaybackResult &result) {
    const int rc = result.rc;
    std::ostringstream message;
    message << "Execution error: " << context << " failed with rc=" << rc;
    std::string detail_sep = " [";
    auto add_detail = [&](const char *detail) {
      message << detail_sep << detail;
      detail_sep = ", ";
    };
    if (rc & RC_TIMEOUT)
      add_detail(result.phase == PlaybackPhase::readback ? "readback timeout" : playback_timeout_text(result.phase));
    if ((rc & RC_ERROR_CHECK) && !(rc & RC_TIMEOUT))
      add_detail("verification mismatch");
    if (rc & RC_ERROR_CRC_MISMATCH)
      add_detail("crc mismatch");
    if (rc & RC_ERROR_BUFFER_ERROR)
      add_detail("buffer error");
    if (rc & RC_ERROR_OVERFLOW)
      add_detail("overflow");
    if (detail_sep != " [")
      message << ']';
    push_error(message.str(), EXECUTION_ERROR);
  }

  void ensure_hardware_objects_locked() {
    if (!s)
      s.emplace(input, fpga);
    if (!rb)
      rb.emplace(input, fpga);
  }

  void prepare_stream_run_locked() {
    ensure_hardware_objects_locked();
    s->reset_for_fifo_playback();
    rb->reset();
    ctr.reset_all();
  }

  void reset_session_state() {
    check = false;
    elements.clear();
    force_trigger_p = false;
  }

  void reset_hardware_run_state() {
    auto lock = fpga.acquire_lock();
    ensure_hardware_objects_locked();
    s->set_initial_value(input);
    fpga.output_enable(true);
    combiner(fpga.dev_h2f, address_map::h2f::combiner_qout, "combiner_qout").reset_passthrough();
    combiner(fpga.dev_h2f, address_map::h2f::combiner_trig, "combiner_trig").reset_passthrough();
    prepare_stream_run_locked();
  }

  void build_tree() {
    // *IDN?
    add_node({"*IDN"}, {}, [this]() {
      return std::string("PulsePins,") + VERSION;
    });
    // *RST
    add_node({"*RST"}, [this](const std::string&) {
      reset_session_state();
      reset_hardware_run_state();
      return "";
    });
    // *CLS
    add_node({"*CLS"}, [this](const std::string&) {
      clear_status();
      return "";
    });
    // *OPC, *OPC?
    add_node({"*OPC"}, [this](const std::string&) {
      sesr_ |= OPERATION_COMPLETE;
      return "";
    }, [](){
      return "1";
    });
    // *ESR?
    add_node({"*ESR"}, {}, [this]() {
      uint8_t v = sesr_;
      sesr_ = 0;
      return std::to_string(v);
    });
    // *STB?
    add_node({"*STB"}, {}, [this]() {
      stb_ = 0;
      if (sesr_ & ese_mask_) stb_ |= EVENT_STATUS_BIT;
      if (!error_queue_.empty()) stb_ |= MESSAGE_AVAILABLE;
      return std::to_string(stb_);
    });
    // SYST:ERR?
    add_node({"SYSTem","ERRor"}, {}, [this]() {
      if (error_queue_.empty()) return std::string("0, \"No error\"");
      auto e = error_queue_.front(); error_queue_.pop_front();
      return "100, \"" + e + "\"";
    });
    // CLOCK:STREAMER?
    add_node({"CLOCk","STREamer"}, {}, [this]() {
      auto lock = fpga.acquire_lock();
      std::ostringstream out;
      out << std::setprecision(17) << fpga.streamer_freq();
      return out.str();
    });
    // test1 (as in pptest)
    add_node({"TEST1"},
              [this](const std::string&) {
                Sequence elements;
                elements.push_back(el(1, 0b11));
                auto input1 = input;
                input1.add("-check");
                auto lock = fpga.acquire_lock();
                prepare_stream_run_locked();
                const auto result = play_sequence(s->fifo, s->sc, *rb, ctr, elements, input1, force_trigger, v);
                if (result.rc)
                  push_rc_failure("TEST1", result);
                return (result.rc ? "FAILURE" : "SUCCESS");
              });
    // Load a sequence
    add_node({"SEQ"},
              [this](const std::string &str) {
                std::stringstream s(str);
                auto result = parse_sequence_from_stream(s);
                elements = result.first;
                force_trigger_p = result.second;
                return "LOADED";
              });
    // Enable/disable readback checking
    add_node({"CHECK"},
              [this](const std::string& arg) {
                std::string up = arg; for (auto& c: up) c = toupper(c);
                if (up == "TRUE" || up == "1" || up == "ON")
                  check = true;
                else if (up == "FALSE" || up == "0" || up == "OFF") check = false;
                else push_error("Execution error: bad boolean option value", EXECUTION_ERROR);
                return "";
              },
              [this]() { return (check ? "TRUE" : "FALSE"); });
    // Stream out a sequence
    add_node({"STREAM"},
              [this](const std::string&) {
                auto input1 = input;
                if (check) input1.add("-check");
                auto lock = fpga.acquire_lock();
                prepare_stream_run_locked();
                const auto result = play_sequence(s->fifo, s->sc, *rb, ctr, elements, input1, force_trigger_p, v);
                sesr_|=OPERATION_COMPLETE;
                if (result.rc)
                  push_rc_failure("STREAM", result);
                return (result.rc == 0 ? "SUCCESS" : "FAILURE");
              });
    // *WAI
    add_node({"*WAI"}, [this](const std::string&) { return ""; });
    // Close only the current SCPI session; the server process keeps running.
    add_node({"DISCONNECT"}, [this](const std::string&) { throw ScpiCloseSession(); return ""; });
    // Stop the whole ppscpi server process.
    add_node({"TERMINATE"}, [this](const std::string&) { throw ScpiStopServer(); return ""; });
  }
};

// Derived server
class PPServer : public ScpiServerBase {
private:
  const InputParser &input;
  FPGA &fpga;
  const Verbosity &v;
public:
  PPServer(asio::io_context &io, const std::string &bind_ip, unsigned short port,
          const InputParser &_input, FPGA &_fpga, const Verbosity &_v)
    : ScpiServerBase(io, bind_ip, port), input(_input), fpga(_fpga), v(_v) {}
protected:
  std::shared_ptr<ScpiSessionBase> make_session(tcp::socket socket) override {
    std::cout << "Connection from " << socket.remote_endpoint().address().to_string() << std::endl;
    return std::make_shared<PPSession>(std::move(socket), input, fpga, v);
  }
};

constexpr int server_port = 5025;

int main(int argc, char *argv[]) {
  try {
    HostRuntime rt(argc, argv, version);
    auto &input = rt.input;
    auto &v = rt.verbosity;
    auto &fpga = rt.get_fpga();
    asio::io_context io;
    const auto bind_ip = input.get_string("-ip", "0.0.0.0");
    PPServer server(io, bind_ip, server_port, input, fpga, v);
    std::cout << "ppscpi running on " << bind_ip << ':' << server_port << std::endl;
    warn_if_external_socket_bind("ppscpi", bind_ip, server_port);
    io.run();
  } catch (const std::exception& e) {
    std::cerr << "Fatal: " << e.what() << "\n";
    return RC_EXCEPTION;
  } catch (...) {
    std::cerr << "Fatal: unknown exception\n";
    return RC_EXCEPTION;
  }
  return RC_OK;
}
