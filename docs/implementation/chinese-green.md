# 中文界面与绿色配色验收

对应需求：../requirements/chinese-green.md。日期：2026-12-08。

## 实现

- app/page.tsx：试穿页标题、上传提示、生成按钮、费用说明、状态、空态、预览对比和本地错误提示汉化；生成提示词、模型标识与 API 参数未变。
- components/image-upload.tsx、multi-image-upload.tsx：各上传布局的提示、移除按钮与图片标签汉化。
- components/workspace-nav.tsx、app/layout.tsx：中文工作台名称和页面描述。
- tailwind.config.js、app/globals.css、components/ui/card.tsx 及三个业务页面：深绿主色、浅绿背景、青绿费用区与翠绿导航/链接；硬编码色值同步调整；错误提示保留警示色。
- .gitattributes：为前端文本和需求文档统一 LF，避免 Windows 文件同步到 Linux 后产生整文件换行差异。

## 验证与边界

1. 生产构建执行 Next 编译、lint、TypeScript 检查、静态页面生成，通过；保留原有 img 优化及浏览器数据时效警告，未弱化检查。
2. Edge 实际浏览：中文标题、上传提示、分类、费用、空态与按钮正常显示；桌面双列与 400px 窄屏单列布局可用。视觉检查发现的模型选中态红色残留已改为 primary 绿色。
3. 服务器验证脚本 `/etc/try-workbench/verify-try-workbench.py`：API 健康、HTML 与 12 个静态资源、商品/历史/模特接口、参数错误响应、SQLite 完整性、MCP 认证与工具发现均通过。
4. `/etc/try-workbench/verify-public-try-workbench.py`：首页、商品页、历史页、商品 API、历史 API 均 200，无登录跳转。
5. 代码 diff 仅包含本需求的文案/配色、换行规则及需求/验收文档；运行配置和凭据位于 /etc，未入库。以最终 Git 提交、远端 main 对齐和 systemd/容器状态作为收尾证据。

本次验收范围为界面调整，5 项验收均需当前构建、运行和同步证据；不据此宣称已完成真实付费出图回归。未新增依赖，未变更 Caddy 路由、数据结构或持久化卷。

## 命令

```bash
docker build --network host -f /etc/try-workbench/Dockerfile.web.deployment -t try-workbench-web:chinese-green ./demo/virtual-tryon
docker compose --env-file /etc/try-workbench.env up -d --no-build --wait web
docker compose --env-file /etc/try-workbench.env exec -T api python - < /etc/try-workbench/verify-try-workbench.py
docker compose --env-file /etc/try-workbench.env exec -T api python - < /etc/try-workbench/verify-public-try-workbench.py
git diff --check
git diff --cached --check
git status --short
git rev-list --left-right --count HEAD...origin/main
systemctl is-active try-workbench.service caddy.service
```

本次仅构建和更新 web，沿用原部署的镜像源与 Python 基础镜像差异。旧版前端镜像保存在 `try-workbench-web:before-chinese-green`，数据卷保持不变。
