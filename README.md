# NPTv6 — ULA 网络前缀转换（LuCI 插件）

基于 OpenWrt fw4（nftables）的 ULA NPT（Network Prefix Translation）方案。
通过单条 nftables 前缀映射规则，在 ULA 内网前缀与 WAN 公网前缀之间做双向 /64 转换，
让使用 `fd00::/7` 地址的内网子网对外呈现为可路由的公网前缀，同时保留内网地址规划不变。

由早期的独立脚本 `nptv6.sh` 演进为可配置、带 Web 界面的 `luci-app-nptv6` 软件包。

## 功能特性

- **多子网批量映射**：按「子网偏移 ID」从 ULA 前缀与 WAN 公网前缀各自派生 /64，
  生成双向映射表（SNAT: LAN→WAN，DNAT: WAN→LAN），每个子网一条 map 元素，规则总量不随子网数增长。
- **WAN 接口自动探测或手动指定**：默认通过 `network_find_wan6` 探测，可在界面改选其它接口。
- **ULA 前缀自动读取，可按子网覆盖**：默认使用 `network.globals.ula_prefix`，
  每个子网可单独填写前缀覆盖，留空自动。
- **内网回流（Hairpin）支持**：内网互访公网前缀时，命中回流集合的流量打上防火墙标记
  （默认 `0xf0`，可配置以避开其它标记占用），走 DNAT + 伪装，实现内网用公网地址互访。
- **ULA 兜底伪装**：未命中映射表的 `fc00::/7` 出站流量统一 masquerade，避免泄露 ULA。
- **偏移合法性校验**：根据 WAN 前缀授权长度（/48、/56、/64）过滤越界偏移，
  偏移超过第 4 组（4 位十六进制）也会被拒绝，防止静默算错前缀。

## 工作原理

规则通过 firewall include（`type=script, reload=1`）注入 fw4，在每次防火墙重载时重建：

| 链 | 规则 |
|---|---|
| `dstnpt`（新建） | WAN→LAN 的 `dnat ip6 prefix` 映射 |
| `srcnat_wan` | LAN→WAN 的 `snat ip6 prefix` 映射 + `fc00::/7` masquerade |
| `dstnat` | 入向：`iifname <WAN设备>` jump dstnpt；回流：`ip6 daddr @NPT6_WAN_PFX` 打标记后 jump dstnpt |
| `srcnat` | 带回流标记的流量 insert jump srcnat_wan |

`NPT6_WAN_PFX` 是 `flags interval` 的命名集合，存放所有派生的 WAN /64，供回流识别。

## 包结构

```
luci-app-nptv6/
├── Makefile                          # 独立包 Makefile（不依赖 luci.mk）
├── luasrc/
│   ├── controller/nptv6.lua          # LuCI 入口：网络 → ULA NPTv6
│   └── model/cbi/nptv6.lua           # CBI 配置界面
└── root/
    ├── etc/config/nptv6              # UCI 默认配置
    ├── etc/uci-defaults/90-nptv6     # 安装时注册 firewall include（幂等）
    ├── lib/upgrade/keep.d/...        # sysupgrade 备份清单（含脚本本体）
    └── usr/share/nptv6/nptv6.sh      # fw4 include 脚本，运行时读 UCI 生成规则
```

## 配置项（UCI: /etc/config/nptv6）

```sh
config global 'global'
    option enabled '1'          # 总开关
    option wan ''               # WAN 接口，留空 = network_find_wan6 自动探测
    option hairpin_mark '0xf0'  # 回流标记（高级选项，与其它标记冲突时修改）

config subnet                   # 可多条，界面「子网映射列表」增删
    option offset 'A'           # 子网偏移 ID，十六进制，最长 4 位
    option ula_prefix ''        # 留空自动使用 network.globals.ula_prefix
```

## 使用方法

### 安装

**方式 A：OpenWrt SDK 编译**（macOS 建议用 Docker）：

```bash
docker run --rm \
  -v "$(pwd)/luci-app-nptv6:/builder/package/luci-app-nptv6" \
  -v "$(pwd)/bin:/builder/bin" \
  openwrt/sdk:ipq40xx-generic-23.05.6 \
  bash -c "make defconfig >/dev/null 2>&1; make package/luci-app-nptv6/compile V=s"
```

说明：

- 镜像为 `openwrt/sdk`，tag 按「target-版本」命名（如 `ipq40xx-generic-23.05.6`），
  可在路由器上 `cat /etc/openwrt_release` 查看 `DISTRIB_TARGET` 后选择对应 tag。
- SDK 根目录是容器内的 `/builder`（不是 `/home/builder/sdk`）。
- `make defconfig` 用于非交互生成 `.config`，否则 SDK 会尝试启动交互式 menuconfig 而失败。
- 本包 `PKGARCH:=all`，任意 target 的 SDK 均可编译出通用 ipk。

产物输出到本地 `bin/packages/<target>/base/luci-app-nptv6_*_all.ipk`，安装：

```bash
scp luci-app-nptv6_*.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "opkg install /tmp/luci-app-nptv6_*.ipk"
```

**方式 B：整机构建**：将 `luci-app-nptv6/` 放入源码树 `package/` 后随固件编译，或加入本地 feed。

依赖 `luci-base`、`luci-lua-runtime`、`fw4`、`owipcalc` 会随包自动安装
（多数官方镜像已自带 owipcalc）。

### 界面配置

1. LuCI → **网络 → ULA NPTv6**。
2. 全局设置：确认「启用」；WAN 接口保持「自动探测」或手动指定；
   如有其它插件占用 `0xf0` 标记，修改「回流标记」。
3. 子网映射列表：逐条添加偏移 ID（如 `A`、`0A`、`FF`）；
   某子网使用了独立 ULA 前缀时在该行填写覆盖值，否则留空。
4. 保存并应用——插件会自动执行 `firewall reload` 使规则生效。

### 验证

```sh
# 映射链与回流集合
nft list chain inet fw4 dstnpt
nft list chain inet fw4 srcnat_wan
nft list set inet fw4 NPT6_WAN_PFX

# 内网设备应能以公网前缀地址出站
ip -6 route get 2400:3200::1
```

### 卸载

```sh
opkg remove luci-app-nptv6   # prerm 会自动删除 firewall.nptv6_include
```

## 注意事项

- **生效时机**：规则在防火墙重载时重建。WAN 重拨后 fw4 会自动 reload，映射随新前缀更新；
  若观察到 PD 仅续约（不重拨）时规则未更新，可手动 `service firewall reload`，
  或自行添加匹配 `ifup`/`ifupdate` 的 hotplug 钩子。
- **偏移与授权长度**：/64 授权只允许偏移 0；/56 允许 `00`–`FF`；/48 允许 4 位以内全部值。
  越界条目在重载时被跳过并输出日志（logread 可见）。
- **sysupgrade**：`/etc/config/nptv6` 为 conffile、脚本本体经 keep.d 进入备份清单，
  即使恢复后包自动重装失败（离线/源缺包/自建包不在 feed），NPT 规则仍可正常恢复生效；
  但 LuCI 界面文件不在备份范围，需重装包恢复。建议将本包做成可访问的 opkg feed 以获得完整恢复能力。
- **旧脚本迁移**：若之前手动在 `/etc/config/firewall` 添加过指向旧 `nptv6.sh` 的 include，
  请先删除该条目，避免规则重复。

## License

GPL-3.0
