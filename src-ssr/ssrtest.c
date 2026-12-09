/* Test aid (26 Nov): ask for a WCNSS (Wi-Fi/Bluetooth) subsystem restart once, at load. Used to check
 * that restart_level=RELATED recovers Wi-Fi without rebooting the phone. Not part of the normal system. */
#include <linux/module.h>
#include <linux/kernel.h>
extern int subsystem_restart(const char *name);
static int __init ssrtest_init(void)
{
	pr_info("ssrtest: requesting wcnss restart\n");
	pr_info("ssrtest: subsystem_restart returned %d\n", subsystem_restart("wcnss"));
	return -EAGAIN;   /* do not stay loaded */
}
module_init(ssrtest_init);
MODULE_LICENSE("GPL");
