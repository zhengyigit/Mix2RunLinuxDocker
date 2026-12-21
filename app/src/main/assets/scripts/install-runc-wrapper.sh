#!/usr/bin/python3
import json, os, sys
args = sys.argv[1:]
LOG = '/root/runc-wrapper.log'
def log(msg):
    try:
        with open(LOG, 'a') as f:
            f.write(str(msg) + '\n')
    except Exception:
        pass

# 1) 给 create 命令注入 --no-pivot
if 'create' in args and '--no-pivot' not in args:
    idx = args.index('create')
    args.insert(idx + 1, '--no-pivot')
    log('injected --no-pivot')

bundle = None
for i, a in enumerate(args):
    if a == '--bundle' and i + 1 < len(args):
        bundle = args[i + 1]
    elif a.startswith('--bundle='):
        bundle = a.split('=', 1)[1]

if bundle and os.path.isfile(os.path.join(bundle, 'config.json')):
    cfg = os.path.join(bundle, 'config.json')
    try:
        with open(cfg) as f:
            data = json.load(f)
        changed = False
        linux = data.get('linux', {})
        ns = linux.get('namespaces', [])
        # 移除 ipc(内核BUG) 和 network(copy_net_ns 卡死) —— 容器继承宿主网络
        DROP = {'ipc', 'network'}
        new_ns = [n for n in ns if n.get('type') not in DROP]
        if len(new_ns) != len(ns):
            removed = [n.get('type') for n in ns if n.get('type') in DROP]
            linux['namespaces'] = new_ns
            changed = True
            log('removed namespaces: ' + ','.join(removed))
        # 如果 config 有 network 相关字段,清空(避免 runc 尝试配置 netns)
        if 'network' in data:
            data['network'] = {}
            changed = True
            log('cleared network config')
        # host 网络下不允许设置 net.* sysctl,全部清除
        sysctls = linux.get('sysctl', {})
        net_sysctls = [k for k in sysctls if k.startswith('net.')]
        for k in net_sysctls:
            del sysctls[k]
        if net_sysctls:
            linux['sysctl'] = sysctls
            changed = True
            log('cleared net sysctls: ' + ','.join(net_sysctls))
        for m in data.get('mounts', []):
            if m.get('destination') == '/dev/mqueue' or m.get('type') == 'mqueue':
                m['type'] = 'tmpfs'
                m['source'] = 'tmpfs'
                m['options'] = ['nosuid','noexec','nodev']
                changed = True
        data['linux'] = linux
        if changed:
            with open(cfg, 'w') as f:
                json.dump(data, f)
            log('config WRITTEN')
    except Exception as e:
        log('ERR ' + repr(e))

os.execv('/usr/sbin/runc.real', ['/usr/sbin/runc.real'] + args)
