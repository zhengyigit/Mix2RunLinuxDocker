import struct, zlib, gzip, io

# 用当前已 root 的 Magisk boot 作为基底，替换 kernel 段，保留 Magisk ramdisk
BASE = 'magisk_patched_boot.img'      # 已 Magisk 修补，含 root
NEW_IMAGE = 'lxc_image_fullcfg_out/Image'  # 新编译内核（带4个config）
OUT = 'boot22_fullcfg_root.img'

base = open(BASE, 'rb').read()
ps = struct.unpack('<I', base[36:40])[0]
ks = struct.unpack('<I', base[8:12])[0]
rs = struct.unpack('<I', base[16:20])[0]
ss = struct.unpack('<I', base[24:28])[0]

def align(x, p=4096):
    return ((x + p - 1) // p) * p

# 从基底 kernel 段提取 DTB
seg = base[ps:ps+ks]
do = zlib.decompressobj(16 + zlib.MAX_WBITS)
do.decompress(seg)
consumed = len(seg) - len(do.unused_data)
dtb = seg[consumed:]
assert dtb[:4] == b'\xd0\x0d\xfe\xed', 'DTB magic mismatch'
print('基底 DTB 长度:', len(dtb))

# Magisk ramdisk 原样保留（含 root）
ro = align(ps + ks)
ramdisk = base[ro:ro+rs]
print('Magisk ramdisk:', len(ramdisk), 'magic:', ramdisk[:3].hex())

# 新内核 gzip（mtime=0, level9，与前次一致）
raw = open(NEW_IMAGE, 'rb').read()
buf = io.BytesIO()
with gzip.GzipFile(fileobj=buf, mode='wb', compresslevel=9, mtime=0) as g:
    g.write(raw)
newgz = buf.getvalue()
new_seg = newgz + dtb
new_ks = len(new_seg)
print('新 kernel 段:', new_ks, ' raw:', len(raw))

# 构造 header：前 64 字节 + cmdline 512，只改 kernel_size
hdr = bytearray(base[:ps])
struct.pack_into('<I', hdr, 8, new_ks)

new_ro = align(ps + new_ks)
kernel_padded = new_seg + b'\x00' * (new_ro - ps - new_ks)
ramdisk_padded = ramdisk + b'\x00' * (align(new_ro + rs) - (new_ro + rs))

out = bytearray()
out += hdr
out += kernel_padded
out += ramdisk_padded
if ss:
    so = align(ro + rs)
    out += base[so:so+ss]

open(OUT, 'wb').write(bytes(out))
print('输出:', OUT, '大小:', len(out))

# 验证
chk = open(OUT, 'rb').read()
chk_ks = struct.unpack('<I', chk[8:12])[0]
chk_seg = chk[ps:ps+chk_ks]
d2 = zlib.decompressobj(16+zlib.MAX_WBITS)
raw2 = d2.decompress(chk_seg)
dtb2 = chk_seg[len(chk_seg)-len(d2.unused_data):]
chk_ro = align(ps + chk_ks)
chk_rd = chk[chk_ro:chk_ro+rs]
print('--- 验证 ---')
print('kernel_size:', chk_ks, '==', new_ks, chk_ks == new_ks)
print('解压还原==新内核:', raw2 == raw)
print('DTB一致:', dtb2 == dtb)
print('Magisk ramdisk一致:', chk_rd == ramdisk)
print('header除kernel_size外一致:', bytes(chk[:8]) == base[:8] and chk[12:ps] == base[12:ps])
