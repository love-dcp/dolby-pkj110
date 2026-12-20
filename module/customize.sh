#!/system/bin/sh
tab=$(printf '\t')
M="$MODPATH"
. "$MODPATH/common.sh"

[ "$KSU" = true ] || abort '只支持 KernelSU（含 KernelSU Next / SukiSU）'
/data/adb/ksud initrc --help >/dev/null 2>&1 || abort '这个 KernelSU 不支持 initrc'
[ -x "$BB" ] || abort '缺少 KernelSU busybox'
model=$(getprop ro.product.model)
case "$model" in
    # X8 Ultra 两个版本：PKJ110 普通版、PKU110 卫星版，系统侧一致，按同一套适配
    PKJ110|PKU110) ;;
    *) abort "只支持 OPPO Find X8 Ultra（PKJ110 普通版 / PKU110 卫星版），当前是 $model" ;;
esac
[ "$(getprop ro.build.version.sdk)" = 37 ] || abort "只支持 Android 17（SDK 37），当前是 $(getprop ro.build.version.sdk)"
[ ! -d "/data/adb/modules/$OLD_ID" ] || abort "请先卸载一加 13 版（$OLD_ID）并重启"
[ ! -d "/data/adb/modules/$OLD_ID2" ] || abort "请先卸载生成器版（$OLD_ID2）并重启"
problem=$(mountify_problem)
[ -z "$problem" ] || abort "mountify 不可用：$problem"
[ -d /metadata ] || abort '没有 /metadata 分区'

sha() { set -- $(sha256sum "$1" 2>/dev/null); echo "$1"; }
owned_known() {
    want_target=$1
    want_hash=$2
    while IFS="$tab" read -r known_target known_hash; do
        [ "$known_target" = "$want_target" ] || continue
        [ "$known_hash" = "$want_hash" ] && return 0
    done < "$MODPATH/owned.tsv"
    return 1
}
# 要替换的系统清单先记下来，它们的路径本来就存在
replace=
while IFS="$tab" read -r source target stock ours label; do replace="$replace $target"; done < "$MODPATH/early/vintf.tsv"
replace="$replace /odm/etc/audio_effects_config.xml"
# 本模块新增的文件在系统里不该已经存在；装过本模块时读到的是替换后的内容，也算正常
[ -s "$MODPATH/owned.tsv" ] || abort '安装包损坏：缺少已发布文件指纹'
while IFS="$tab" read -r source target size label; do
    [ -e "$target" ] || continue
    case " $replace " in *" $target "*) continue ;; esac
    now=$(sha "$target")
    [ "$now" = "$(sha "$MODPATH/$source")" ] && continue
    # 升级本模块时，系统视图会指向旧版模块文件。只有目标哈希与旧版模块目录
    # 中的同路径文件完全一致，或命中本模块已发布的归属指纹，才允许覆盖。
    old="/data/adb/modules/$ID/$source"
    if [ -f "$old" ] && [ "$now" = "$(sha "$old")" ]; then
        continue
    fi
    owned_known "$target" "$now" && continue
    ui_print "- 检测到未知同名文件：$target"
    ui_print "- 目标文件 sha256：$now"
    ui_print '- 若刚卸载旧版模块但尚未重启，请先重启后再刷入'
    abort "系统里已有同名文件，不能覆盖：$target"
done < "$MODPATH/files.tsv"
# 要替换的系统清单必须和适配的版本一致
while IFS="$tab" read -r source target stock ours label; do
    now=$(sha "$target")
    [ "$now" = "$stock" ] || [ "$now" = "$ours" ] || abort "系统清单与适配版本不同（$model 这个系统版本还没适配）：$target"
    [ "$(sha "$MODPATH/early/$source")" = "$ours" ] || abort "安装包损坏：$source"
done < "$MODPATH/early/vintf.tsv"
. "$MODPATH/stock.conf"
# 装着本模块时读到的是它替换的内容：本版的，或以前版本的，都算正常
now=$(sha /odm/etc/audio_effects_config.xml)
known=
for s in "$EFFECTS_STOCK" "$EFFECTS_OURS" $EFFECTS_OLD; do [ "$now" != "$s" ] || known=1; done
[ -n "$known" ] || abort "系统音效配置与适配版本不同（$model 的系统更新后需要重新适配）"

set_perm_recursive "$MODPATH" 0 0 0755 0644
while IFS="$tab" read -r source label; do
    case "$source" in
        */bin/hw/*|*/bin/*) mode=0755 ;;
        *) mode=0644 ;;
    esac
    set_perm "$MODPATH/$source" 0 0 "$mode" "$label"
done < "$MODPATH/labels.tsv"
for f in "$MODPATH"/*.sh "$MODPATH"/early/*.sh "$MODPATH/audioinfo" "$MODPATH/atmosprobe" "$MODPATH/runs"; do
    [ -e "$f" ] || continue
    set_perm "$f" 0 0 0755
done

P=$(pick_preinit_dir)
[ ! -L "$P" ] || abort '早期目录是链接，已停止'
mkdir -p "$P" || abort '无法创建早期目录'
rm -f "$P/blocked" "$P/boot_try" "$P/rebooted" "$P/skip"
cp -R "$MODPATH/early/." "$P/" && cp "$MODPATH/files.tsv" "$P/files.tsv" || abort '复制早期文件失败'
{
    echo "WANT_MODEL='$(getprop ro.product.model)'"
    echo "WANT_SDK='$(getprop ro.build.version.sdk)'"
    echo "WANT_FINGERPRINT='$(getprop ro.build.fingerprint)'"
} > "$P/build.conf" || abort '无法记录系统版本'
chown -R 0:0 "$P"
chmod 0755 "$P" "$P"/*.sh
sync
while IFS="$tab" read -r source target stock ours label; do
    [ "$(sha "$P/$source")" = "$ours" ] || abort "早期文件写入不完整：$source"
done < "$P/vintf.tsv"
for f in early.sh gate.sh; do cmp -s "$MODPATH/early/$f" "$P/$f" || abort "早期文件写入不完整：$f"; done
cmp -s "$MODPATH/files.tsv" "$P/files.tsv" || abort '早期文件写入不完整：files.tsv'
echo "$P" > "$MODPATH/preinit-path"
sed -i "s|@PREINIT@|$P|g" "$MODPATH/initrc/dolby.rc" || abort '写入启动配置失败'
if grep -q '@PREINIT@' "$MODPATH/initrc/dolby.rc"; then abort '启动配置不完整'; fi

# 更新模块时保留原来的设置
for k in FREEZE_OPLUS FIX_AC3 FIX_SPAT AC4_MC AC4_IMS AUDIO_INFO SAVE_LOG; do
    old=$(sed -n "s/^$k=\([01]\).*/\1/p" "/data/adb/modules/$ID/config.conf" 2>/dev/null | tail -n 1)
    [ -z "$old" ] || sed -i "s/^$k=.*/$k=$old/" "$MODPATH/config.conf"
done
for k in AC4_TUNE ATMOS_GAME HRIR; do
    old=$(sed -n "s/^$k=\([0-3]\).*/\1/p" "/data/adb/modules/$ID/config.conf" 2>/dev/null | tail -n 1)
    [ -z "$old" ] || sed -i "s/^$k=.*/$k=$old/" "$MODPATH/config.conf"
done

# 本模块自己按目录逐个叠（见 common.sh 里的 mount_all），不让 mountify 整目录硬叠：
# 整目录 overlay 会把 /system_ext/lib64/oplusex/*、/vendor/bin/hw 这些 OPPO 的 opex
# 子挂载一起盖掉，系统应用会闪退。mountify 继续当元模块挂别的模块，只是跳过本模块。
rm -f "$MODPATH/skip_mount"
: > "$MODPATH/skip_mountify"
[ ! -d "/data/adb/modules/$ID/.runtime" ] || cp -a "/data/adb/modules/$ID/.runtime" "$MODPATH/"
rm -f "$MODPATH/.runtime/player.off"

ui_print "- 已适配 $model（X8U）当前系统，元模块 mountify 2.0.3 保持不动"
ui_print '- 模块文件由本模块按目录叠加（只读 overlay），不新建、不覆盖系统目录'
ui_print '- 开机检查不通过会自动停用（下次开机不挂载），不会反复重启'
ui_print '- 重启后约 2 分钟，可点“操作”查看状态'
ui_print '- 杜比 App 会在开机并确认稳定后安装'
if [ "$(sha /system_ext/lib64/liboplusmediaplayerservice.so)" = "$PLAYER_STOCK" ]; then
    ui_print '- 系统播放器可放 AC3 / E-AC3，可在 config.conf 里关'
else
    ui_print '- 系统播放器和适配的版本不同，不修 AC3，其他功能照常'
fi
if [ "$(sha /system/lib64/libmediaplayerservice.so)" = "$NUPLAYER_STOCK" ]; then
    ui_print '- 配合手机自带的空间音频，可在 config.conf 里关'
    ui_print '- AC4 在耳机空间音频开着时输出 7.1.4，转头有效，可在 config.conf 里关'
else
    ui_print '- 系统播放器和适配的版本不同，空间音频不给 12 声道，其他功能照常'
fi
ui_print '- 耳机空间音频默认用 SADIE II D2 头部模型，转头更平滑；可在杜比 App → 高级里换回原厂'
if grep -qE "^(STOCK_SHA|OUT_SHA1|OUT_SHA2|OUT_SHA3)=$(sha /system/lib64/libwilhelm.so) " "$MODPATH/atmosgame.sh"; then
    ui_print '- 游戏（如三角洲行动）可开杜比全景声，可在 config.conf 里改档位'
else
    ui_print '- 系统 OpenSL ES 库和适配的版本不同，游戏杜比全景声不改，其他功能照常'
fi
ui_print '- 想在通知栏看当前音频信息：杜比 App → 高级 → 打开“通知显示音频信息”'
ui_print "- 出错时自动存档到 $LOGS，可在 config.conf 里关"
ui_print '- 默认不停用 OPLUS 音效中心，可在 config.conf 里改'
