# 更新清单中的 Windows 下载入口

Android 与 Windows 使用同一份更新清单，并按 `versionCode` 比较版本。原有 `updates` / `updateUrl` 中的 APK 链接只在 Android 展示，未标平台的网盘链接在两个平台均展示；如网盘内没有 Windows 文件，请提供专用入口。

在清单顶层添加可选的 `windowsUpdates` 数组，使用 HTTPS 地址，例如：

```json
"windowsUpdates": [
  {"drive": "Windows x64", "url": "https://example.com/QYReader-windows-x64.zip"}
]
```

Windows 通过浏览器打开这些地址；如果条目带 `password`，打开前复制提取码。这里的地址仅为格式示例，发布时需替换为真实链接。旧版 Android 不读取 `windowsUpdates`，不会把 Windows 专用下载地址显示成 Android 安装包。Windows 不支持自动覆盖安装，下载压缩包后需由用户解压使用。

面向旧版应用时，`notes` 仍需是字符串，分类列表放在 `updateNote`；新版也支持 `notes` 直接使用分类对象。发布时 `versionName`、`versionCode` 和下载文件必须指向同一实际版本。

## 多源检查与过渡版本

从 3.29.0+304 开始，首屏显示后在后台检查，成功后六小时内跳过自动检查。开机恢复到阅读页或导入文件时不会在阅读页上弹窗。设置 → 关于 → 检查更新不受六小时限制。手动操作会复用尚未结束的后台请求。

默认并行读取以下公开来源，无需在安装包中保存云端凭据。

- 阿里云 OSS 的 `https://mtl-updates.oss-cn-beijing.aliyuncs.com/qyreader_latest.json`，保留给旧版客户端。
- GitHub 的 `https://api.github.com/repos/baiqinglun/qyreader/releases/latest`，只解析正式版。通用 APK 与 Windows ZIP 的命名分别为 `QYReader-v版本-构建号-YYYYMMDD-universal.apk` 和 `QYReader-v版本-构建号-YYYYMMDD-windows-x64.zip`。两者需使用同一版本、构建号和日期，并有 GitHub 提供的 SHA-256。

新增直链时，构建 Android 和 Windows 使用相同的 `--dart-define=QYREADER_UPDATE_URLS=...` 参数，多个地址用英文逗号分隔。地址应公开可读、私有写入，HTTPS GET 直接返回 UTF-8 JSON，不能依赖跳转、登录、短期签名或网盘分享页。建议响应头为 `Content-Type: application/json; charset=utf-8` 和 `Cache-Control: public, max-age=60`。单个来源最多等待 3 秒，响应上限 1 MiB。客户端筛掉没有当前平台下载入口的版本，选择最大的 versionCode，同版按附加直链、OSS、GitHub 的顺序优先。不跨版本拼接下载链接。

Android 下载直链可在对应条目增加 `sha256`（64 位十六进制），有值时下载后校验。交给系统安装前还会核对包名、版本号和签名证书集合。无摘要的旧清单继续兼容。Windows 下载由浏览器处理，不在应用内安装。

## 本地生成待发布清单

在项目根目录执行 `dart tool/prepare_update.dart`。工具只读 GitHub 最新正式发布，逐个比对 `qyreader/` 下同名通用 APK 与 Windows ZIP 的 SHA-256，写入 `qyreader/staging/v版本-构建号/qyreader_latest.json`。不会上传文件、覆盖历史归档或改动远端。若本机网络需要代理，可为命令进程设置 HTTPS_PROXY。

正式发布后，先验证安装包可下载，核实网盘备用链接也已更新至同版，再将同一份清单同步到各个地址。不要将旧版本的网盘链接直接复制到新清单。旧客户端只读原 OSS，必须保留这个地址；已安装的旧客户端在升级到包含新逻辑的版本之前不会使用新来源。
