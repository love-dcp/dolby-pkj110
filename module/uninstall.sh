#!/system/bin/sh
# 卸载：恢复音效中心，卸掉由本模块装的杜比 App，删掉早期文件。
# 出错存档一起删；杜比自己的数据 /data/vendor/dolby 不删。
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
CENTER=com.oplus.audio.effectcenter
restore_center=0
remove_app=0
[ "$(cat "$R/audioeffectcenter-disabled-by-module" 2>/dev/null)" != "$CENTER" ] || restore_center=1
[ ! -e "$R/app-installed-by-module" ] || remove_app=1

run_pm() { "$BB" timeout -s TERM -k 2 "$@"; }

# 恢复音效中心 + 卸掉杜比 App。两者都靠 pm，必须在系统起来之后做。
cleanup() {
    local n=0 p
    while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$n" -lt 120 ]; do n=$((n+1)); sleep 2; done
    sleep 5
    n=0
    while [ "$n" -lt 8 ] && [ "$restore_center$remove_app" != 00 ]; do
        n=$((n+1))
        if [ "$restore_center" = 1 ]; then
            run_pm 10 pm enable --user 0 "$CENTER" && restore_center=0
        fi
        if [ "$remove_app" = 1 ]; then
            # 卸载瞬间模块还挂载着，pm path 指向的可能是挂载出来的系统层副本
            # （/system_ext/priv-app），不能据此断定 /data 层不存在——挂载副本
            # 随模块消失，/data 实体会残留。
            # 另外 /data/app 是两级目录（Android 11+）：
            #   /data/app/~~xxx==/org.lunaris.dolby-yyy==/base.apk
            # 用 ls /data/app/*pkg* 匹配不到，必须 find 到第二级。
            p=$(run_pm 10 pm path --user 0 "$DOLBY_APP")
            case "$p" in
                package:/data/app/*)
                    run_pm 20 pm uninstall --user 0 "$DOLBY_APP" && remove_app=0 ;;
                '')
                    # pm 还没就绪：下一轮再试；pm 正常但没有这个包就收工
                    [ -z "$(run_pm 10 pm path android)" ] || remove_app=0 ;;
                *)
                    if [ -n "$(find /data/app -maxdepth 2 -name "$DOLBY_APP*" 2>/dev/null)" ]; then
                        run_pm 20 pm uninstall --user 0 "$DOLBY_APP" && remove_app=0
                    else
                        # 只有系统层挂载副本：模块卸载后自然消失，不用动
                        remove_app=0
                    fi ;;
            esac
        fi
        sleep 3
    done
}

if [ "$restore_center$remove_app" != 00 ]; then
    if [ "$(getprop sys.boot_completed)" = 1 ]; then
        # 已经开机完成（KSU 里点卸载的常见情况）：同步做完再返回，
        # 后台子 shell 会随模块目录被删而失联，之前就是因此没删掉 App。
        cleanup
    else
        ( cleanup ) </dev/null >/dev/null 2>&1 &
    fi
fi
for p in /metadata/vold/ksu/$ID /metadata/watchdog/ksu/$ID /metadata/ksu/$ID; do
    if [ -d "$p" ] && [ ! -L "$p" ] && [ "$(readlink -f "$p")" = "$p" ]; then rm -rf "$p"; fi
done
[ -L "${LOGS%/*}" ] || rm -rf "${LOGS%/*}"
