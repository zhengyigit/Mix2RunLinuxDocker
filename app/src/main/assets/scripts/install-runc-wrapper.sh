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

# --no-pivot（4.4 pivot_root 问题）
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
        # ipc 始终移除；network 仅当开关文件存在时移除（默认保留，供 bridge 使用）
        DROP = {'ipc'}
        if os.path.exists('/root/runc-drop-netns'):
            DROP.add('network')
        new_ns = [n for n in ns if n.get('type') not in DROP]
        if len(new_ns) != len(ns):
            removed = [n.get('type') for n in ns if n.get('type') in DROP]
            linux['namespaces'] = new_ns
            changed = True
            log('removed namespaces: ' + ','.join(removed))
        else:
            log('kept namespaces: ' + ','.join(n.get('type','?') for n in ns))
        # 仅当 network 被移除时才清空 network 配置（宿主继承模式需要）
        if 'network' in data and 'network' in DROP:
            data['network'] = {}
            changed = True
            log('cleared network config')
        # net.* sysctl：bridge 模式下保留容器自己的 net sysctl（如 ip_unprivileged_port_start）
        # 但要移除内核不支持的项，避免 setns 失败
        sysctls = linux.get('sysctl', {})
        for k in ['net.ipv4.ip_unprivileged_port_start']:
            if k in sysctls:
                pass
        if 'network' in DROP:
            net_sysctls = [k for k in sysctls if k.startswith('net.')]
            for k in net_sysctls:
                del sysctls[k]
            if net_sysctls:
                linux['sysctl'] = sysctls
                changed = True
                log('cleared net sysctls')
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
