#!/system/bin/sh
# 查看状态；保护触发后可以在这里解除。
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
P=$(preinit_dir)
tab=$(printf '\t')
show() { echo "—— $1"; cat "$2" 2>/dev/null || echo '（无记录）'; }
echo '【当前状态】'
if is_active; then echo '本次开机：已启用'; else echo "本次开机：未启用。$(cat "$P/skip" 2>/dev/null)"; fi
problem=$(mountify_problem)
echo "mountify：${problem:-正常}"
for s in hwservicemanager mio-dolby-hidl mio-dolby-dms mio-dolby-codec vendor.audio-hal-aidl audioserver; do
    echo "$s：$(getprop init.svc.$s)"
done
good=0
bad=0
while IFS="$tab" read -r source target size label; do
    f=$target; [ -f "$f" ] || f="/proc/1/root$target"
    if cmp -s "$M/$source" "$f"; then
        good=$((good+1))
    else
        bad=$((bad+1))
        [ "$bad" -gt 5 ] || echo "没有加载：$target"
    fi
done < "$M/files.tsv"
echo "文件：已加载 $good 个，没加载 $bad 个"
sha() { set -- $(sha256sum "$1" 2>/dev/null); echo "$1"; }
while IFS="$tab" read -r source target stock ours label; do
    if [ "$(sha "$target")" != "$ours" ]; then way='没有替换'
    elif grep -qF " $target " /proc/1/mountinfo; then way='已替换（挂载）'
    else way='已替换（bind）'; fi
    echo "清单 ${target##*/}：$way"
done < "$M/early/vintf.tsv"
if [ "$(conf FREEZE_OPLUS)" = 1 ]; then echo '音效中心：设置为停用'; else echo '音效中心：设置为不停用'; fi
if [ "$(conf FIX_AC3)" = 0 ]; then echo 'AC3：设置为不修'; else echo "AC3：$(grep -v 空间音频 "$R/player.log" 2>/dev/null | tail -n 1)"; fi
if [ "$(conf FIX_SPAT)" = 0 ]; then
    echo '空间音频：设置为不管'
else
    case "$(getprop debug.mio.dolby.spat)" in
        0) s='没开' ;;
        1) s='耳机空间音频开着，没在处理' ;;
        2) s='耳机空间音频正在处理' ;;
        3) s='扬声器空间音频正在处理' ;;
        *) s='不知道（后台小程序没在运行）' ;;
    esac
    echo "空间音频：$s；$(grep 空间音频 "$R/player.log" 2>/dev/null | tail -n 1)"
fi
if [ "$(conf AC4_MC)" = 0 ]; then echo 'AC4：设置为一直双声道'
elif [ "$(conf FIX_SPAT)" = 0 ]; then echo 'AC4：一直双声道（要 FIX_SPAT=1 才会输出 7.1.4）'
elif [ "$(getprop debug.mio.dolby.ac4mc)" = 12 ]; then
    if [ "$(getprop debug.mio.dolby.ac4ims)" = 1 ]; then i='也交给空间音频'; else i='原样双声道'; fi
    case "$(getprop debug.mio.dolby.ac4tune)" in
        1) t='调音 1（清澈均衡）' ;;
        2) t='调音 2（贴近杜比）' ;;
        3) t='调音 3（高响厚实）' ;;
        *) t='调音关' ;;
    esac
    echo "AC4：耳机空间音频开着时输出 7.1.4（12 声道）；没有对象的（IMS）$i，$t"
elif [ "$(getprop debug.mio.dolby.ac4mc)" = 6 ]; then echo 'AC4：耳机空间音频开着时输出 5.1'
else echo 'AC4：本次开机没打开多声道（模块本次没生效，或开机脚本还没跑）'; fi
set -- $(/system/bin/sh "$M/hrir.sh" status 2>/dev/null)
case "$3" in 1) h='SADIE II D1（KU100）' ;; 2) h='SADIE II D2（KEMAR）' ;; 3) h='FABIAN' ;; *) h='原厂' ;; esac
if [ "$2" = "$3" ]; then echo "头部模型：$h"; else echo "头部模型：现在是$h，和设置（$2）不同，重启或在杜比 App 里再选一次"; fi
set -- $(/system/bin/sh "$M/atmosgame.sh" status 2>/dev/null)
case "$2" in 0) g='设置为不改' ;; 1) g='设置为打开并交给空间音频' ;; 2) g='设置为只打开（不交给空间音频）' ;; *) g='设置为官方做法（杜比游戏音效）' ;; esac
if [ "$2" = "$3" ]; then g="$g，已生效"; else g="$g，现在没生效；$(grep ATMOS_GAME "$R/post-fs-data.log" 2>/dev/null | tail -n 1)"; fi
echo "游戏杜比全景声：$g"
c=$(/system/bin/sh "$M/atmoscheck.sh" status 2>/dev/null)
echo "游戏杜比自检：${c:-还没跑（开机稳定后自动跑一次）}"
case "$c" in 通过*) echo '  （自检以 root 身份运行；游戏若开了“卸载模块”，游戏里仍会打不开）' ;; esac
if [ "$(conf AUDIO_INFO)" = 0 ]; then echo '音频信息：设置为不提供'
elif [ "$(getprop init.svc.mio-dolby-info)" = running ]; then echo '音频信息：后台小程序正常'
else echo "音频信息：后台小程序没在运行；$(tail -n 1 "$R/audioinfo.log" 2>/dev/null)"; fi
show '早期检查' "$P/early.log"
show '启动前检查' "$P/gate.log"
show '文件加载' "$R/post-fs-data.log"
show '稳定检查' "$R/service.log"
show '系统播放器' "$R/player.log"
show '空间音频' "$R/spat.log"
show '游戏杜比自检' "$R/atmoscheck.log"
show '音频信息' "$R/audioinfo.log"
show '杜比 App 安装' "$R/app-install.log"
echo "—— 出错存档（$LOGS）"
if [ "$(conf SAVE_LOG)" = 0 ]; then echo '设置为不存'; else tail -n 10 "$LOGS/errors.log" 2>/dev/null || echo '（无记录）'; fi
echo '—— 近期相关错误'
"$BB" timeout 5 logcat -b all -d -t 1500 2>/dev/null \
    | grep -iE 'mio-dolby|dolbycodecservice|vendor\.dolby|swdap|avc: .*denied.*(dms|dolby|mediacodec)' \
    | grep -viE 'adbd|adb service|shell,v2|su -c|pgrep -f|service list' \
    | tail -n 25
[ -e "$P/blocked" ] || exit 0
echo
echo "【保护已触发】$(cat "$P/blocked")"
echo '8 秒内按音量上键：解除保护，下次开机再试一次'
echo '不按，或按音量下键：保持停用'
key=$("$BB" timeout 8 getevent -lqc 2 2>/dev/null | grep -m1 -oE 'KEY_VOLUME(UP|DOWN)')
if [ "$key" = KEY_VOLUMEUP ]; then
    rm -f "$P/blocked" "$P/boot_try" "$P/rebooted"
    sync
    echo '已解除，请手动重启。'
else
    echo '保持停用。'
fi
