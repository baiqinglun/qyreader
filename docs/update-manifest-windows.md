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
