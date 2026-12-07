# Test of EXTRA_MODULE_DIRS

Two tiny out-of-tree modules, used only by CI (`build-kernel-s9.yml`) to check
that `scripts/build-kernel-antminer-s9.sh` builds external drivers against the
kernel tree, installs them under `lib/modules/<release>/extra`, and passes the
symbols of one external module to the next (`consumer` calls a function that
`provider` exports). They never go into the release images.

See wiki/Antminer-S9-Kernel.md, section "Внешние модули".
