# pllcalc

`pllcalc` computes integer [Cyclone V](https://www.intel.com/content/www/us/en/products/details/fpga/cyclone/v.html) [phase-locked loop](https://en.wikipedia.org/wiki/Phase-locked_loop) (PLL) parameters for the PulsePins 50 MHz reference clock without touching the FPGA hardware.

## Usage

```bash
pllcalc 66M
```

The frequency argument may use the usual frequency suffixes such as `Hz`, `kHz`, `MHz`, and `GHz`. Bare `M`, `k`, and `G` suffixes are also accepted for convenience, so `66M` means 66 MHz.

The command prints the requested frequency, the computed `N,M,C` triplet, the actual output frequency, phase-frequency detector frequency (`fPFD`), VCO frequency (`fVCO`), and the residual error.

## Constraints

Calculated settings follow the Cyclone V integer-PLL limits used by the project:

* `fPFD` must be between 5 MHz and 325 MHz
* `fVCO` must be between 600 MHz and 1600 MHz for the DE10-Nano `-I7` speed grade
* `N`, `M`, and `C` must each be 2 through 510; the writer uses two nonzero 8-bit counts without bypass. For odd dividers it programs the larger high count and enables the half-cycle adjustment for 50% duty.

Both PulsePins PLLs use `pll_vco_div(2)`. Changing `N,M,C` leaves this post-divider in place. The physical oscillator runs at **twice** the frequency feeding the `C` counter:

* `fPFD = 50 MHz / N`
* `fVCO = 2 × fPFD × M`
* `fOUT = fVCO / (2 × C)`

Quartus reports the post-divided value, which must be 300–800 MHz here. See [Cyclone V PLL specifications, note 53](https://docs.altera.com/r/docs/683801/current/cyclone-v-device-datasheet/pll-specifications) and [AN 661, Table 2](https://docs.altera.com/r/docs/683640/current/an-661-implementing-fractional-pll-reconfiguration-with-altera-pll-and-altera-pll-reconfig-ip-cores/fractional-pll-dynamic-reconfiguration-registers-and-settings). Recheck the generated post-divider for both PLLs when changing clock generation.

For example, `2,20,4` gives 125 MHz with a 1 GHz VCO. Doubling both `M` and `C` preserves the output ratio but requests a 2 GHz VCO, outside the device limit. `2,40,8` and `2,48,8` are both rejected. A valid PLL profile does not guarantee timing closure for the rest of the design.

If no strict solution exists, `pllcalc` exits nonzero.

## CLI PLL Options

For the [two validated internal clock settings](ppreset.md#runtime-clock-settings), use the same preset for both PLLs:

| Preset | `N,M,C` | Physical VCO | Output time step |
| ------ | ------- | ------------ | ---------------- |
| `125M` (2026.12 default) | `2,15,3` | 750 MHz | 8 ns |
| `100M` | `5,40,4` | 800 MHz | 10 ns |

`125M` selects the counters fitted in the 2026.12 image. The standalone `pllcalc 125M` command searches for a solution independently and returns `2,20,4`. Both produce exactly 125 MHz.

The normal `-core_pll` and `-int_pll` options first examine existing preset names from
[`c++/pll_rules.hh`]({{ source_file("c++/pll_rules.hh") }}) and raw `N,M,C` strings. Raw triplets are accepted only when they satisfy the same strict `fPFD` and `fVCO` limits listed above. If the value is neither a preset nor raw parameters,
the string is parsed as a requested frequency and the PLL calculator is used to obtain the N,M,C
parameters.

When runtime calculation is used, the tool prints a warning and the calculated parameters to standard output before programming the PLL.

The legacy incommensurate profiles `ilj`, `ih`, `i2h`, and `i2l` cannot produce their exact ratios within these limits. They are rejected rather than approximated. The numeric presets, `lj`, and `il` retain their nominal frequencies.
