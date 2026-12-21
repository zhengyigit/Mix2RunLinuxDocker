#!/system/bin/sh
# Portainer CE 开机自启 + 配置持久化
# /data 用 tmpfs 规避 4.4 内核 + vfs + bind mount 的 ENOKEY 问题；
# 备份在 chroot 内 /root/portainer-backup（data 分区，持久化），开机恢复，手动 save 保存。
R=/data/local/linux/debian
P="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
DATA_DIR="/var/lib/portainer-data"
BAK="/root/portainer-backup"
LOG=/data/local/tmp/portainer.log
echo "=== portainer $(date) ===" > "$LOG"

# 用法：sh 98b-portainer.sh [save]
if [ "$1" = "save" ]; then
  nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
  mkdir -p $BAK
  cp -a $DATA_DIR/. $BAK/ 2>/dev/null && echo 'portainer config saved' || echo 'save failed'
  "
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
mkdir -p $DATA_DIR
if ! mount | grep -q '$DATA_DIR.*tmpfs'; then
  mount -t tmpfs tmpfs $DATA_DIR 2>/dev/null
fi
if [ -f $BAK/portainer.db ]; then
  cp -a $BAK/. $DATA_DIR/ 2>/dev/null
  chmod 600 $DATA_DIR/portainer.db 2>/dev/null
  echo 'config restored'
fi
" >> "$LOG" 2>&1

# 3) 启动容器（不存在才创建，已存在则 start）
nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
if docker ps -a --format '{{.Names}}' | grep -q '^portainer$'; then
  docker start portainer >/dev/null 2>&1
  echo 'portainer started(existing)'
else
  docker run -d --name portainer --restart=always \\
    --network host \\
    -e TZ=Asia/Shanghai -e DOCKER_HOST=unix:///docker.sock \\
    -v /var/run/docker.sock:/docker.sock \\
    -v $DATA_DIR:/data \\
    portainer/portainer-ce:latest 2>&1
fi
" >> "$LOG" 2>&1

sleep 5
chroot "$R" /bin/sh -c "export PATH=$P; docker ps --format '{{.Names}} {{.Status}}' | grep portainer" >> "$LOG" 2>&1
echo "=== done $(date) ===" >> "$LOG"
