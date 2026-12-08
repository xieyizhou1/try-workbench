# OpenTryOn 工作台

这个版本在 OpenTryOn 上增加了多件商品试穿、万相媒体 MCP 接入、商品库和生成历史。历史任务保存模特原图、商品原图和成片，可以把原素材带回试穿页。Docker 部署版使用媒体 MCP，无需在服务器上安装本地生图模型或 GPU 依赖。

## 用 Docker 部署

服务器需要 Docker 和 Compose。克隆仓库后，进入目录并创建本地配置。

```bash
git clone https://github.com/xieyizhou1/try-workbench.git
cd try-workbench
cp .env.example .env
chmod 600 .env
```

编辑 `.env`，填写已有的媒体 MCP 地址和 Bearer 密钥。密钥值直接填写，无需加 `Bearer ` 前缀。

```dotenv
MEDIA_MCP_URL=https://your-mcp.example.com/path
MEDIA_MCP_TOKEN=replace-with-your-token
```

```bash
docker compose up -d --build
docker compose ps
curl -fsS http://127.0.0.1:3100/api/v1/workspace/products
```

默认入口监听服务器本机的 `127.0.0.1:3100`。网页、商品图和 API 使用同一域名，FastAPI 端口留在 Compose 内部。远程访问时，在已有网关上配置 HTTPS 和访问控制，再反代到 `http://127.0.0.1:3100`。例如使用 Nginx 时，可以将上传上限设为 `200m`、读取超时设为 `600s`，以覆盖多图上传和等待出图。此版本是单工作区，网关应同时保护页面、图片和 API。

## iPhone 客户端

原生客户端工程在 `ios/TryWorkbench.xcodeproj`。移动端使用独立的工作台访问码，并支持退出 App 后继续查看生成任务。真机运行、服务端配置和接口见 [iOS 部署与使用](ios/README.md)。

## 素材与数据

- 支持 iPhone 的 HEIC/HEIF 照片。浏览器选择后会先上传到服务器转换为 JPG，再进行预览、保存或试穿，无需修改手机相机设置。转换接口不保存原 HEIC 文件；转换后不保留 EXIF/GPS 元数据。
- 人物/商品参考图每张最大 20 MB，商品库每张最大 12 MB；最多 5000 万像素。HEIC 转换后的 JPG 也受同一大小限制。MOV 视频和 Live Photo 动画不支持，只处理照片主图。
- 本工作台 API 的安装依赖为 `requirements-server.txt`（包含 HEIC 解码插件）。根目录 `requirements.txt` 为上游 GPU 流程保留，不用于部署此工作台 API。

- `workspace` 卷存放 SQLite 数据库和商品、历史图片，`generated` 卷存放原流程落盘的成片。备份时一起保留两个卷。
- 预设模特可放入 `model-presets` 卷。应用读取 JPG、PNG 或 WebP。服务启动后可用 `docker compose cp ./model.jpg api:/app/model-presets/model.jpg` 添加。
- 初始化后，商品库和历史为空。部署仓库不包含本机的数据库、试穿图、预设素材和密钥。尽量保持这三个数据卷持久化，重建应用时使用 `docker compose up -d --build`。

## 原项目与许可

基于 [TryOn Labs 的 OpenTryOn](https://github.com/tryonlabs/opentryon)。本版本使用的上游快照为 [`5e84673`](https://github.com/KShakilRana2026/opentryon/commit/5e84673cb800fdfdffddaf0ba27dc4412de26734)，在此基础上修改了生图接入、试穿界面、素材存储和部署配置。上游采用 [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/)，许可范围为非商业用途。用于商业电商生产前，应取得权利人的商业授权。
