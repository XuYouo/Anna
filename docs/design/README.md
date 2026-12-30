# Anna 应用图标

Mac 上按 `⌘,` 打开设置，在「通用 → 外观 → 应用图标」中选择。Android 手机和平板在「设置 → 外观设置 → 应用图标」中选择。点选后立即生效，下次打开时保留选择。

|  | 图标 | 资源名 | 原图 |
| --- | --- | --- | --- |
| <img src="../../ui/assets/common/app_icon_ink.png" width="52" alt="墨影"> | 墨影（默认） | `ink` | B1-Ink |
| <img src="../../ui/assets/common/app_icon_cobalt.png" width="52" alt="蓝橙"> | 蓝橙 | `cobalt` | B2-Cobalt |
| <img src="../../ui/assets/common/app_icon_camellia.png" width="52" alt="山茶"> | 山茶 | `camellia` | B3-Camellia |
| <img src="../../ui/assets/common/app_icon_paper.png" width="52" alt="白墨"> | 白墨 | `paper` | A1-Paper |
| <img src="../../ui/assets/common/app_icon_mint.png" width="52" alt="薄荷"> | 薄荷 | `mint` | A2-Mint |
| <img src="../../ui/assets/common/app_icon_orbit.png" width="52" alt="夜紫"> | 夜紫 | `orbit` | A3-Orbit |

## 各端显示位置

- Mac 会更新运行中的 Dock 图标、侧栏和启动页。安装盘、访达和启动前的应用图标使用随包签名的「墨影」。
- Android 会更新桌面入口、最近任务和深浅色开屏。Android 12 及以上由系统执行开屏过渡动画。
- 内置助手的默认头像跟随本机图标，单独选过的头像优先。手机提供的网页聊天复用手机上的助手头像，网页标签使用「墨影」。

## 更新图稿

构建时使用仓库里的资源。重新导入图稿时，在 Mac 上从仓库根目录运行下列脚本。

```sh
./scripts/import_anna_icons.sh /path/to/Omni-Mac-Icons
```

省略路径时，脚本读取 `output/imagegen/Omni-Mac-Icons`。每套目录包含全幅的 `Original.png` 和带系统留白的 `Omni-<目录名>.icns`，默认款还包含 `AppIcon.appiconset`。

脚本把全幅图导出到 Flutter 的 `ui/assets/common` 和 Android 的 `app/src/main/res/drawable-nodpi`。Android 自适应图标在 XML 中设置前景留白。Mac 的默认资源放在 Xcode 资产目录里，备选图标随包放在 `Contents/Resources/AppIcons`，切换时由 AppKit 加载。
