**[English](README.md) | 简体中文**

# luci-app-nat66 — ULA 公网前缀映射 NAT66（LuCI 插件）

基于 OpenWrt fw4（nftables）的 ULA NAT66 方案。
通过 nftables 的 snat/dnat 前缀映射规则，在 ULA 内网前缀与 WAN 公网前缀之间做双向 /64 转换，
让使用 `fd00::/7` 地址的内网子网对外呈现为可路由的公网前缀，同时保留内网地址规划不变。

> **改名说明**：本项目原名 `luci-app-nptv6`。由于实现基于 nftables snat/dnat 地址映射，
> 并不满足 RFC 8215 对 NPTv6「校验和中性（checksum-neutral）」的要求，故更名为 `luci-app-nat66`。

由早期的独立脚本 `nptv6.sh` 演进为可配置、带 Web 界面的 `luci-app-nat66` 软件包。

## 功能特性

- **多子网批量映射**：按「子网偏移 ID」从 ULA 前缀与 WAN 公网前缀各自派生 /64，
  生成双向映射表（SNAT: LAN→WAN，DNAT: WAN→LAN），每个子网一条 map 元素，规则总量不随子网数增长。
- **WAN 接口自动探测或手动指定**：默认通过 `network_find_wan6` 探测，可在界面改选其它接口。
- **ULA 前缀自动读取**：使用 `network.globals.ula_prefix`，在 LuCI 网络设置中维护。
- **内网回流（Hairpin）支持**：内网互访公网前缀时，命中回流集合的流量打上防火墙标记
  （默认 `0xf0`，可配置以避开其它标记占用），走 DNAT + 伪装，实现内网用公网地址互访。
- **ULA 兜底伪装**：未命中映射表的 `fc00::/7` 出站流量统一 masquerade，避免泄露 ULA。
- **偏移合法性校验**：根据 WAN 前缀授权长度（/48、/56、/64）过滤越界偏移，
  偏移超过第 4 组（4 位十六进制）也会被拒绝，防止静默算错前缀。
- **界面中英文双语**：源码使用英文源串，简体中文放在 `po/zh_Hans`，构建时用内置的
  `tools/po2lmo` 编译为 `.lmo`。LuCI 自动跟随 系统 → 语言与时间 中的语言设置。
- **卸载与数据面解耦**：卸载软件包只移除 Web 界面，NAT66 照常转换（重装即可继续改配置）；
  界面上的「清理」按钮才是一步到位的彻底移除——删除全部状态并自动卸载本包。

## 工作原理

规则通过 firewall include（`type=script`）注入 fw4，在每次防火墙重载时重建
（新版 ucode fw4 已移除 `reload` 选项且每次渲染总会执行 script include；
旧版 C fw4 ≤24.10 热插拔重载只执行 `reload=1` 的 include，安装脚本会探测
`/usr/share/firewall4/main.uc` 是否存在来自动决定是否写入该选项）：

| 链 | 规则 |
|---|---|
| `dstnat66`（新建） | WAN→LAN 的 `dnat ip6 prefix` 映射 |
| `srcnat_wan` | LAN→WAN 的 `snat ip6 prefix` 映射 + `fc00::/7` masquerade |
| `dstnat` | 入向：`iifname <WAN设备>` jump dstnat66；回流：`ip6 daddr @NAT66_WAN_PFX` 打标记后 jump dstnat66 |
| `srcnat` | 带回流标记的流量 insert jump srcnat_wan |

`NAT66_WAN_PFX` 是 `flags interval` 的命名集合，存放所有派生的 WAN /64，供回流识别。

## 包结构

```
luci-app-nat66/
├── Makefile                          # 独立包 Makefile（不依赖 luci.mk）
├── luasrc/
│   ├── controller/nat66.lua          # LuCI 入口：网络 → ULA NAT66
│   └── model/cbi/nat66.lua           # CBI 配置界面（英文源串）
├── po/
│   ├── templates/nat66.pot           # gettext 翻译模板
│   └── zh_Hans/nat66.po              # 简体中文翻译
├── tools/                            # 内置 po2lmo，构建时编译 .po → .lmo
└── root/
    ├── etc/config/nat66              # UCI 默认配置
    ├── etc/init.d/nat66              # 触发器脚本，另提供 setup / purge 子命令
    ├── etc/uci-defaults/90-nat66     # 安装时执行 "/etc/init.d/nat66 setup"（幂等）
    └── usr/share/nat66/nat66.sh      # fw4 include 脚本，运行时读 UCI 生成规则
```

## 配置项（UCI: /etc/config/nat66）

```sh
config global 'global'
    option enabled '1'          # 总开关
    option wan ''               # WAN 接口，留空 = network_find_wan6 自动探测
    option hairpin_mark '0xf0'  # 回流标记（高级选项，与其它标记冲突时修改）

# 默认不含子网条目，需在界面「子网映射列表」点「添加」创建，可多条：
config subnet
    option offset 'A'           # 子网偏移 ID，十六进制，最长 4 位
```

## 版本兼容性

**最低支持 OpenWrt 23.05**，各代际适配情况：

| 版本 | 包格式 | fw4 实现 | LuCI 实现 | 说明 |
|---|---|---|---|---|
| 23.05 | opkg（v1 `.ipk`） | C | 纯 Lua | 保存后由 `on_after_commit` 钩子重载防火墙 |
| 24.10 | opkg（v1 `.ipk`） | C | ucode + luci-compat | 与 25.12 同走 luci-compat 的钩子流程 |
| 25.12+ | apk（v2 `.apk`） | ucode | ucode + luci-compat | 本包默认目标环境 |

- ≤24.10 的 C 实现 fw4 需要 include 声明 `reload=1` 才能在热插拔重载时执行，
  安装脚本探测 `/usr/share/firewall4/main.uc` 自动写入；25.12+ 的 ucode fw4
  不支持该选项，自动跳过。
- **22.03 及更早不支持**：22.03 仓库缺少本包依赖的 `luci-lua-runtime`；
  21.02 及更早为 fw3/iptables，规则链模型完全不兼容。
- 跨代际安装需用对应大版本的 SDK 编译（v1/v2 包格式互不兼容）。

## 使用方法

### 安装

**方式 A：从 GitHub Releases 下载安装**（推荐，无需编译）：

打开 [Releases 页面](https://github.com/jasnma/luci-app-nat66/releases/latest)，
按设备 OpenWrt 大版本选择对应产物（均为 `_all` 架构通用包，文件名中的
`x86-64` 只是构建所用 SDK 的 target，与设备架构无关）：

| 设备版本 | 下载文件 | 安装命令 |
|---|---|---|
| 25.12+ | `luci-app-nat66-25.12-…-<版本>-r<release>.apk` | `apk add --allow-untrusted` |
| 24.10 | `luci-app-nat66-24.10-…_<版本>-r<release>.ipk` | `opkg install` |
| 23.05 | `luci-app-nat66-23.05-…_<版本>-<release>.ipk` | `opkg install` |

设备能直连 GitHub 时，可在路由器上直接下载安装（以 25.12 的 v0.0.5 为例）：

```sh
wget -O /tmp/luci-app-nat66.apk \
  https://github.com/jasnma/luci-app-nat66/releases/download/v0.0.5/luci-app-nat66-25.12-x86-64-luci-app-nat66-0.0.5-r1.apk
apk add --allow-untrusted /tmp/luci-app-nat66.apk
```

设备无法访问 GitHub 时，先在电脑浏览器下载对应文件，再传到路由器安装：

```bash
scp luci-app-nat66-25.12-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "apk add --allow-untrusted /tmp/luci-app-nat66-*.apk"
```

23.05 / 24.10 改用 `opkg install /tmp/luci-app-nat66*.ipk`。
注意 v1（`.ipk`）/ v2（`.apk`）包格式互不兼容，装错会报 `v2 package format error`。

**方式 B：OpenWrt SDK 编译**（想改代码或 Releases 无对应版本时；macOS 建议用 Docker）：

先确认设备包管理器代际——**23.05 / 24.10 正式版用 opkg（v1 格式 `.ipk`），
25.12 起改用 apk（v2 格式 `.apk`）**，两种格式互不兼容：apk 装 v1 包会报
`v2 package format error`，opkg 也装不了 v2 包。在设备上执行
`cat /etc/openwrt_release` 确认后，选择**同代**的 SDK 编译。

GitHub Actions 会在 `main` 分支推送、PR 和手动触发时分别构建 23.05、24.10
（产物为 `.ipk`）和 25.12（产物为 `.apk`）；可从对应 workflow run 的 Artifacts
下载 `luci-app-nat66-<版本>-x86-64`。推送 `v` 开头的标签（如 `v1.0.0`）时，
所有版本构建成功后还会自动创建同名 GitHub Release，并附上按 OpenWrt 版本区分命名的安装包
（即方式 A 中下载的来源）。
25.12 使用固定的 `25.12.6` SDK 镜像，避免跟随 snapshot 时遇到校验文件同步造成的签名不匹配。

以 25.12（apk）为例，使用常驻容器（SDK 缓存在容器内，避免每次重下 230MB）：

```bash
# 一次性初始化
docker run -d --name nat66build \
  -v "$(pwd)/luci-app-nat66:/src/luci-app-nat66:ro" \
  -v "$(pwd)/bin:/out" \
  openwrt/sdk:bcm27xx-bcm2709-openwrt-25.12 sleep infinity
docker exec nat66build bash -c '/builder/setup.sh && make defconfig'

# 每次改完代码后重编译
docker exec nat66build bash -c 'rm -rf /builder/package/luci-app-nat66 \
  && cp -r /src/luci-app-nat66 /builder/package/ \
  && make package/luci-app-nat66/compile V=s \
  && cp /builder/bin/packages/arm_cortex-a7_neon-vfpv4/base/*.apk \
       /out/packages/arm_cortex-a7_neon-vfpv4/base/'
```

说明：

- 镜像为 `openwrt/sdk`，tag 按「target-版本」命名（如 `bcm27xx-bcm2709-openwrt-25.12`），
  可在路由器上 `cat /etc/openwrt_release` 查看 `DISTRIB_TARGET` 后选择对应 tag。
- 25.12 起的 SDK 镜像是**引导容器**：镜像内只有 `setup.sh`，需先运行它下载并解压真正的 SDK，
  否则 `make` 会报 `No rule to make target`。
- 容器以非 root 用户 `buildbot` 运行。**不能**把宿主目录直接挂载到 `/builder/package/xxx`——
  镜像里该父目录不存在，Docker 会以 root 创建它，导致 SDK 解压时权限拒绝。
  正确做法是挂到 `/src` 等其它路径，解压完 SDK 后再拷进 `package/`。
- `make defconfig` 用于非交互生成 `.config`，否则 SDK 会尝试启动交互式 menuconfig 而失败。
- 本包 `PKGARCH:=all`，任意 target 的 SDK 均可编译出通用包。
- 若设备仍是 23.05 / 24.10（opkg），用对应旧版镜像（如 `openwrt/sdk:ipq40xx-generic-23.05.6`），
  旧镜像 SDK 已预解压，可直接挂到 `/builder/package/` 编译，产物为 `.ipk`。

产物输出到本地 `bin/packages/<arch>/base/luci-app-nat66-<版本>-r<release>.apk`，安装：

```bash
scp bin/packages/arm_cortex-a7_neon-vfpv4/base/luci-app-nat66-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "apk add --allow-untrusted /tmp/luci-app-nat66-*.apk"
```

**方式 C：整机构建**：将 `luci-app-nat66/` 放入源码树 `package/` 后随固件编译，或加入本地 feed。

依赖 `luci-base`、`luci-lua-runtime`、`luci-compat`、`owipcalc` 会由 apk 从
`/etc/apk/repositories` 配置的仓库自动安装（多数官方镜像已自带 owipcalc）。
注意 LuCI ucode 化拆分后，CBI 框架（`luci.cbi` 及 `view/cbi` 模板）位于
`luci-compat` 包，传统 Lua CBI 应用必须显式依赖它，否则打开页面会报
`module 'luci.cbi' not found`。
运行时所需的 `fw4`/nftables 不声明为包依赖——设备固件通常已内置，
自制镜像场景下 apk 数据库可能没有 fw4 包记录，声明依赖反而会导致安装失败。

### 界面配置

1. LuCI → **网络 → ULA NAT66**。
2. 全局设置：确认「启用」；WAN 接口保持「自动探测」或手动指定；
   如有其它插件占用 `0xf0` 标记，修改「回流标记」。
3. 子网映射列表：逐条添加偏移 ID（如 `A`、`0A`、`FF`），
   ULA /64 与公网 /64 两列实时预览自动派生结果。
4. 保存并应用——插件会自动执行 `firewall reload` 使规则生效。
   生效链路有两条：CBI 页面的 `on_after_commit` 钩子（25.12 起 luci-compat 的
   `Map:parse()` 不再调用 `Map:commit()`，旧式 commit 覆盖会静默失效，
   故改用钩子并设 `apply_on_parse=false` 保证配置先落盘）；以及 `/etc/init.d/nat66`
   注册的 procd 触发器（`config.change` 事件携带 nat66 包名时重载防火墙），
   覆盖「保存 → 顶部横幅应用」等不经过页面内钩子的路径。

### 验证

```sh
# 映射链与回流集合
nft list chain inet fw4 dstnat66
nft list chain inet fw4 srcnat_wan
nft list set inet fw4 NAT66_WAN_PFX

# 内网设备应能以公网前缀地址出站
ip -6 route get 2400:3200::1
```

### 卸载

**仅卸载 UI——NAT66 继续运行**（包刻意不带 pre-deinstall 脚本）：

```sh
apk del luci-app-nat66
```

配置、防火墙 include、`nat66.sh`（已声明为 conffile，apk 卸载会保留）与运行中的
nft 规则全部留存，转换照常进行，只是失去 Web 界面；重装软件包即可继续修改配置，
原有配置原样接回。

**彻底移除**——在界面点「清理 → 清空全部配置」（或命令行执行
`/etc/init.d/nat66 purge`）：

停用 NAT66，删除全部内容（配置、include、`nat66.sh`、钩子、init 脚本与
`/etc/sysupgrade.conf` 保留条目），重载防火墙使运行中的规则随重建消失，
最后自动 `apk del luci-app-nat66` 卸载本包，不留任何残余。
之后重装软件包可恢复，并生成新的默认配置。

## 注意事项

- **生效时机**：规则在防火墙重载时重建。WAN 重拨后 fw4 会自动 reload，映射随新前缀更新；
  若观察到 PD 仅续约（不重拨）时规则未更新，可手动 `service firewall reload`，
  或自行添加匹配 `ifup`/`ifupdate` 的 hotplug 钩子。
- **偏移与授权长度**：/64 授权只允许偏移 0；/56 允许 `00`–`FF`；/48 允许 4 位以内全部值。
  越界条目在重载时被跳过并输出日志（logread 可见）。
- **sysupgrade**：`/etc/config/nat66` 为 conffile，`setup` 还会把脚本本体、hotplug 钩子
  与 init 脚本登记进 `/etc/sysupgrade.conf`。与 keep.d（包文件，卸载即被删）不同，
  该文件位于 /etc，apk 从不删除——因此即使先卸载了软件包，NAT66 也能跨 sysupgrade 存活。
  但 LuCI 界面文件不在备份范围，需重装包恢复。建议将本包做成可访问的 apk feed 以获得完整恢复能力。
- **旧版迁移**：若设备上装过旧版 `luci-app-nptv6`，请先 `apk del luci-app-nptv6`（或 `opkg remove`），
  再安装本包；旧包名对应的 `firewall.nptv6_include`、`/etc/config/nptv6`、`/usr/share/nptv6/` 
  如有残留需手动清理，避免规则重复。若之前手动在 `/etc/config/firewall` 添加过指向旧 `nptv6.sh`
  的 include，也请先删除该条目。

## License

GPL-3.0
