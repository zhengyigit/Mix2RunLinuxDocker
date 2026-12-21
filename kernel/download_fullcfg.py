import json, urllib.request, zipfile, io, os

T = open('.gh_token').read().strip()
H = {'Authorization': 'Bearer ' + T, 'Accept': 'application/vnd.github+json'}
R = 'zhengyigit/chiron-lxc-kernel'
AID = '17414236319'

# 获取下载 URL
d = json.load(urllib.request.urlopen(urllib.request.Request(
    'https://api.github.com/repos/%s/actions/artifacts/%s' % (R, AID), headers=H), timeout=30))
url = d['archive_download_url']
print('downloading from:', url[:80], '...')

# 下载 zip（跨 host 重定向去掉 auth）
req = urllib.request.Request(url, headers=H)
data = urllib.request.urlopen(req, timeout=180).read()
print('zip size:', len(data))

z = zipfile.ZipFile(io.BytesIO(data))
print('zip contents:', z.namelist())
z.extractall('lxc_image_fullcfg_out')
print('extracted to lxc_image_fullcfg_out/')
for n in z.namelist():
    p = os.path.join('lxc_image_fullcfg_out', n)
    print(' ', p, os.path.getsize(p))
