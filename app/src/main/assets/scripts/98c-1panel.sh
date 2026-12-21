#!/system/bin/sh
# 1Panel v2 开机自启 + 配置持久化
# /opt/1panel 用 tmpfs 规避 4.4 内核 + vfs + bind mount 的 ENOKEY 问题；
# 备份在 chroot 内 /root/1panel-backup（data 分区，持久化），开机恢复，手动 save 保存。
R=/data/local/linux/debian
P="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
DATA_DIR="/opt/1panel"
BAK="/root/1panel-backup"
LOG=/data/local/tmp/1panel.log
echo "=== 1panel $(date) ===" > "$LOG"

# 用法：sh 98c-1panel.sh [save]
if [ "$1" = "save" ]; then
  nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
  mkdir -p $BAK
  cp -a $DATA_DIR/. $BAK/ 2>/dev/null && echo '1panel config saved' || echo 'save failed'
  "
  exit 0
fi

# 0) 二进制不存在则在线下载安装（走资源站，不内置进 APK）
if ! nsenter -t 1 -m -- chroot "$R" /bin/sh -c 'test -x /usr/local/bin/1panel-core' 2>/dev/null; then
  echo "downloading 1Panel..." >> "$LOG"
  nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
  VER=v2.6.1
  URL=https://resource.fit2cloud.com/1panel/package/v2/stable/\$VER/release/1panel-\$VER-linux-arm64.tar.gz
  curl -sfL \"\$URL\" -o /tmp/1panel-pkg.tar.gz || exit 1
  mkdir -p /tmp/1p-extract /usr/local/bin/lang
  tar -xzf /tmp/1panel-pkg.tar.gz -C /tmp/1p-extract
  cd /tmp/1p-extract/1panel-\$VER-linux-arm64
  cp 1panel-core 1panel-agent 1pctl /usr/local/bin/
  chmod 755 /usr/local/bin/1panel-core /usr/local/bin/1panel-agent /usr/local/bin/1pctl
  cp -r lang/* /usr/local/bin/lang/ 2>/dev/null
  cp GeoIP.mmdb /usr/local/bin/ 2>/dev/null
  ln -sf /usr/local/bin/1panel-core /usr/bin/1panel
  ln -sf /usr/local/bin/1panel-core /usr/bin/1panel-core
  ln -sf /usr/local/bin/1panel-agent /usr/bin/1panel-agent
  ln -sf /usr/local/bin/1pctl /usr/bin/1pctl
  sed -i 's#^BASE_DIR=.*#BASE_DIR=/opt#g' /usr/local/bin/1pctl
  sed -i 's#^ORIGINAL_PORT=.*#ORIGINAL_PORT=18080#g' /usr/local/bin/1pctl
  sed -i 's#^ORIGINAL_ENTRANCE=.*#ORIGINAL_ENTRANCE=panel#g' /usr/local/bin/1pctl
  sed -i 's#^ORIGINAL_USERNAME=.*#ORIGINAL_USERNAME=admin#g' /usr/local/bin/1pctl
  sed -i 's#^ORIGINAL_PASSWORD=.*#ORIGINAL_PASSWORD=Admin@123456#g' /usr/local/bin/1pctl
  sed -i 's#^LANGUAGE=.*#LANGUAGE=zh#g' /usr/local/bin/1pctl
  rm -rf /tmp/1panel-pkg.tar.gz /tmp/1p-extract
  echo '1panel installed'
  " >> "$LOG" 2>&1
fi

# 1) 挂 tmpfs + 恢复配置（chroot 内路径）
nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
mkdir -p $DATA_DIR
if ! mount | grep -q '$DATA_DIR.*tmpfs'; then
  mount -t tmpfs tmpfs $DATA_DIR 2>/dev/null
fi
if [ -d $BAK/db ]; then
  cp -a $BAK/. $DATA_DIR/ 2>/dev/null
  echo 'config restored'
fi
" >> "$LOG" 2>&1

# 2) 启动 core（core 会生成 /etc/1panel/.1panel）
nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
pkill -9 -x 1panel-core 2>/dev/null
pkill -9 -x 1panel-agent 2>/dev/null
sleep 1
nohup /usr/local/bin/1panel-core > /var/log/1panel-core.log 2>&1 &
echo 'core started'
" >> "$LOG" 2>&1

# 3) 等 .1panel 标记文件出现后启动 agent
i=0
while [ $i -lt 30 ]; do
  nsenter -t 1 -m -- chroot "$R" /bin/sh -c 'test -f /etc/1panel/.1panel' 2>/dev/null && break
  sleep 1; i=$((i+1))
done
nsenter -t 1 -m -- chroot "$R" /bin/sh -c "export PATH=$P
nohup /usr/local/bin/1panel-agent > /var/log/1panel-agent.log 2>&1 &
echo 'agent started'
" >> "$LOG" 2>&1

sleep 5
chroot "$R" /bin/sh -c "export PATH=$P; ps aux 2>/dev/null | grep -E '1panel-(core|agent)' | grep -v grep" >> "$LOG" 2>&1
echo "=== done $(date) ===" >> "$LOG"
