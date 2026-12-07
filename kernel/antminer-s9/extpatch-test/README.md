# Test of EXTRA_PATCH_DIRS and EXTRA_CONFIG

A patch that adds a tiny in-tree module (`drivers/misc/s9_extpatch_test.c`)
and a config fragment that enables it (`=m`). Used only by CI
(`build-kernel-s9.yml`) to check that `scripts/build-kernel-antminer-s9.sh`
applies patches from a directory given in `EXTRA_PATCH_DIRS`, merges and checks
the fragments in `EXTRA_CONFIG`, and that the next build without them resets
the tree. They never go into the release images.

See wiki/Antminer-S9-Kernel.md, section "Свои патчи и опции ядра".
