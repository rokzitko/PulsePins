# ppvcd

`ppvcd` is the VCD compatibility alias for `ppplay` when replaying [Value Change Dump (VCD)](https://en.wikipedia.org/wiki/Value_change_dump) files.

VCD import parses `$timescale`; `-scale` is the conversion period in ns and defaults to `10`. Use `-scale 8` for physically timed VCD input at 125 MHz. At 100 MHz, or to preserve sample counts from an unmodified `ppread` capture at either rate, use `-scale 10`.

Equivalent commands for a physically timed waveform at 125 MHz:

```bash
ppvcd -file waveform.vcd -target outs -scale 8 -force
```

corresponds to:

```bash
ppplay -format vcd -file waveform.vcd -target outs -scale 8 -force
```

For format support, option descriptions, and examples, see [ppplay](ppplay.md).
