# Test of EXTRA_PATCH_DIRS and EXTRA_CONFIG

A patch (on top of the board patches) that adds `s9_extpatch_test=1` to the
default environment, and a config fragment that enables the `time` command.
Used only by CI (`build-uboot-s9.yml`) to check that
`scripts/build-uboot-antminer-s9.sh` applies patches from a directory given in
`EXTRA_PATCH_DIRS` and merges the fragments in `EXTRA_CONFIG`. They never go
into the release images.

See wiki/Antminer-S9-U-Boot.md, section "Свои патчи и опции U-Boot".
