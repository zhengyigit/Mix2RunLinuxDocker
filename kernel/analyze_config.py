#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
从 boot.img 解压出的 arm64 Image 中, 通过 kallsyms 符号名反推内核 config.
Android boot.img 的 kernel 是 Image.gz, 解压后是裸 Image,
里面内嵌 kallsyms 符号表(符号名是明文 null-terminated 字符串).

判定依据:
  CONFIG_PID_NS=y      -> pid_ns_operations, create_pid_namespace, ...
  CONFIG_USER_NS=y     -> user_ns_operations, create_user_ns, ...
  CONFIG_IPC_NS=y      -> ipc_ns_operations, create_ipc_ns, ...
  CONFIG_MNT_NS=y      -> mnt_ns_operations, copy_mnt_ns, ...
  CONFIG_NET_NS=y      -> net_ns_operations, copy_net_ns, ...
  CONFIG_UTS_NS=y      -> uts_ns_operations, copy_utsname, ...
  CONFIG_NAMESPACES=y  -> sys_unshare, sys_setns, copy_namespaces, ...
  CONFIG_CGROUPS=y     -> cgroup_subsys, cgroup_init, ...
  CONFIG_MEMCG=y       -> mem_cgroup_*, memcg_*, ...
  CONFIG_CGROUP_DEVICE -> devcgroup_*, devices_cgroup_subsys
  CONFIG_CGROUP_FREEZER-> freezer_cgroup_subsys, cgroup_freezer_*
  CONFIG_VETH=m/y      -> veth_*
  CONFIG_BRIDGE=m/y    -> br_*, bridge_*
  CONFIG_ANDROID_PARANOID_NETWORK -> "android.paranoid" / AID_NET_*
"""
import re
import sys
import gzip
import zlib
import struct
import os

BASE = os.path.dirname(os.path.abspath(__file__))
KERNEL = os.path.join(BASE, "kernel_decompressed")
BOOT = os.path.join(BASE, "extracted_boot.img")


def extract_strings(blob, minlen=4):
    return re.findall(rb"[ -~]{%d,}" % minlen, blob)


def main():
    data = open(KERNEL, "rb").read()
    print("kernel image size:", len(data))
    strs = extract_strings(data)
    print("total printable strings:", len(strs))
    # 转成 set 加速精确匹配
    S = set(strs)
    text = b"\n".join(strs)

    groups = {
        "NAMESPACES (总开关)": [
            "sys_unshare", "sys_setns", "copy_namespaces", "switch_task_namespaces",
            "ns_alloc_inum", "ns_free_inum", "nsproxy",
        ],
        "PID_NS": [
            "pid_ns_operations", "create_pid_namespace", "copy_pid_ns",
            "proc_pid_ns_init", "put_pid_ns", "get_pid_ns", "task_active_pid_ns",
            "activate_pid_ns", "pid_ns_for_children",
        ],
        "USER_NS": [
            "user_ns_operations", "create_user_ns", "copy_user_ns",
            "put_user_ns", "get_user_ns", "current_user_ns", "userns",
        ],
        "IPC_NS": [
            "ipc_ns_operations", "create_ipc_ns", "copy_ipcs",
            "put_ipc_ns", "get_ipc_ns", "ipc_namespace",
        ],
        "MNT_NS": [
            "mnt_ns_operations", "copy_mnt_ns", "create_mnt_ns",
            "put_mnt_ns", "get_mnt_ns", "clone_mnt",
        ],
        "NET_NS": [
            "net_ns_operations", "copy_net_ns", "create_net_ns",
            "put_net", "get_net", "net_namespace",
        ],
        "UTS_NS": [
            "uts_ns_operations", "copy_utsname", "uts_namespace",
        ],
        "CGROUPS (总开关)": [
            "cgroup_subsys", "cgroup_init", "cgroup_mount", "cgroupfs_root",
            "cgroup_add_css_set", "cgroup_path", "cgroup_procs_show",
        ],
        "MEMCG": [
            "mem_cgroup_from_task", "mem_cgroup_charge", "mem_cgroup_uncharge",
            "try_charge", "memcg", "memory_cgroup_subsys", "mem_cgroup_subsys",
        ],
        "CGROUP_DEVICE": [
            "devcgroup", "devices_cgroup_subsys", "device_cgroup",
        ],
        "CGROUP_FREEZER": [
            "freezer_cgroup_subsys", "cgroup_freezer", "freeze_task",
            "cgroup_freezing",
        ],
        "VETH": [
            "veth_setup", "veth_dev_ops", "veth_xmit", "veth_newlink",
        ],
        "BRIDGE": [
            "br_netif", "br_device_event", "br_stp", "br_ioctl", "br_fdb",
        ],
        "OVERLAYFS": [
            "ovl_mount", "ovl_super", "ovl_inode", "overlayfs",
        ],
        "ANDROID_PARANOID_NETWORK": [
            "AID_NET_BT_ADMIN", "AID_NET_RAW", "android_paranoid",
        ],
    }

    results = {}
    for gname, syms in groups.items():
        found = []
        for s in syms:
            b = s.encode()
            # 精确符号匹配, 或子串(部分符号带 .constprop.0 后缀)
            if b in S or b in text:
                found.append(s)
        results[gname] = found

    print("\n" + "=" * 68)
    print("内核 namespace / cgroup 能力符号探测结果")
    print("=" * 68)
    for gname, found in results.items():
        flag = "YES" if found else "NO "
        print("[%s] %-26s -> %s" % (flag, gname, ", ".join(found) if found else "-"))

    # ---------- 提取 ramdisk 找 config.gz ----------
    print("\n" + "=" * 68)
    print("检查 ramdisk 是否包含内核 config")
    print("=" * 68)
    boot = open(BOOT, "rb").read()
    kernel_size, = struct.unpack_from("<I", boot, 8)
    rdisk_size, = struct.unpack_from("<I", boot, 16)
    page_size, = struct.unpack_from("<I", boot, 36)
    hdr_ver, = struct.unpack_from("<I", boot, 40)
    koff = page_size
    roff = (koff + kernel_size + page_size - 1) // page_size * page_size
    rdisk = boot[roff:roff + rdisk_size]
    print("ramdisk size:", rdisk_size, "offset:", roff)
    # ramdisk 常见 gzip / cpio
    rdstr = b"\n".join(extract_strings(rdisk))
    for kw in [b"config.gz", b"kernel/configs", b"defconfig", b"proc/config"]:
        print("  ramdisk contains %-16s : %s" % (kw.decode(), b"YES" if kw in rdstr else "NO"))
    # 尝试解压 ramdisk
    try:
        d = zlib.decompressobj(16 + zlib.MAX_WBITS)
        rdout = d.decompress(rdisk)
        print("ramdisk decompressed:", len(rdout))
        for kw in [b"config.gz", b"defconfig", b"proc/config"]:
            print("  decompressed ramdisk contains %-16s : %s" % (
                kw.decode(), b"YES" if kw in rdout else "NO"))
    except Exception as e:
        print("ramdisk decompress failed:", e)


if __name__ == "__main__":
    main()
