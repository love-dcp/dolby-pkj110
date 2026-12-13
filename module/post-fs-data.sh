#!/system/bin/sh
# 在 zygote 之前运行：自己把模块文件叠到系统目录上（不交给 mountify，原因见 common.sh），
# 再给文件重设一遍标签。
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
tab=$(printf '\t')
mkdir -p "$R"
exec > "$R/post-fs-data.log" 2>&1
rm -f "$R/refuse" "$R/refuse.boot"
[ ! -e "$M/disable" ] && [ ! -e "$M/remove" ] || { echo 'SKIP 模块已停用'; exit 0; }

# 临时 root 场景：KSU 是开机后才加载的，early-init / post-fs-data 都赶不上。
# 这时 post-fs-data 其实是"迟到"执行的，改走热生效：自己挂文件、绑清单、拉服务。
if [ "$(getprop sys.boot_completed)" = 1 ]; then
    echo 'LATE 开机后才加载，转 apply-now.sh'
    /system/bin/sh "$M/apply-now.sh" | tail -n 12
    exit 0
fi

# 1. 文件：按目录逐个叠，被盖住的 opex 子挂载会备份后挂回去
mount_all
# 一个目录都没叠上：环境不完整（ksud 迟到加载常见），此时只 bind 清单会让系统
# 停在半挂载状态（清单声明了杜比 HAL、文件却没叠上），比不挂更糟。整体放弃，
# 留给 service.sh 的迟到分支走 apply-now 重来。
if [ $? = 2 ]; then
    echo 'MNT_ABORT 保持系统原状，等 apply-now 重来'
    exit 0
fi

# 2. 标签：文件标签决定杜比进程能否读取，叠完再确认一遍
bad=0
while IFS="$tab" read -r source target size label; do
    chcon "$label" "$M/$source" || bad=$((bad+1))
done < "$M/files.tsv"
echo "LOAD label_failures=$bad"

# 2.5 立体声空间音频：默认保持原厂状态（不设这个属性）。
# 强开会把普通立体声音乐也路由到 Spatializer 输出，OPPO 的音效在扬声器上配置失败，
# 音乐 App 会一直"播放失败→跳下一首"（详见 common.sh 的 stereo_spat）。
stereo_spat

# 3. 游戏杜比全景声：系统 OpenSL ES 库要在 zygote 启动前换好（见 atmosgame.sh）
/system/bin/sh "$M/atmosgame.sh" | tail -n 1
