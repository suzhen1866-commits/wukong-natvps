#!/bin/sh
# Wukong VPS | Alpine (OpenRC) and Debian (systemd) NAT installer
# One sing-box process, plus cloudflared only for selection B.
set -eu
umask 077
BASE=/opt/natnode
CONF=/etc/natnode
PARAMS=$CONF/params
METRICS=127.0.0.1:20241
say() { printf '[Wukong VPS] %s\n' "$*"; }
die() { say "错误：$*" >&2; exit 1; }
banner() {
    printf '\n%s\n%s\n\n' '欢迎使用 Wukong VPS · NAT 小鸡一键安装' '轻量 NAT VPS，欢迎访问 https://wukongvps.cloud'
    printf '%s\n' 'A  VLESS + Reality（TCP）' 'B  Cloudflare 临时隧道（无需入站端口）' 'C  Hysteria 2（UDP）'
    printf '\n%s\n' '方括号内是默认值。直接回车采用默认值，输入其他内容即可修改。'
    printf '%s\n' "独立程序目录  $BASE/（sing-box、cloudflared）" "临时下载目录  $BASE/dl/（结束后清理本次下载）" "独立配置目录  $CONF/"
    printf '%s\n\n' '只管理 natnode 专用服务，不替换其他目录中的同名程序。'
}
ask() {
    printf '%s [%s]：' "$1" "$2" >&2
    IFS= read -r reply || die "无法读取输入，请先下载脚本再执行"
    printf '%s' "${reply:-$2}"
}
port() {
    case "$1" in ''|0*|*[!0-9]*|??????*) die "端口必须为 1 到 65535 的十进制数";; esac
    [ "$1" -le 65535 ] || die "端口不能大于 65535"
}
ipv4() {
    printf '%s\n' "$1" | awk -F. '
        NR!=1 || NF!=4 {bad=1}
        {for(i=1;i<=NF;i++) if ($i !~ /^[0-9]+$/ || length($i)>3 || $i+0>255 || $i ~ /^0[0-9]/) bad=1}
        END {exit (bad || NR!=1)}'
}
valid_host() {
    case "$1" in
        ''|[-.]*|*[!a-zA-Z0-9.-]*|*..*|*.) return 1 ;;
        *[!0-9.]*) printf '%s\n' "$1" | awk -F. '
            length>253 || NF<2 {exit 1}
            {for(i=1;i<=NF;i++) if (length($i)>63 || $i ~ /^-/ || $i ~ /-$/) exit 1}' ;;
        *) ipv4 "$1" ;;
    esac
}
host() {
    valid_host "$1" || die "请输入有效的 IPv4 或域名，不带协议、端口和路径"
}
detect_ipv4() {
    for endpoint in https://api.ipify.org https://ipv4.icanhazip.com; do
        ip=$(curl -q -4fsS --noproxy '*' --connect-timeout 3 --max-time 5 --max-filesize 64 "$endpoint" 2>/dev/null) || continue
        ipv4 "$ip" || continue
        case "$ip" in
            0.*|10.*|127.*|169.254.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*|22[4-9].*|23[0-9].*|24[0-9].*|25[0-5].*) continue ;;
        esac
        printf '%s' "$ip"
        return 0
    done
    return 1
}
public_address() {
    if detected=$(detect_ipv4); then
        say "自动检测到出口公网 IPv4：$detected" >&2
        if [ -n "$1" ] && [ "$1" != "$detected" ]; then
            say "上次使用 $1。若入站地址不同，请输入实际地址。" >&2
        fi
        choice=$(ask 'IP 是否正确？回车确认，输入 N 重填，或直接输入 IP / 域名' Y) || exit 1
        case "$choice" in
            y|Y|yes|YES) printf '%s' "$detected"; return ;;
            n|N|no|NO) ;;
            *) if valid_host "$choice"; then printf '%s' "$choice"; return; fi
               say '地址格式不正确，请重新输入。' >&2 ;;
        esac
    else
        say '未能自动检测公网 IPv4。' >&2
    fi
    while :; do
        manual=$(ask '请输入公网 IPv4 或域名' "$1") || exit 1
        if valid_host "$manual"; then printf '%s' "$manual"; return; fi
        say '请填写有效的 IPv4 或域名，不要带协议和端口。' >&2
    done
}
banner
if [ "${1:-}" = --help ]; then
    echo "sh remote-install.sh  交互安装。回车选全部，或输入 a、b、c 的组合，例如 a,b。"
    echo "sh remote-install.sh --info  查看链接。重装时以本次所选协议为准。"
    exit 0
fi
[ "$(id -u)" = 0 ] || die "需要 root 用户"
if [ "${1:-}" = --info ]; then
    [ -x /usr/local/bin/node-info ] || die "尚未安装"
    exec /usr/local/bin/node-info
fi
# Platform checks run before the installer creates files or contacts a service.
detect_os() {
    [ -r "$1" ] || die "无法读取 /etc/os-release"
    os_id=$(awk -F= '$1=="ID"{gsub(/["\047[:space:]]/,"",$2);print $2;exit}' "$1")
    case "$os_id" in
        alpine|debian) printf '%s\n' "$os_id" ;;
        *) die "仅支持 Alpine Linux 或 Debian" ;;
    esac
}
memory_bytes() {
    # Prefer the smaller of the container limit and visible physical memory.
    {
        awk '/^MemTotal:/{printf "%.0f\n",$2*1024}' "$1" 2>/dev/null || :
        shift
        for limit in "$@"; do
            if [ -r "$limit" ]; then cat "$limit"; fi
        done
    } | awk '/^[0-9]+$/ && $1+0>0 && $1+0<9007199254740992 {
        if(!m || $1+0<m)m=$1+0
    } END{printf "%.0f\n",m+0}'
}
check_memory() {
    [ "$1" = debian ] || return 0
    [ "$2" -gt 0 ] || die "无法确认 Debian 内存上限，未安装"
    [ "$2" -gt $((90 * 1048576)) ] || die "Debian 内存必须大于 90 MiB，当前约 $(( $2 / 1048576 )) MiB。请重装 Alpine 系统再执行脚本。"
}
# End platform helpers
OS=$(detect_os /etc/os-release)
MEM_BYTES=$(memory_bytes /proc/meminfo /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes /sys/fs/cgroup/memory.limit_in_bytes)
MEM_MAX_MB=$(( MEM_BYTES / 1048576 ))
check_memory "$OS" "$MEM_BYTES"
case "$OS" in
    alpine)
        command -v apk >/dev/null && command -v rc-service >/dev/null && command -v rc-update >/dev/null || die "Alpine 需要 apk 和 OpenRC"
        say "自动识别 Alpine Linux · OpenRC"
        LIBC=musl NODE_INIT=openrc ;;
    debian)
        command -v apt-get >/dev/null && command -v systemctl >/dev/null && [ -d /run/systemd/system ] || die "Debian 需要 apt 和运行中的 systemd"
        say "自动识别 Debian · systemd"
        LIBC=glibc NODE_INIT=systemd ;;
esac
case "$(uname -m)" in
    x86_64) ARCH=amd64
        CF_SHA=758796d8fdea3c095a6899865e50a7a80b99d12d63a6e0e881ac14dcb1da51c2 ;;
    aarch64) ARCH=arm64
        CF_SHA=4dcab96c353485a9b7f3919c2762f2875560553469460c821a696b6f16e2d947 ;;
    *) die "不支持的 CPU 架构" ;;
esac
case "$ARCH-$LIBC" in
    amd64-musl)  SB_SHA=95f82cd869cb8589c8f76964bfb9d6ec9eb60cfc16bcaf6ba9c16cba5378036e ;;
    arm64-musl)  SB_SHA=e3baa266d0cdc3e893802c49464455fc043cf0e2712946ea438d01aad2a0624a ;;
    amd64-glibc) SB_SHA=26299981d00bdacfd90e9da65f11af8a8e3f8c26f46f678a5ea3982d40db196f ;;
    arm64-glibc) SB_SHA=766ff3b868dff8fc6cc0020acddab960bedb47d1a375a302d24062e0dc12ff8f ;;
esac
if [ "$OS" = debian ]; then
    for component in singbox argo; do
        unit="/etc/systemd/system/natnode-$component.service"
        existing=$(systemctl show -p FragmentPath --value "natnode-$component.service" 2>/dev/null || :)
        [ -z "$existing" ] || [ "$existing" = "$unit" ] || die "服务名已占用：$existing"
        [ ! -L "$unit" ] || die "服务文件是符号链接：$unit"
        if [ -e "$unit" ]; then
            grep -Fxq "ExecStart=$BASE/run-$component.sh" "$unit" || die "已存在其他服务，未覆盖：$unit"
        fi
    done
fi
# Allow upgrades of the original Wukong layout, including a partial start.
legacy=0
if [ -f "$PARAMS" ] && [ -f "$BASE/run-singbox.sh" ] &&
   grep -Fq 'exec /opt/natnode/sing-box run -c /etc/natnode/config.json' "$BASE/run-singbox.sh" &&
   grep -Fq 'command="/opt/natnode/run-singbox.sh"' /etc/init.d/natnode-singbox 2>/dev/null; then
    legacy=1
fi
for path in "$BASE" "$CONF"; do
    [ ! -L "$path" ] || die "路径是符号链接，停止安装：$path"
    if [ -e "$path" ]; then
        [ -d "$path" ] && [ "$(stat -c %u "$path")" = 0 ] || die "目录不属于本安装器：$path"
        if [ "$legacy" = 0 ] && [ ! -f "$path/.wukong-natvps" ] && [ -n "$(ls -A "$path")" ]; then
            die "$path 已被其他文件占用，未覆盖。"
        fi
    fi
done
for path in "$BASE/dl" "$BASE/sing-box" "$BASE/cloudflared" "$BASE/run-singbox.sh" "$BASE/run-argo.sh" "$BASE/argo-status.sh" "$PARAMS" "$CONF/config.json" "$CONF/hy.key" "$CONF/hy.crt" /usr/local/bin/node-info /root/node-info.txt /etc/init.d/natnode-singbox /etc/init.d/natnode-argo /var/log/natnode-singbox.log /var/log/natnode-argo.log; do
    [ ! -L "$path" ] || die "发现冲突的符号链接，停止安装：$path"
done
for path in /etc/init.d/natnode-singbox /etc/init.d/natnode-argo /usr/local/bin/node-info /root/node-info.txt; do
    [ -e "$path" ] || continue
    case "$path" in
        */natnode-singbox) marker='command="/opt/natnode/run-singbox.sh"' ;;
        */natnode-argo) marker='command="/opt/natnode/run-argo.sh"' ;;
        */node-info) marker='. /etc/natnode/params' ;;
        *) marker='Wukong VPS · https://wukongvps.cloud' ;;
    esac
    grep -Fq "$marker" "$path" || die "已存在其他程序的文件，未覆盖：$path"
done
UUID='' PRIV='' PUB='' SID='' WS_PATH='' WS_PORT='' HY_PASS=''
[ ! -f "$PARAMS" ] || . "$PARAMS"
# Only interactive A/C installs need an address lookup.
DEFAULT_PORT=10000
MODE=interactive
case "$#" in
    0)
        [ ! -f "$PARAMS" ] || say "重装会停用未选择的协议，重新启动 B 会换临时域名。"
        default_tcp=${PUBLIC_PORT:-$DEFAULT_PORT}
        default_udp=${HY_PUBLIC:-$default_tcp}
        say "默认全选 A+B+C。端口为公网 → 内部：TCP $default_tcp → ${INNER_PORT:-$default_tcp}，UDP $default_udp → ${HY_PORT:-$default_udp}"
        CHOICE=$(ask '选择线路（回车全选，也可输入 a、b、c 或 a,b 等组合）' 'a,b,c')
        ADDR_DEFAULT=${SERVER_ADDR:-}
        SNI=${SNI:-www.microsoft.com}
        CF_ADDR=${CF_ADDR:-}
        NODE_NAME=${NODE_NAME:-WukongVPS}
        ;;
    6|9)
        MODE=batch
        INNER_PORT=$1 PUBLIC_PORT=$2 SERVER_ADDR=$3 SNI=$4 CF_ADDR=$5 NODE_NAME=$6
        [ "$CF_ADDR" != - ] || CF_ADDR=''
        CHOICE=${7:-a,b}
        HY_PORT=${8:-$DEFAULT_PORT} HY_PUBLIC=${9:-$DEFAULT_PORT}
        ;;
    *) die "参数错误，请用 sh remote-install.sh 交互安装" ;;
esac
CHOICE=$(printf '%s' "$CHOICE" | tr 'ABC' 'abc' | tr -d '[:space:]')
case "$CHOICE" in ''|,*|*,|*,,*|*[!abc,]*) die "请选择 a、b、c 或组合，例如 a,c";; esac
A=0 B=0 C=0
case "$CHOICE" in *a*) A=1;; esac
case "$CHOICE" in *b*) B=1;; esac
case "$CHOICE" in *c*) C=1;; esac
if [ "$MODE" = interactive ]; then
    if [ "$A$C" != 00 ]; then
        SERVER_ADDR=$(public_address "$ADDR_DEFAULT")
        host "$SERVER_ADDR"
        say "请按实际端口映射填写，不要占用 SSH。直接回车采用默认值。"
    fi
    if [ "$A" = 1 ]; then
        PUBLIC_PORT=$(ask 'A · TCP 公网端口' "${PUBLIC_PORT:-$DEFAULT_PORT}")
        INNER_PORT=$(ask 'A · TCP 内部端口' "${INNER_PORT:-$PUBLIC_PORT}")
    fi
    if [ "$C" = 1 ]; then
        HY_PUBLIC=$(ask 'C · UDP 公网端口' "${HY_PUBLIC:-${PUBLIC_PORT:-$DEFAULT_PORT}}")
        HY_PORT=$(ask 'C · UDP 内部端口' "${HY_PORT:-$HY_PUBLIC}")
    fi
fi
SERVER_ADDR=${SERVER_ADDR:-} INNER_PORT=${INNER_PORT:-} PUBLIC_PORT=${PUBLIC_PORT:-}
HY_PORT=${HY_PORT:-} HY_PUBLIC=${HY_PUBLIC:-}
[ "$A$C" = 00 ] || host "$SERVER_ADDR"
host "$SNI"
[ -z "$CF_ADDR" ] || host "$CF_ADDR"
case "$NODE_NAME" in ''|*[!A-Za-z0-9._-]*) die '名称仅支持英文字母、数字、点、横线或下划线';; esac
if [ "$A" = 1 ]; then
    port "$INNER_PORT"; port "$PUBLIC_PORT"
    [ "$INNER_PORT" != 22 ] || die "TCP 内部端口 22 用于 SSH"
    [ "$B" = 0 ] || [ "$INNER_PORT" != 20241 ] || die "TCP 20241 用于本地隧道状态"
    say "A · TCP $PUBLIC_PORT → $INNER_PORT"
fi
[ "$B" = 0 ] || say "B · Cloudflare 临时隧道，无需入站映射"
if [ "$C" = 1 ]; then
    port "$HY_PORT"; port "$HY_PUBLIC"
    say "C · UDP $HY_PUBLIC → $HY_PORT"
fi
mkdir -p "$BASE/dl" "$CONF" /usr/local/bin
touch "$BASE/.wukong-natvps" "$CONF/.wukong-natvps"
chmod 700 "$BASE/dl" "$CONF"
export TMPDIR="$BASE/dl"
stage=$(mktemp -d "$TMPDIR/install.XXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' INT TERM HUP
ensure_tools() {
    set --
    if ! command -v curl >/dev/null || [ ! -s /etc/ssl/certs/ca-certificates.crt ]; then
        set -- "$@" ca-certificates curl
    fi
    if [ "$C" = 1 ] && ! command -v openssl >/dev/null; then set -- "$@" openssl; fi
    [ "$#" -gt 0 ] || return 0
    if [ "$OS" = alpine ]; then
        apk add --no-cache "$@" >/dev/null
    else
        export DEBIAN_FRONTEND=noninteractive
        apt-get -o Acquire::Languages=none update -qq
        apt-get -o Acquire::Languages=none install -y --no-install-recommends "$@" >/dev/null
    fi
}
ensure_tools
download() {
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --retry 3 -o "$stage/$1" "$2" || die "下载 $1 失败"
    printf '%s  %s\n' "$3" "$stage/$1" | sha256sum -c - >/dev/null || die "$1 SHA-256 校验失败"
}
SB_VER=1.14.11
CF_VER=2026.12.2
# The extracted binary is cached with a root-only manifest bound to the verified archive digest.
if [ -x "$BASE/sing-box" ] && [ -s "$CONF/sb-$SB_SHA.sha256" ] && sha256sum -c "$CONF/sb-$SB_SHA.sha256" >/dev/null 2>&1; then
    say "复用已校验的 sing-box $SB_VER"
    ln "$BASE/sing-box" "$stage/sing-box"
else
say "下载并校验 sing-box $SB_VER"
download sb.tar.gz "https://github.com/SagerNet/sing-box/releases/download/v$SB_VER/sing-box-$SB_VER-linux-$ARCH-$LIBC.tar.gz" "$SB_SHA"
tar --no-same-owner -xzf "$stage/sb.tar.gz" -C "$stage"
mv "$stage"/sing-box-*/sing-box "$stage/sing-box"
chmod 755 "$stage/sing-box"
fi
if [ "$B" = 1 ] && ! printf '%s  %s\n' "$CF_SHA" "$BASE/cloudflared" | sha256sum -c - >/dev/null 2>&1; then
    say "下载并校验 cloudflared $CF_VER"
    download cloudflared "https://github.com/cloudflare/cloudflared/releases/download/$CF_VER/cloudflared-linux-$ARCH" "$CF_SHA"
    chmod 755 "$stage/cloudflared"
    "$stage/cloudflared" --version >/dev/null
fi

if [ "$A$B" != 00 ]; then
    [ -n "$UUID" ] || UUID=$("$stage/sing-box" generate uuid)
fi
if [ "$A" = 1 ]; then
if [ -z "$PRIV" ] || [ -z "$PUB" ]; then
    KP=$("$stage/sing-box" generate reality-keypair)
    PRIV=$(echo "$KP" | awk -F': *' '/PrivateKey/ {print $2}')
    PUB=$(echo "$KP" | awk -F': *' '/PublicKey/ {print $2}')
fi
[ -n "$PRIV" ] && [ -n "$PUB" ] || die "生成 Reality 密钥失败"
[ -n "$SID" ] || SID=$("$stage/sing-box" generate rand --hex 8)
fi
if [ "$B" = 1 ]; then
[ -n "$WS_PATH" ] || WS_PATH="/$("$stage/sing-box" generate rand --hex 6)"
if [ -z "$WS_PORT" ] || [ "$WS_PORT" = 20241 ] || [ "$WS_PORT" = "$INNER_PORT" ]; then
    WS_PORT=$(( $(od -An -N2 -tu2 /dev/urandom | tr -d ' ') % 10000 + 20000 ))
    while [ "$WS_PORT" = "$INNER_PORT" ] || [ "$WS_PORT" = 20241 ]; do WS_PORT=$((WS_PORT + 1)); done
fi

fi
if [ "$C" = 1 ]; then
    [ -n "$HY_PASS" ] || HY_PASS=$(openssl rand -hex 24)
    if [ ! -s "$CONF/hy.key" ] || [ ! -s "$CONF/hy.crt" ] || ! openssl x509 -in "$CONF/hy.crt" -noout -checkend 86400 >/dev/null; then
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
            -subj /CN=hy2.natnode.invalid -addext 'subjectAltName=DNS:hy2.natnode.invalid' \
            -keyout "$stage/hy.key" -out "$stage/hy.crt"
        mv "$stage/hy.key" "$CONF/hy.key"
        mv "$stage/hy.crt" "$CONF/hy.crt"
    fi
    HY_PIN=$(openssl x509 -in "$CONF/hy.crt" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr A-F a-f)
    [ "${#HY_PIN}" = 64 ] || die "证书指纹生成失败"
fi
say "校验 sing-box 配置"
{
cat <<EOF
{
  "log": {"level":"warn","timestamp":true},
  "inbounds": [
EOF
sep=''
if [ "$A" = 1 ]; then
cat <<EOF
    {
      "type": "vless",
      "tag": "reality-in",
      "listen": "0.0.0.0",
      "listen_port": $INNER_PORT,
      "users": [ { "uuid": "$UUID", "flow": "xtls-rprx-vision" } ],
      "tls": {
        "enabled": true,
        "server_name": "$SNI",
        "reality": {
          "enabled": true,
          "handshake": { "server": "$SNI", "server_port": 443 },
          "private_key": "$PRIV",
          "short_id": [ "$SID" ]
        }
      }
    }
EOF
sep=','
fi
if [ "$B" = 1 ]; then
printf '%s' "$sep"
cat <<EOF
    {
      "type": "vless",
      "tag": "argo-ws-in",
      "listen": "127.0.0.1",
      "listen_port": $WS_PORT,
      "users": [ { "uuid": "$UUID" } ],
      "transport": { "type": "ws", "path": "$WS_PATH" }
    }
EOF
sep=','
fi
if [ "$C" = 1 ]; then
printf '%s' "$sep"
cat <<EOF
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "0.0.0.0",
      "listen_port": $HY_PORT,
      "users": [{"password":"$HY_PASS"}],
      "tls": {"enabled":true,"certificate_path":"$CONF/hy.crt","key_path":"$CONF/hy.key"}
    }
EOF
fi
cat <<EOF
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ]
}
EOF
} > "$stage/config.json"
"$stage/sing-box" check -c "$stage/config.json" || die "sing-box 配置检查失败"
cat > "$stage/params" <<EOF
A='$A'
B='$B'
C='$C'
HY_PORT='$HY_PORT'
HY_PUBLIC='$HY_PUBLIC'
HY_PASS='$HY_PASS'
HY_PIN='${HY_PIN:-}'
UUID='$UUID'
PRIV='$PRIV'
PUB='$PUB'
SID='$SID'
WS_PATH='$WS_PATH'
WS_PORT='$WS_PORT'
INNER_PORT='$INNER_PORT'
PUBLIC_PORT='$PUBLIC_PORT'
SERVER_ADDR='$SERVER_ADDR'
SNI='$SNI'
CF_ADDR='$CF_ADDR'
NODE_NAME='$NODE_NAME'
METRICS='$METRICS'
NODE_INIT='$NODE_INIT'
EOF
# Only replace the previous setup once the downloads and configuration have passed validation.
for svc in natnode-argo natnode-singbox; do
    if [ "$OS" = debian ]; then
        if [ -f "/etc/systemd/system/$svc.service" ]; then
            systemctl stop "$svc.service"
            if [ "$B" = 0 ] && [ "$svc" = natnode-argo ]; then systemctl disable "$svc.service"; fi
        fi
    elif [ -x "/etc/init.d/$svc" ]; then
        rc-service "$svc" stop >/dev/null 2>&1 || true
    fi
done
if [ "$OS" = alpine ] && [ "$B" = 0 ] && [ -e /etc/runlevels/default/natnode-argo ]; then
    rc-update del natnode-argo default >/dev/null
fi
if ! [ "$stage/sing-box" -ef "$BASE/sing-box" ]; then
    mv -f "$stage/sing-box" "$BASE/sing-box"
    sha256sum "$BASE/sing-box" > "$CONF/sb-$SB_SHA.sha256"
fi
chown 0:0 "$BASE/sing-box"
if [ -f "$stage/cloudflared" ]; then mv -f "$stage/cloudflared" "$BASE/cloudflared"; fi
mv -f "$stage/config.json" "$CONF/config.json"
mv -f "$stage/params" "$PARAMS"
chmod 600 "$PARAMS" "$CONF/config.json"
# ── 内存限制：小鸡内存小（64M~128M），两个 Go 程序都要设软上限 ─────────────
# GOMEMLIMIT 让 Go 在接近上限时加紧回收内存；额度取小鸡内存上限的 1/4，最少 12M、最多 64M。
if [ "$MEM_MAX_MB" -gt 0 ]; then GO_LIMIT_MB=$(( MEM_MAX_MB / 4 )); else GO_LIMIT_MB=64; fi
[ "$GO_LIMIT_MB" -lt 12 ] && GO_LIMIT_MB=12
[ "$GO_LIMIT_MB" -gt 64 ] && GO_LIMIT_MB=64
SMALL=0
GO_EXTRA=""
GO_GC=50
if [ "$MEM_MAX_MB" -gt 0 ] && [ "$MEM_MAX_MB" -lt 96 ]; then
    SMALL=1
    # Limit THP on Go heaps only. Never change the host-wide kernel setting.
    GO_LIMIT_MB=12
    GO_GC=40
    GO_EXTRA=" GOMAXPROCS=1 GODEBUG=disablethp=1"
    say "低内存模式：减少 Go 堆大页占用，按需分阶段启动。"
fi
say "内存上限 ${MEM_MAX_MB} MiB（0 表示未限制），每个 Go 进程的软目标 ${GO_LIMIT_MB} MiB"

cat > "$BASE/run-singbox.sh" <<EOF
#!/bin/sh
# 内存真不够时让系统优先杀 sing-box（5 秒后自动拉起，链接不变），保住隧道（隧道一重启域名就变）
{ echo 500 > /proc/self/oom_score_adj; } 2>/dev/null || true
export GOMEMLIMIT=${GO_LIMIT_MB}MiB GOGC=${GO_GC}${GO_EXTRA}
exec $BASE/sing-box run -c $CONF/config.json
EOF
if [ "$B" = 1 ]; then
cat > "$BASE/run-argo.sh" <<EOF
#!/bin/sh
{ echo -500 > /proc/self/oom_score_adj; } 2>/dev/null || true
export GOMEMLIMIT=${GO_LIMIT_MB}MiB GOGC=${GO_GC}${GO_EXTRA}
if [ "$OS" = debian ]; then sleep \$(( \$(od -An -N1 -tu1 /dev/urandom | tr -d ' ') % 21 )); fi
exec $BASE/cloudflared tunnel --no-autoupdate --edge-ip-version auto --protocol http2 --ha-connections 2 --metrics $METRICS --loglevel warn --url http://127.0.0.1:$WS_PORT
EOF
chmod 755 "$BASE/run-argo.sh"
fi
chmod 755 "$BASE/run-singbox.sh"

say "注册开机自启服务"
if [ "$OS" = debian ]; then
    write_unit() {
        cat > "$stage/natnode-$1.service" <<EOF
[Unit]
Description=Wukong VPS natnode $1
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
UMask=0077
ExecStart=$BASE/run-$1.sh
Restart=always
RestartSec=$2
StandardOutput=append:/var/log/natnode-$1.log
StandardError=inherit

[Install]
WantedBy=multi-user.target
EOF
        install -m 0644 "$stage/natnode-$1.service" "/etc/systemd/system/natnode-$1.service"
    }
    write_unit singbox 5
    if [ "$B" = 1 ]; then write_unit argo 30; fi
    systemctl daemon-reload
    systemctl enable natnode-singbox.service
    if [ "$B" = 1 ]; then systemctl enable natnode-argo.service; fi
else
# ── OpenRC 服务（崩溃自动拉起，开机自启） ──────────────────────────────────
cat > /etc/init.d/natnode-singbox <<'EOF'
#!/sbin/openrc-run
description="Wukong VPS: sing-box (natnode)"
supervisor=supervise-daemon
command="/opt/natnode/run-singbox.sh"
respawn_delay=5
respawn_max=0
output_log="/var/log/natnode-singbox.log"
error_log="/var/log/natnode-singbox.log"
depend() { after net; }
EOF
if [ "$B" = 1 ]; then
cat > /etc/init.d/natnode-argo <<EOF
#!/sbin/openrc-run
description="cloudflared quick tunnel (natnode)"
supervisor=supervise-daemon
command="/opt/natnode/run-argo.sh"
# 同一母鸡上的小鸡共用一个公网 IP，Cloudflare 会对频繁创建临时隧道返回 429。
# 启动前随机等 0~20 秒错开，失败后 30 秒再重试，避免母鸡重启时所有小鸡一起挤。
respawn_delay=30
respawn_max=0
output_log="/var/log/natnode-argo.log"
error_log="/var/log/natnode-argo.log"
depend() { after net; }
start_pre() { sleep \$(( \$(od -An -N1 -tu1 /dev/urandom | tr -d ' ') % 21 )); }
EOF
chmod 755 /etc/init.d/natnode-argo
fi
chmod 755 /etc/init.d/natnode-singbox
rc-update add natnode-singbox default >/dev/null
if [ "$B" = 1 ]; then rc-update add natnode-argo default >/dev/null; fi

fi

# Keep probes small on Alpine. The monotonic deadline includes probe and startup time.
cat > "$BASE/argo-status.sh" <<'PROBES'
service_active() {
    if [ "$NODE_INIT" = systemd ]; then
        systemctl is-active --quiet natnode-singbox.service
    else
        rc-service natnode-singbox status >/dev/null 2>&1
    fi
}
now_s() {
    read -r seconds rest < /proc/uptime
    echo "${seconds%%.*}"
}
metric() {
    if command -v busybox >/dev/null 2>&1; then
        busybox wget -T 2 -qO- "http://$METRICS/$1" 2>/dev/null
    else
        curl -fs --max-time 2 "http://$METRICS/$1" 2>/dev/null
    fi
}
argo_host() {
    metric ready >/dev/null || return 1
    tunnel_name=$(metric quicktunnel | sed -n 's/.*"hostname"[[:space:]]*:[[:space:]]*"\([a-z0-9-][a-z0-9-]*\.trycloudflare\.com\)".*/\1/p' | head -1)
    [ -n "$tunnel_name" ] || return 1
    # The local connector can be ready before its temporary DNS record exists.
    if [ -z "$CF_ADDR" ]; then
        timeout 4 getent hosts "$tunnel_name" >/dev/null 2>&1 || return 1
    fi
    printf '%s\n' "$tunnel_name"
}
wait_argo() {
    while [ "$(now_s)" -lt "$1" ]; do
        if current_host=$(argo_host) && [ -n "$current_host" ]; then return 0; fi
        [ "$(now_s)" -lt "$1" ] || break
        sleep 2
    done
    return 1
}
PROBES
. "$BASE/argo-status.sh"
cat > "$stage/node-info" <<'EOF'
#!/bin/sh
set -eu
umask 077
. /etc/natnode/params
. /opt/natnode/argo-status.sh
{
    echo "===== Wukong VPS · https://wukongvps.cloud ====="
    if ! service_active; then
        echo "提示：sing-box 未运行，以下仅为配置信息。请检查服务状态。"
    fi
    echo "链接包含登录凭据，请妥善保管。再次查看请运行 node-info"
    if [ "$A" = 1 ]; then
        echo "A · VLESS + Reality · TCP $PUBLIC_PORT → $INNER_PORT"
        echo "vless://$UUID@$SERVER_ADDR:$PUBLIC_PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp#$NODE_NAME-Reality"
    fi
    if [ "$B" = 1 ]; then
        echo "B · VLESS + WS + TLS · 临时隧道重启后请重新获取链接"
        HOST=$(argo_host) || HOST=''
        if [ -n "$HOST" ]; then
            ADDR="${CF_ADDR:-$HOST}"
            P=$(printf '%s' "$WS_PATH" | sed 's#/#%2F#g')
            echo "vless://$UUID@$ADDR:443?encryption=none&security=tls&sni=$HOST&fp=chrome&type=ws&host=$HOST&path=$P#$NODE_NAME-Argo"
        else
            echo "隧道或域名解析尚未就绪，稍后运行 node-info。日志 /var/log/natnode-argo.log"
        fi
    fi
    if [ "$C" = 1 ]; then
        echo "C · Hysteria 2 · UDP $HY_PUBLIC → $HY_PORT"
        echo "hysteria2://$HY_PASS@$SERVER_ADDR:$HY_PUBLIC/?sni=hy2.natnode.invalid&insecure=1&pinSHA256=$HY_PIN#$NODE_NAME-HY2"
        echo "请使用支持 pinSHA256 的客户端，核对自签名证书指纹。"
    fi
} | tee /root/node-info.txt
chmod 600 /root/node-info.txt
EOF
chmod 755 "$stage/node-info"
mv -f "$stage/node-info" /usr/local/bin/node-info
say "已安装 node-info。正在启动服务，请等待安装完成。"
start_node() {
    if [ "$OS" = debian ]; then systemctl start "$1.service"; else rc-service "$1" start; fi
}
start_tunnel() {
    start_node natnode-argo >/dev/null || say "隧道启动失败，其他线路会继续启动。请检查 /var/log/natnode-argo.log"
}
DEADLINE=$(( $(now_s) + 150 ))
if [ "$B" = 1 ] && [ "$SMALL" = 1 ]; then
    start_tunnel
    wait_argo "$(( $(now_s) + 35 ))" || say "隧道仍在申请，先启动直连服务"
fi
start_node natnode-singbox >/dev/null || die "sing-box 启动失败，请检查 /var/log/natnode-singbox.log。可运行 node-info 查看配置。"
if [ "$B" = 1 ] && [ "$SMALL" = 0 ]; then start_tunnel; fi
if [ "$B" = 1 ]; then say "正在确认隧道及域名，请等待（含启动最多约 150 秒）。"; fi
# ── 等待隧道就绪 ────────────────────────────────────────────────────────────
if [ "$B" = 1 ] && ! wait_argo "$DEADLINE" && [ -z "$(argo_host || true)" ]; then
    if metric ready >/dev/null && [ -z "$CF_ADDR" ]; then
        say "隧道已连接，但临时域名尚未解析。稍后用 node-info 查看，其他已启动的线路不受影响。"
    else
        say "隧道仍未就绪，稍后用 node-info 取最新链接"
    fi
    if tail -n 5 /var/log/natnode-argo.log 2>/dev/null | grep -q 'status 429'; then
        say "近期日志出现 Cloudflare 429，等待后台重试，勿反复重装"
    fi
    if [ -r /sys/fs/cgroup/io.pressure ]; then
        awk '/^full / {split($2, a, "="); if (a[2]+0 > 20) print "[natnode] 磁盘等待过高，请检查内存压力和磁盘限速"}' /sys/fs/cgroup/io.pressure
    fi
fi

# Check IPv4 sockets in the current network namespace on both systems.
listening() {
    awk -v ip="$2" -v port="$3" -v state="$4" '
        $2==sprintf("%s:%04X",ip,port) && $4==state {found=1}
        END{exit !found}' "/proc/net/$1"
}
ready() {
    service_active || return 1
    [ "$A" = 0 ] || listening tcp 00000000 "$INNER_PORT" 0A || return 1
    [ "$B" = 0 ] || listening tcp 0100007F "$WS_PORT" 0A || return 1
    [ "$C" = 0 ] || listening udp 00000000 "$HY_PORT" 07 || return 1
    return 0
}
END=$(( $(now_s) + 20 ))
until ready; do
    [ "$(now_s)" -lt "$END" ] || die "服务未能监听所选端口，请检查端口占用及 /var/log/natnode-singbox.log"
    sleep 1
done

echo "@@NATNODE-BEGIN@@"
/usr/local/bin/node-info
echo "@@NATNODE-END@@"

# ── 内存占用 ────────────────────────────────────────────────────────────────
for p in sing-box cloudflared; do
    pid=$(pidof "$p" 2>/dev/null | awk '{print $1}')
    [ -n "$pid" ] && say "$p 内存（RSS）: $(awk '/VmRSS/ {print $2 " " $3}' "/proc/$pid/status")"
done
if [ -r /sys/fs/cgroup/memory.current ]; then
    cur=$(( $(cat /sys/fs/cgroup/memory.current) / 1048576 ))
    max=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
    [ "$max" = max ] || max="$(( max / 1048576 ))M"
    say "小鸡总内存占用: ${cur}M / 上限 ${max}"
fi
