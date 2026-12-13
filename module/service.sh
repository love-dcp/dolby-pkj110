#!/system/bin/sh
# 开机后检查一次是否稳定；不常驻，不重启任何系统服务。
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
mkdir -p "$R"
exec > "$R/service.log" 2>&1
# ── 临时 root 场景：KSU 开机后才加载（post-fs-data 早不到），迟加载时直接走热激活 ──
bid=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
if [ "$(getprop sys.boot_completed)" = 1 ]; then
    # 热重启会杀掉 runs 直启的服务（boot_id 不变），注册也可能丢，掉了就再激活一次
    reg_ok() { timeout 8 service list 2>/dev/null | grep -qF 'vendor.dolby.dms.IDms/default'; }
    late_done=$(cat "$R/late-$bid" 2>/dev/null)
    if [ "$late_done" != 1 ] || ! reg_ok; then
        echo 1 > "$R/late-$bid"
        /system/bin/sh "$M/apply-now.sh"
    else
        echo '本次开机已热激活过，跳过'
    fi
    exit 0
fi
P=$(preinit_dir) || { echo 'NO_PREINIT'; exit 0; }
# AC4 多声道开关（解码器补丁读这个属性，每解一帧都看，什么时候设都生效）；属性重启就清，所以每次开机设一次。
# 不放在 post-fs-data.sh：那时 init 在等脚本，setprop 可能卡住开机。
if is_active && [ "$(conf AC4_MC)" != 0 ] && [ "$(conf FIX_SPAT)" != 0 ]; then
    setprop debug.mio.dolby.ac4mc 12 && echo 'AC4_MC 12'
    # 没有对象的 AC4（IMS）默认原样双声道（0）；设为 1 时交 12 声道给空间音频（每首第一帧看一次）
    if [ "$(conf AC4_IMS)" = 1 ]; then setprop debug.mio.dolby.ac4ims 1 && echo 'AC4_IMS 1'; else setprop debug.mio.dolby.ac4ims 0; fi
    # 没有对象的 AC4（IMS）调音档位（默认 2；仅 IMS 生效，播放中每 12 帧重读一次）
    t=$(conf_tune AC4_TUNE)
    [ -n "$t" ] || t=2
    setprop debug.mio.dolby.ac4tune "$t" && echo "AC4_TUNE $t"
fi
# 空间音频的头部模型（bind 挂载，重启就清，所以每次开机设一次；耳机连上前设好就行）
if is_active; then
    /system/bin/sh "$M/hrir.sh" | tail -n 1
fi
n=0
while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$n" -lt 120 ]; do n=$((n+1)); sleep 2; done
[ "$(getprop sys.boot_completed)" = 1 ] || { echo 'BOOT_NOT_COMPLETED'; note '开机没有完成'; exit 0; }
if ! is_active; then
    # 早期检查根本没运行过（early.log 不存在）＝ initrc 没注入，root 是开机中途才有的。
    # 这时走热激活兜底，每个开机只试一次；早期检查跑过但不通过的（系统更新等）不在这里硬来。
    late_done=$(cat "$R/late-$bid" 2>/dev/null)
    if [ ! -e "$P/early.log" ] && [ "$late_done" != 1 ]; then
        echo 1 > "$R/late-$bid"
        set_status 'root 迟到，正在热激活'
        echo 'LATE_ROOT 早期检查没运行，转热激活'
        /system/bin/sh "$M/apply-now.sh"
        if is_active; then
            set_status '已生效（root 迟到热激活）'
            echo 'ACTIVE_LATE 热激活成功'
        else
            set_status '未生效：热激活失败'
            echo 'STILL_INACTIVE 热激活失败'
            note '热激活失败，本次开机没有生效'
            /system/bin/sh "$M/oplus-center.sh" restore
        fi
        exit 0
    fi
    why=$(cat "$P/skip" 2>/dev/null)
    set_status "未生效：${why:-没有运行早期检查}"
    echo "INACTIVE $why"
    note "本次开机没有生效：${why:-没有运行早期检查}"
    # 杜比没生效时，别让手机两头都没有音效
    /system/bin/sh "$M/oplus-center.sh" restore
    exit 0
fi
# 迟到开机（早期检查从未运行）：热激活已自带 IDms 注册检查和音频 HAL 稳定等待，
# 而且 apply-now 会按设计重启音频 HAL，下面的"服务重启过"检查会把预期行为
# 误判成不稳定，反过来写 blocked/skip_mount 把模块停掉，所以整套检查不跑。
[ -e "$P/early.log" ] || { echo 'LATE_BOOT 热激活已验证，跳过开机稳定检查'; exit 0; }
set -- $(cat "$P/boot_try" 2>/dev/null)
echo "completed ${2:-1}" > "$P/boot_try.tmp" && mv -f "$P/boot_try.tmp" "$P/boot_try" && sync
set_status '已开机，正在检查稳定性'

tab=$(printf '\t')
sha() { set -- $(sha256sum "$1" 2>/dev/null); echo "$1"; }
pid_of() { getprop "init.svc_debug_pid.$1"; }
# 进程启动时间比首次启动晚 2 秒以上，说明中途重启过
restarted() {
    local pid ticks first
    pid=$(pid_of "$1")
    first=$(getprop "ro.boottime.$1")
    [ -n "$pid" ] && [ -r "/proc/$pid/stat" ] || return 0
    case "$first" in ''|*[!0-9]*) return 1 ;; esac
    ticks=$(sed 's/.*) //' "/proc/$pid/stat" | cut -d' ' -f20)
    # 手机 shell 只有 32 位整数，所以去掉末 7 位来换算，不做除法
    first=${first%???????}
    [ $((ticks - first)) -gt 200 ]
}
sleep 60
bad=
for s in vendor.audio-hal-aidl audioserver; do
    if restarted "$s"; then bad="音频服务异常或重启过：$s"; break; fi
done
first_pid=$(pid_of mio-dolby-codec)
[ -n "$bad" ] || [ "$(getprop init.svc.mio-dolby-codec)" = running ] || bad='杜比解码服务没有运行'
if [ -z "$bad" ]; then
    sleep 20
    [ "$(pid_of mio-dolby-codec)" = "$first_pid" ] || bad='杜比解码服务反复重启'
fi
if [ -z "$bad" ]; then
    while IFS="$tab" read -r source target stock ours label; do
        [ "$(sha "$target")" = "$ours" ] || { bad="系统清单没有保持替换：$target"; break; }
    done < "$P/vintf.tsv"
fi
# mountify 挂载的文件必须对得上（init 的命名空间里看，脚本自己可能看不到）
if [ -z "$bad" ]; then
    while IFS="$tab" read -r source target size label; do
        f=$target
        [ -f "$f" ] || f="/proc/1/root$target"
        if [ "$(sha "$f")" != "$(sha "$M/$source")" ]; then bad="mountify 挂载没有保持：$target"; break; fi
    done < "$M/files.tsv"
fi
# 补存漏掉的崩溃记录，并确认解码日志在记（已在运行就没有作用）
setprop ctl.start mio-dolby-crash
setprop ctl.start mio-dolby-log
setprop ctl.start mio-dolby-spat
if [ -n "$bad" ]; then
    echo "$bad" > "$P/blocked"
    : > "$M/skip_mount" 2>/dev/null   # 下次开机不让 mountify 挂载本模块
    sync
    set_status "不稳定，下次开机停用：$bad"
    echo "UNSTABLE $bad"
    note "开机检查没通过：$bad"
    exit 0
fi
rm -f "$P/boot_try" "$P/rebooted"
sync
set_status '已生效'
echo 'STABLE'
[ ! -e "$M/disable" ] && [ ! -e "$M/remove" ] && [ ! -e "$M/update" ] || exit 0
setprop ctl.start mio-dolby-info
if [ "$(conf FREEZE_OPLUS)" = 1 ]; then
    /system/bin/sh "$M/oplus-center.sh" disable
else
    /system/bin/sh "$M/oplus-center.sh" restore
fi
# 游戏杜比全景声自检：不开游戏，按游戏的参数放 3 秒静音 5.1.2，看链路通不通（见 atmoscheck.sh）
[ "$(conf_tune ATMOS_GAME)" = 0 ] || /system/bin/sh "$M/atmoscheck.sh" | tail -n 1

# 杜比 App 只在确认稳定后安装；原来不在 /data/app 才记为由本模块安装
pkg_path() { "$BB" timeout -s TERM -k 1 5 pm path --user 0 "$1" </dev/null 2>/dev/null | sed -n 's/^package://p' | head -n 1; }
MARK="$R/app-installed-by-module"
before=$(pkg_path "$DOLBY_APP")
if [ -z "$before" ] && [ -z "$(pkg_path android)" ]; then
    echo 'APP_SKIP 包管理没有响应，下次开机再试'
    exit 0
fi
case "$before" in /data/app/*) ;; *) echo "$DOLBY_APP" > "$MARK" ;; esac
if /system/bin/sh "$M/install-app.sh"; then
    # AutoEQ 的索引源在国内很慢，直接写进 App 自己的文件缓存，打开就不用等那条线（见 autoeq.sh）
    /system/bin/sh "$M/autoeq.sh" | tail -n 1
    exit 0
fi
case "$(pkg_path "$DOLBY_APP")" in ''|/data/app/*) ;; *) rm -f "$MARK" ;; esac
