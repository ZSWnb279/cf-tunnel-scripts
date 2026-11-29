# Cloudflare Quick Tunnel Manager

一个轻量级 Bash 脚本，用于在 Linux VPS 上创建和管理多个 **Cloudflare Quick Tunnel（临时隧道）**。

脚本会把指定的本地 HTTP 服务转发到 Cloudflare 分配的 `*.trycloudflare.com` 临时域名。VPS 不需要为该服务额外开放公网入站端口；`cloudflared` 会从 VPS 主动建立到 Cloudflare 的出站连接。

> **注意：** Quick Tunnel 是临时隧道，适合测试和临时访问，不是稳定的生产环境入口。进程停止或 VPS 重启后，隧道会失效；重新创建时通常会获得新的临时域名。

## Script

- **脚本文件：** [`argo-add.sh`](https://github.com/ZSWnb279/cf-tunnel-scripts/blob/main/argo-add.sh)
- **Raw 下载地址：** <https://raw.githubusercontent.com/ZSWnb279/cf-tunnel-scripts/main/argo-add.sh>

## Requirements

- Linux VPS
- Bash
- `root` 权限
- 本地目标服务已经启动，并且可以通过 `127.0.0.1:PORT` 访问
- `curl`：仅当系统中找不到 `cloudflared`、需要脚本自动下载时使用

脚本目前支持以下常见架构：

- `x86_64` / `amd64`
- `aarch64` / `arm64`

脚本会优先查找以下位置的 `cloudflared`：

1. `/usr/local/x-ui/cloudflared`
2. 系统 `PATH` 中的 `cloudflared`
3. `/usr/local/bin/cloudflared`
4. `/usr/local/bin/cloudflared-quick`

如果都不存在，会尝试从 Cloudflare 的 GitHub Releases 下载对应架构的二进制文件到 `/usr/local/bin/cloudflared-quick`。

## Installation

以 root 用户执行：

```bash
curl -fsSL \
  https://raw.githubusercontent.com/ZSWnb279/cf-tunnel-scripts/main/argo-add.sh \
  -o /usr/local/bin/argo-add

chmod 755 /usr/local/bin/argo-add
```

检查 Bash 语法：

```bash
bash -n /usr/local/bin/argo-add
```

没有任何输出通常表示语法检查通过。

## Usage

### 1. Create a Quick Tunnel

例如，本地服务监听在 `60000` 端口：

```bash
argo-add add 60000
```

创建前，脚本会检查 `127.0.0.1:60000` 是否可以连接。随后启动独立的 `cloudflared` 进程，并等待最多 60 秒，从日志中提取临时域名。

成功时会显示类似信息：

```text
Tunnel 创建成功
端口：60000
域名：https://example-random.trycloudflare.com
进程 PID：12345
Tunnel ID：tunnel-60000-AbCdEf
日志：/var/lib/cf-quick-tunnels/tunnel-60000-AbCdEf/cloudflared.log
```

实际域名、PID 和 Tunnel ID 以命令输出为准。

### 2. Create More Tunnels

可以为其他本地 HTTP 服务创建另一个隧道：

```bash
argo-add add 60001
```

每次创建都会生成独立的状态目录、日志和 `cloudflared` 进程。该脚本不会主动修改或停止其他已有的 `cloudflared` 进程。

### 3. List Tunnels

```bash
argo-add list
```

只列出本脚本在 `/var/lib/cf-quick-tunnels/` 下创建并记录的隧道。其他脚本或手动启动的 Tunnel 不会显示在这里。

### 4. Stop a Tunnel

先运行：

```bash
argo-add list
```

找到要停止的 `Tunnel ID`，然后执行：

```bash
argo-add stop tunnel-60000-AbCdEf
```

将示例 ID 替换为实际输出的 ID。停止后，脚本会删除该 Tunnel 对应的状态目录和日志。

## Data and Logs

所有由本脚本创建的 Tunnel 状态保存在：

```text
/var/lib/cf-quick-tunnels/
```

每个 Tunnel 使用独立目录，通常包含：

- `port`：本地目标端口
- `binary`：使用的 cloudflared 二进制文件路径
- `pid`：cloudflared 进程 PID
- `domain`：获取到的 Quick Tunnel 域名
- `cloudflared.log`：运行日志
- `home/`：该 Tunnel 独立的 HOME 目录

查看日志示例：

```bash
tail -n 100 /var/lib/cf-quick-tunnels/tunnel-60000-*/cloudflared.log
```

## How It Works

脚本对指定端口执行的核心操作相当于：

```bash
cloudflared tunnel \
  --url http://127.0.0.1:PORT \
  --edge-ip-version auto \
  --no-autoupdate \
  --protocol http2
```

工作流程：

1. 检查本地 `127.0.0.1:PORT` 是否可连接。
2. 启动一个独立的 `cloudflared` 进程。
3. `cloudflared` 主动连接 Cloudflare 网络。
4. Cloudflare 分配一个 `trycloudflare.com` 临时域名。
5. 外部 HTTP 请求经 Tunnel 转发到 VPS 的本地 HTTP 服务。

## Important Notes

- **这是 Quick Tunnel，不是固定域名 Tunnel。** 临时域名可能在重建后改变。
- **不会自动开机恢复。** VPS 重启后，需要重新运行 `argo-add add PORT` 创建隧道。
- **目标是 HTTP 服务。** 脚本使用 `http://127.0.0.1:PORT` 作为 Tunnel 源站；它不是任意 TCP 端口转发工具。基于 HTTP 的 WebSocket 服务可以使用，但应确认应用本身的协议和路径配置正确。
- **本地端口仍然存在。** Tunnel 避免的是客户端直接访问 VPS 的公网入站端口，不代表服务没有监听端口。
- **注意访问控制。** 知道临时域名的人可能访问对应服务。不要把未设置认证的管理面板、内部服务或敏感内容直接暴露出去。
- **脚本只管理自己的记录。** `list` 不会枚举 VPS 上所有 Cloudflare Tunnel；`stop` 只针对脚本自己的 Tunnel ID。
- **停止会清理日志。** 如需保留日志，请在停止前自行复制。
- **网络要求。** VPS 必须能够访问 Cloudflare 网络；若连接失败，请先查看对应 `cloudflared.log`。

## Commands at a Glance

| Command | Description |
|---|---|
| `argo-add add PORT` | 为本地端口创建 Quick Tunnel |
| `argo-add list` | 查看本脚本创建的 Tunnel |
| `argo-add stop TUNNEL_ID` | 停止并清理指定 Tunnel |

## Disclaimer

This project is provided as-is for learning, testing, and personal use. Cloudflare Quick Tunnels are temporary and subject to Cloudflare's service behavior and limits. Review the [Cloudflare Quick Tunnels documentation](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/do-more-with-tunnels/trycloudflare/) before relying on the service.
