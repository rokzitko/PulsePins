Tools for building the SD card image for the DE10-Nano.

First build PulsePins by running `make` in the repository root. Then run the scripts in this directory to build the image.

For the 48-bit DE10-Nano, `export DATA_WIDTH=48` before both the build and the image scripts, or set it in `Makefile.local`. `4b_copy_python` then expects matching board-built bindings under `$HOME/yocto/48/python/`. If unavailable, skip `4b` and build them on the board after boot. `5_copy_img` stages the matching sources and `width.mk`; `C_copy_rbf` takes the boot image from `.build/48/`. Check the [pin map](../docs/docs/de10_nano_reference.md#48-bit-output-map) before using the image.

The binary files to be placed in `$HOME/yocto` are distributed separately; they are not part of the GitHub repository.

`local` -> `/usr/local` (contains `jed`, `mc`, `ninja`, `meson`, and supporting libraries such as `glib` and `slang`)
`src` -> `/home/root/src` (corresponding source files)
`python` -> `/home/root/python/build` (precompiled Python bindings)
`site-packages` -> `/usr/lib/python3.8/site-packages` (preinstalled `pytest`, `nanobind`, and supporting packages)
`rsYocto_1_042_D10NANO.img` -> original rsyocto image
