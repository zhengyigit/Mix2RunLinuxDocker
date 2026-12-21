#!/system/bin/sh
# 主机密码 = 唯一密码源（chroot 的 /etc/shadow 中 root 密码）
# SSH 没有独立密码：sshd 用系统 shadow 认证，自动同步主机密码；修改密码即改主机密码
# 明文镜像 ssh-password 仅用于 App 弹框显示"当前密码"（shadow 是哈希，无法反推）
# 用法：
#   ssh-passwd.sh init        首次部署设置默认主机密码
#   ssh-passwd.sh get         输出当前主机密码明文（供 App 弹框显示）
#   ssh-passwd.sh set <pwd>   修改主机密码（chpasswd 改 shadow + 更新明文镜像）
PWF=/data/local/tmp/trierarch-deploy/ssh-password
DEFAULT=123456
R=/data/local/linux/debian
E="/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root"

# 取当前密码明文（供 start-linux / 98-linux-services / App 弹框获取）
ssh_get_pass() {
  if [ -f "$PWF" ]; then
    P=$(cat "$PWF" 2>/dev/null | tr -d '\r\n')
    [ -n "$P" ] && echo "$P" || echo "$DEFAULT"
  else
    echo "$DEFAULT"
  fi
}

# 写密码：写明文镜像 + chpasswd 改主机 root 密码（$1=新密码）
# 通过 stdin 传给 chpasswd，避免密码中的特殊字符被 shell 解释
ssh_set_pass() {
  NEW="$1"
  [ -z "$NEW" ] && return 1
  mkdir -p "$(dirname "$PWF")"
  printf '%s\n' "$NEW" > "$PWF"
  chmod 600 "$PWF"
  printf 'root:%s\n' "$NEW" | chroot "$R" $E chpasswd >/dev/null 2>&1
  return $?
}

case "$1" in
  init) ssh_set_pass "$DEFAULT" ;;
  get)  ssh_get_pass ;;
  set)  ssh_set_pass "$2" ;;
esac
