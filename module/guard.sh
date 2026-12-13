#!/system/bin/sh
# 杜比服务注册守护。
#
# 为什么需要：dms / codec 有个很难受的状态——进程活着，但 servicemanager 里的
# 注册没了（启动时 VINTF 还没就绪、servicemanager 重启过、框架重启过都会这样），
# 而它们既不重试也不退出，init 也不会重启它。表现就是：
#   播放器点播放一直转圈（等 IComponentStore/default9）、杜比 App 写不了参数
#   （等 vendor.dolby.dms.IDms/default），看起来"服务都在"，其实全废。
# 以前每次都要手动 kill 再拉起。这里每 30 秒看一次注册表，丢了就按 init 里定义的
# uid/组/域重新拉起，彻底不用手动处理。
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
LOG="$R/guard.log"
mkdir -p "$R"
[ -s "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 65536 ] && : > "$LOG"
exec >> "$LOG" 2>&1
echo "--- $(date '+%m-%d %H:%M:%S') 守护启动 boot=$(boot_id)"

HIDL=/vendor/bin/hw/vendor.dolby.hardware.dms@2.0-service
DMS=/system_ext/bin/hw/vendor.dolby.dms.service
CODEC=/system_ext/bin/hw/dolbycodecservice
RUN="$M/runs"

has() { timeout 8 service list 2>/dev/null | grep -qF "$1"; }
alive() { pgrep -f "^$1" >/dev/null 2>&1; }

start_svc() { # $1 二进制  $2 uid:gid  $3 补充组  $4 域
    local pids
    pids=$(pgrep -f "^$1")
    [ -z "$pids" ] || kill $pids 2>/dev/null
    sleep 1
    [ -x "$RUN" ] || { echo "!! runs 不可执行，重启不了 $(basename "$1")"; return 1; }
    "$RUN" "$2" "$3" "$4" "$1" >/dev/null 2>&1 &
    sleep 3
    alive "$1"
}

while :; do
    sleep 30
    [ ! -e "$M/remove" ] || { echo '模块正在卸载，守护退出'; exit 0; }
    [ ! -e "$M/disable" ] || continue
    [ "$(getprop sys.boot_completed)" = 1 ] || continue
    # AutoEQ 索引：App 自己的文件缓存（files/autoeq/index.json）被清掉、
    # 或者 App 重装换了 uid 之后补写一次；十分钟最多试一次，免得刷日志（见 autoeq.sh）
    if [ "$(conf FIX_AUTOEQ)" != 0 ]; then
        aeq=
        for d in /data/user_de/0/$DOLBY_APP /data/user/0/$DOLBY_APP; do
            [ -d "$d" ] || continue
            [ -s "$d/files/autoeq/index.json" ] || aeq=1
        done
        if [ -n "$aeq" ] && [ "$(cat "$R/autoeq.retry" 2>/dev/null || echo 0)" -lt "$(( $(date +%s) - 600 ))" ]; then
            date +%s > "$R/autoeq.retry"
            echo "$(date '+%T') AutoEQ 索引缓存缺失，补写"
            /system/bin/sh "$M/autoeq.sh" | tail -n 1
        fi
    fi
    # 音频 HAL 没起来时服务起不来是正常的（开机早期），别在这里刷日志
    [ -n "$(pidof audiohalservice.qti)" ] || continue

    if ! alive "$HIDL"; then
        echo "$(date '+%T') HIDL DMS 进程没了，重启"
        start_svc "$HIDL" 1013:1013 1005,1013 u:r:hal_dms_default:s0 || sleep 120
    fi
    if ! alive "$DMS" || ! has 'vendor.dolby.dms.IDms/default'; then
        echo "$(date '+%T') AIDL DMS 没注册（App 写参数会失败），重启"
        start_svc "$DMS" 1013:1013 1005,1013 u:r:hal_aidl_dms_default:s0 || sleep 120
    fi
    if ! alive "$CODEC" || ! has 'IComponentStore/default9'; then
        echo "$(date '+%T') 解码服务 default9 没注册（播放器会一直转圈），重启"
        start_svc "$CODEC" 1041:1041 1005,1006,1010,1026,1000 u:r:mediacodec:s0 || sleep 120
        # 服务换了新进程，mediaserver 缓存的组件列表就指向死进程了，必须让它重新枚举
        ensure_dolby_decoders || sleep 60
    elif ! dolby_decoders_visible; then
        # 服务在、注册也在，但 mediaserver 手里那份列表是旧的（服务被重启过，或注册晚于它枚举）
        echo "$(date '+%T') mediaserver 看不到杜比解码器（杜比音轨会播放失败），重启 media"
        refresh_media || sleep 120
    fi
done
