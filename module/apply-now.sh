#!/system/bin/sh
# 热生效：不重启、不写任何分区，把模块文件叠到系统目录上，再拉起杜比服务。
#
# 原理
#   /data 是开了 casefold 的 f2fs，overlayfs 不接受它当 lowerdir 或 upperdir（mount 直接 EINVAL），
#   所以先把模块文件复制到一块 tmpfs（内存），再用「只读 overlay」叠上去：
#       mount -t overlay overlay -o lowerdir=<tmpfs 里的目录>:<系统原目录> <系统原目录>
#   只有 lowerdir、没有 upperdir/workdir，全程只读。
#
# 安全性
#   /system_ext /vendor /odm 全程以 ro 挂载，本脚本只做 mount / umount，
#   不写、不建目录、不动分区表；重启后一切自动还原。模块本体只落在 /data。
#   叠的时候按「文件所在目录」逐个来，并且把被盖住的 OPPO opex 子挂载备份后挂回去
#   （整目录硬叠会让 /system_ext/lib64/oplusex/* 消失，系统应用会闪退）。
#
# 用法：apply-now.sh            做一次完整激活
#       apply-now.sh files      只叠文件
#       apply-now.sh status     只报状态
#       apply-now.sh undo       把叠上去的全部撤掉
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
tab=$(printf '\t')
mkdir -p "$R"

# 全局只允许一个 apply-now：ksud 迟到时 post-fs-data.sh 和 service.sh 两个
# 入口都会调到这里，并发的话后到的会把先到的刚拉起的服务当"注册丢失"杀掉，
# 互相残杀最后全灭（SIGTERM 不留崩溃记录）。锁目录 10 分钟视为陈旧可强拆。
LOCK="$R/apply-now.lock"
if [ -d "$LOCK" ]; then
    now=$(date +%s); mt=$(stat -c %Y "$LOCK" 2>/dev/null || echo 0)
    [ $((now - mt)) -gt 600 ] && rm -rf "$LOCK"
fi
if ! mkdir "$LOCK" 2>/dev/null; then
    echo '另一个 apply-now 正在跑，跳过本次'
    exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

case "$1" in
status)
    for s in mio-dolby-hidl mio-dolby-dms mio-dolby-codec; do echo "$s=$(getprop init.svc.$s)"; done
    for g in $(mod_dirs); do
        if done_has "O:$g"; then echo "overlay $g ok"
        elif done_has "B:$g"; then echo "bind    $g"
        elif [ -e "$g" ] && [ "$(mnt_type "$g")" = overlay ] && [ -n "$(ls -A "$g" 2>/dev/null | head -n 1)" ]; then
            echo "overlay $g (别人的)"
        else echo "        $g -"; fi
    done
    exit 0 ;;
undo)
    umount_all
    echo '已撤掉 overlay'; exit 0 ;;
files|"") ;;
*) echo "用法：$0 [files|status|undo]"; exit 2 ;;
esac

exec > "$R/apply-now.log" 2>&1

echo "== 1. 叠文件"
mount_all
if [ $? = 2 ]; then
    # 半挂载比不挂载更危险：清单声明了杜比 HAL 但文件没叠上，系统会一直
    # 尝试拉起不存在的服务。这种情况直接放弃本次热激活，等下次重来。
    echo "APPLY_FAIL 挂载整体失败，不拉起服务"
    exit 1
fi

# 热激活补写"本次开机已启用"标记（正常开机由 early/gate.sh 写），
# 否则 audioinfo 等服务的 is_active 检查会误判模块没启用而跳过
P=$(preinit_dir) || P=$(pick_preinit_dir)
[ -d "$P" ] && boot_id > "$P/bound"

echo "== 2. 校验关键文件"
for f in /system_ext/lib64/libcodec2_soft_ac4dec_dolby.so \
         /system_ext/lib64/libdmshal_dolby.so \
         /vendor/lib64/soundfx/libswdapaidl.so \
         /vendor/bin/hw/vendor.dolby.hardware.dms@2.0-service \
         /odm/etc/audio_effects_config.xml; do
    if [ -e "$f" ]; then echo "在 $(ls -lZ "$f" | awk '{print $1,$5,$3":"$4}') $f"
    else echo "缺 $f"; fi
done
# 被 opex 挂着的目录必须还在（少一个系统应用就会闪退）
for d in /system_ext/lib64/oplusex/com.oplus.odmf \
         /system_ext/lib64/oplusex/com.oplus.moduleservices \
         /system_ext/lib64/oplusex/com.oplus.NetworkAssistSys \
         /vendor/bin/hw; do
    if [ -n "$(ls -A "$d" 2>/dev/null | head -n 1)" ]; then echo "子挂载在 $d"
    else echo "子挂载丢了 $d"; fi
done

echo "== 3. 数据目录"
prepare_data && echo DATA_OK

echo "== 4. hwservicemanager + VINTF 缓存"
# 这台机器 hwservicemanager.disabled=true，HIDL 注册会被直接拒掉；
# 清掉属性把 HWS 拉起来，HIDL 就走 hwservicemanager 注册，不再依赖 VINTF 清单检查。
if [ "$(getprop init.svc.hwservicemanager)" != running ]; then
    resetprop -n hwservicemanager.disabled false 2>/dev/null
    setprop ctl.start hwservicemanager 2>/dev/null
    n=0
    while [ "$(getprop init.svc.hwservicemanager)" != running ] || [ "$(getprop hwservicemanager.ready)" != true ]; do
        [ "$n" -lt 15 ] || break
        n=$((n+1)); sleep 1
    done
    echo "hws=$(getprop init.svc.hwservicemanager) ready=$(getprop hwservicemanager.ready)"
fi
# 让 libvintf 的缓存失效：servicemanager 是开机时读的清单，重摸 apex-info 的 mtime
# 之后它下次检查会重新解析，能看到我们的 ODM 碎片。
if [ -f /apex/apex-info-list.xml ]; then
    if ! grep -q " /apex/apex-info-list.xml " /proc/self/mountinfo; then
        cp -p /apex/apex-info-list.xml "$R/apex-info-list.xml" 2>/dev/null || cp /apex/apex-info-list.xml "$R/apex-info-list.xml"
        chcon u:object_r:apex_info_file:s0 "$R/apex-info-list.xml" 2>/dev/null
        sleep 1
        touch "$R/apex-info-list.xml"
        if mount -o bind "$R/apex-info-list.xml" /apex/apex-info-list.xml; then
            echo 'VINTF 缓存已刷新'
        else
            echo 'apex-info bind 失败'
        fi
    else
        touch "$R/apex-info-list.xml" 2>/dev/null
        echo 'VINTF 缓存已刷新（沿用已 bind 的副本）'
    fi
fi

echo "== 5. 拉起服务"
# 优先走 init（ksud 注入过 rc 时 ctl.start 才有效）；init 不认识就由本脚本直接拉起
start_once() {
    svc=$1 binary=$2 rg=$3 groups=$4 domain=$5 check=$6
    pids=$(pgrep -f "^$binary")
    # 进程在但注册丢了（热重启后 servicemanager 重来）也要重启；
    # pidof 匹配不到 15 字符截断的进程名，这里必须用 pgrep -f。
    # 注意锚定 ^：runs 自己的命令行里也含这个路径，不锚定会把 runs 当成服务进程。
    if [ -n "$pids" ] && { [ -z "$check" ] || timeout 5 service list 2>/dev/null | grep -qF "$check"; }; then
        echo "$svc 已在运行 pid=$(echo "$pids" | head -n 1)"
        return 0
    fi
    [ -n "$pids" ] && { kill $pids 2>/dev/null; sleep 1; echo "$svc 注册丢失，重启"; }
    setprop ctl.start "$svc" 2>/dev/null
    sleep 1
    if pgrep -f "^$binary" >/dev/null 2>&1; then
        echo "$svc pid=$(pgrep -f "^$binary" | head -n 1)"
        return 0
    fi
    # init 不认识 rc 服务（root 迟到）时由 runs 直启：降到 media 用户、补上补充组
    # 并换到 init 会给的域。直接以 root/ksu 域启动会被 servicemanager 的 VINTF
    # 检查拒绝，服务 SIGABRT。
    # runs 用法是 5 个参数：runs UID:GID 组1,组2 上下文 程序 —— 少一个组列表
    # 它只会打印用法退出，而 $! 是 runs 自己的 pid，脚本会误以为启动成功。
    if [ -n "$domain" ] && [ -x "$M/runs" ]; then
        "$M/runs" "$rg" "$groups" "$domain" "$binary" >/dev/null 2>&1 &
        sleep 2
        if pgrep -f "^$binary" >/dev/null 2>&1; then
            echo "$svc runs直启 pid=$(pgrep -f "^$binary" | head -n 1)"
            return 0
        fi
        echo "$svc runs直启失败（runs 没把进程带起来）"
        return 1
    fi
    "$binary" >/dev/null 2>&1 &
    sleep 2
    if pgrep -f "^$binary" >/dev/null 2>&1; then
        echo "$svc 直启 pid=$(pgrep -f "^$binary" | head -n 1)"
        return 0
    fi
    echo "$svc 直启失败"
    return 1
}
# uid:gid、补充组、域都与 initrc/dolby.rc 保持一致（user/group 那两行）
start_once mio-dolby-hidl /vendor/bin/hw/vendor.dolby.hardware.dms@2.0-service 1013:1013 1005,1013 u:r:hal_dms_default:s0 ''
start_once mio-dolby-dms /system_ext/bin/hw/vendor.dolby.dms.service 1013:1013 1005,1013 u:r:hal_aidl_dms_default:s0 'vendor.dolby.dms.IDms/default'
start_once mio-dolby-codec /system_ext/bin/hw/dolbycodecservice 1041:1041 1005,1006,1010,1026,1000 u:r:mediacodec:s0 'IComponentStore/default9'
# 音频信息后台小程序（通知显示当前音频流；rc 里是 disabled oneshot）
if [ "$(conf AUDIO_INFO)" != 0 ]; then
    setprop ctl.start mio-dolby-info 2>/dev/null
    sleep 1
    [ -n "$(pidof audioinfo)" ] || "$M/audioinfo.sh" >/dev/null 2>&1 &
    echo "mio-dolby-info pid=$(pidof audioinfo)"
fi
# 空间音频状态机（盯系统空间音频日志写 debug.mio.dolby.spat；rc 里是 disabled oneshot）。
# 迟到开机时 init 不认识 rc 服务，ctl.start 无效，必须兜底直启，否则 AC4 调音永远不触发。
if [ "$(conf FIX_SPAT)" != 0 ]; then
    setprop ctl.start mio-dolby-spat 2>/dev/null
    sleep 1
    if ! pgrep -f '/spat\.sh' >/dev/null 2>&1; then
        "$M/spat.sh" >/dev/null 2>&1 &
    fi
    echo "mio-dolby-spat pid=$(pgrep -f '/spat\.sh' | head -n 1)"
fi
# 杜比解码服务日志（SAVE_LOG=1 时记录；正常开机由 init 在 codec 服务起来后拉起）。
# 迟到开机 init 不会拉，必须兜底，否则出错时没有 codec.log 可查。
if [ "$(conf SAVE_LOG)" != 0 ]; then
    if ! pgrep -f '/codeclog\.sh' >/dev/null 2>&1; then
        "$M/codeclog.sh" >/dev/null 2>&1 &
    fi
    echo "mio-dolby-log pid=$(pgrep -f '/codeclog\.sh' | head -n 1)"
fi

echo "== 5.5 AC4 属性"
# 解码器补丁每帧都读这些属性，什么时候设都生效
if [ "$(conf AC4_MC)" != 0 ] && [ "$(conf FIX_SPAT)" != 0 ]; then
    # 必须是 12，不能带 f。带 f 是"强制 12 声道"，连扬声器/没开空间音频时也输出
    # 7.1.4，而 OPPO 的 audiox 音效只吃双声道/5.1，收到 12 声道会每帧报
    # "Input channel configuration 0xC is not supported"，播放直接卡住不出声
    # （系统音乐放杜比全景声的歌就是这个现象）。不带 f 时只有耳机空间音频
    # 真在处理才升到 12 声道，和 service.sh 的正常开机路径保持一致。
    setprop debug.mio.dolby.ac4mc 12
    if [ "$(conf AC4_IMS)" = 1 ]; then setprop debug.mio.dolby.ac4ims 1; else setprop debug.mio.dolby.ac4ims 0; fi
    t=$(conf_tune AC4_TUNE); [ -n "$t" ] || t=2
    setprop debug.mio.dolby.ac4tune "$t"
    echo "AC4 属性已设（ac4mc=$(getprop debug.mio.dolby.ac4mc) ac4ims=$(getprop debug.mio.dolby.ac4ims) ac4tune=$t）"
fi

echo "== 6. 空间音频 / 游戏"
/system/bin/sh "$M/hrir.sh" | tail -n 1
/system/bin/sh "$M/atmosgame.sh" | tail -n 1
# 系统播放器 AC3/E-AC3 放行 + 空间音频 12 声道联动（内存补丁，rc 里是 oneshot）。
# 迟到开机时 ctl.start 无效，漏跑会导致欢律等系统播放器拒绝 AC3/E-AC3（"AC3 decoder is not supported"）。
/system/bin/sh "$M/player.sh" | tail -n 2
# OPLUS 音效中心：与 service.sh 保持同一策略（幂等，重复跑不会重复停用）
if [ "$(conf FREEZE_OPLUS)" = 1 ]; then
    /system/bin/sh "$M/oplus-center.sh" disable | tail -n 1
else
    /system/bin/sh "$M/oplus-center.sh" restore | tail -n 1
fi

echo "== 7. 重载音频"
# 迟到热激活可能在 framework 还没起稳时就跑到这里。中途重启音频 HAL / media
# 会和正在启动的 AudioService 撞车，system_server 看门狗直接自杀（实测连续
# 崩 3 次：一堆崩溃弹窗、壁纸解码不出黑屏、OPPO 清理器还顺手杀掉直启服务）。
# 必须等 boot_completed 再动手。
n=0
while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$n" -lt 90 ]; do
    n=$((n+1)); sleep 2
done
[ "$(getprop sys.boot_completed)" = 1 ] && sleep 15
# 软重启后 boot_completed 会先置 1 再被 zygote 重启拉回 0，光看这个属性不够：
# 实测 17:08 那次 init abort 正好落在 boot_completed 的同一秒。再等 system_server
# 的 pid 连续 3 次（约 6 秒）不变，确认 framework 真的稳住了才动音频 HAL。
sp=
stable=0
n=0
while [ "$n" -lt 60 ]; do
    p=$(pidof system_server)
    if [ -n "$p" ] && [ "$p" = "$sp" ]; then
        stable=$((stable+1)); [ "$stable" -ge 3 ] && break
    else
        stable=0
    fi
    sp=$p; sleep 2; n=$((n+1))
done
[ "$stable" -ge 3 ] && echo "system_server 已稳定 pid=$sp" || echo "system_server 没等到稳定，继续"
sleep 10
# 重载前存一次崩溃现场（正常开机由 service.sh 在开机检查后补存；这里对应迟到开机）
/system/bin/sh "$M/crash.sh" >/dev/null 2>&1
# 音效工厂在音频 HAL 进程里，重启它才会加载杜比音效库和新配置
# 立体声空间音频：默认关掉（强开会让音乐 App 播放失败，见 common.sh 的 stereo_spat）
stereo_spat
# HAL 还没起来（开机早期挂载完成）就不重启：它首次启动自然加载杜比配置；
# 已经在跑的（挂载后才启动的机器）才需要重启重载音效工厂
oldpid=$(pidof audiohalservice.qti)
if [ -z "$oldpid" ]; then
    echo '音频 HAL 尚未启动，等待首次加载'
    n=0 stable=0
    while [ "$n" -lt 120 ]; do
        sleep 2; n=$((n+1))
        if pidof audiohalservice.qti >/dev/null 2>&1 \
           && timeout 4 service list | grep -q 'android.hardware.audio.effect.IFactory/default'; then
            stable=$((stable+2)); break
        fi
    done
    [ "$stable" -ge 2 ] && echo '音频工厂已就绪（首次加载）' || echo '音频 HAL 没等到稳定'
else
    setprop ctl.restart vendor.audio-hal-aidl 2>/dev/null
    n=0 stable=0 lastpid=
    while [ "$n" -lt 20 ]; do
        sleep 1; n=$((n+1))
        pid=$(pidof audiohalservice.qti)
        if [ -n "$pid" ] && [ "$pid" != "$oldpid" ] && timeout 4 service list | grep -q 'android.hardware.audio.effect.IFactory/default'; then
            if [ "$pid" = "$lastpid" ]; then stable=$((stable+1)); else stable=0; fi
            [ "$stable" -ge 2 ] && break
        else
            stable=0
        fi
        lastpid=$pid
    done
    [ "$stable" -ge 2 ] && echo '音频工厂已重载' || echo '音频 HAL 没等到稳定'
fi

echo "== 8. 注册情况"
sleep 2
# 光看进程不算数：服务进程在、注册丢了，App 写参数照样失败、视频壁纸也解码不出。
# 这里按注册名逐个核对，缺了就再拉一次（不重启音频 HAL，避免撞 framework）。
reg_missing() {
    m=
    timeout 8 service list 2>/dev/null | grep -qF 'vendor.dolby.dms.IDms/default' || m="$m IDms"
    timeout 8 service list 2>/dev/null | grep -qF 'IComponentStore/default9' || m="$m default9"
    echo "$m"
}
miss=$(reg_missing)
if [ -n "$miss" ]; then
    echo "注册缺失:$miss，重新拉起"
    start_once mio-dolby-hidl /vendor/bin/hw/vendor.dolby.hardware.dms@2.0-service 1013:1013 1005,1013 u:r:hal_dms_default:s0 ''
    start_once mio-dolby-dms /system_ext/bin/hw/vendor.dolby.dms.service 1013:1013 1005,1013 u:r:hal_aidl_dms_default:s0 'vendor.dolby.dms.IDms/default'
    start_once mio-dolby-codec /system_ext/bin/hw/dolbycodecservice 1041:1041 1005,1006,1010,1026,1000 u:r:mediacodec:s0 'IComponentStore/default9'
    sleep 3
    miss=$(reg_missing)
fi
timeout 8 service list 2>/dev/null | grep -iE 'dolby|IComponentStore' || echo '（还没看到杜比服务）'
if [ -n "$miss" ]; then
    echo "APPLY_FAIL 注册仍缺失:$miss"
    exit 1
fi

echo "== 8.5 杜比解码器可见性"
# 注册齐了不等于 mediaserver 看得见：它缓存的组件列表可能是服务注册之前枚举的，
# 或者指向已经被我们重启掉的旧进程。看不见的表现是音乐 App 一直"播放失败→跳下一首"
# （NuPlayer: Failed to create audio/eac3 decoder）。这里按需重启 media 重新枚举。
ensure_dolby_decoders || note 'mediaserver 看不到杜比解码器，杜比音轨可能播不了'

# 本次开机已热激活成功的标记：service.sh / post-fs-data.sh 的迟到分支看到它
# 且服务注册正常就不再重复跑（重复跑会再重启一次音频 HAL）
echo 1 > "$R/late-$(cat /proc/sys/kernel/random/boot_id)"

echo "== 9. 杜比 App"
# 正常开机由 service.sh 稳定检查后安装；迟到开机（含卸载重装后首次开机）
# 只走这里，不装的话就是"服务都在、没有 App 界面"。
# 标记逻辑与 service.sh 一致：装之前不在 /data/app 的才算模块装的，
# 卸载模块时才会连 App 一起清掉。
pkg_path() { "$BB" timeout -s TERM -k 1 5 pm path --user 0 "$DOLBY_APP" </dev/null 2>/dev/null | sed -n 's/^package://p' | head -n 1; }
before=$(pkg_path)
case "$before" in /data/app/*) ;; *) echo "$DOLBY_APP" > "$R/app-installed-by-module" ;; esac
/system/bin/sh "$M/install-app.sh" | tail -n 2
case "$(pkg_path)" in ''|/data/app/*) ;; *) rm -f "$R/app-installed-by-module" ;; esac

echo "== 9.5 App 身份（priv-app）"
# 临时 root 的固有问题：ksud 迟到加载，开机早期 PMS 扫描 /system_ext/priv-app 时
# 模块还没挂载 → App 只看到 /data 层那份，被注册成普通第三方应用
# （untrusted_app 域、没有 MODIFY_AUDIO_ROUTING）。后果是 AudioEffect.setEnabled
# 对 session 0 的 DAP 效果失败 → 开关存着 true 但效果永远 enabled=n →
# 场景切不动、均衡器预设选不了、低音增强 Failed to set bass level、AutoEQ 刷不出。
# 检测 PMS 的 PRIVILEGED 标志，不对就重启框架让它重新扫描（约 30 秒）。
identity_fixed=0
if [ -n "$(pidof system_server)" ]; then
    if dumpsys package "$DOLBY_APP" 2>/dev/null | grep -q 'PRIVILEGED'; then
        echo 'App 已是 priv-app 身份'
    else
        echo 'App 不是 priv-app 身份，重启框架重新扫描'
        stop
        sleep 2
        start
        n=0
        while [ "$(getprop sys.boot_completed)" != 1 ] && [ "$n" -lt 90 ]; do n=$((n+1)); sleep 2; done
        sleep 10
        if dumpsys package "$DOLBY_APP" 2>/dev/null | grep -q 'PRIVILEGED'; then
            echo 'App 身份已修复'
            identity_fixed=1
        else
            echo 'App 身份修复失败（框架重启后仍不是 priv-app）'
        fi
    fi
fi
# 身份变了以后数据目录标签要从 app_data_file 换成 privapp_data_file，
# 否则 priv_app 域写自己的 SharedPreferences 会被 MLS 类别挡住
if [ "$identity_fixed" = 1 ]; then
    /system/bin/sh "$M/install-app.sh" | tail -n 2
fi

echo "== 9.6 AutoEQ 索引缓存"
# AutoEQ 的索引在 raw.githubusercontent.com，国内线路经常被限速到几十 KB/s 或
# 直接连不上，App 自己不重试 → 一直转圈、列表空白。用 jsdelivr 镜像下下来，
# 直接写进 App 自己的文件缓存 files/autoeq/，打开就能列出 8000+ 配置（见 autoeq.sh）。
/system/bin/sh "$M/autoeq.sh" | tail -n 1

echo "== 10. 注册守护"
# 迟到开机时三个服务是 runs 直启的，init 的 init.svc.* 属性不会置位，
# rc 里"codec 起来就启动守护"的触发器不会响，这里补一次（见 guard.sh）
if pgrep -f 'guard\.sh$' >/dev/null 2>&1; then
    echo '守护已在运行'
else
    setprop ctl.start mio-dolby-guard 2>/dev/null
    sleep 1
    if ! pgrep -f 'guard\.sh$' >/dev/null 2>&1 && [ -x "$M/runs" ]; then
        "$M/runs" 0:0 0 u:r:ksu:s0 /system/bin/sh "$M/guard.sh" >/dev/null 2>&1 &
        sleep 1
    fi
    pgrep -f 'guard\.sh$' >/dev/null 2>&1 && echo '守护已启动' || echo '守护没起来（不影响本次激活）'
fi

echo "APPLY_DONE $(cat /proc/uptime)"
