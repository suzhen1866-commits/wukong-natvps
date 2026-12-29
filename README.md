# Wukong VPS · NAT 小鸡一键安装

在一台 Alpine 或 Debian NAT VPS 上按需启用 **VLESS Reality、Cloudflare 临时隧道和 Hysteria 2**。三条线路共用一个 sing-box，选了临时隧道才会运行 cloudflared。支持在其他平台使用。

**[访问 Wukong VPS 官网 → wukongvps.cloud](https://wukongvps.cloud)**

## 先选线路

| 输入 | 线路 | 所需入站映射 |
| --- | --- | --- |
| `a` | VLESS + Reality | TCP |
| `b` | VLESS + WebSocket + TLS，经 Cloudflare 临时隧道 | 无需入站端口 |
| `c` | Hysteria 2（HY2） | UDP |
| `a,b` | Reality 和临时隧道 | TCP |
| 直接回车 | 三条全部启用 | TCP 和 UDP |

也可以输入 `a,c` 或 `b,c`。大小写均可。**没有 UDP 映射时请选择 `a,b`，不要选 C。**

## 一条命令安装

**先用 SSH 登录小鸡，再在小鸡的终端粘贴下面的命令。** 无需另外准备管理机，不需要给安装脚本输入 SSH 密码。

同一条命令自动读取 `/etc/os-release`，支持 x86_64 和 aarch64。请使用 root 运行。

| 系统 | 服务管理 | 内存要求 |
| --- | --- | --- |
| Alpine Linux | OpenRC | 保留 64 MB 小鸡的低内存优化 |
| Debian（实测 12） | systemd | 必须大于 90 MiB，推荐 128 MB 或以上 |

Debian 的内存检查在安装依赖、下载程序和改动服务之前执行。按 cgroup 与系统可见内存中的较小值判断。90 MiB 及以下会停止并提示重装 Alpine。**脚本不会自动重装系统**，如需重装请先备份。

请先查看 [安装脚本](remote-install.sh)，确认来源后执行。

```sh
curl -fsSL https://raw.githubusercontent.com/suzhen1866-commits/wukong-natvps/main/remote-install.sh -o /root/wukong-install.sh && sh /root/wukong-install.sh
```

没有 curl 时，Debian 先执行 `apt-get update && apt-get install -y ca-certificates curl`，Alpine 先执行 `apk add --no-cache ca-certificates curl`。安装需要访问 GitHub Releases。使用 B 还需要能访问 Cloudflare。

**默认值合适时，一路按回车就能安装。** 首次安装默认全选 A、B、C，TCP 和 UDP 都默认公网 10000 → 内部 10000。请先确认这些端口可用，切勿占用 SSH 端口。

1. 选择线路。只装 B 时自动跳过地址和端口问题。
2. 选择 A 或 C 后，脚本会通过 api.ipify.org 检测出口公网 IPv4，失败时尝试 ipv4.icanhazip.com。这些服务会看到出口 IP。结果正确就按回车，若入站地址不同，可直接输入正确的 IP 或域名，或输入 `N` 后重新填写。检测失败时可沿用上次的地址，首次安装则需手动输入。
3. 按实际映射填写 TCP、UDP 的公网端口和内部端口。每一项都显示回车将采用的值。首次安装时内部端口默认跟随公网端口，UDP 公网端口默认跟随 TCP 公网端口。重装优先显示上次的端口。
4. 复制需要的链接导入客户端。以后随时运行 `node-info` 查看。

例如，TCP 公网 32001 转发到内部 443，就依次输入 `32001`、`443`。如果 TCP 和 UDP 都分配到 10000 并转到内部 10000，首次安装时各项直接回车即可。脚本不会创建端口映射，也不会修改 SSH 端口。

## 安装位置

| 用途 | 专用路径 |
| --- | --- |
| 下载和解压 | `/opt/natnode/dl/install.XXXXXX/`，每次独立创建，退出时清理本次临时文件 |
| 可执行文件 | `/opt/natnode/sing-box`、`/opt/natnode/cloudflared` |
| 配置和证书 | `/etc/natnode/` |
| Debian 服务 | `/etc/systemd/system/natnode-singbox.service`、`/etc/systemd/system/natnode-argo.service` |
| Alpine 服务 | `/etc/init.d/natnode-singbox`、`/etc/init.d/natnode-argo` |
| 查看链接 | `/usr/local/bin/node-info` |

脚本只管理上述专用程序和服务，不替换其他目录中的 sing-box 或 cloudflared。若专用路径已被其他文件占用，脚本会提示冲突并停止。已有服务使用同一端口时，请选择其他端口。

## 已安装的机器

- **查看链接**　执行 `node-info`。链接保存在 `/root/node-info.txt`，包含登录凭据，不要公开分享终端截图或日志。
- **更换线路**　重新执行安装命令。以本次选择为准，未选的旧线路会停用。脚本复用已生成的身份信息。重启临时隧道可能改变域名，届时重新获取 B 链接。
- **检查状态**　Debian 执行 `systemctl is-active natnode-singbox`，选择 B 时再执行 `systemctl is-active natnode-argo`。Alpine 执行 `rc-service natnode-singbox status`。使用 B 时再执行 `rc-service natnode-argo status`。两种系统均开机自启，异常退出后自动重试。
- **隧道暂未就绪**　临时域名可能需要一点时间才能解析。先使用已就绪的线路，稍后运行 `node-info`。临时隧道依赖第三方服务，域名和可用性不能保证。
- **HY2 证书**　首次安装会在本机生成自签名证书。链接携带 `pinSHA256`，请确认客户端实际校验该指纹。只跳过证书验证却忽略指纹的客户端无法验证服务端身份。可在小鸡执行 `openssl x509 -in /etc/natnode/hy.crt -noout -fingerprint -sha256` 核对。
- **日志**　查看 `/var/log/natnode-singbox.log` 和 `/var/log/natnode-argo.log`。配置与私钥保存在 `/etc/natnode/`，请勿上传。

## 低内存与版本

在检测到的有效内存低于 96 MiB 时启用低内存模式。下载与解压放到磁盘目录，服务分阶段启动，限制 Go 并行度并提高回收频率。12 MiB 是每个 Go 运行时的软目标，实际进程内存可能更高。

在 Wukong VPS 的 Debian 12（128 MB）和 Alpine 3.23（64 MB）x86_64 实例上实测默认安装、服务自启配置及 TCP / UDP 10000 的 HTTPS 连通性。结果仅代表测试环境，持续负载与并发会影响内存占用。内存紧张时可减少启用的线路。

| 组件 | 固定版本 |
| --- | --- |
| [sing-box](https://github.com/SagerNet/sing-box/releases/tag/v1.14.11) | 1.14.11 |
| [cloudflared](https://github.com/cloudflare/cloudflared/releases/tag/2026.12.2) | 2026.12.2 |

安装器按架构检查固定的 SHA-256，校验不通过时终止。升级版本需要同时更新校验值并重新测试。

仅在自己拥有或获授权的服务器上使用，请遵守服务商条款及当地法律。
