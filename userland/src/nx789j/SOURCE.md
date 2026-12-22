# NX789J v76 源码来源与 K90 适配

本目录的文件取自 `GIT-LINCC/nx789j-hakios-ios26` 的 `v76`（提交 `2399474`，2026-12-13），上游仓库许可证为 MPL-2.0；`hakios_fairplay.c` 单独为 MIT。保留文件头与许可证声明。

文件对应关系：

- `redwood_anisetted.mm`、`redwood_anisette_util.h`、`com.redwood.anisetted.plist`：本机回环 Anisette 服务（`127.0.0.1:6969`）。
- `inject_store26.m`：账号 / GSA / AuthKit / cloudd / APNs 统一注入库。
- `inject_fp26.c`：文件提供器与安装兼容注入库。
- `redwood_fpdec.c`、`redwood_fpdec.h`：FairPlay 凭据导入、离线解密与内核页登记工具。

K90 侧改动：

- `redwood_anisetted.mm` 的 `RW_FPDEC_BIN_DEFAULT` 由 `/redwood/bin/redwood_fpdec` 改为 `/annibale/bin/redwood_fpdec`。
- `com.redwood.anisetted.plist` 的 `ProgramArguments` 由 `/redwood/bin/redwood_anisetted` 改为 `/annibale/bin/redwood_anisetted`，并放到 `userland/` 由 `build.sh` 复制进镜像。
- `redwood_fpdec` 的默认 `--resign` ldid 路径仍为 `/var/jb/usr/bin/ldid`；K90 设备上需要按实际 ldid 位置显式传 `--resign <ldid>`。
- HFSX 专用的 `/private/var` shim 在原代码里只对 `hfs` 文件系统生效，在 K90 的原生 APFS 上自然不启用；未改其判定逻辑。
