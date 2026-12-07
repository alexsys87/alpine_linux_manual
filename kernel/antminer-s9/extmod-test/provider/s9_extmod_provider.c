// SPDX-License-Identifier: GPL-2.0
/* CI test of EXTRA_MODULE_DIRS: exports a symbol for s9_extmod_consumer. */
#include <linux/module.h>

int s9_extmod_answer(void)
{
	return 42;
}
EXPORT_SYMBOL_GPL(s9_extmod_answer);

MODULE_DESCRIPTION("Antminer S9 external module build test (provider)");
MODULE_LICENSE("GPL");
