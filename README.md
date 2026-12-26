**English | [简体中文](README.zh-CN.md)**

# luci-app-nat66 — ULA-to-Public-Prefix NAT66 Mapping (LuCI package)

A ULA-based NAT66 solution for OpenWrt fw4 (nftables).
Using nftables snat/dnat prefix mapping rules, it performs bidirectional /64 translation between
the ULA internal prefix and the WAN public prefix, letting internal subnets that use `fd00::/7`
addresses appear externally as routable public prefixes while keeping the internal addressing
plan unchanged.

> **Rename note**: this project was originally named `luci-app-nptv6`. Since the implementation
> is based on nftables snat/dnat address mapping and does not satisfy the RFC 8215
> "checksum-neutral" requirement for NPTv6, it has been renamed to `luci-app-nat66`.

Evolved from the early standalone script `nptv6.sh` into the configurable, web-UI-driven
`luci-app-nat66` package.

## Features

- **Batch multi-subnet mapping**: derives a /64 from both the ULA prefix and the WAN public
  prefix per "subnet offset ID", building a bidirectional map (SNAT: LAN→WAN, DNAT: WAN→LAN).
  One map element per subnet — total rule count does not grow with the number of subnets.
- **WAN interface auto-detection or manual selection**: detected via `network_find_wan6` by
  default; a different interface can be chosen in the UI.
- **Automatic ULA prefix reading**: uses `network.globals.ula_prefix`, maintained in the LuCI
  network settings.
- **Hairpin (internal loopback) support**: when internal hosts reach the public prefixes,
  traffic hitting the hairpin set is stamped with a firewall mark (default `0xf0`, configurable
  to avoid conflicts with other marks) and sent through DNAT + masquerade, enabling internal
  access via public addresses.
- **ULA fallback masquerade**: outbound `fc00::/7` traffic that misses the map is uniformly
  masqueraded to prevent ULA leakage.
- **Offset validation**: offsets are filtered against the WAN prefix's delegated length
  (/48, /56, /64); offsets beyond the 4th group (more than 4 hex digits) are also rejected,
  preventing silently wrong prefix computation.
- **Bilingual web UI (English / 简体中文)**: English source strings plus a `po/zh_Hans`
  translation catalog compiled to `.lmo` at build time with the bundled `tools/po2lmo`;
  LuCI follows the language set in System → Language & Time automatically.
- **Uninstall is decoupled from the data plane**: uninstalling the package only removes the
  web UI while NAT66 keeps translating (re-install to edit the config again); the in-page
  **Cleanup** button is the one-shot complete removal — it deletes all state and uninstalls
  the package itself.

## How It Works

Rules are injected into fw4 via a firewall include (`type=script`) and rebuilt on every
firewall reload (the newer ucode fw4 has removed the `reload` option and always executes
script includes on each render; the older C fw4 ≤24.10 only executes includes with
`reload=1` during hotplug reloads — the install script probes whether
`/usr/share/firewall4/main.uc` exists and decides automatically whether to write that option):

| Chain | Rules |
|---|---|
| `dstnat66` (new) | WAN→LAN `dnat ip6 prefix` mapping |
| `srcnat_wan` | LAN→WAN `snat ip6 prefix` mapping + `fc00::/7` masquerade |
| `dstnat` | Inbound: `iifname <WAN device>` jump to dstnat66; hairpin: `ip6 daddr @NAT66_WAN_PFX` marked, then jump to dstnat66 |
| `srcnat` | Hairpin-marked traffic: insert jump to srcnat_wan |

`NAT66_WAN_PFX` is a named set with `flags interval`, holding all derived WAN /64s for
hairpin recognition.

## Package Structure

```
luci-app-nat66/
├── Makefile                          # standalone package Makefile (no luci.mk dependency)
├── luasrc/
│   ├── controller/nat66.lua          # LuCI entry: Network → ULA NAT66
│   └── model/cbi/nat66.lua           # CBI configuration page (English source strings)
├── po/
│   ├── templates/nat66.pot           # gettext translation template
│   └── zh_Hans/nat66.po              # Simplified Chinese catalog
├── tools/                            # bundled po2lmo, compiles .po → .lmo at build time
└── root/
    ├── etc/config/nat66              # UCI default config
    ├── etc/init.d/nat66              # trigger script; also provides setup/purge subcommands
    ├── etc/uci-defaults/90-nat66     # runs "/etc/init.d/nat66 setup" on install (idempotent)
    └── usr/share/nat66/nat66.sh      # fw4 include script, reads UCI at runtime to generate rules
```

## Configuration (UCI: /etc/config/nat66)

```sh
config global 'global'
    option enabled '1'          # master switch
    option wan ''               # WAN interface; empty = auto-detect via network_find_wan6
    option hairpin_mark '0xf0'  # hairpin mark (advanced; change if it conflicts with other marks)

# No subnet entries by default; add them via "Add" in the Subnet Mapping List section (multiple allowed):
config subnet
    option offset 'A'           # subnet offset ID, hexadecimal, up to 4 digits
```

## Version Compatibility

**Minimum supported OpenWrt is 23.05**. Adaptation per generation:

| Version | Package format | fw4 implementation | LuCI implementation | Notes |
|---|---|---|---|---|
| 23.05 | opkg (v1 `.ipk`) | C | pure Lua | firewall reloaded via the `on_after_commit` hook after save |
| 24.10 | opkg (v1 `.ipk`) | C | ucode + luci-compat | same luci-compat hook flow as 25.12 |
| 25.12+ | apk (v2 `.apk`) | ucode | ucode + luci-compat | default target environment for this package |

- The C fw4 in ≤24.10 requires the include to declare `reload=1` to run during hotplug
  reloads; the install script probes `/usr/share/firewall4/main.uc` and writes it
  automatically. The ucode fw4 in 25.12+ does not support this option and skips it.
- **22.03 and earlier are not supported**: the 22.03 repositories lack `luci-lua-runtime`,
  a dependency of this package; 21.02 and earlier use fw3/iptables, whose chain model is
  completely incompatible.
- Cross-generation installation requires building with the SDK of the matching major version
  (v1/v2 package formats are mutually incompatible).

## Usage

### Installation

**Method A: download from GitHub Releases** (recommended, no compilation needed):

Open the [Releases page](https://github.com/jasnma/luci-app-nat66/releases/latest) and pick the
artifact matching your device's OpenWrt major version (all are `_all`-architecture generic
packages; the `x86-64` in the filename is only the SDK target used for building, unrelated to
your device architecture):

| Device version | File to download | Install command |
|---|---|---|
| 25.12+ | `luci-app-nat66-25.12-…-<version>-r<release>.apk` | `apk add --allow-untrusted` |
| 24.10 | `luci-app-nat66-24.10-…_<version>-r<release>.ipk` | `opkg install` |
| 23.05 | `luci-app-nat66-23.05-…_<version>-<release>.ipk` | `opkg install` |

If the device can reach GitHub directly, download and install on the router (example: v0.0.5 for 25.12):

```sh
wget -O /tmp/luci-app-nat66.apk \
  https://github.com/jasnma/luci-app-nat66/releases/download/v0.0.5/luci-app-nat66-25.12-x86-64-luci-app-nat66-0.0.5-r1.apk
apk add --allow-untrusted /tmp/luci-app-nat66.apk
```

If the device cannot access GitHub, download the file in a browser on your computer first,
then copy it to the router:

```bash
scp luci-app-nat66-25.12-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "apk add --allow-untrusted /tmp/luci-app-nat66-*.apk"
```

For 23.05 / 24.10 use `opkg install /tmp/luci-app-nat66*.ipk` instead.
Note that v1 (`.ipk`) and v2 (`.apk`) package formats are mutually incompatible; installing the
wrong one reports `v2 package format error`.

**Method B: build with the OpenWrt SDK** (when you want to modify the code or no matching
version exists in Releases; Docker is recommended on macOS):

First confirm your device's package-manager generation — **23.05 / 24.10 stable releases use
opkg (v1 format `.ipk`); 25.12 onward switched to apk (v2 format `.apk`)** — the two formats
are mutually incompatible: apk reports `v2 package format error` on v1 packages, and opkg
cannot install v2 packages either. Run `cat /etc/openwrt_release` on the device to confirm,
then pick an SDK of the **same generation**.

GitHub Actions builds 23.05 and 24.10 (producing `.ipk`) and 25.12 (producing `.apk`) on pushes
to `main`, on PRs, and on manual triggers; download `luci-app-nat66-<version>-x86-64` from the
Artifacts of the corresponding workflow run. Pushing a tag starting with `v` (e.g. `v1.0.0`)
also automatically creates a GitHub Release of the same name once all version builds succeed,
attaching the install packages named per OpenWrt version (the source of Method A downloads).
25.12 uses the pinned `25.12.6` SDK image to avoid signature mismatches caused by checksum-file
syncing when following snapshots.

Example for 25.12 (apk) using a persistent container (the SDK is cached inside the container,
avoiding a 230MB re-download each time):

```bash
# one-time initialization
docker run -d --name nat66build \
  -v "$(pwd)/luci-app-nat66:/src/luci-app-nat66:ro" \
  -v "$(pwd)/bin:/out" \
  openwrt/sdk:bcm27xx-bcm2709-openwrt-25.12 sleep infinity
docker exec nat66build bash -c '/builder/setup.sh && make defconfig'

# rebuild after each code change
docker exec nat66build bash -c 'rm -rf /builder/package/luci-app-nat66 \
  && cp -r /src/luci-app-nat66 /builder/package/ \
  && make package/luci-app-nat66/compile V=s \
  && cp /builder/bin/packages/arm_cortex-a7_neon-vfpv4/base/*.apk \
       /out/packages/arm_cortex-a7_neon-vfpv4/base/'
```

Notes:

- The image is `openwrt/sdk`, tagged as "target-version" (e.g. `bcm27xx-bcm2709-openwrt-25.12`).
  Check `DISTRIB_TARGET` via `cat /etc/openwrt_release` on the router to pick the matching tag.
- SDK images from 25.12 onward are **bootstrap containers**: the image only contains `setup.sh`;
  run it first to download and unpack the real SDK, otherwise `make` fails with
  `No rule to make target`.
- The container runs as the non-root user `buildbot`. Do **not** mount a host directory directly
  at `/builder/package/xxx` — that parent directory does not exist in the image, so Docker
  creates it as root, causing permission denied when the SDK unpacks. Mount it under `/src` or
  another path instead, and copy it into `package/` after the SDK is unpacked.
- `make defconfig` generates `.config` non-interactively; otherwise the SDK tries to launch the
  interactive menuconfig and fails.
- This package sets `PKGARCH:=all`, so the SDK of any target can build the generic package.
- If the device is still on 23.05 / 24.10 (opkg), use a matching older image (e.g.
  `openwrt/sdk:ipq40xx-generic-23.05.6`); older images ship a pre-unpacked SDK, so you can mount
  directly under `/builder/package/` and build, producing `.ipk`.

Artifacts land in `bin/packages/<arch>/base/luci-app-nat66-<version>-r<release>.apk` locally. Install:

```bash
scp bin/packages/arm_cortex-a7_neon-vfpv4/base/luci-app-nat66-*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "apk add --allow-untrusted /tmp/luci-app-nat66-*.apk"
```

**Method C: full-image build**: place `luci-app-nat66/` under `package/` in the source tree and
build it with the firmware, or add it to a local feed.

The dependencies `luci-base`, `luci-lua-runtime`, `luci-compat` and `owipcalc` are installed
automatically by apk from the repositories configured in `/etc/apk/repositories` (most official
images already ship owipcalc). Note that after LuCI's ucode split, the CBI framework
(`luci.cbi` and the `view/cbi` templates) lives in the `luci-compat` package; classic Lua CBI
apps must depend on it explicitly, otherwise opening the page reports
`module 'luci.cbi' not found`.
The runtime-required `fw4`/nftables is deliberately not declared as a package dependency —
device firmware normally includes it, and on self-built images the apk database may have no fw4
package record, so declaring the dependency would instead cause installation to fail.

### UI Configuration

1. LuCI → **Network → ULA NAT66**.
2. Global settings: confirm "Enabled"; keep the WAN interface on "auto-detect" or select one
   manually; if another plugin occupies the `0xf0` mark, change the "Hairpin mark".
3. Subnet mapping list: add offset IDs one by one (e.g. `A`, `0A`, `FF`); the ULA /64 and public
   /64 columns preview the derived results in real time.
4. Save & apply — the plugin automatically runs `firewall reload` to activate the rules.
   There are two activation paths: the CBI page's `on_after_commit` hook (since 25.12, luci-compat's
   `Map:parse()` no longer calls `Map:commit()`, so the old commit override would silently stop
   working; hence the hook plus `apply_on_parse=false` to guarantee the config is written to disk
   first); and the procd trigger registered by `/etc/init.d/nat66` (reloads the firewall when a
   `config.change` event carries the nat66 package name), covering paths such as
   "save → apply from the top banner" that bypass the in-page hook.

### Verification

```sh
# mapping chains and the hairpin set
nft list chain inet fw4 dstnat66
nft list chain inet fw4 srcnat_wan
nft list set inet fw4 NAT66_WAN_PFX

# internal devices should egress with public-prefix addresses
ip -6 route get 2400:3200::1
```

### Uninstallation

**Remove the UI only — NAT66 keeps running** (by design there is no pre-deinstall script):

```sh
apk del luci-app-nat66
```

The config, the firewall include, `nat66.sh` (declared as a conffile, so apk keeps it) and
the live nft rules all survive the uninstall — translation continues; only the web UI is
gone. Re-installing the package brings the UI back and picks up the existing config as-is.

**Complete removal** — click **Cleanup → Purge all settings** in the UI (or run
`/etc/init.d/nat66 purge` on the CLI):

It stops NAT66, deletes everything (config, include, `nat66.sh`, hooks, init script and the
`/etc/sysupgrade.conf` keep entries), reloads the firewall so the live rules disappear with
the rebuild, and finally runs `apk del luci-app-nat66` itself — nothing is left behind.
Re-installing the package restores NAT66 with a fresh default config.

## Caveats

- **When rules take effect**: rules are rebuilt on firewall reload. After a WAN reconnect, fw4
  reloads automatically and the mapping follows the new prefix; if rules appear stale when the
  PD is only renewed (without reconnecting), run `service firewall reload` manually, or add your
  own hotplug hook matching `ifup`/`ifupdate`.
- **Offsets vs. delegated length**: a /64 delegation allows only offset 0; /56 allows `00`–`FF`;
  /48 allows all values up to 4 digits. Out-of-range entries are skipped on reload and logged
  (visible in logread).
- **sysupgrade**: `/etc/config/nat66` is a conffile, and `setup` additionally records
  `nat66.sh`, the hotplug hook and the init script in `/etc/sysupgrade.conf`. Unlike keep.d
  entries (a package file removed on uninstall), that file lives under `/etc`, which apk never
  deletes — so NAT66 survives sysupgrade even after the package itself has been uninstalled.
  LuCI UI files are not backed up, however — reinstall the package to recover them.
  Consider publishing this package as a reachable apk feed for full restore capability.
- **Migrating from the old version**: if the legacy `luci-app-nptv6` was installed on the device,
  remove it first with `apk del luci-app-nptv6` (or `opkg remove`) before installing this package.
  Leftovers under the old names — `firewall.nptv6_include`, `/etc/config/nptv6`,
  `/usr/share/nptv6/` — must be cleaned up manually to avoid duplicate rules. If you previously
  added a manual include in `/etc/config/firewall` pointing at the old `nptv6.sh`, delete that
  entry too.

## License

GPL-3.0
