// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Rok Zitko

#include "ppwebgui_http.hh"

#include <cerrno>
#include <cstdlib>
#include <cctype>
#include <iostream>
#include <limits>
#include <optional>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>

#ifndef CPPHTTPLIB_FORM_URL_ENCODED_PAYLOAD_MAX_LENGTH
#define CPPHTTPLIB_FORM_URL_ENCODED_PAYLOAD_MAX_LENGTH (64 * 1024)
#endif
#include "httplib.h"
#include "misc.hh"
#include "ppwebgui_frontend.hh"
#include "ppwebgui_json.hh"
#include "ppwebgui_service_api.hh"
#include "ppwebgui_types.hh"

namespace {

constexpr size_t MAX_FORM_BODY_BYTES = 64 * 1024;
constexpr size_t MAX_SEQUENCE_TEXT_BYTES = 32 * 1024;

const char *bool_text(const bool value) {
  return value ? "true" : "false";
}

const char *clock_source_text(const ClockSourceSelection source) {
  switch (source) {
  case ClockSourceSelection::INT_CLK: return "int_clk";
  case ClockSourceSelection::EXT_CLK: return "ext_clk";
  }
  return "unknown";
}

ClockSourceSelection clock_source_from_string(std::string source) {
  for (auto &c : source) {
    c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
  }
  if (source == "int_clk") return ClockSourceSelection::INT_CLK;
  if (source == "ext_clk") return ClockSourceSelection::EXT_CLK;
  throw WebGuiBadRequest("Invalid clock source: " + source);
}

const char *trigger_mode_text(const TriggerModeSelection mode) {
  switch (mode) {
  case TriggerModeSelection::INT: return "INT";
  case TriggerModeSelection::EXT: return "EXT";
  case TriggerModeSelection::MISC: return "MISC";
  case TriggerModeSelection::ANY: return "ANY";
  case TriggerModeSelection::ALL: return "ALL";
  }
  return "UNKNOWN";
}

TriggerModeSelection trigger_mode_from_string(std::string mode) {
  for (auto &c : mode) {
    c = static_cast<char>(toupper(static_cast<unsigned char>(c)));
  }
  if (mode == "INT") return TriggerModeSelection::INT;
  if (mode == "EXT") return TriggerModeSelection::EXT;
  if (mode == "MISC") return TriggerModeSelection::MISC;
  if (mode == "ANY") return TriggerModeSelection::ANY;
  if (mode == "ALL") return TriggerModeSelection::ALL;
  throw WebGuiBadRequest("Invalid trigger mode: " + mode);
}

comb_mode comb_mode_from_string(std::string mode) {
  for (auto &c : mode) {
    c = static_cast<char>(toupper(static_cast<unsigned char>(c)));
  }
  if (mode == "SEL1") return comb_mode::SEL1;
  if (mode == "SEL2") return comb_mode::SEL2;
  if (mode == "SEL3") return comb_mode::SEL3;
  if (mode == "SEL4") return comb_mode::SEL4;
  if (mode == "AND") return comb_mode::AND;
  if (mode == "OR") return comb_mode::OR;
  if (mode == "XOR") return comb_mode::XOR;
  if (mode == "XNOR") return comb_mode::XNOR;
  if (mode == "MAJ") return comb_mode::MAJ;
  if (mode == "BLOCK8") return comb_mode::BLOCK8;
  if (mode == "BLOCK16") return comb_mode::BLOCK16;
  if (mode == "SUM12") return comb_mode::SUM12;
  if (mode == "SUM1234") return comb_mode::SUM1234;
  if (mode == "DIFF12") return comb_mode::DIFF12;
  throw WebGuiBadRequest("Invalid combiner mode: " + mode);
}

uint64_t parse_literal(std::string value, uint64_t limit) {
  value = trim(stripUnderscores(value));
  if (value.empty()) {
    throw std::invalid_argument("Empty integer string");
  }
  if (value.front() == '+' || value.front() == '-') {
    throw std::invalid_argument("Signed integer string");
  }

  if (containsChar(value, '\'')) {
    const auto parsed = parseVerilogInt(value);
    if (parsed > limit) {
      throw std::out_of_range("Integer exceeds field width");
    }
    return parsed;
  }

  if (value.size() > 2 && value[0] == '0' && (value[1] == 'b' || value[1] == 'B')) {
    if (value[2] == '+' || value[2] == '-') {
      throw std::invalid_argument("Signed binary integer");
    }
    errno = 0;
    char *end = nullptr;
    const auto parsed = std::strtoull(value.c_str() + 2, &end, 2);
    if (end == value.c_str() + 2 || *end != '\0' || errno == ERANGE || parsed > limit) {
      throw std::invalid_argument("Invalid binary integer");
    }
    return parsed;
  }

  errno = 0;
  char *end = nullptr;
  const auto parsed = std::strtoull(value.c_str(), &end, 0);
  if (end == value.c_str() || *end != '\0' || errno == ERANGE || parsed > limit) {
    throw std::invalid_argument("Invalid integer");
  }
  return parsed;
}

void respond_json(httplib::Response &res, const std::string &body, const int status = httplib::StatusCode::OK_200) {
  res.status = status;
  res.set_content(body, "application/json");
}

void respond_error(httplib::Response &res, const int status, std::string_view error_text) {
  std::cerr << "ppwebgui: HTTP " << status << " error: " << error_text << std::endl;
  std::ostringstream body;
  body << "{\"ok\":false,\"error\":\"" << json_escape(error_text) << "\"}";
  respond_json(res, body.str(), status);
}

void require_form_post(const httplib::Request &req, const size_t max_body_bytes = MAX_FORM_BODY_BYTES) {
  const auto content_type = req.get_header_value("Content-Type");
  if (content_type.empty()) {
    throw WebGuiBadRequest("Missing Content-Type header");
  }
  if (content_type.find("application/x-www-form-urlencoded") == std::string::npos) {
    throw WebGuiBadRequest("Expected application/x-www-form-urlencoded request body");
  }
  if (req.body.size() > max_body_bytes) {
    throw WebGuiBadRequest("Request body is too large");
  }
}

std::string require_param(const httplib::Request &req, const char *name) {
  if (!req.has_param(name)) {
    throw WebGuiBadRequest(std::string("Missing parameter: ") + name);
  }
  return req.get_param_value(name);
}

std::string optional_param(const httplib::Request &req, const char *name, const std::string &def = "") {
  return req.has_param(name) ? req.get_param_value(name) : def;
}

std::string require_bounded_text_param(const httplib::Request &req, const char *name, const size_t max_bytes) {
  const auto value = require_param(req, name);
  if (value.size() > max_bytes) {
    throw WebGuiBadRequest(std::string(name) + " exceeds the maximum supported size");
  }
  return value;
}

uint64_t parse_integer_param(const httplib::Request &req, const char *name, uint64_t limit, const std::string &def = "") {
  const auto value = def.empty() ? require_param(req, name) : optional_param(req, name, def);
  try {
    return parse_literal(value, limit);
  } catch (const std::exception &) {
    throw WebGuiBadRequest(std::string("Invalid integer for ") + name + ": " + value);
  }
}

uint32_t parse_u32_param(const httplib::Request &req, const char *name, const std::string &def = "") {
  return parse_integer_param(req, name, UINT32_MAX, def);
}

bool parse_bool_param(const httplib::Request &req, const char *name, const bool def = false) {
  const auto value = optional_param(req, name, def ? "1" : "0");
  try {
    return parse_bool(value);
  } catch (const std::exception &) {
    throw WebGuiBadRequest(std::string("Invalid boolean for ") + name + ": " + value);
  }
}

StreamerOverrideState parse_streamer_override_request(const httplib::Request &req) {
  StreamerOverrideState state;
  state.enabled = parse_bool_param(req, "override_enabled");
  state.value = parse_integer_param(req, "override_value", DATA_MASK, "0x0");
  return state;
}

ClockConfigRequest parse_clock_config_request(const httplib::Request &req) {
  ClockConfigRequest request;
  request.source = clock_source_from_string(require_param(req, "source"));
  request.core_profile = require_param(req, "core_profile");
  request.int_profile = require_param(req, "int_profile");
  if (request.core_profile.empty()) {
    throw WebGuiBadRequest("core_profile must not be empty");
  }
  if (request.int_profile.empty()) {
    throw WebGuiBadRequest("int_profile must not be empty");
  }
  return request;
}

TriggerConfigRequest parse_trigger_config_request(const httplib::Request &req) {
  TriggerConfigRequest request;
  request.mode = trigger_mode_from_string(require_param(req, "mode"));
  request.invert_result = parse_u32_param(req, "invert_result");
  request.invert_int = parse_u32_param(req, "invert_int");
  request.invert_ext = parse_u32_param(req, "invert_ext");
  request.invert_misc = parse_u32_param(req, "invert_misc");
  request.mask_int = parse_u32_param(req, "mask_int");
  request.mask_ext = parse_u32_param(req, "mask_ext");
  request.mask_misc = parse_u32_param(req, "mask_misc");
  return request;
}

CombinerRequest parse_combiner_request(const httplib::Request &req) {
  CombinerRequest request;
  request.mode = comb_mode_from_string(require_param(req, "mode"));

  auto parse_port = [&](const std::string &prefix) {
    PortState state;
    state.invert = parse_integer_param(req, (prefix + "_invert").c_str(), DATA_MASK);
    state.mask = parse_integer_param(req, (prefix + "_mask").c_str(), DATA_MASK);
    state.force_enabled = parse_bool_param(req, (prefix + "_force_enabled").c_str());
    state.force_value = parse_integer_param(req, (prefix + "_force_value").c_str(), DATA_MASK);
    return state;
  };

  request.output = parse_port("output");
  for (size_t i = 0; i < request.inputs.size(); ++i) {
    request.inputs[i] = parse_port("in" + std::to_string(i + 1));
  }
  return request;
}

} // namespace

void register_ppwebgui_routes(httplib::Server &server,
                              WebGuiService &service,
                              const WebGuiHttpOptions &options,
                              const WebGuiAssets &assets) {
  auto *service_ptr = &service;

  server.Get("/", [assets](const httplib::Request &, httplib::Response &res) {
    res.set_content(assets.index_html, "text/html; charset=utf-8");
  });
  server.Get("/app.css", [assets](const httplib::Request &, httplib::Response &res) {
    res.set_content(assets.app_css, "text/css; charset=utf-8");
  });
  server.Get("/app.js", [assets](const httplib::Request &, httplib::Response &res) {
    res.set_content(assets.app_js, "application/javascript; charset=utf-8");
  });

  auto wrap = [service_ptr](auto handler) {
    return [service_ptr, handler = std::move(handler)](const httplib::Request &req, httplib::Response &res) mutable {
      try {
        handler(req, res);
      } catch (const WebGuiBadRequest &e) {
        service_ptr->set_last_error(e.what());
        respond_error(res, httplib::StatusCode::BadRequest_400, e.what());
      } catch (const std::exception &e) {
        service_ptr->set_last_error(e.what());
        respond_error(res, httplib::StatusCode::InternalServerError_500, e.what());
      } catch (...) {
        service_ptr->set_last_error("Unhandled non-standard exception");
        respond_error(res, httplib::StatusCode::InternalServerError_500, "Unhandled non-standard exception");
      }
    };
  };

  server.Get("/api/status", wrap([service_ptr](const httplib::Request &, httplib::Response &res) {
    res.set_header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0");
    res.set_header("Pragma", "no-cache");
    res.set_header("Expires", "0");
    respond_json(res, status_to_json(service_ptr->get_status_copy()));
  }));

  server.Post("/api/qout", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    if (options.veryverbose) {
      std::cout << "ppwebgui: entered /api/qout" << std::endl;
    }
    require_form_post(req);
    const auto state = parse_streamer_override_request(req);
    if (options.veryverbose) {
      std::cout << "ppwebgui: parsed /api/qout parameters" << std::endl;
      std::cout << "ppwebgui action: apply streamer override" << std::endl;
      std::cout << "  enabled=" << bool_text(state.enabled) << std::endl;
      std::cout << "  value=0x" << std::hex << state.value << std::dec << std::endl;
    }
    service_ptr->apply_streamer_override(state);
    if (options.veryverbose) {
      std::cout << "ppwebgui: applied /api/qout request" << std::endl;
    }
    respond_json(res, operation_json("Applied streamer override", service_ptr->get_status_copy()));
  }));

  server.Post("/api/clocking", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    require_form_post(req);
    const auto request = parse_clock_config_request(req);
    if (options.veryverbose) {
      std::cout << "ppwebgui action: apply clock config" << std::endl;
      std::cout << "  source=" << clock_source_text(request.source) << std::endl;
      std::cout << "  core_profile=" << request.core_profile << std::endl;
      std::cout << "  int_profile=" << request.int_profile << std::endl;
    }
    service_ptr->apply_clock_config(request);
    respond_json(res, operation_json("Applied clock config", service_ptr->get_status_copy()));
  }));

  server.Post("/api/clocking/measure", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    require_form_post(req);
    if (options.veryverbose) {
      std::cout << "ppwebgui action: remeasure clocks" << std::endl;
    }
    service_ptr->measure_clocks();
    respond_json(res, operation_json("Remeasured clocks", service_ptr->get_status_copy()));
  }));

  server.Post("/api/trigger", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    require_form_post(req);
    const auto request = parse_trigger_config_request(req);
    if (options.veryverbose) {
      std::cout << "ppwebgui action: apply trigger config" << std::endl;
      std::cout << "  mode=" << trigger_mode_text(request.mode) << std::endl;
      std::cout << "  invert_result=0x" << std::hex << request.invert_result << std::dec << std::endl;
      std::cout << "  invert_int=0x" << std::hex << request.invert_int << std::dec << std::endl;
      std::cout << "  invert_ext=0x" << std::hex << request.invert_ext << std::dec << std::endl;
      std::cout << "  invert_misc=0x" << std::hex << request.invert_misc << std::dec << std::endl;
      std::cout << "  mask_int=0x" << std::hex << request.mask_int << std::dec << std::endl;
      std::cout << "  mask_ext=0x" << std::hex << request.mask_ext << std::dec << std::endl;
      std::cout << "  mask_misc=0x" << std::hex << request.mask_misc << std::dec << std::endl;
    }
    service_ptr->apply_trigger_config(request);
    respond_json(res, operation_json("Applied trigger config", service_ptr->get_status_copy()));
  }));

  server.Post("/api/combiner", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    require_form_post(req);
    const auto request = parse_combiner_request(req);
    if (options.veryverbose) {
      std::cout << "ppwebgui action: apply combiner" << std::endl;
      std::cout << "  mode=" << to_string(request.mode) << std::endl;
      auto log_port = [](const char *label, const PortState &state) {
        std::cout << "  " << label
                  << " invert=" << state.invert
                  << " mask=" << state.mask
                  << " force_enabled=" << bool_text(state.force_enabled)
                  << " force_value=" << state.force_value << std::endl;
      };
      log_port("output", request.output);
      for (size_t i = 0; i < request.inputs.size(); ++i) {
        const auto label = std::string("input") + std::to_string(i + 1);
        log_port(label.c_str(), request.inputs[i]);
      }
    }
    service_ptr->apply_combiner_config(request);
    respond_json(res, operation_json("Applied combiner config", service_ptr->get_status_copy()));
  }));

  server.Post("/api/reset", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    require_form_post(req);
    if (options.veryverbose) {
      std::cout << "ppwebgui action: reset hardware" << std::endl;
    }
    const auto result = service_ptr->reset_hardware();
    respond_json(res, operation_json(result.message, service_ptr->get_status_copy()));
  }));

  server.Post("/api/stream", wrap([service_ptr, options](const httplib::Request &req, httplib::Response &res) {
    require_form_post(req, MAX_FORM_BODY_BYTES);
    const std::optional<bool> force_trigger_override = req.has_param("force_trigger")
      ? std::optional<bool>(parse_bool_param(req, "force_trigger"))
      : std::nullopt;
    StreamLaunchRequest request;
    request.sequence_text = require_bounded_text_param(req, "sequence_text", MAX_SEQUENCE_TEXT_BYTES);
    if (request.sequence_text.empty()) {
      throw WebGuiBadRequest("Sequence text must not be empty");
    }
    request.force_trigger_override = force_trigger_override;
    request.check_readback = parse_bool_param(req, "check_readback");
    if (options.veryverbose) {
      std::cout << "ppwebgui action: start stream" << std::endl;
      std::cout << "  force_trigger_override="
                << (request.force_trigger_override ? bool_text(*request.force_trigger_override) : "(none)")
                << std::endl;
      std::cout << "  check_readback=" << bool_text(request.check_readback) << std::endl;
      std::cout << "  sequence_text:" << std::endl;
      std::cout << request.sequence_text;
      if (request.sequence_text.empty() || request.sequence_text.back() != '\n') {
        std::cout << std::endl;
      }
    }
    const auto result = service_ptr->stream_text_sequence(std::move(request));
    std::ostringstream body;
    body << "{\"ok\":" << (result.ok ? "true" : "false")
      << ",\"rc\":" << result.rc
      << ",\"message\":\"" << json_escape(result.message) << "\"";
    if (result.ok) {
      body << ",\"status\":" << status_to_json(service_ptr->get_status_copy());
    }
    body << '}';
    respond_json(res, body.str(), result.http_status);
  }));
}
