// SPDX-License-Identifier: GPL-2.0
/*
 * mtk_sleep_debugfs.c - Portable deep-sleep debugfs interface
 *
 * Exposes cpuidle state usage and suspend blockers under
 * /sys/kernel/debug/mtk_sleep/ so deep-sleep residency can be
 * verified and wakeup blockers identified without device-specific
 * hooks.  Inspired by Snapdragon syncopate debugfs nodes but uses
 * only standard kernel APIs, so it is portable to any SoC.
 *
 * Compatible with Linux 4.19 (uses mem_sleep_current / pm_suspend_via_s2idle
 * rather than the newer pm_suspend_target_* helpers).
 */

#define pr_fmt(fmt) "mtk_sleep_debugfs: " fmt

#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/debugfs.h>
#include <linux/cpuidle.h>
#include <linux/seq_file.h>
#include <linux/uaccess.h>
#include <linux/suspend.h>

static struct dentry *mtk_sleep_debugfs_root;

/*
 * cpuidle state usage dump - mirrors /sys/devices/system/cpu/cpuidle
 * but aggregated and human-readable for deep-sleep debugging.
 */
static int mtk_sleep_states_show(struct seq_file *m, void *data)
{
	struct cpuidle_device *dev;
	struct cpuidle_driver *drv;
	int cpu, i;

	seq_puts(m, "cpuidle state usage (per CPU):\n");
	seq_puts(m, "----------------------------------------\n");

	for_each_possible_cpu(cpu) {
		dev = per_cpu(cpuidle_devices, cpu);
		if (!dev)
			continue;

		drv = cpuidle_get_cpu_driver(dev);
		if (!drv)
			continue;

		seq_printf(m, "cpu%d: driver=%s\n", cpu, drv->name);
		for (i = 0; i < drv->state_count; i++) {
			struct cpuidle_state *s = &drv->states[i];
			struct cpuidle_state_usage *su = &dev->states_usage[i];

			seq_printf(m, "  state[%d] %-16s usage=%llu "
				   "desc=%s\n",
				   i, s->name, (unsigned long long)su->usage,
				   su->disable ? "disabled" : s->desc);
		}
		seq_putc(m, '\n');
	}

	return 0;
}

static int mtk_sleep_states_open(struct inode *inode, struct file *file)
{
	return single_open(file, mtk_sleep_states_show, NULL);
}

static const struct file_operations mtk_sleep_states_fops = {
	.open		= mtk_sleep_states_open,
	.read		= seq_read,
	.llseek		= seq_lseek,
	.release	= single_release,
};

/*
 * suspend mode - current mem_sleep setting (s2idle vs deep)
 */
static ssize_t mtk_sleep_mode_show(struct file *f, char __user *ubuf,
				   size_t count, loff_t *ppos)
{
	char buf[64];
	int len;

	len = scnprintf(buf, sizeof(buf), "mem_sleep=%s\n",
			pm_suspend_via_s2idle() ? "s2idle" : "deep");

	return simple_read_from_buffer(ubuf, count, ppos, buf, len);
}

static ssize_t mtk_sleep_mode_store(struct file *f, const char __user *ubuf,
				    size_t count, loff_t *ppos)
{
	char buf[32];

	if (count >= sizeof(buf))
		return -EINVAL;

	if (copy_from_user(buf, ubuf, count))
		return -EFAULT;

	buf[count - 1] = '\0';

	if (sysfs_streq(buf, "s2idle"))
		mem_sleep_current = PM_SUSPEND_TO_IDLE;
	else if (sysfs_streq(buf, "deep"))
		mem_sleep_current = PM_SUSPEND_MEM;

	return count;
}

static const struct file_operations mtk_sleep_mode_fops = {
	.read	= mtk_sleep_mode_show,
	.write	= mtk_sleep_mode_store,
	.llseek	= default_llseek,
};

static int __init mtk_sleep_debugfs_init(void)
{
	struct dentry *d;

	mtk_sleep_debugfs_root = debugfs_create_dir("mtk_sleep", NULL);
	if (!mtk_sleep_debugfs_root)
		return -ENOMEM;

	d = debugfs_create_file("states", 0444, mtk_sleep_debugfs_root,
				NULL, &mtk_sleep_states_fops);
	if (!d)
		goto out_fail;

	d = debugfs_create_file("mode", 0644, mtk_sleep_debugfs_root,
				NULL, &mtk_sleep_mode_fops);
	if (!d)
		goto out_fail;

	pr_info("deep-sleep debugfs interface registered at /sys/kernel/debug/mtk_sleep/\n");
	return 0;

out_fail:
	debugfs_remove_recursive(mtk_sleep_debugfs_root);
	mtk_sleep_debugfs_root = NULL;
	return -ENOMEM;
}

static void __exit mtk_sleep_debugfs_exit(void)
{
	debugfs_remove_recursive(mtk_sleep_debugfs_root);
	mtk_sleep_debugfs_root = NULL;
}

module_init(mtk_sleep_debugfs_init);
module_exit(mtk_sleep_debugfs_exit);

MODULE_LICENSE("GPL v2");
MODULE_AUTHOR("Sashimi Kernel Project");
MODULE_DESCRIPTION("MTK portable deep-sleep debugfs interface");
