PulsePins C++ software lives in `c++/`.

This directory contains the board-control code that configures the FPGA fabric, streams pulse programs, runs self-tests, and exposes measurement blocks. It also contains the portable sequence model and the command-line tools shipped as `pptool` and its symlink-based modes.

## What lives here

- `pptool.cc` - main executable entry point and symlink-based command dispatcher
- `ppwebgui_main.cc` - standalone embedded web GUI process entry point
- `ppwebgui_app.cc` - ppwebgui composition root that anchors the hardware controller and wires the service, HTTP, assets, and config layers together
- `ppwebgui_server.cc` - ppwebgui server lifecycle, bind/listen flow, and route/asset server assembly
- `ppwebgui_service.cc` - hardware-owning ppwebgui controller implementation
- `ppwebgui_service_api.cc` - non-owning service adapter used by the GUI/HTTP side
- `ppwebgui_http.cc` - request parsing, error handling, and route registration
- `ppwebgui_json.cc` - JSON/status presentation helpers
- `ppwebgui_assets.cc` - embedded HTML, CSS, and JavaScript assets
- `ppwebgui_frontend.hh` - small pure-value boundary types shared by the non-hardware ppwebgui layers
- `ppwebgui_config.cc` - pure runtime/config resolution from `InputParser`
- `ppwebgui_bootstrap.cc` - fatal-signal installation and startup URL reporting
- `pll_calc.hh` and `pllcalc.cc` - strict Cyclone V integer-PLL parameter calculation and the standalone calculator tool
- `pptool_commands.hh` - catalog of supported `pp...` command handlers
- `pptool_streaming.cc` - commands that primarily drive the streamer datapath
- `pptool_measurement.cc` - commands for readback, counters, timestamps, temperature, and frequency measurement
- `host_runtime.hh` - shared bootstrap/runtime type used by the main target-board executables
- `fpga.hh` - top-level HPS-side ownership of memory maps, PLL helpers, trigger monitors, and the physical `oe` GPIO
- `startup.hh` - common process bootstrap and FPGA startup configuration
- `options.hh` - typed option-resolution helpers shared by startup, trigger, streamer, and measurement code
- `ppworkflow.hh` - shared send/trigger/readback/check workflow used by several commands
- `elements.hh` and `sequence.hh` - portable C++ representation of pulse programs and trigger elements, including text/VCD import and exact binary serialization
- `streamer_control.hh`, `streamer_fifo.hh`, `streamer_dma.hh`, `basic_multi_dma.hh` - HPS-side streamer lifecycle control and transport/topology helpers
- `streamer*.hh`, `readback.hh`, `counter.hh`, `timestamp.hh`, `freq_meter.hh` - typed wrappers around major FPGA subsystems

## C++ architecture

`ppinfo` runs before `HostRuntime` construction. It reads the FPGA identity through read-only mappings and checks the ABI before inspecting device status. This keeps the command safe to use during playback.

For the other `pptool` modes the control flow is:

1. `main()` in `pptool.cc` builds a `HostRuntime`, which parses options, applies shared process/bootstrap behavior, constructs the single `FPGA` instance, and performs the startup frequency-meter report.
2. `startup.hh` applies clock-selection and PLL configuration before command execution begins.
3. The executable name (`pptool`, `ppfg`, `ppcounter`, and so on) selects a command handler from the dispatch table in `pptool.cc`.
4. Command handlers construct typed subsystem wrappers such as `streamer`, `readback`, `counter`, `timestamp`, or `freq_meter`.
5. Streaming-oriented commands typically build a `Sequence`, transmit it through a transport (`streamer_fifo` or DMA-based transport), then use `send_and_trig(...)` from `ppworkflow.hh` to coordinate triggering, completion checks, CRC verification, and optional readback validation.

This split is intentional:

- `host_runtime.hh` owns the shared executable bootstrap and startup reporting behavior.
- `pptool*.cc` files define user-facing behavior and option handling.
- wrapper headers expose hardware blocks as typed C++ interfaces.
- sequence classes model the programmable pulse stream in a way that can be reused by CLI tools, tests, and future bindings.

## Hardware wrapper lifetime

Some HPS-side hardware wrappers are sensitive not only to call ordering but also to instance lifetime and storage layout on the target board.

- Keep hardware-owning runtime instances in one anchored owner for the full process lifetime.
- Do not copy, move, or re-own instances that directly hold FPGA-facing wrappers, MMIO helpers, or transport/control blocks.
- If higher layers need access, pass a pointer or reference to the anchored owner instead of embedding or relocating it.
- When refactoring, prefer adding thin adapter layers over changing where hardware-owning instances live.

`ppwebgui` is the current concrete example of this rule: `WebGuiController` must remain a stable owner of the hardware wrappers, while the HTTP/UI layer talks to it through non-owning service adapters.

## ppwebgui module map

The current `ppwebgui` split is intentionally layered:

- `ppwebgui_main.cc` handles only process entry.
- `ppwebgui_app.cc` is the composition root and the only place that anchors the `WebGuiController` instance.
- `ppwebgui_server.cc` owns `httplib::Server`, bind/listen configuration, and startup URL reporting for the web server process.
- `ppwebgui_service.cc` owns hardware-facing wrappers and executes value-based requests.
- `ppwebgui_service_api.cc` exposes a non-owning interface bridge for GUI/HTTP code.
- `ppwebgui_http.cc` converts HTTP requests into value requests and registers routes.
- `ppwebgui_json.cc` renders status and operation responses.
- `ppwebgui_assets.cc` contains browser assets.
- `ppwebgui_frontend.hh` centralizes the remaining pure GUI/server boundary types such as assets, bind values, and HTTP logging options.
- `ppwebgui_config.cc` converts raw CLI/input state into a pure runtime config object.
- `ppwebgui_bootstrap.cc` handles signal/backtrace setup and startup URL reporting.

When extending `ppwebgui`, keep browser/UI work out of the service layer and keep hardware ownership out of HTTP/UI modules.

The current `ppwebgui` control flow is:

1. `ppwebgui_main.cc` builds `HostRuntime`, resolves `WebGuiRuntimeConfig`, and enters the app runner.
2. `ppwebgui_app.cc` anchors the single `WebGuiController` instance and creates the non-owning `WebGuiService` adapter.
3. `ppwebgui_server.cc` creates `httplib::Server`, wires routes/assets, binds, and starts listening.
4. `ppwebgui_http.cc` parses requests into value requests and forwards them through `WebGuiService`.
5. `ppwebgui_service.cc` executes those value requests against the hardware wrappers and returns value snapshots/results.
6. `ppwebgui_json.cc` renders returned snapshots/results into HTTP responses.

The app/server/http side should continue to communicate through small value types such as:

- `WebGuiRuntimeConfig`
- `WebGuiServerBinding`
- `WebGuiAssets`
- `WebGuiHttpOptions`

That keeps the non-hardware layers explicit and prevents them from reaching into broader runtime state or hardware wrappers.

## Main extension points

If you want to customize or extend the C++ software, the usual starting points are:

- add a new CLI mode: implement a new `pp...` function and register it in the dispatch table in `pptool.cc`
- add a new sequence construct: extend `elements.hh` and `sequence.hh`, then update the relevant command or parser path. Prefer the immutable `el` helpers and shared reconstruction/token utilities in `elements.hh` over new ad hoc setter choreography or duplicated control-bit decoding.
- change common streamer execution behavior: update `send_and_trig(...)` in `ppworkflow.hh`
- change how sequences reach hardware: update `streamer_fifo.hh`, `streamer_dma.hh`, and `basic_multi_dma.hh`
- change default startup behavior: update `apply_fpga_startup_policy(...)` in `startup.hh`
- change clock-selection or PLL option semantics: update `options.hh`, `pll_rules.hh`, and `pll_calc.hh`
- expose a new hardware block: add a typed wrapper header, then call it from a command handler or higher-level API

The project aims to keep high-level interfaces stable, so the preferred pattern is to extend behind existing command names and wrapper types rather than renaming public entry points.

## Reading order for maintainers

For a first pass through the codebase, read in this order:

1. `pptool.cc`
2. `pptool_commands.hh`
3. `host_runtime.hh`
4. `pptool_streaming.cc` and `pptool_measurement.cc`
5. `fpga.hh` and `startup.hh`
6. `options.hh` and `pll_rules.hh`
7. `ppworkflow.hh`
8. `streamer_control.hh`, `streamer_fifo.hh`, `streamer_dma.hh`, and `basic_multi_dma.hh`
9. `elements.hh` and `sequence.hh`
10. subsystem wrappers such as `streamer.hh`, `readback.hh`, `counter.hh`, `timestamp.hh`, and `freq_meter.hh`

That order mirrors the path a user command takes from CLI invocation down to FPGA-facing transactions.

## Verification and related docs

- build ARM tools and the matching header: `make DATA_WIDTH=48 c++` (default width: 32)
- run host unit tests: `make -C c++ DATA_WIDTH=48 USE_PREGENERATED=1 test`
- check whitespace rules: `make -C c++ lint-whitespace`
- broader contributor workflow: `HACKING.md`
- C++ API overview: `docs/docs/cpp.md`
- CLI command overview: `docs/docs/pptool.md`
- hardware subsystem reference: `docs/docs/counter.md`, `docs/docs/freq_meter.md`, `docs/docs/timestamp.md`, `docs/docs/details.md`

## Whitespace rules

- C++ files use spaces only, never tabs.
- Indentation width is 2 spaces.
- Leading indentation must be divisible by 2.
- Lines use LF endings, no trailing whitespace, and end with a final newline.
- These rules intentionally do not enforce a single brace style or broad auto-formatting.
- `.editorconfig` is the editor-facing source of truth, and `make -C c++ lint-whitespace` checks compliance.
