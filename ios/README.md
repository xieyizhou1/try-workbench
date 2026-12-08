# 试穿工作台 iOS

SwiftUI 原生客户端包含试穿、商品库和生成历史。最低目标为 iOS 17。默认工作台地址为 https://try.jsnanshuo.com，也可在连接页改填其他 HTTPS 测试地址。

## 在自己的 iPhone 上运行

1. 用完整 Xcode 打开 `ios/TryWorkbench.xcodeproj`，选择 `TryWorkbench` scheme。
2. 在 **Signing & Capabilities** 选择自己的 Personal Team 或公司的开发者团队。若示例 Bundle ID 被 Apple 判定不可用，可改成团队下的唯一标识。
3. 选择自己的 iPhone 后点 **Run**。填入测试环境的地址和工作台访问码。访问码保存在 iOS 钥匙串里。

本机的 Xcode 模拟器或真机必须能访问配置的 HTTPS 入口。应用只在用户点「同意并生成」后提交照片。iOS 客户端始终通过工作台 API，媒体 MCP Key 保留在后端。

## 开启移动端 API

在目标环境现有 `.env` 里增加 `OPENTRYON_WORKSPACE_TOKEN`，使用独立随机访问码，至少 32 个字符。例如运行 `openssl rand -hex 32` 生成。保持现有媒体 MCP 配置并重建 API 容器。

```bash
docker compose up -d --build api
```

有访问码时，工作台 API 和素材 URL 都要求认证。iOS 用 Bearer 访问码。网页版可以访问同域的 `/api/v1/workspace-login` 登录，继续使用现有页面。没有设置访问码时，旧网页流程保持原行为，移动端入口返回 `503`。这是团队内部共享一个工作区的方案。

## 移动端接口

| 接口 | 用途 |
|---|---|
| `GET /api/v1/mobile/session` | 验证访问码，获取模型和商品数量限制 |
| `POST /api/v1/mobile/jobs` | 发送 multipart 的 `client_id`、`ai_consent=true`、`model_image` 和多项 `garment_images`，返回 `202` 和本地任务 ID |
| `GET /api/v1/mobile/jobs` | 查询最近任务，进行中优先 |
| `GET /api/v1/mobile/jobs/{id}` | 查询单笔任务，成功时通过 `history_id` 读取原有历史接口 |
| `GET /api/v1/model-presets` | 获取预设模特与图片 |
| `GET/POST/PATCH /api/v1/workspace/products` | 浏览、上传、编辑、归档、恢复商品。PATCH 需要商品 ID |
| `GET /api/v1/workspace/history` | 成片列表、详情与素材复用 |

任务 ID 由客户端生成，重试上传会沿用同一个 ID。SQLite 保存队列和状态。工作进程重启后会继续执行未开始的任务。执行中断时，已有成片存档的任务会恢复为成功，其他会显示为待核对。服务器不会自动再次提交这些任务。

## 验证

完整 Xcode 下可验证 iOS 编译。

```bash
xcodebuild -project ios/TryWorkbench.xcodeproj -scheme TryWorkbench \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

基础网络协议、multipart 和解码可使用 Mac 的 Swift 命令行工具验证。

```bash
swiftc ios/TryWorkbench/WorkspaceAPI.swift ios/Tests/WorkspaceAPIChecks.swift -o /tmp/tryworkbench-api-check
/tmp/tryworkbench-api-check
python -m unittest discover -s tests -p 'test_*.py'
```

后端回归用替身模拟万相，不会触发付费生成。真机验收用一张 iPhone HEIC 人像和上衣、裤子、鞋子各一张。确认结果出现后退出并重开 App，检查历史可回填四张输入图。生成期间切后台再回来，确认任务可继续查看。
