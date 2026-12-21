#!/system/bin/sh
# 固化无线 ADB - 开机自动监听 0.0.0.0:5555
# 安装到 /data/adb/service.d/99-wifi-adb.sh (Magisk 开机自动执行)
# 等待系统启动完成（最多 2 分钟）
n=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $n -lt 24 ]; do
  sleep 5
  n=$((n+1))
done

# persist 属性跨重启保留
setprop persist.adb.tcp.port 5555
# service 属性 adbd 实际读取
setprop service.adb.tcp.port 5555
# 保持 root 调试
setprop service.adb.root 1

# 重启 adbd 使其监听 TCP
stop adbd
sleep 1
start adbd
