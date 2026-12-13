#!/system/bin/sh
# 给杜比 App 的 AutoEQ 预置索引——直接写 App 自己的文件缓存。
#
# 【为什么不再写 OkHttp 磁盘缓存】12-13 在设备上实测出来的根因：
#   App 拉索引走的是 java.net.HttpURLConnection，调用是
#     fetchString(index.json.gz, forceRefresh = true, isGzipped = false)
#   · forceRefresh=true → 请求头带 "Cache-Control: no-cache"，OkHttp 一定回源，
#     预置进去的缓存条目永远不会被命中（设备 journal 里 index 那条从来没有 READ，
#     只有 metadata 有 READ）；
#   · isGzipped=false → App 按文本读响应体，而索引本身是 .gz，
#     就算命中缓存，App 拿到的也是 gzip 二进制，JSON 解析必然失败。
#   所以"按 OkHttp 格式预置缓存"这条路对索引是无效的。之前列表能出来纯属侥幸：
#   12-12 20:44 那次网络恰好通了，App 自己把索引存进了 files/autoeq/index.json。
#
# 【App 真正的读取路径】（AutoEqRepository.initialize）
#   1. AutoEqCache.loadIndex() 读 <filesDir>/autoeq/index.json → 列表数据；
#   2. 再拉 metadata.json 比对 indexHash，本地索引非空且哈希一致就直接用，不再下载。
#   第 1 步没文件就必然去 raw.githubusercontent.com 下载索引，国内基本连不上，
#   App 自己不重试 → 列表永远空白。
#
# 所以这里把解压后的 index.json 和 metadata.json 直接写进 <filesDir>/autoeq/，
# 用 jsdelivr 镜像下载，装完离线可用。
# App 数据被清、重装、换 uid 之后文件会没，guard.sh 发现缺失会再补写一次。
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

# App 的数据目录可能在 DE（/data/user_de/0）也可能在 CE（/data/user/0）。
# 实测这个 App 用的是 DE，两个都写，DE 为主。
DIRS="/data/user_de/0/$APP /data/user/0/$APP"

[ -d "/data/user/0/$APP" ] || [ -d "/data/user_de/0/$APP" ] || {
    echo 'SKIP App 数据目录不存在（还没装或没启动过）'; exit 0; }
mkdir -p "$TMP" || exit 0

fetch() { # $1 url  $2 输出文件
    curl -sS -L --connect-timeout 8 -m 90 -o "$2" "$1" 2>/dev/null && [ -s "$2" ]
}

# ── 1. metadata.json（100 多字节，用来判断索引有没有更新）──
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
[ -n "$hash" ] || { echo 'WARN metadata 里读不到 indexHash，放弃'; exit 0; }

# "已是最新"必须按 App 真正会读的目录判断：文件在、且里面记的 indexHash 就是当前这个。
seeded() { # $1 数据根目录
    [ -s "$1/files/autoeq/index.json" ] || return 1
    [ -s "$1/files/autoeq/metadata.json" ] || return 1
    [ "$(wc -c < "$1/files/autoeq/index.json" 2>/dev/null || echo 0)" -gt 100000 ] || return 1
    grep -q "\"indexHash\"[[:space:]]*:[[:space:]]*\"$hash\"" "$1/files/autoeq/metadata.json" 2>/dev/null
}

if [ "$(cat "$R/autoeq.hash" 2>/dev/null)" = "$hash" ]; then
    miss=
    for d in $DIRS; do
        [ -d "$d" ] || continue
        seeded "$d" || miss="$miss $d"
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
idx=$TMP/index.json
gunzip -c "$gz" > "$idx" 2>/dev/null || { echo 'WARN 索引解压失败，放弃'; rm -f "$gz" "$idx"; exit 0; }
# indexHash 就是解压后 index.json 的 md5，对不上说明镜像内容不一致，宁可不写
got=$(md5sum < "$idx" | cut -d' ' -f1)
if [ "$got" != "$hash" ]; then
    echo "WARN 索引哈希对不上（$got != $hash），放弃"
    rm -f "$gz" "$idx"
    exit 0
fi
size=$(wc -c < "$idx" | tr -d ' ')

# ── 3. 写进 App 自己的文件缓存 ──
# App 用 org.json 解析，空白和字段顺序都无所谓，但 id / name / searchKey 必须有，
# 上游索引本来就齐。写之前先停掉 App，免得它正读着旧文件。
"$BB" timeout -s TERM -k 1 10 am force-stop "$APP" >/dev/null 2>&1
sleep 1

install_to() { # $1 数据根目录
    local d=$1 a own lbl
    [ -d "$d" ] || return 0
    a="$d/files/autoeq"
    own=$(stat -c '%u:%g' "$d/files" 2>/dev/null)
    [ -n "$own" ] || own=$(stat -c '%u:%g' "$d" 2>/dev/null)
    lbl=$(stat -c '%C' "$d/files" 2>/dev/null)
    [ -n "$lbl" ] || lbl=$(stat -c '%C' "$d" 2>/dev/null)
    mkdir -p "$a/profiles" 2>/dev/null || { echo "WARN 建不了 $a"; return 0; }
    # 先写临时文件再改名，避免写一半被 App 读到
    if cp -f "$idx" "$a/index.json.tmp" && cp -f "$meta" "$a/metadata.json.tmp" \
        && mv -f "$a/index.json.tmp" "$a/index.json" \
        && mv -f "$a/metadata.json.tmp" "$a/metadata.json"; then
        :
    else
        echo "WARN 写入 $a 失败"
        rm -f "$a/index.json.tmp" "$a/metadata.json.tmp" 2>/dev/null
        return 0
    fi
    [ -n "$own" ] && chown -R "$own" "$a" 2>/dev/null
    chmod 0700 "$a" "$a/profiles" 2>/dev/null
    chmod 0600 "$a/index.json" "$a/metadata.json" 2>/dev/null
    [ -n "$lbl" ] && chcon -R "$lbl" "$a" 2>/dev/null
    echo "已写入 $a"
}

for d in $DIRS; do install_to "$d"; done
echo "$hash" > "$R/autoeq.hash"
rm -f "$gz" "$idx" "$meta"
echo "OK 已预置 ${count:-?} 个 AutoEQ 配置（索引 $size 字节，hash $hash）"
