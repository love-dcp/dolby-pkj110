#!/system/bin/sh
# 杜比相关服务出错时，由 init 运行一次，把现场存进长期日志；不常驻。
# 开机检查后也会运行一次，补存漏掉的崩溃记录。
M=${0%/*}
. "$M/common.sh"
[ "$(conf SAVE_LOG)" != 0 ] && [ ! -e "$M/remove" ] || exit 0
P=$(preinit_dir)
is_active || exit 0
umask 077
C="$LOGS/crash"
TOMB=/data/tombstones
WATCH='mio-dolby-codec mio-dolby-hidl mio-dolby-dms media audioserver vendor.audio-hal-aidl'
mkdir -p "$C"

service_of() {
    case "$1" in
        /system_ext/bin/hw/dolbycodecservice) echo mio-dolby-codec ;;
        /vendor/bin/hw/vendor.dolby.hardware.dms@2.0-service) echo mio-dolby-hidl ;;
        /system_ext/bin/hw/vendor.dolby.dms.service) echo mio-dolby-dms ;;
        /system/bin/mediaserver) echo media ;;
        /system/bin/audioserver) echo audioserver ;;
        /vendor/bin/hw/audiohalservice.qti) echo vendor.audio-hal-aidl ;;
    esac
}

down=
for s in $WATCH; do [ "$(getprop "init.svc.$s")" != restarting ] || down="$down $s"; done

# 一次开机最多存 20 次，防止反复崩溃写个不停
set -- $(cat "$C/count" 2>/dev/null)
times=0
[ "$1" != "$(boot_id)" ] || times=${2:-0}
if [ "$times" -ge 20 ]; then
    if [ "$times" = 20 ]; then
        note '本次开机出错太多，后面的不再存'
        echo "$(boot_id) 21" > "$C/count"
    fi
    exit 0
fi

# 系统日志只留几秒，所以先存。只取解码和音频的标签，不取通知和歌曲路径
new="$C/.new"
rm -rf "$new"
mkdir -p "$new"
if [ -n "$down" ]; then
    "$BB" timeout 5 logcat -b main,system -d -v threadtime -s CCodec:D CCodecBufferChannel:I CCodecBuffers:W MediaCodec:D Codec2Client:D C2SoftAc4Dec:D C2SoftDdpDec:D SimpleC2Component:D AudioFlinger:I libc:F 2>/dev/null | grep -vi notification | tail -n 400 > "$new/audio.txt"
    cat "$LOGS/codec.log.1" "$LOGS/codec.log" 2>/dev/null | tail -n 400 > "$new/codec.txt"
    sleep 2
fi

# 找没存过的崩溃记录
# 注意：/data/tombstones 里留着调试期的历史崩溃，如果没有基线，第一次跑会把
# 它们全部当成"新崩溃"存下来（errors.log 里一堆 15:00 的记录、时间戳却是存档
# 时间，用户看到以为刚崩了）。第一次运行时先把现有的全记为已处理。
if [ ! -s "$C/seen" ]; then
    for f in "$TOMB"/tombstone_[0-9][0-9]; do
        [ -f "$f" ] || continue
        top=$(head -n 30 "$f")
        when=$(echo "$top" | sed -n 's/^Timestamp: *//p' | head -n 1)
        pid=$(echo "$top" | sed -n 's/^pid: *\([0-9]*\).*/\1/p' | head -n 1)
        [ -n "$when" ] && echo "$when $pid" >> "$C/seen"
    done
fi

found=
for f in "$TOMB"/tombstone_[0-9][0-9]; do
    [ -f "$f" ] || continue
    top=$(head -n 30 "$f")
    cmd=$(echo "$top" | sed -n 's/^Cmdline: *//p' | head -n 1)
    s=$(service_of "${cmd%% *}")
    [ -n "$s" ] || continue
    when=$(echo "$top" | sed -n 's/^Timestamp: *//p' | head -n 1)
    pid=$(echo "$top" | sed -n 's/^pid: *\([0-9]*\).*/\1/p' | head -n 1)
    if grep -qxF "$when $pid" "$C/seen" 2>/dev/null; then continue; fi
    gzip -c "$f" > "$new/tombstone-$s-$pid.txt.gz" || continue
    echo "$when $pid" >> "$C/seen"
    sig=$(echo "$top" | grep '^signal' | head -n 1)
    found="$found $s"
    echo "$s 崩溃：${sig%%,*}，pid=$pid，发生于 ${when%%.*}" >> "$new/events"
    {
        echo "== $s，发生于 $when"
        sed -n '/^pid:/p; /^signal/p; /^Abort message/p; /^Cause:/p; /^ *#[0-9][0-9] pc /p; /^memory near/q' "$f" | head -n 40
    } >> "$new/stack"
done
for s in $down; do
    case "$found " in
        *" $s "*) ;;
        *) echo "$s 重启，没有找到崩溃记录" >> "$new/events" ;;
    esac
done
if [ ! -e "$new/events" ]; then rm -rf "$new"; exit 0; fi
echo "$(boot_id) $((times+1))" > "$C/count"
if [ -e "$C/seen" ]; then tail -n 100 "$C/seen" > "$C/seen.tmp" && mv -f "$C/seen.tmp" "$C/seen"; fi

{
    echo "存档时间：$(date '+%F %T')，开机后 $(cut -d. -f1 /proc/uptime) 秒"
    echo "模块：$(sed -n 's/^version=//p' "$M/module.prop")，系统：$(getprop ro.build.fingerprint)"
    echo "AC3：$(tail -n 1 "$M/.runtime/player.log" 2>/dev/null)"
    for s in $WATCH; do echo "$s：$(getprop "init.svc.$s") pid=$(getprop "init.svc_debug_pid.$s")"; done
    echo
    cat "$new/events" "$new/stack" 2>/dev/null
    echo
    echo '== 系统内核日志里的相关行'
    dmesg 2>/dev/null | grep -E "mio-dolby|dolbycodecservice|[Ss]ervice '(media|audioserver|vendor\.audio-hal-aidl)'" | tail -n 20
} > "$new/info.txt"

# 文件夹用存档时间命名，同一秒有两次就加编号
name=$(date '+%Y%m%d-%H%M%S')
n=1
dir=$name
while [ -e "$C/$dir" ]; do n=$((n+1)); dir="$name-$n"; done
while read -r line; do note "$line，详情 crash/$dir"; done < "$new/events"
rm -f "$new/events" "$new/stack"
mv "$new" "$C/$dir"

# 只留最近 15 次
ls -1 "$C" | grep '^[0-9]' | sort -r | tail -n +16 | while read -r old; do rm -rf "$C/$old"; done
