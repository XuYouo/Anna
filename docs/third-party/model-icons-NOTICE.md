# 模型、服务商和智能体图标

图标来自 [LobeHub Icons](https://icons.lobehub.com/) 的官方静态资源。上游项目为 [lobehub/lobe-icons](https://github.com/lobehub/lobe-icons)。版权为 Copyright (c) 2023 LobeHub。仓库及应用包中的 [MIT 许可原文](../../ui/assets/provider_icons/LICENSE.txt) 与图标一起分发。各品牌的名称和商标归其各自权利人所有。

| 来源 | 取用路径 | 用途 |
| --- | --- | --- |
| [@lobehub/icons-static-svg 1.107.0](https://www.npmjs.com/package/@lobehub/icons-static-svg/v/1.107.0) | `icons/<name>.svg`、`icons/<name>-color.svg` | 默认、彩色及按主题着色的矢量图标 |
| [@lobehub/icons-static-png 2.13.0](https://www.npmjs.com/package/@lobehub/icons-static-png/v/2.13.0) | `light/antigravity-color.png`、`light/poolside.png` | 保留渐变滤镜或遮罩的渲染结果 |

文件沿用发布包名称和内容。深色背景下难以辨认的品牌可使用官方单色图标，前景色跟随主题。应用从本地 Flutter 资源读取图标，无需连接图标服务。

## 维护与复核

新增资源时更新 [ModelBrand](../../ui/lib/services/model_brand.dart) 和 [ModelVendorCatalog](../../ui/lib/services/model_vendor_catalog.dart) 的映射。厂商分组键、ACP 标识、服务商账号 ID 和实际请求的模型 ID 独立保存。图标只参与界面展示。若升级发布包，请先核对版本、上游许可和摘要。

在仓库根目录执行以下命令，可以在临时目录重新取得发布文件，并逐个检查是否与仓库文件一致。运行应用无需安装这些 npm 包。

```bash
set -eu
tmp="$(mktemp -d)"
icon_dir="$PWD/ui/assets/provider_icons"
(
  cd "$tmp"
  archive="$(npm pack --ignore-scripts --silent @lobehub/icons-static-svg@1.107.0)"
  test "$(openssl dgst -sha512 -binary "$archive" | openssl base64 -A)" = 'eCcev8PGmtOMm67S/bzLHM/XH9XOMbdv5PW8h2gfpT7O81DbD+dz+91+I5P9YPS1HdLXViXFsHZH/jUBBvJNcA=='
  tar -xzf "$archive"
  for file in "$icon_dir"/*.svg; do
    cmp "$file" "package/icons/$(basename "$file")"
  done
  for file in "$icon_dir"/*.png; do
    name="$(basename "$file")"
    curl -fsSL "https://cdn.jsdelivr.net/npm/@lobehub/icons-static-png@2.13.0/light/$name" -o "$name"
    cmp "$name" "$file"
  done
  shasum -a 256 -c <<'EOF'
ac20d11802a405491048957d68c84f7303ceaf682a95cf890263452ccdd97897  antigravity-color.png
86022db0323cae4d777d3028cd9598c51f84c9cf26b20ab16da0bff6271ddbc7  poolside.png
EOF
)
(cd ui && flutter test test/widgets/model_brand_icon_test.dart)
```

测试会读取实际的 Flutter 资源清单，检查映射覆盖率，并在深浅主题下渲染每个图标的原色与单色两种状态，检测空白图标。
