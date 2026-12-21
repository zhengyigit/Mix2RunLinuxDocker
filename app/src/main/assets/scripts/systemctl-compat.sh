#!/bin/sh
# systemctl 兼容层 —— 给 ServerBox 的"服务"插件用
# 实际服务由 Android 侧 /data/adb/service.d/98-linux-services.sh 启动
# 本脚本只做状态呈现 + 受限的 start/stop/restart
# 放置路径: /usr/local/bin/systemctl  (PATH 优先于 /usr/bin/systemctl)

PROG=$(basename "$0")
USER_SCOPE=0

# 过滤 ServerBox 的查询选项；--user 保留为标记，用于区分 system / user scope
# 我们的服务全部由 service.d 在 system scope 启动，没有用户级服务
ARGS=""
for a in "$@"; do
  case "$a" in
    --user) USER_SCOPE=1 ;;
    --*) continue ;;
    *) ARGS="$ARGS $a" ;;
  esac
done
set -- $ARGS

ACTION="$1"
shift 2>/dev/null

# 单元名（去掉 -- 前缀残留）
UNIT="$1"
[ "$UNIT" = "--" ] && UNIT="$2"
UNIT=$(printf '%s' "$UNIT" | tr -d "'" )

# 把 unit.full_name 映射成服务定义
# name|描述|可执行文件匹配|init脚本
lookup() {
  case "$1" in
    docker.service|docker)        printf 'docker|Docker daemon|dockerd|docker' ;;
    containerd.service|containerd) printf 'containerd|containerd runtime|containerd|' ;;
    ssh.service|sshd.service|ssh|sshd) printf 'ssh|OpenSSH server daemon|sshd|ssh' ;;
    *) return 1 ;;
  esac
}

is_active() {
  exe="$1"
  pgrep -x "$exe" >/dev/null 2>&1
}

state_fields() {
  # $1=name $2=exe $3=desc -> "name.service loaded active running desc"
  name="$1"; exe="$2"; desc="$3"
  if is_active "$exe"; then
    printf '%s.service loaded active running %s\n' "$name" "$desc"
  else
    printf '%s.service loaded inactive dead %s\n' "$name" "$desc"
  fi
}

emit_list_units() {
  for u in docker.service containerd.service ssh.service; do
    lookup "$u" >/dev/null 2>&1 || continue
    IFS='|' read -r name desc exe init <<EOF
$(lookup "$u")
EOF
    state_fields "$name" "$exe" "$desc"
  done
}

emit_unit_files() {
  printf 'docker.service enabled\n'
  printf 'containerd.service enabled\n'
  printf 'ssh.service enabled\n'
}

emit_show() {
  # 参数形如 '*.service' '*.socket' ... 或具体单元；逐个输出属性块
  targets="$*"
  [ -z "$targets" ] && targets="'*.service'"
  case "$targets" in
    *'*'*)
      emit_show_unit docker.service
      emit_show_unit containerd.service
      emit_show_unit ssh.service
      ;;
    *)
      for t in $targets; do
        t=$(printf '%s' "$t" | tr -d "'")
        emit_show_unit "$t"
      done
      ;;
  esac
}

emit_show_unit() {
  lookup "$1" >/dev/null 2>&1 || return 0
  IFS='|' read -r name desc exe init <<EOF
$(lookup "$1")
EOF
  if is_active "$exe"; then
    active=active; sub=running; result=success; mainstatus=0
  else
    active=inactive; sub=dead; result=success; mainstatus=0
  fi
  printf 'Id=%s.service\n' "$name"
  printf 'ActiveState=%s\n' "$active"
  printf 'UnitFileState=enabled\n'
  printf 'SubState=%s\n' "$sub"
  printf 'Result=%s\n' "$result"
  printf 'ExecMainStatus=%s\n' "$mainstatus"
  printf 'MemoryCurrent=[not set]\n'
  printf 'ActiveEnterTimestamp=\n'
  printf 'ActiveExitTimestamp=\n'
  printf 'InactiveEnterTimestamp=\n'
  printf 'InactiveExitTimestamp=\n'
  printf 'NextElapseUSecRealtime=\n'
  printf '\n'
}

do_action() {
  op="$1"; unit="$2"
  lookup "$unit" >/dev/null 2>&1 || { echo "Unknown unit: $unit" >&2; return 1; }
  IFS='|' read -r name desc exe init <<EOF
$(lookup "$unit")
EOF
  case "$op" in
    start)
      if is_active "$exe"; then return 0; fi
      case "$name" in
        docker) /system/bin/sh /data/local/tmp/start-docker.sh >/dev/null 2>&1 ;;
        containerd) /system/bin/sh /data/local/tmp/start-docker.sh >/dev/null 2>&1 ;;
        ssh)
          mkdir -p /run/sshd; chmod 755 /run/sshd
          /usr/sbin/sshd -D -e -p 2222 >/var/log/sshd.log 2>&1 &
          ;;
      esac
      ;;
    stop)
      case "$name" in
        docker) pkill -f '/usr/sbin/dockerd' ;;
        containerd) pkill -f '/usr/bin/containerd' ;;
        ssh) pkill -x sshd ;;
      esac
      ;;
    restart)
      $0 stop "$unit" >/dev/null 2>&1
      sleep 1
      $0 start "$unit" >/dev/null 2>&1
      ;;
    status)
      if is_active "$exe"; then
        printf '%s.service - %s\n   Active: active (running)\n' "$name" "$desc"
      else
        printf '%s.service - %s\n   Active: inactive (dead)\n' "$name" "$desc"
      fi
      ;;
    cat|show-unit)
      printf '# %s.service (managed by service.d, not systemd)\n' "$name"
      printf '[Unit]\nDescription=%s\n\n[Service]\nExecStart=/usr/sbin/%s\n' "$desc" "$exe"
      ;;
    enable|disable)
      # 开机自启由 service.d 控制，这里只回报成功
      case "$name" in
        docker|containerd) grep -q 'start-docker.sh' /data/adb/service.d/98-linux-services.sh 2>/dev/null || echo "note: autostart via service.d" >&2 ;;
        ssh) : ;;
      esac
      ;;
    *) echo "Unsupported action: $op" >&2; return 1 ;;
  esac
  return 0
}

# user scope 下没有任何用户级服务：返回空成功，避免与 system scope 重复显示
if [ "$USER_SCOPE" = 1 ]; then
  case "$ACTION" in
    list-units|list-unit-files|show|status|cat|is-active|is-enabled|start|stop|restart|reload|try-restart|enable|disable) exit 0 ;;
  esac
fi

case "$ACTION" in
  list-units)    emit_list_units ;;
  list-unit-files) emit_unit_files ;;
  show)          emit_show $* ;;
  status)        do_action status "$UNIT" ;;
  start)         do_action start "$UNIT" ;;
  stop)          do_action stop "$UNIT" ;;
  restart|reload|try-restart) do_action restart "$UNIT" ;;
  enable)        do_action enable "$UNIT" ;;
  disable)       do_action disable "$UNIT" ;;
  cat)           do_action cat "$UNIT" ;;
  is-active)     lookup "$UNIT" >/dev/null 2>&1 && IFS='|' read -r n d e i <<EOF
$(lookup "$UNIT")
EOF
                 if is_active "$e"; then echo active; else echo inactive; fi ;;
  is-enabled)    echo enabled ;;
  daemon-reload) : ;;
  --version)     echo "systemctl compat 1.0 (service.d shim)" ;;
  *)             echo "unsupported: $ACTION" >&2; exit 1 ;;
esac
