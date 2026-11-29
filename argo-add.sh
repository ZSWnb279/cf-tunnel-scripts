#!/usr/bin/env bash
set -Eeuo pipefail

BASE_DIR="/var/lib/cf-quick-tunnels"

log() {
    printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

die() {
    printf '错误：%s\n' "$*" >&2
    exit 1
}

require_root() {
    [[ "${EUID}" -eq 0 ]] || die "请使用 root 用户运行。"
}

find_cloudflared() {
    local candidate=""
    local machine
    machine="$(uname -m)"

    if [[ -x /usr/local/x-ui/cloudflared ]]; then
        candidate="/usr/local/x-ui/cloudflared"
    elif command -v cloudflared >/dev/null 2>&1; then
        candidate="$(command -v cloudflared)"
    elif [[ -x /usr/local/bin/cloudflared ]]; then
        candidate="/usr/local/bin/cloudflared"
    elif [[ -x /usr/local/bin/cloudflared-quick ]]; then
        candidate="/usr/local/bin/cloudflared-quick"
    fi

    if [[ -n "$candidate" ]]; then
        printf '%s\n' "$candidate"
        return 0
    fi

    command -v curl >/dev/null 2>&1 || die "找不到 cloudflared，而且系统没有 curl。"

    local arch
    case "$machine" in
        x86_64) arch="amd64" ;;
        aarch64|arm64) arch="arm64" ;;
        *)
            die "暂不支持系统架构：$machine"
            ;;
    esac

    candidate="/usr/local/bin/cloudflared-quick"
    log "正在下载 cloudflared（${arch}）……" >&2
    curl -fL --retry 3 \
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}" \
        -o "$candidate" >&2 || die "cloudflared 下载失败。"
    chmod 755 "$candidate"
    printf '%s\n' "$candidate"
}

check_port() {
    local port="$1"
    if ! bash -c ":</dev/tcp/127.0.0.1/${port}" 2>/dev/null; then
        die "127.0.0.1:${port} 无法连接。请先启动该端口对应的本地服务。"
    fi
}

add_tunnel() {
    local port="${1:-}"
    [[ "$port" =~ ^[0-9]+$ ]] || die "用法：argo-add add PORT"
    (( port >= 1 && port <= 65535 )) || die "端口必须在 1 到 65535 之间。"

    check_port "$port"

    local cf_bin
    cf_bin="$(find_cloudflared)"

    mkdir -p "$BASE_DIR"
    chmod 700 "$BASE_DIR"

    local tunnel_dir
    tunnel_dir="$(mktemp -d "${BASE_DIR}/tunnel-${port}-XXXXXX")"
    mkdir -p "${tunnel_dir}/home"
    printf '%s\n' "$port" > "${tunnel_dir}/port"
    printf '%s\n' "$cf_bin" > "${tunnel_dir}/binary"

    log "正在启动 Quick Tunnel：127.0.0.1:${port}"
    HOME="${tunnel_dir}/home" nohup "$cf_bin" tunnel \
        --url "http://127.0.0.1:${port}" \
        --edge-ip-version auto \
        --no-autoupdate \
        --protocol http2 \
        > "${tunnel_dir}/cloudflared.log" 2>&1 < /dev/null &

    local pid=$!
    printf '%s\n' "$pid" > "${tunnel_dir}/pid"

    local domain=""
    local attempt
    for ((attempt = 1; attempt <= 60; attempt++)); do
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi

        domain="$(grep -Eo 'https://[A-Za-z0-9-]+\.trycloudflare\.com' \
            "${tunnel_dir}/cloudflared.log" 2>/dev/null | head -n 1 || true)"
        if [[ -n "$domain" ]]; then
            break
        fi
        sleep 1
    done

    if [[ -n "$domain" ]]; then
        printf '%s\n' "$domain" > "${tunnel_dir}/domain"
        log "Tunnel 创建成功"
        printf '端口：%s\n域名：%s\n进程 PID：%s\nTunnel ID：%s\n日志：%s\n' \
            "$port" "$domain" "$pid" "$(basename "$tunnel_dir")" \
            "${tunnel_dir}/cloudflared.log"
        return 0
    fi

    log "未能在 60 秒内获取域名。日志如下："
    tail -n 40 "${tunnel_dir}/cloudflared.log" 2>/dev/null || true
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
    fi
    die "Tunnel 创建失败。失败目录和日志已保留：${tunnel_dir}"
}

list_tunnels() {
    mkdir -p "$BASE_DIR"
    local found=0
    local dir pid port domain status

    printf '%s\n' "========== Quick Tunnel 列表 =========="
    for dir in "${BASE_DIR}"/tunnel-*; do
        [[ -d "$dir" ]] || continue
        found=1
        port="$(cat "${dir}/port" 2>/dev/null || printf '?')"
        pid="$(cat "${dir}/pid" 2>/dev/null || printf '?')"
        domain="$(cat "${dir}/domain" 2>/dev/null || printf '尚未获取')"

        if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
            status="运行中"
        else
            status="已停止"
        fi

        printf '\nID：%s\n端口：%s\n域名：%s\nPID：%s\n状态：%s\n' \
            "$(basename "$dir")" "$port" "$domain" "$pid" "$status"
    done

    (( found == 1 )) || printf '%s\n' "目前没有记录。"
    printf '%s\n' "======================================="
}

stop_tunnel() {
    local id="${1:-}"
    [[ -n "$id" && "$id" != */* && "$id" != "." && "$id" != ".." ]] \
        || die "用法：argo-add stop TUNNEL_ID"

    local dir="${BASE_DIR}/${id}"
    [[ -d "$dir" ]] || die "找不到 Tunnel：${id}"

    local pid
    pid="$(cat "${dir}/pid" 2>/dev/null || true)"

    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        local command_line
        command_line="$(ps -p "$pid" -o args= 2>/dev/null || true)"
        [[ "$command_line" == *cloudflared* && "$command_line" == *tunnel* ]] \
            || die "PID ${pid} 不像是 cloudflared tunnel，拒绝停止。"

        kill "$pid" 2>/dev/null || true
        local attempt
        for ((attempt = 1; attempt <= 10; attempt++)); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 1
        done
        kill -0 "$pid" 2>/dev/null && die "进程仍在运行；日志保留在 ${dir}/cloudflared.log"
    fi

    rm -rf -- "$dir"
    log "已停止并清理 Tunnel：${id}"
}

usage() {
    cat <<'USAGE'
Cloudflare Quick Tunnel 管理工具

用法：
  argo-add add PORT        新增一个临时 Tunnel
  argo-add list            列出本脚本创建的 Tunnel
  argo-add stop TUNNEL_ID  停止指定 Tunnel

示例：
  argo-add add 60000
  argo-add list
USAGE
}

main() {
    require_root
    case "${1:-}" in
        add)  add_tunnel "${2:-}" ;;
        list) list_tunnels ;;
        stop) stop_tunnel "${2:-}" ;;
        *)    usage; exit 1 ;;
    esac
}

main "$@"
