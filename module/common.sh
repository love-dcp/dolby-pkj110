# 各脚本共用；使用前先设置 M
# PATH 固定成 toybox 优先：ksud 迟到加载时环境里 /data/adb/ksu/bin 在前面，
# busybox 的 stat 不支持 -c %C（会原样输出字符 C），chcon 也不保证支持 MLS 标签，
# 结果 stage_dir 全部"准备失败"却仍把清单 bind 上去，系统停在半挂载状态。
PATH=/system/bin:/system/xbin:/odm/bin:/vendor/bin
export PATH
ID=dolby_pkj110_mf
OLD_ID=dolby_pjz110_fix          # 一加 13 版，不能同时装
OLD_ID2=mio_dolby_c17_generated   # 生成器直接产出的模块
MF_DIR=/data/adb/modules/mountify
MF_MIN=203                        # mountify 2.0.3
BB=/data/adb/ksu/bin/busybox
DOLBY_APP=org.lunaris.dolby
LOGS=/data/adb/$ID/logs
BASE_DESC='杜比音效和解码。用于 OPPO Find X8 Ultra（PKJ110 普通版 / PKU110 卫星版）、ColorOS 17，需要 mountify 2.0.3 或更新。'

boot_id() { cat /proc/sys/kernel/random/boot_id; }

preinit_dir() {
    local p
    p=$(cat "$M/preinit-path" 2>/dev/null)
    case "$p" in
        /metadata/vold/ksu/$ID|/metadata/watchdog/ksu/$ID|/metadata/ksu/$ID) echo "$p"; return 0 ;;
    esac
    return 1
}

# 与 KernelSU 自己选的位置保持一致
pick_preinit_dir() {
    if [ -d /metadata/vold/ksu ]; then echo /metadata/vold/ksu/$ID
    elif [ -d /metadata/watchdog ]; then echo /metadata/watchdog/ksu/$ID
    else echo /metadata/ksu/$ID; fi
}

is_active() { [ -n "$P" ] && [ "$(cat "$P/bound" 2>/dev/null)" = "$(boot_id)" ]; }

# 没问题时不输出；有问题时输出原因
# 元模块是 mountify 2.0.3：模块目录里的 system/ 由它用 overlayfs 整包挂到 system/system_ext/vendor/odm
mountify_problem() {
    local code m
    [ "$(readlink -f /data/adb/metamodule)" = "$MF_DIR" ] || { echo '当前元模块不是 mountify'; return; }
    [ ! -e "$MF_DIR/disable" ] || { echo 'mountify 已停用'; return; }
    [ ! -e "$MF_DIR/remove" ] || { echo 'mountify 正在卸载'; return; }
    code=$(sed -n 's/^versionCode=//p' "$MF_DIR/module.prop" 2>/dev/null | head -n 1)
    case "$code" in ''|*[!0-9]*) echo '读不到 mountify 版本'; return ;; esac
    [ "$code" -ge "$MF_MIN" ] || { echo 'mountify 版本低于 2.0.3'; return; }
    m=$(sed -n 's/^mountify_mounts=\([0-9]*\).*/\1/p' /data/adb/mountify/config.sh 2>/dev/null | tail -n 1)
    [ "$m" != 0 ] || { echo 'mountify 设置为不挂载（mountify_mounts=0）'; return; }
}

# 读配置，只认 0 和 1
conf() { sed -n "s/^$1=\([01]\).*/\1/p" "$M/config.conf" 2>/dev/null | tail -n 1; }
# 读 0~3 档位配置（用于 AC4_TUNE）
conf_tune() { sed -n "s/^$1=\([0-3]\).*/\1/p" "$M/config.conf" 2>/dev/null | tail -n 1; }

# mountinfo 里 "-" 之后才是文件系统类型，前面可能还有 shared:xx 之类的可选字段
mnt_type() { awk -v p="$1" '$5==p { for (i=1;i<=NF;i++) if ($i=="-") { print $(i+1); exit } }' /proc/self/mountinfo; }
is_tmpfs() { [ "$(mnt_type "$1")" = tmpfs ]; }
is_overlay() { [ "$(mnt_type "$1")" = overlay ]; }

# 杜比服务的数据目录：/data/vendor/dolby，属主 1013(media)，标签 vendor_data_file
prepare_data() {
    local D=/data/vendor/dolby name f
    [ ! -L "$D" ] || { echo 'DATA 目录是链接，跳过'; return 1; }
    mkdir -p "$D" && [ "$(readlink -f "$D")" = "$D" ] || { echo 'DATA 目录异常，跳过'; return 1; }
    chown 1013:1013 "$D" && chmod 0770 "$D" && chcon u:object_r:vendor_data_file:s0 "$D" || return 1
    for name in dax_sqlite3.db dax_sqlite3.db-wal dax_sqlite3.db-shm dax_sqlite3.db-journal; do
        f="$D/$name"
        [ -e "$f" ] || [ -L "$f" ] || continue
        [ -f "$f" ] && [ ! -L "$f" ] && [ "$(stat -c %h "$f")" = 1 ] || { echo "DATA 跳过异常文件 $f"; continue; }
        chown 1013:1013 "$f" && chmod 0600 "$f" && chcon u:object_r:vendor_data_file:s0 "$f" || return 1
    done
}

# ── 挂载模块文件 ───────────────────────────────────────────────────────────
# 为什么不交给 mountify：它把模块的 system/<分区> 整目录 overlay 到 /<分区>，会把 OPPO 挂在这些
# 目录里的 opex 子挂载（/system_ext/lib64/oplusex/*、/vendor/bin/hw、/odm/etc/camera/config/* 等）
# 一起盖掉，系统应用和相机都会出问题。这里的做法：
#   1. 原厂本来就有的文件（音效配置、vintf 清单）：直接 bind 到那个文件上，不碰目录
#   2. 原厂没有的新文件：按「所在目录」逐个 overlay，并且叠之前把被盖住的子挂载备份、叠完挂回去
STAGE=/mnt/vendor/mio_dolby      # 中转用的 tmpfs，重启即消失
DONE=$STAGE/.done                # 已经做过的记录：O:<目录> / B:<文件>

# 原厂没有的文件（新文件），格式：源 目标 标签
gen_new() {
    : > "$STAGE/.new"
    while IFS="$tab" read -r source target size label; do
        d=${target%/*}
        # 目录已被本模块 overlay 过的（O: 记录）说明是上一轮放出来的新文件，仍按新文件算
        if [ -e "$target" ] && ! done_has "O:$d"; then continue; fi
        printf '%s\t%s\t%s\n' "$source" "$target" "$label" >> "$STAGE/.new"
    done < "$M/files.tsv"
}
new_dirs() {   # 新文件所在目录，浅的在前
    awk -F"$tab" '{ n=split($2,a,"/"); p=""; for (i=2;i<n;i++) p=p"/"a[i]; print p }' "$STAGE/.new" \
        | sort -u | awk '{ print length($0) " " $0 }' | sort -n | cut -d' ' -f2-
}
new_files_in() {
    awk -F"$tab" -v g="$1" '{ n=split($2,a,"/"); p=""; for (i=2;i<n;i++) p=p"/"a[i];
        if (p==g) print $1 "\t" $2 "\t" $3 }' "$STAGE/.new"
}
# 已 overlay 的目录在模块升级后仍会读旧 stage。逐个核对本组文件，
# 内容有变化就重挂，避免软重启后继续看到旧权限清单或旧 APK。
group_matches() {
    local g=$1 source target label
    new_files_in "$g" > "$STAGE/.check"
    [ -s "$STAGE/.check" ] || return 1
    while IFS="$tab" read -r source target label; do
        [ -e "$target" ] || return 1
        cmp -s "$M/$source" "$target" || return 1
    done < "$STAGE/.check"
    return 0
}
mod_dirs() {   # 全部目标目录，供 status / undo 用
    awk -F"$tab" 'NF>=4 { n=split($2,a,"/"); p=""; for (i=2;i<n;i++) p=p"/"a[i]; print p }' "$M/files.tsv" \
        | sort -u | awk '{ print length($0) " " $0 }' | sort -n | cut -d' ' -f2-
}
done_has() { grep -qx "$1" "$DONE" 2>/dev/null; }
done_add() { echo "$1" >> "$DONE"; }
# $1 目录下面的全部挂载点（撤的时候要先撤它们，不然父目录撤不掉）
all_sub_mounts() { awk -v t="$1/" 'index($5,t)==1 { print $5 }' /proc/self/mountinfo | sort -r; }

# $1 目录下面（不含自己）的挂载点；本模块自己 bind 上去的不算
sub_mounts() {
    awk -v t="$1/" -v done="$DONE" '
        BEGIN { while ((getline l < done) > 0) if (substr(l,1,2)=="B:") mine[substr(l,3)]=1 }
        index($5,t)==1 && !($5 in mine) { print $5 }' /proc/self/mountinfo | sort
}

stage_dir() {   # $1=目标目录 $2=临时目录：把新文件复制过去并按标签 chcon
    local g=$1 s=$2 source target label rel
    rm -rf "$s" && mkdir -p "$s" || { echo "准备失败 $g（建临时目录 $s）"; return 1; }
    new_files_in "$g" > "$STAGE/.list" || { echo "准备失败 $g（写临时清单）"; return 1; }
    while IFS="$tab" read -r source target label; do
        rel=${target#"$g"/}
        mkdir -p "$s/$(dirname "$rel")" || { echo "准备失败 $g（mkdir $rel）"; return 1; }
        cp -f "$M/$source" "$s/$rel" || { echo "准备失败 $g（cp $source）"; return 1; }
        case "$source" in
            */bin/hw/*) chmod 0755 "$s/$rel" ;;
            *) chmod 0644 "$s/$rel" ;;
        esac
        chcon "$label" "$s/$rel" 2>/dev/null
    done < "$STAGE/.list"
    chmod 0755 "$s"
    # 关键：stage 目录本身要带上目标目录的 SELinux 标签（tmpfs 默认标签受限域读不了），
    # 不然 hwservicemanager / audioserver 这些域打开 overlay 目录就是 Permission denied
    dl=$(/system/bin/stat -c %C "$g" 2>/dev/null)
    [ -n "$dl" ] && chcon "$dl" "$s" 2>/dev/null
    # 上一行的返回值会变成函数返回值：标签取不到（[ -n ] 为假）或 chcon 失败都会
    # 让调用方误判"准备失败"。这里成功与否由调用方的 overlay 结果决定，明确返回 0。
    return 0
}

# 叠一个目录：先备份子挂载，再 overlay，再把子挂载挂回去
overlay_dir() {
    local t=$1 s=$2 refresh=${3:-0} i=0 p snap
    # 每个目标目录用自己的快照子目录，避免文件备份和目录备份共用编号互相踩
    snap="$STAGE/.snap/$(printf '%s' "${t#/}" | tr '/' '_')"
    sub_mounts "$t" > "$STAGE/.sub"
    rm -rf "$snap"
    mkdir -p "$snap"
    while read -r p; do
        [ -n "$p" ] || continue
        i=$((i+1))
        # 子挂载可能是目录也可能是文件，备份点要跟着变
        if [ -d "$p" ]; then mkdir -p "$snap/$i"; else : > "$snap/$i"; fi
        mount -o bind "$p" "$snap/$i" 2>/dev/null || echo "备份子挂载失败 $p"
    done < "$STAGE/.sub"
    if [ "$refresh" = 1 ]; then
        # 模块文件变了：先把旧 overlay 及其子挂载全部卸掉，再用新 stage 重挂。
        # 外部子挂载上面已经快照，挂完后会恢复；本模块自己的 B: bind 会在后面重做。
        # Android 的 mksh 不支持进程替换；先写临时文件，再由普通重定向读回。
        all_sub_mounts "$t" > "$STAGE/.children"
        while read -r p; do
            [ -n "$p" ] || continue
            umount "$p" 2>/dev/null || umount -l "$p" 2>/dev/null
        done < "$STAGE/.children"
        umount "$t" 2>/dev/null || umount -l "$t" 2>/dev/null
    fi
    if ! mount -t overlay overlay -o "lowerdir=$s:$t" "$t" 2>/dev/null; then
        echo "overlay 失败 $t"
        i=0
        while read -r p; do
            [ -n "$p" ] || continue
            i=$((i+1))
            mount -o bind "$snap/$i" "$p" 2>/dev/null
        done < "$STAGE/.sub"
        return 1
    fi
    i=0
    while read -r p; do
        [ -n "$p" ] || continue
        i=$((i+1))
        mount -o bind "$snap/$i" "$p" 2>/dev/null || echo "子挂载没挂回去 $p"
    done < "$STAGE/.sub"
    return 0
}

mount_all() {
    local g ok=0 fail=0 refresh source target size label
    if ! is_tmpfs "$STAGE"; then
        mkdir -p "$STAGE"
        mount -t tmpfs -o size=256m tmpfs "$STAGE" || { echo 'tmpfs 挂不上'; return 1; }
    fi
    : >> "$DONE"

    # 1. 先算清楚哪些是原厂没有的新文件（算完再挂，顺序不能反）
    gen_new

    # 2. 新文件：按目录 overlay
    for g in $(new_dirs); do
        refresh=0
        if done_has "O:$g"; then
            if group_matches "$g"; then
                echo "跳过 $g（内容未变化）"
                continue
            fi
            echo "overlay 过期，重挂 $g"
            sed -i "\|^O:$g$|d" "$DONE"
            refresh=1
        fi
        stage_dir "$g" "$STAGE$g" || { echo "准备失败 $g"; fail=$((fail+1)); continue; }
        if overlay_dir "$g" "$STAGE$g" "$refresh"; then
            done_add "O:$g"; ok=$((ok+1)); echo "叠上 $g"
        else
            fail=$((fail+1))
        fi
    done

    # 一个目录都没叠上却还要往下 bind 清单，会把系统留在半挂载状态：
    # 清单里声明了杜比 HAL，HAL/库却没叠上，servicemanager 于是不停让 init
    # 拉起不存在的服务（dmesg 里成片的 Could not find 'vendor.dolby.hardware.dms@2.0'），
    # audio HAL 也会读到引用不存在效果库的配置。这种情况整体放弃，交给 apply-now 重来。
    if [ "$ok" = 0 ] && [ "$fail" -gt 0 ]; then
        echo "MNT abort 没有目录叠成功（$fail 个失败），不 bind 清单，保持系统原状"
        return 2
    fi

    # 3. 原厂本来就有的文件：直接 bind 到那个文件上。
    #    必须放在 overlay 之后，否则 /vendor/etc 这种目录的 overlay 会把文件 bind 盖掉。
    while IFS="$tab" read -r source target size label; do
        [ -e "$target" ] || continue
        cut -f2 "$STAGE/.new" | grep -qx "$target" && continue
        # 模块更新会先删旧文件再放新文件，之前 bind 的挂载会钉在旧 inode 上
        # （mountinfo 里带 //deleted）。内容对不上就重挂一次。
        if done_has "B:$target"; then
            cmp -s "$M/$source" "$target" && continue
            echo "bind 过期，重挂 $target"
        fi
        if bind_put "$target" "$M/$source" "$label"; then
            done_add "B:$target"; echo "bind $target"
        else
            echo "bind 失败 $target"; fail=$((fail+1))
        fi
    done < "$M/files.tsv"

    echo "MNT ok=$ok fail=$fail"
    # 部分目录失败不算致命（例如 /vendor/lib64/soundfx 的原厂文件本来就在，
    # overlay 叠不上也不影响功能）；关键文件由 apply-now 步骤 2 逐个校验。
    [ "$fail" -gt 0 ] && echo "MNT warn 有 $fail 项没成功，关键文件见步骤 2 校验"
    return 0
}

umount_all() {
    local e d p
    [ -f "$DONE" ] || return 0
    awk '{ a[NR]=$0 } END { for (i=NR;i>0;i--) print a[i] }' "$DONE" > "$STAGE/.undo"
    while read -r e; do
        [ -n "$e" ] || continue
        case "$e" in
            O:*)
                d=${e#O:}
                for p in $(all_sub_mounts "$d"); do umount "$p" 2>/dev/null; done
                umount "$d" 2>/dev/null ;;
            B:*) umount "${e#B:}" 2>/dev/null ;;
        esac
    done < "$STAGE/.undo"
    # 备份点的 bind 也要撤掉，不然 tmpfs 一直占着
    for p in $(all_sub_mounts "$STAGE"); do umount "$p" 2>/dev/null; done
    : > "$DONE"
    rm -f "$STAGE/.undo"
    return 0
}

# 随档位变化的个别文件用 bind 挂载（目标文件本来就在，不会盖掉别的东西）
bind_put() { # 目标 源文件 标签
    case "$2" in
        */bin/*|*/bin) chmod 0755 "$2" ;;
        *) chmod 0644 "$2" ;;
    esac
    chown 0:0 "$2" && chcon "$3" "$2" || return 1
    umount "$1" 2>/dev/null
    mount -o bind "$2" "$1" 2>/dev/null || return 1
    cmp -s "$2" "$1"
}
bind_del() { umount "$1" 2>/dev/null || umount -l "$1" 2>/dev/null; return 0; }

# 把错误记进长期日志：重启、更新模块都不会丢，最多留 400 行
note() {
    [ "$(conf SAVE_LOG)" != 0 ] || return 0
    (
        umask 077
        mkdir -p "$LOGS" && echo "$(date '+%F %T') $*" >> "$LOGS/errors.log" || exit 0
        if [ "$(wc -l < "$LOGS/errors.log")" -gt 400 ]; then
            tail -n 300 "$LOGS/errors.log" > "$LOGS/errors.tmp" && mv -f "$LOGS/errors.tmp" "$LOGS/errors.log"
        fi
    )
}

set_status() {
    sed -i "s|^description=.*|description=[$1] $BASE_DESC|" "$M/module.prop"
}

# ── 杜比解码器对系统是否可见 ──
# mediaserver 在进程内缓存 IComponentStore 的组件列表（MediaCodecList 是单例）。
# 杜比解码服务（default9）如果比它晚注册、或者被重启过，mediaserver 手里那份
# 就指向一个已经不存在的进程 → NuPlayer 报 "Failed to create audio/eac3 decoder"，
# 杜比音轨（AC3/E-AC3/AC4）全部播放失败，音乐 App 就一直"播放失败→跳下一首"。
dolby_decoders_visible() {
    timeout 20 dumpsys media.player 2>/dev/null | grep -q 'c2\.dolby'
}

# 重启 mediaserver 让它重新枚举解码器；重启后 AC3 放行的内存补丁要重打一遍
# （rc 里有 init.svc.media=running 触发 player.sh，迟到开机没有 rc，这里自己补）
refresh_media() {
    local old new n
    old=$(pidof mediaserver)
    setprop ctl.restart media 2>/dev/null
    n=0
    while [ "$n" -lt 30 ]; do
        sleep 1; n=$((n+1))
        new=$(pidof mediaserver)
        [ -n "$new" ] && [ "$new" != "$old" ] && break
    done
    sleep 3
    [ -n "$new" ] && [ "$new" != "$old" ] || return 1
    /system/bin/sh "$M/player.sh" >/dev/null 2>&1
    return 0
}

# 解码服务起来/重启之后调用：看不到杜比解码器就重启 media
ensure_dolby_decoders() {
    if dolby_decoders_visible; then
        echo '杜比解码器对系统可见'
        return 0
    fi
    echo 'mediaserver 看不到杜比解码器（服务注册晚于它枚举或服务重启过），重启 media 重新枚举'
    refresh_media || { echo 'media 重启失败'; return 1; }
    if dolby_decoders_visible; then
        echo '杜比解码器已可见'
        return 0
    fi
    echo '重启后仍看不到杜比解码器'
    return 1
}

# ── 立体声空间音频（ro.audio.stereo_spatialization_enabled）──
# 以前这里把它强制设成 true，想让外放也有空间感。实测这是音乐 App 播不了歌的元凶：
# 属性为 true 时普通立体声音乐也会被路由到 Spatializer 输出（AudioOut_5D），
# 而 OPPO 的音效在这条路上配置失败——
#   OplusAudioxEffect_AIDL: setConfig() Setting configuration failed with error -22
#   OplusSpatEffect_AIDL: setParamforSpeaker : Invalid Parameter ID 12 / 9
# AudioFlinger 会把 OplusAudioX 和 DAP 两个全局效果从该线程摘掉，音轨反复
# "dead IAudioTrack" 重建 → 音乐 App 一直"播放失败→跳下一首"。
# OPPO 自己也判定"spatial not support current device"（扬声器），只是被这个属性
# 强行绕过了。杜比在外放靠的是普通 mixer 线程上的 DAP 效果，不靠这个属性，
# 所以默认关掉（等于原厂状态）；想试可以改 config.conf 的 STEREO_SPAT=1。
RP=/data/adb/ksu/bin/resetprop
stereo_spat() {
    local want v
    want=$(conf STEREO_SPAT)
    [ -n "$want" ] || want=0
    [ -x "$RP" ] || return 0
    v=$(getprop ro.audio.stereo_spatialization_enabled)
    if [ "$want" = 1 ]; then
        [ "$v" = true ] || { "$RP" -n ro.audio.stereo_spatialization_enabled true 2>/dev/null; echo '立体声空间音频已开（扬声器上可能播放失败）'; }
        return 0
    fi
    [ "$v" != true ] || { "$RP" -n ro.audio.stereo_spatialization_enabled false 2>/dev/null; echo '立体声空间音频已关（强开会让音乐 App 播放失败）'; }
}
