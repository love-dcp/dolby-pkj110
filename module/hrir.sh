#!/system/bin/sh
# 手机自带空间音频（耳机）用的头部模型（HRIR）：0 原厂，1 SADIE II D1（KU100），2 SADIE II D2（KEMAR），3 FABIAN。
# 用法：hrir.sh [0|1|2|3]   不给参数就按 config.conf 的 HRIR。成功时最后一行是 "HRIR <档> ok"。
#
# 空间音频从 /odm/etc/spatializer/SPAT_AUDIOX_ROOMMODEL_{MUSIC,MOVIE}.bin 读头部模型，只在耳机连上、音效新建时读一次。
# 做法：拿手机上的原厂文件，只把其中直达声 HRIR 那一段（0x10010 起 256008 字节）换成模块里的 SADIE / FABIAN 数据，
# 早期反射、混响、查表都不动；再把这两个路径用 bind 挂到拼好的文件上（元模块是 mountify，动态文件用 bind）。
# 挂载只在内存里，重启就没了；开机时 service.sh 会按设置再设一次。不改系统文件。
M=${0%/*}
. "$M/common.sh"
D=/odm/etc/spatializer
STOCK_SHA=8564c14bb98b2adc7ad1e30d5b894afb19c31c50e2e4a520adb650abd70beb13   # 原厂房间模型（PKJ110 17.0.1.201 与一加 13 一致）
OUT_SHA1=109f3ebc2a8c7457b8563f0763d8654b2040eb670949e96cb16b1cf89705595e      # 拼好的 D1
OUT_SHA2=ae472d11b56f6b2a546fdcad77b1e9a76b1e0f9d2dc80907ed7f6611c4195be5      # 拼好的 D2
OUT_SHA3=015e61877aa3f5ce74ee0f77372ed956704af6fe82df53e14b35447cbe10c703      # 拼好的 FABIAN
SRC1=sadie_d1 SRC2=sadie_d2 SRC3=fabian   # 各档的数据文件 hrir/<名>.hrir
sha() { set -- $(sha256sum "$1" 2>/dev/null); echo "$1"; }
fail() { echo "HRIR $v fail $*"; exit 1; }   # 只记在开机日志里；原厂文件不同（如系统更新）属预期，不算出错
bound_to() { awk -v p="$1" '$5==p {print $4; exit}' /proc/self/mountinfo; }

v=$(sed -n 's/^HRIR=\([0-3]\).*/\1/p' "$M/config.conf" 2>/dev/null | tail -n 1)
case "$v" in 0|1|2|3) ;; *) v=2 ;; esac
if [ "$1" = status ]; then   # 设置里的档、现在实际生效的档
    case "$(bound_to "$D/SPAT_AUDIOX_ROOMMODEL_MUSIC.bin")" in
        *"/hrir/d1.bin") now=1 ;;
        *"/hrir/d2.bin") now=2 ;;
        *"/hrir/d3.bin") now=3 ;;
        *) now=0 ;;
    esac
    echo "hrircfg $v $now"
    exit 0
fi
[ -z "$1" ] || v=$1
case "$v" in 0|1|2|3) ;; *) echo "HRIR $v fail 档位不对"; exit 1 ;; esac

# 先撤掉旧挂载，下面才能读到真正的原厂文件
for f in MUSIC MOVIE; do bind_del "$D/SPAT_AUDIOX_ROOMMODEL_$f.bin"; done
[ "$v" != 0 ] || { echo 'HRIR 0 ok'; exit 0; }

eval want=\$OUT_SHA$v data=\$SRC$v
out="$M/hrir/d$v.bin"
if [ "$(sha "$out")" != "$want" ]; then
    src="$D/SPAT_AUDIOX_ROOMMODEL_MUSIC.bin"
    [ "$(sha "$src")" = "$STOCK_SHA" ] || fail '原厂房间模型和适配的版本不同'
    rm -f "$out.tmp"
    cp "$src" "$out.tmp" &&
        "$BB" dd if="$M/hrir/$data.hrir" of="$out.tmp" bs=8 seek=8194 count=32001 conv=notrunc 2>/dev/null &&
        [ "$(sha "$out.tmp")" = "$want" ] && mv -f "$out.tmp" "$out" || { rm -f "$out.tmp"; fail '拼文件出错'; }
fi
chmod 644 "$out"
for f in MUSIC MOVIE; do
    bind_put "$D/SPAT_AUDIOX_ROOMMODEL_$f.bin" "$out" u:object_r:vendor_configs_file:s0 || {
        for g in MUSIC MOVIE; do bind_del "$D/SPAT_AUDIOX_ROOMMODEL_$g.bin"; done
        fail 'bind 挂载没成功'
    }
done
echo "HRIR $v ok"
