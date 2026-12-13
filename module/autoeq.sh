#!/system/bin/sh
# 给杜比 App 的 AutoEQ 预置索引缓存。
#
# 为什么要这么做：AutoEQ 要从 raw.githubusercontent.com 拉 200 KB 的索引，
# 这条线在国内经常被限速到几十 KB/s、甚至直接连不上，而 App 自己没有重试，
# 于是一直转圈、列表永远是空的（不是 App 的 bug，也不是模块没装好）。
# jsdelivr 镜像同一条内容能跑到 1~3 秒，所以这里用镜像把索引下下来，
# 按 OkHttp 的磁盘缓存格式写进 App 的缓存目录（key = md5(请求 url)），
# 并给一个超长 max-age，App 打开就直接读缓存，不再依赖那条慢线路。
# 索引更新时（metadata.json 里的 indexHash 变了）下次开机自动重下。
M=${0%/*}
. "$M/common.sh"
R="$M/.runtime"
APP=$DOLBY_APP
LOG="$R/autoeq.log"
mkdir -p "$R"
[ -s "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 65536 ] && : > "$LOG"
exec >> "$LOG" 2>&1
echo "--- $(date '+%m-%d %H:%M:%S') boot=$(boot_id)"

[ "$(conf FIX_AUTOEQ)" != 0 ] || { echo 'OFF 设置为不处理'; exit 0; }
[ ! -e "$M/disable" ] && [ ! -e "$M/remove" ] || { echo 'SKIP 模块已停用'; exit 0; }

BASE=https://raw.githubusercontent.com/Pong-Development/DolbyProfiles/main
MIRROR=https://cdn.jsdelivr.net/gh/Pong-Development/DolbyProfiles@main
TMP=$R/autoeq.tmp

# App 的缓存目录可能在 CE（/data/user/0）也可能在 DE（/data/user_de/0）。
# 实测这个 App 用的是 DE：硬重启后 DE 里留了它自己下的一份坏缓存（见下），
# 而脚本一直只写 CE，App 压根读不到 → 列表永远空白。两个都写，DE 为主。
DIRS="/data/user_de/0/$APP /data/user/0/$APP"
CACHE=/data/user_de/0/$APP/cache/autoeq_http

[ -d "/data/user/0/$APP" ] || [ -d "/data/user_de/0/$APP" ] || {
    echo 'SKIP App 数据目录不存在（还没装或没启动过）'; exit 0; }
mkdir -p "$TMP" || exit 0

# 取缓存 key：OkHttp 的 key 就是请求 url 的 md5
key() { printf '%s' "$1" | md5sum | cut -d' ' -f1; }

fetch() { # $1 url  $2 输出文件
    curl -sS -L --connect-timeout 8 -m 90 -o "$2" "$1" 2>/dev/null && [ -s "$2" ]
}

# ── 1. metadata.json（128 字节，用来判断索引有没有更新）──
meta=$TMP/metadata.json
ok=
for i in 1 2 3; do
    fetch "$MIRROR/metadata.json" "$meta" && ok=1 && break
    fetch "$BASE/metadata.json" "$meta" && ok=1 && break
    sleep 2
done
[ -n "$ok" ] || { echo 'WARN 拉不到 metadata，保留现有缓存'; exit 0; }
hash=$(sed -n 's/.*"indexHash"[[:space:]]*:[[:space:]]*"\([0-9a-f]\{32\}\)".*/\1/p' "$meta" | head -n 1)
count=$(sed -n 's/.*"profileCount"[[:space:]]*:[[:space:]]*\([0-9]\{1,\}\).*/\1/p' "$meta" | head -n 1)

K1=$(key "$BASE/index.json.gz")
K2=$(key "$BASE/metadata.json")

# "已是最新"必须按 App 真正会读的目录判断。
# 之前只查 CE 的那份，DE 里 App 自己下的坏缓存一直没被覆盖，
# 于是脚本每次都报 OK、App 却一直空白——判断和现实脱节。
seeded() { # $1 目录：两个条目都在且 journal 认它们
    [ -s "$1/$K1.1" ] && [ -s "$1/$K2.1" ] \
        && [ -s "$1/$K1.0" ] && [ -s "$1/$K2.0" ] \
        && grep -q "CLEAN $K1" "$1/journal" 2>/dev/null \
        && grep -q "CLEAN $K2" "$1/journal" 2>/dev/null
}

if [ -n "$hash" ] && [ "$(cat "$R/autoeq.hash" 2>/dev/null)" = "$hash" ]; then
    miss=
    for d in $DIRS; do
        [ -d "$d" ] || continue
        seeded "$d/cache/autoeq_http" || miss="$miss $d"
    done
    if [ -z "$miss" ]; then
        echo "OK 缓存已是最新（${count:-?} 个配置）"
        exit 0
    fi
    echo "需要补写：$miss"
fi

# ── 2. index.json.gz ──
gz=$TMP/index.json.gz
ok=
for i in 1 2 3 4; do
    fetch "$MIRROR/index.json.gz" "$gz" && ok=1 && break
    fetch "$BASE/index.json.gz" "$gz" && ok=1 && break
    sleep 3
done
[ -n "$ok" ] || { echo 'WARN 拉不到索引，保留现有缓存'; exit 0; }
gzip -t "$gz" 2>/dev/null || { echo 'WARN 索引不是完整的 gzip，放弃'; rm -f "$gz"; exit 0; }
got=$(gunzip -c "$gz" 2>/dev/null | md5sum | cut -d' ' -f1)
if [ -n "$hash" ] && [ "$got" != "$hash" ]; then
    echo "WARN 索引哈希对不上（$got != $hash），放弃"
    rm -f "$gz"
    exit 0
fi

# ── 3. 按 OkHttp 的缓存格式生成条目 ──
# <key>.0 是响应头（url/方法/vary 头/空行/状态行/头个数/头/空行），<key>.1 是原始响应体
#
# 格式必须和 App 自己写出来的完全一致，否则 OkHttp 读到就当条目损坏丢掉：
#   · vary 头个数要写 1 + "Accept-Encoding: gzip"（App 请求时带这个头，
#     vary 个数对不上 OkHttp 会判定缓存不匹配）
#   · 状态行是大写 "HTTP/1.1"（App 写的是大写，小写解析不了）
#   · content-length 写解压前的字节数（index 是 gzip 原文，按原文长度算）
build_head() { # $1 url  $2 body  $3 content-type  $4 输出
    local len
    len=$(wc -c < "$2" | tr -d ' ')
    printf '%s\n' "$1" GET 1 'Accept-Encoding: gzip' "" "HTTP/1.1 200 OK" 6 \
        "date: $(date -u '+%a, %d %b %Y %H:%M:%S GMT')" \
        'cache-control: public, max-age=31536000' \
        "content-type: $3" \
        "content-length: $len" \
        'content-encoding: identity' \
        'x-seeded-by: mio-dolby' "" > "$4"
}
build_head "$BASE/index.json.gz" "$gz" application/octet-stream "$TMP/$K1.0"
build_head "$BASE/metadata.json" "$meta" application/json "$TMP/$K2.0"
L1=$(wc -c < "$TMP/$K1.0" | tr -d ' ')
B1=$(wc -c < "$gz" | tr -d ' ')
L2=$(wc -c < "$TMP/$K2.0" | tr -d ' ')
B2=$(wc -c < "$meta" | tr -d ' ')

# journal 头的 appVersion 必须和 App 自己写的一致。App 建的是 201105，
# 之前写死 10040（UID），OkHttp 对不上就把整个缓存当无效清掉。
# 从 App 现有 journal 里读，读不到再用 201105。
AVER=201105
for d in $DIRS; do
    j="$d/cache/autoeq_http/journal"
    if [ -s "$j" ]; then
        v=$(sed -n '3p' "$j" 2>/dev/null)
        case "$v" in ''|*[!0-9]*) ;; *) AVER=$v; break ;; esac
    fi
done
printf '%s\n' 'libcore.io.DiskLruCache' 1 "$AVER" 2 \
    "CLEAN $K1 $L1 $B1" "CLEAN $K2 $L2 $B2" > "$TMP/journal"
echo "journal appVersion=$AVER"

# ── 4. 装进 App 的缓存目录 ──
# 先停掉 App，否则它拿着旧 journal，写进去也不会读到
"$BB" timeout -s TERM -k 1 10 am force-stop "$APP" >/dev/null 2>&1
sleep 1

# 逐个目录装：DE 是 App 真正读的那份，CE 留一份兜底。
# 装之前先清掉 App 自己下的缓存——它那份是坏的：请求带 Accept-Encoding: gzip，
# CDN 压完 OkHttp 把压缩字节存进 .1，头里却写 content-type: text/plain，
# App 把 gzip 字节当 JSON 解析直接失败；而且 cache-control 只有 max-age=300，
# 早过期 → 每次都回源，国内连不上 raw.githubusercontent.com → 永远空白。
install_to() { # $1 数据根目录
    local d=$1 c
    c="$d/cache/autoeq_http"
    [ -d "$d" ] || return 0
    own=$(stat -c '%u:%g' "$d/cache" 2>/dev/null)
    [ -n "$own" ] || own=$(stat -c '%u:%g' "$d" 2>/dev/null)
    lbl=$(stat -c '%C' "$d" 2>/dev/null)
    mkdir -p "$c" 2>/dev/null || { echo "WARN 建不了 $c"; return 0; }
    rm -f "$c"/*.0 "$c"/*.1 "$c"/journal 2>/dev/null
    cp -f "$TMP/$K1.0" "$c/$K1.0" && cp -f "$gz" "$c/$K1.1" \
        && cp -f "$TMP/$K2.0" "$c/$K2.0" && cp -f "$meta" "$c/$K2.1" \
        && cp -f "$TMP/journal" "$c/journal" || { echo "WARN 写入 $c 失败"; return 0; }
    [ -n "$own" ] && chown -R "$own" "$c" 2>/dev/null
    chmod 0771 "$c" 2>/dev/null
    chmod 0660 "$c"/* 2>/dev/null
    [ -n "$lbl" ] && chcon -R "$lbl" "$c" 2>/dev/null
    echo "已写入 $c"
}

for d in $DIRS; do install_to "$d"; done
[ -n "$hash" ] && echo "$hash" > "$R/autoeq.hash"
rm -f "$gz"
echo "OK 已预置 ${count:-?} 个 AutoEQ 配置（索引 $B1 字节，hash ${hash:-?}）"
