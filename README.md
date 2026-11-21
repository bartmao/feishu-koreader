# KOReader 飞书文档插件

在 Kindle 的 KOReader 中查看飞书最近访问的文档，下载为 EPUB 并离线阅读。设备直接连接飞书，不需要电脑或中转服务持续运行。当前版本 **0.1.3**，属于实验性插件。

## 安装

需要能正常运行 KOReader 的设备及网络连接。Kindle 需要先完成适合自身机型和固件的越狱与 KOReader 安装；本仓库不包含越狱工具。接口适配参考 KOReader 2026.07.1，其他版本尚未全面验证。

1. 运行下方打包命令，解压 `dist/feishu-koreader-0.1.3-plugin.zip`。
2. 将 `feishu.koplugin` 文件夹复制到 `koreader/plugins/`，重启 KOReader。
3. 在工具菜单打开“飞书文档”；安装微信读书插件时，它紧随“微信读书”。
4. 选择“扫码登录”。首次使用先用手机扫码创建个人应用，再扫码授权读取文档；已有应用可选择“配置个人应用”。注册与授权受企业策略限制。
5. 打开“最近访问”，选中文档下载。下载完成后用 KOReader 阅读，也可在离线书架打开旧版本。

升级前退出 KOReader，用新目录替换旧 `plugins/feishu.koplugin`。账号和书架在 KOReader 数据目录的 `feishu/` 中，与插件代码分开保存。

## 功能与限制

- 最近访问列表、分页、Docx 和指向 Docx 的 Wiki 节点，也可手动输入链接导入。
- 标题、段落、列表、引用、代码、待办和基本表格转换为可重排文字；分栏按顺序展开。
- 通过认证图片预览接口取得图片并内嵌 EPUB。预览清晰度取决于服务端返回与原图，不能恢复低清原图；大图可在 KOReader 图片查看器放大。
- 下载显示正文块数、图片项数及大小、校验和保存阶段；支持取消。
- 下载失败或文档在下载期间修改时，保留已有 EPUB。新版本另存文件，旧阅读进度保留但不自动迁移。
- 不支持的块显示占位和原文链接；不承诺还原画板、多维表格、投票等交互内容。
- 暂不支持编辑、评论写回、跨端阅读进度同步、WebP/SVG 转码，以及“手机扫码投递文档链接”。

每次响应上限 16 MiB，单篇图片合计上限 100 MiB，正文最多 20000 个块。旧 EPUB 不自动删除。

## 授权和本地数据

每位用户使用自己的飞书应用，插件不分发共享密钥。申请范围：

```text
offline_access search:docs:read docx:document:readonly docs:document.media:download wiki:node:read
```

`KOReader 数据目录/feishu/credentials.json` 保存应用与用户凭证；支持 Unix 权限时设置为 `0600`，Kindle USB 用户分区不提供相同的文件权限隔离。不要上传该文件、书架数据、日志或下载文档。退出登录会保留离线文档。

网络层校验 CA 链与主机名，只访问配置的飞书/Lark 官方 API 与账号域名，拒绝重定向。CA 证书来源见 [NOTICE](feishu.koplugin/certs/NOTICE.md)。请求失败不会关闭 TLS 校验。403 会展示失败阶段和可用错误码，不统一解释为授权过期；图片预览被拒绝时保留旧版本。

## 开发与打包

需要 Python 3.9+；Python 和 Lupa 仅用于开发测试，设备端不需要它们。

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-dev.txt
.venv/bin/python -m unittest discover -s tests -v
python3 scripts/package.py
```

打包脚本使用显式文件清单，将插件包、源码包和 SHA-256 清单写入 `dist/`；可通过 `--output-dir` 指定目录。打包不访问网络、不使用账号凭证，也不读取设备数据。请在仓库根目录运行测试。

```text
feishu.koplugin/main.lua          菜单、二维码与后台任务
feishu.koplugin/feishu/client.lua 授权、搜索、正文与图片 API
feishu.koplugin/feishu/epub.lua   文档块到 EPUB 的转换
feishu.koplugin/feishu/store.lua  本地账号、书架、下载与原子发布
feishu.koplugin/feishu/tls.lua    TLS 与主机名验证
feishu.koplugin/feishu/transport.lua 受限 HTTP 传输
feishu.koplugin/feishu/errors.lua 错误提示
feishu.koplugin/feishu/menu.lua   菜单排序
scripts/package.py               可移植发布打包
tests/                           合成数据离线测试
```

验证范围见 [VALIDATION.md](VALIDATION.md)，版本变化见 [CHANGELOG.md](CHANGELOG.md)。早期依赖个人文档、工作区绝对路径和研究环境的探测脚本未纳入仓库；日常测试不需要飞书账号。

## 来源与许可

源码采用 **AGPL-3.0-or-later**，见 [LICENSE](LICENSE)。证书数据使用其单独声明的许可。交互思路参考 weread.koplugin，没有复制它的实现。

- [KOReader](https://github.com/koreader/koreader)：插件、二维码、后台任务与归档接口。
- [weread.koplugin](https://github.com/finlater/weread.koplugin)：阅读插件交互参考。
- [飞书官方 CLI](https://github.com/larksuite/cli)：个人应用注册、Device Flow 与图片预览接口参考。
