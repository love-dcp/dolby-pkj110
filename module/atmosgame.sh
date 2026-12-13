#!/system/bin/sh
# 游戏的杜比全景声（Dolby Atmos Game，例如三角洲行动）：
# 游戏里的杜比插件用 OpenSL ES 建一个 8 声道、48k、float、5.1.2 的播放器，建得出来才开全景声。
# 系统的 OpenSL ES（/system/lib64/libwilhelm.so）里 OPLUS 加了两处：
#   1. checkAtmosGameSupport（0x1e468）：ro.oplus.audio.effect.type 含 audiox（本机是 audiox_merge）就一律拒绝，
#      否则还要 libgameextimpl.so 点头。
#   2. 建 5.1.2 播放器时给音轨标 AUDIO_FLAG_NEVER_SPATIALIZE（0x1f0bc：mov w8,#0x8000），
#      音频策略因此不交给手机自带的空间音频。
# 档位（config.conf 的 ATMOS_GAME）：
#   0 不改。
#   1 第 1 处改成“直接返回可以”（mov w0,#1; ret），第 2 处改成不标（mov w8,#0）：5.1.2 交给空间音频。
#   2 只改第 1 处：5.1.2 由系统按固定方式混成双声道（默认，最稳）。
#   3 官方路线，和一加 11 这类官方杜比机一样：5.1.2 由杜比的游戏音效（DAP_game）渲染成双声道。
#     - libwilhelm 0x21600：跳过 audiox 那道检查（cbnz x0 -> b 0x21640），交给 libgameextimpl.so 判断；
#       第 2 处照原样标“不做空间音频”。
#     - 挂上一加 11 的 libgameextimpl.so：它看系统里有游戏音效就说支持，并在 AudioFlinger 混音时建游戏音效。
#     - AudioFlinger（/system/lib64/libaudioflinger.so）只在 ro.oplus.audio.effect.type 等于 dolby 时
#       才让混音线程用游戏音效：把读这个开关的三处 b.ne 改成 nop。不改属性，免得别的地方跟着变。
#     游戏音效本身（vendor 里的库和音效配置）由模块平时就加载，只有上面三样按档位处理。
# 元模块是 mountify：改好的系统库用 bind 挂到原路径；libgameextimpl.so 是新增文件，直接随模块挂进 /system_ext/lib64。
# 应用进程都从 zygote 分出来，zygote 一启动就加载了 libwilhelm，所以必须在 post-fs-data（zygote 之前）设好；
# audioserver 也在这之后才启动。
# 用法：atmosgame.sh        按设置设一次（开机时由 post-fs-data.sh 调用）
#       atmosgame.sh status 输出 "atmosgame <设置> <现在>"
M=${0%/*}
. "$M/common.sh"
L=/system/lib64/libwilhelm.so
STOCK_SHA=c08c48db4a1dff28c0c254fe6343d62593b59f640449eefb219bb8380db2e270   # PKJ110 17.0.1.201 原厂（与一加 13 一致）
OUT_SHA1=cfe814813c1f979687bef715d812fb0517d1f02a615319a279151783b83b8d65    # 两处都改
OUT_SHA2=db7ed8df42f65ac0b9b74a13f2b9dd31d46ffb23ea38fd49317eb56747660f50    # 只改第 1 处
OUT_SHA3=8790b23ed790c4501a6fcd50af7bbba77cdb437735353f0118faae4c1846b1a7    # 官方路线
AF=/system/lib64/libaudioflinger.so
AF_STOCK=7047c0b614c36bca02ae74d356bd3d7aba69245508575ec6c3b1c2aa7174736f    # PKJ110 17.0.1.201 原厂
AF_OUT=92bd59827012cc78da7907c1cdd6ee61629b35573b083e75ea3472e958ce0b9b
GX=/system_ext/lib64/libgameextimpl.so
GX_MOD="$M/system/system_ext/lib64/libgameextimpl.so"
GX_SHA=31a368f979d6b36df3241ada2acb27f74bf3a8926910250a948eb34db175754c       # 一加 11（PHB110）原厂
LABEL=u:object_r:system_lib_file:s0
sha() { set -- $(sha256sum "$1" 2>/dev/null); echo "$1"; }
# 代码段文件偏移与地址相同；dd 用十进制
put() { printf "$2" | "$BB" dd of="$1" bs=1 seek="$3" count="$4" conv=notrunc 2>/dev/null; }
NOP='\037\040\003\325'

v=$(sed -n 's/^ATMOS_GAME=\([0-3]\).*/\1/p' "$M/config.conf" 2>/dev/null | tail -n 1)
[ -n "$v" ] || v=2
if [ "$1" = status ]; then
    case "$(sha "$L")" in
        "$OUT_SHA1") now=1 ;;
        "$OUT_SHA2") now=2 ;;
        "$OUT_SHA3") [ "$(sha "$AF")" = "$AF_OUT" ] && [ -f "$GX" ] && now=3 || now=0 ;;
        *) now=0 ;;
    esac
    echo "atmosgame $v $now"
    exit 0
fi
fail() { echo "ATMOS_GAME $v fail $*"; exit 1; }   # 只记在开机日志里；原厂文件不同（如系统更新）属预期
del() { for f; do bind_del "$f"; done; }

# 改好一份：make 原文件 原厂校验值 生成到哪 应得校验值 改法…（改法：十进制偏移:字节）
# 返回 2 原文件不对，3 改完校验不对，1 其他出错
make() {
    m_src=$1 m_stock=$2 m_out=$3 m_want=$4; shift 4
    [ "$(sha "$m_out")" != "$m_want" ] || return 0
    [ "$(sha "$m_src")" = "$m_stock" ] || return 2
    mkdir -p "${m_out%/*}" && rm -f "$m_out.tmp" && cp "$m_src" "$m_out.tmp" || return 1
    for m_p; do   # 字节都写成 \八进制，四个字符一个字节
        m_b=${m_p#*:}
        put "$m_out.tmp" "$m_b" "${m_p%%:*}" $((${#m_b} / 4)) || { rm -f "$m_out.tmp"; return 1; }
    done
    [ "$(sha "$m_out.tmp")" = "$m_want" ] && mv -f "$m_out.tmp" "$m_out" || { rm -f "$m_out.tmp"; return 3; }
}
why() { case $1 in 2) echo "$2和适配的版本不同" ;; 3) echo "生成的$2校验不对" ;; *) echo "生成$2出错" ;; esac; }

# 先撤掉旧挂载，下面才能读到真正的原厂文件
del "$L" "$AF"
[ "$v" != 0 ] || { echo 'ATMOS_GAME 0 ok'; exit 0; }
# 官方路线需要一加 11 的游戏扩展库；模块里没带就退回档位 2
if [ "$v" = 3 ] && { [ ! -f "$GX_MOD" ] || [ "$(sha "$GX_MOD")" != "$GX_SHA" ]; }; then
    echo 'ATMOS_GAME 3 -> 2：模块里没有可用的 libgameextimpl.so'
    v=2
fi

OUT="$M/atmosgame/libwilhelm$v.so"
eval want=\$OUT_SHA$v
case $v in
    1) make "$L" "$STOCK_SHA" "$OUT" "$OUT_SHA1" '124008:\040\000\200\122\300\003\137\326' '127164:\010\000\200\122' ;;
    2) make "$L" "$STOCK_SHA" "$OUT" "$OUT_SHA2" '124008:\040\000\200\122\300\003\137\326' ;;
    3) make "$L" "$STOCK_SHA" "$OUT" "$OUT_SHA3" '136704:\020\000\000\024' ;;
esac || fail "$(why $? '系统 OpenSL ES 库')"
if [ "$v" = 3 ]; then
    AOUT="$M/atmosgame/libaudioflinger.so"
    make "$AF" "$AF_STOCK" "$AOUT" "$AF_OUT" "1352804:$NOP" "1364172:$NOP" "1383612:$NOP" || fail "$(why $? '系统 AudioFlinger 库')"
    bind_put "$AF" "$AOUT" "$LABEL" || fail 'AudioFlinger 挂载没成功'
fi
bind_put "$L" "$OUT" "$LABEL" || { del "$AF"; fail 'OpenSL ES 挂载没成功'; }
echo "ATMOS_GAME $v ok"
