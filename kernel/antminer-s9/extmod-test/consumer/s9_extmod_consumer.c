// SPDX-License-Identifier: GPL-2.0
/* CI test of EXTRA_MODULE_DIRS: uses a symbol of s9_extmod_provider. */
#include <linux/module.h>

int s9_extmod_answer(void);

static int __init s9_extmod_consumer_init(void)
{
	pr_info("s9_extmod_consumer: answer %d\n", s9_extmod_answer());
	return 0;
}

static void __exit s9_extmod_consumer_exit(void)
{
}

module_init(s9_extmod_consumer_init);
module_exit(s9_extmod_consumer_exit);

MODULE_DESCRIPTION("Antminer S9 external module build test (consumer)");
MODULE_LICENSE("GPL");
