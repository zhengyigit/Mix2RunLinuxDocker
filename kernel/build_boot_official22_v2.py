import struct, zlib, gzip, io

ORIG = 'official22_boot/boot.img'
NEW_IMAGE = 'lxc_image_v4_out/Image'
OUT = 'boot22_official_lxc.img'

orig = open(ORIG, 'rb').read()
ks = struct.unpack('<I', orig[8:12])[0]
ka = struct.unpack('<I', orig[12:16])[0]
rs = struct.unpack('<I', orig[16:20])[0]
ra = struct.unpack('<I', orig[20:24])[0]
ss = struct.unpack('<I', orig[24:28])[0]
sa = struct.unpack('<I', orig[28:32])[0]
tags = struct.unpack('<I', orig[32:36])[0]
ps = struct.unpack('<I', orig[36:40])[0]

def align(x, p=4096):
    return ((x + p - 1) // p) * p

ko = ps
ro = align(ko + ks)
so = align(ro + rs)

# 提取原 kernel 段里的 DTB
seg = orig[ko:ko+ks]
do = zlib.decompressobj(16 + zlib.MAX_WBITS)
do.decompress(seg)
consumed = len(seg) - len(do.unused_data)
dtb = seg[consumed:]
assert dtb[:4] == b'\xd0\x0d\xfe\xed'
print('DTB 长度:', len(dtb))

# ramdisk / second 原样保留
ramdisk = orig[ro:ro+rs]
second = orig[so:so+ss] if ss else b''
print('ramdisk:', len(ramdisk), ' second:', len(second))

# 新内核 gzip
raw = open(NEW_IMAGE, 'rb').read()
buf = io.BytesIO()
with gzip.GzipFile(fileobj=buf, mode='wb', compresslevel=9, mtime=0) as g:
    g.write(raw)
newgz = buf.getvalue()
new_seg = newgz + dtb
new_ks = len(new_seg)
print('新 kernel 段:', new_ks, ' (原', ks, ')')

# 构造新 boot.img
# header: 前 64 字节 + cmdline(512) 原样, 只改 kernel_size
hdr = bytearray(orig[:ps])
struct.pack_into('<I', hdr, 8, new_ks)  # 更新 kernel_size

# kernel 段补零到页对齐
new_ko = ps
new_ro = align(new_ko + new_ks)
kernel_padded = new_seg + b'\x00' * (new_ro - new_ko - new_ks)
ramdisk_padded = ramdisk + b'\x00' * (align(new_ro + rs) - (new_ro + rs))

out = bytearray()
out += hdr                    # 0 .. ps
out += kernel_padded          # kernel 段
out += ramdisk_padded         # ramdisk 段
if second:
    out += second

open(OUT, 'wb').write(bytes(out))
print('输出:', OUT, ' 大小:', len(out))

# 验证
chk = open(OUT, 'rb').read()
chk_ks = struct.unpack('<I', chk[8:12])[0]
chk_seg = chk[ps:ps+chk_ks]
do2 = zlib.decompressobj(16 + zlib.MAX_WBITS)
raw2 = do2.decompress(chk_seg)
c2 = len(chk_seg) - len(do2.unused_data)
dtb2 = chk_seg[c2:]
chk_ro = align(ps + chk_ks)
chk_rd = chk[chk_ro:chk_ro+rs]
print('--- 验证 ---')
print('kernel_size 字段:', chk_ks, '==', new_ks, chk_ks == new_ks)
print('解压还原 == 新内核:', raw2 == raw)
print('DTB 一致:', dtb2 == dtb)
print('ramdisk 一致:', chk_rd == ramdisk)
print('header 除kernel_size外一致:', bytes(chk[:8]) == orig[:8] and chk[12:ps] == orig[12:ps])
