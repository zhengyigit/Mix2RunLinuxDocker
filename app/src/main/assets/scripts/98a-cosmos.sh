#!/system/bin/sh
# Cosmos Cloud 开机自启（在 98-linux-services.sh 启动 dockerd 之后运行）
# /config 用 tmpfs 规避 4.4 内核 + vfs + bind mount 的 ENOKEY 问题；
# 配置备份在 /data/local/linux/cosmos-backup/config.json，开机恢复，手动 save 保存。
R=/data/local/linux/debian
P="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
CFG_DST="$R/var/lib/cosmos"
# 备份放在 chroot 内的 /root/cosmos-backup（即宿主 $R/root/cosmos-backup，data 分区，持久化）
CFG_BAK="/root/cosmos-backup/config.json"
LOG=/data/local/tmp/cosmos.log
echo "=== cosmos $(date) ===" > "$LOG"

# 用法：sh 98a-cosmos.sh [save]
if [ "$1" = "save" ]; then
  nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
  mkdir -p /root/cosmos-backup
  cp /var/lib/cosmos/cosmos.config.json $CFG_BAK 2>/dev/null && chmod 600 $CFG_BAK
  echo 'config saved' "
  exit 0
fi

# 1) 等 docker socket 就绪（dockerd 由 98-linux-services.sh 启动）
i=0
while [ $i -lt 90 ]; do
  nsenter -t 1 -m -- chroot "$R" /bin/sh -c 'test -S /var/run/docker.sock' 2>/dev/null && break
  sleep 1; i=$((i+1))
done

# 2) 挂 tmpfs + 恢复配置（chroot 内路径）
nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
if ! mount | grep -q '/var/lib/cosmos.*tmpfs'; then
  mount -t tmpfs tmpfs /var/lib/cosmos 2>/dev/null
fi
mkdir -p /var/lib/cosmos
if [ -s $CFG_BAK ]; then
  cp $CFG_BAK /var/lib/cosmos/cosmos.config.json 2>/dev/null
  chmod 600 /var/lib/cosmos/cosmos.config.json 2>/dev/null
fi
" >> "$LOG" 2>&1

# 3) 启动容器（不存在才创建，已存在则 start）
nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
if docker ps -a --format '{{.Names}}' | grep -q '^cosmos-server$'; then
  docker start cosmos-server >/dev/null 2>&1
  echo 'cosmos started(existing)' 
else
  docker run -d --name cosmos-server -h cosmos-server --restart=always \\
    --network host \\
    -e COSMOS_SERVER_COUNTRY=CN -e TZ=Asia/Shanghai \\
    -e COSMOS_HTTP_PORT=8080 -e COSMOS_HTTPS_PORT=18443 \\
    -v /var/run/docker.sock:/var/run/docker.sock \\
    -v /var/lib/cosmos:/config \\
    azukaar/cosmos-server:latest-arm64 2>&1
fi
" >> "$LOG" 2>&1

sleep 8
chroot "$R" /bin/sh -c "export PATH=$P; docker ps --format '{{.Names}} {{.Status}}'" >> "$LOG" 2>&1
echo "=== done $(date) ===" >> "$LOG"
