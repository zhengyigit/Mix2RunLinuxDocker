import sys, os, zipfile, struct, gzip, re

ZIP = sys.argv[1] if len(sys.argv) > 1 else "lineage-24.0-4.19-20261214.zip"

# 1) locate boot.img in zip
zf = zipfile.ZipFile(ZIP)
names = zf.namelist()
print("=== zip entries (top) ===")
for n in names[:40]:
    print("  ", n)
print("total entries:", len(names))

bootname = None
for n in names:
    if n.lower() in ("boot.img", "boot", "boot.img.lz4", "boot.img.gz") or \
       n.lower().endswith("/boot.img") or "boot.img" in n.lower():
        bootname = n
        break
print("boot entry:", bootname)
if not bootname:
    print("NO BOOT IMG FOUND")
    sys.exit(1)

data = zf.read(bootname)
print("boot size:", len(data))
open("extracted_boot.img", "wb").write(data)

# 2) parse Android boot header v0-v4
magic = data[:8]
print("magic:", magic)
if magic[:7] != b"ANDROID":
    print("NOT ANDROID BOOT MAGIC")
    sys.exit(1)

# header v4 fields
# magic(8) kernel_size(4) kernel_addr(4) ramdisk_size(4) ramdisk_addr(4) second_size(4) second_addr(4)
# tags_addr(4) page_size(4) header_version(4) ...
kernel_size, = struct.unpack_from("<I", data, 8)
rdisk_size, = struct.unpack_from("<I", data, 16)
second_size, = struct.unpack_from("<I", data, 24)
page_size, = struct.unpack_from("<I", data, 36)
hdr_ver, = struct.unpack_from("<I", data, 40)
print(f"kernel_size={kernel_size} ramdisk_size={rdisk_size} second_size={second_size} page_size={page_size} hdr_ver={hdr_ver}")

# determine header offset by version
if hdr_ver >= 1:
    # v1+: os_version(4) then name etc. header size varies; kernel starts at page_size for v0-v3
    pass
kernel_off = page_size
kernel = data[kernel_off:kernel_off+kernel_size]
print("kernel extracted bytes:", len(kernel), "first bytes:", kernel[:16].hex())
open("extracted_kernel", "wb").write(kernel)

# 3) IKCONFIG: search for gzip magic in kernel, try decompress to find CONFIG_ lines
def try_ikconfig(blob):
    results = []
    for m in re.finditer(b"\x1f\x8b\x08", blob):
        start = m.start()
        try:
            d = gzip.GzipFile(fileobj=__import__("io").BytesIO(blob[start:]))
            out = d.read()
            if b"CONFIG_" in out:
                results.append((start, out))
        except Exception:
            continue
    return results

print("=== searching IKCONFIG ===")
res = try_ikconfig(kernel)
print("gzip config candidates:", len(res))
config_text = None
if res:
    # pick the largest
    off, out = max(res, key=lambda x: len(x[1]))
    print("chosen ikconfig offset:", off, "size:", len(out))
    config_text = out.decode("utf-8", "replace")
    open("extracted_config", "w").write(config_text)

if config_text:
    keys = ["CONFIG_NAMESPACES","CONFIG_PID_NS","CONFIG_IPC_NS","CONFIG_UTS_NS","CONFIG_USER_NS",
            "CONFIG_NET_NS","CONFIG_CGROUPS","CONFIG_CGROUP_DEVICE","CONFIG_CGROUP_FREEZER",
            "CONFIG_MEMCG","CONFIG_CFS_BANDWIDTH","CONFIG_CGROUP_PIDS","CONFIG_CPUSETS",
            "CONFIG_SECCOMP","CONFIG_SECCOMP_FILTER","CONFIG_OVERLAY_FS","CONFIG_VETH","CONFIG_BRIDGE",
            "CONFIG_ANDROID_PARANOID_NETWORK","CONFIG_DEVTMPFS","CONFIG_BINFMT_MISC"]
    print("=== KEY CONFIGS ===")
    for k in keys:
        found = [l for l in config_text.splitlines() if l.startswith(k+"=")]
        if found:
            print(" ", found[0])
        else:
            print(" ", k, "= (not in config)")
    vl = [l for l in config_text.splitlines() if l.startswith("# Linux/")]
    print("kernel version hint:", vl[:1])
else:
    print("NO IKCONFIG — kernel built without CONFIG_IKCONFIG; will need other method")
