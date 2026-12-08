# HEIC Upload Implementation Plan

**Goal:** 支持 iPhone HEIC/HEIF 从上传、预览到商品保存/试穿的完整兼容。
**Architecture:** image_inputs.py 统一解码与限制；api_server 和 workspace_store 复用；lib/image-upload.ts 做异步转换；组件保留原布局。
**Tech Stack:** FastAPI / Pillow / pillow-heif 1.9.0 / Next.js / unittest。
**Spec:** ../requirements/heic-upload.md。

- [ ] 先编写真实编码 HEIC 的 API/商品/试穿/拒绝路径测试，隔离 fixture 数据库与 mock 生成服务，确认基线失败。
- [ ] 实现统一图片输入与转换 API，接入两条服务端业务链路；固定解码依赖与 Docker 文件。
- [ ] 前端公共转换函数接入人物、多商品与商品库；中文忙碌/失败反馈及选择数量限制。
- [ ] 运行数据盘独立 QA 测试和前端构建；独立代码审查；补齐拒绝/回归用例。
- [ ] 按项目测试配置构建镜像；保留旧镜像，更新测试服务并做无收费运行 smoke；逐条回填证据。
- [ ] 完整 diff/清洁检查、提交、push main 对齐；同步服务器文档本机副本。
