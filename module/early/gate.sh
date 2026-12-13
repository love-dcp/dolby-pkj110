#!/system/bin/sh
# mountify 挂载完成之后、杜比服务启动之前运行（on early-boot，先于三个服务）。
# 清单已换但杜比文件没到位时，系统会一直等杜比解码服务，所以改为停用并自动重启一次。
# 全部到位才启动服务；启动由本脚本发出，init 里的服务保持 disabled。
P=${0%/*}
ID=dolby_pkj110_mf
M=/data/adb/modules/$ID
exec > "$P/gate.log" 2>&1
tab=$(printf '\t')
boot=$(cat /proc/sys/kernel/random/boot_id)
sha() { set -- $(sha256sum "$1" 2>/dev/null); echo "$1"; }
why=
n=0
if [ "$(cat "$P/bound" 2>/dev/null)" != "$boot" ]; then
    # 没有完成记录，再看清单是不是换到一半被打断
    while IFS="$tab" read -r source target stock ours label; do
        [ "$(sha "$target")" != "$ours" ] || why='清单替换没有完整结束'
    done < "$P/vintf.tsv"
    [ -n "$why" ] || { echo 'INACTIVE 本次开机没有替换清单'; exit 0; }
elif [ ! -d "$M" ]; then why='模块目录不存在'
elif [ -e "$M/remove" ]; then why='模块正在卸载'
elif [ -e "$M/disable" ]; then why='模块已停用'
elif [ "$(cat "$M/.runtime/refuse.boot" 2>/dev/null)" = "$boot" ]; then
    why=$(cat "$M/.runtime/refuse")
    [ -n "$why" ] || why='mountify 不可用'
else
    # mountify 在 init 的命名空间里挂载；脚本自己的命名空间里可能看不到，所以两边都查
    while IFS="$tab" read -r source target size label; do
        n=$((n+1))
        f=$target
        [ -f "$f" ] || f="/proc/1/root$target"
        if [ ! -f "$f" ]; then why="mountify 没有挂载：$target"; break; fi
        if [ "$(stat -c %s "$f")" != "$size" ]; then why="文件大小不对：$target"; break; fi
        if [ "$(stat -c %C "$f")" != "$label" ]; then why="文件标签不对：$target"; break; fi
    done < "$P/files.tsv"
    [ -n "$why" ] || [ "$n" -gt 0 ] || why='文件清单为空'
fi

# 只整理杜比数据目录的权限，不删除、不重建数据库
D=/data/vendor/dolby
prepare_data() {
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

if [ -n "$why" ]; then
    echo "FALLBACK $why"
    echo "$why" > "$P/blocked"
    sync
    # 停用标记写成功后，下次开机不让 mountify 挂载本模块
    if [ -s "$P/blocked" ]; then
        : > "$M/skip_mount" 2>/dev/null
        sync
        # 只有确认停用标记写成功才重启，避免反复重启
        if [ ! -e "$P/rebooted" ]; then
            : > "$P/rebooted"
            sync
            [ -e "$P/rebooted" ] && reboot
        fi
    fi
    exit 0
fi

echo "FILES_OK $n"
if prepare_data; then echo DATA_OK; else echo DATA_FAILED; fi
# 三个杜比服务：清单和文件都确认到位后才拉起
for s in mio-dolby-hidl mio-dolby-dms mio-dolby-codec; do
    setprop ctl.start "$s"
    echo "START $s -> $(getprop init.svc.$s)"
done
echo "GATE_OK $(cat /proc/uptime)"
