#!/system/bin/sh
# 记下杜比解码服务自己的日志，出错时用来看前面放过什么格式。
# 只收这一个服务的，不收别的应用，去掉每几秒一行的内存池日志；满 128 KB 换一个文件，最多留 3 个。
M=${0%/*}
. "$M/common.sh"
[ "$(conf SAVE_LOG)" != 0 ] && [ ! -e "$M/remove" ] || exit 0
pid=$(getprop init.svc_debug_pid.mio-dolby-codec)
# 迟到开机时服务不是 init 拉的，没有 svc_debug_pid，用 pidof 兜底
case "$pid" in ''|*[!0-9]*) pid=$(pidof dolbycodecservice) ;; esac
case "$pid" in ''|*[!0-9]*) exit 0 ;; esac
umask 077
mkdir -p "$LOGS"
echo "---- $(date '+%F %T') 解码服务启动，pid=$pid" >> "$LOGS/codec.log"
exec logcat -b main,system --pid="$pid" -v threadtime -f "$LOGS/codec.log" -r 128 -n 2 AidlBufferPool:S AidlBufferPoolAcc:S '*:D'
