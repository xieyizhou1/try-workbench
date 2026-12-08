# HEIC 上传当前实现与验收

2026-12-08，服务器权威源码 `/data/projects/try-workbench`，测试域名 https://try.jsnanshuo.com。

## 当前状态

HEIC 转换、商品库、模拟试穿链路已实现并部署。用户手机实测进入了生成阶段，但随后出现旧版通用媒体预检错误；该历史故障尚未重现，不能报告真实出图已通过。当前保留 feature/heic-upload 测试分支，等待用户回归后再决定 main 提升。

| 验收 | 实现/证据 | 状态 |
|---|---|---|
| AC-1 转换/方向/元数据 | image_inputs.py；HEIC orientation=6 fixture、元数据清除测试；公网转换 smoke | 完成 |
| AC-2 浏览器预览/处理状态 | lib/image-upload.ts、use-image-preparation.tsx；7 条 helper 测试；独立审查；用户手机实测仍待完整反馈 | 待手机回归 |
| AC-3 商品库兼容 | workspace_store.py；隔离数据库真实 HEIC 保存与 JPEG 读取测试 | 完成 |
| AC-4 试穿/历史 JPEG | api_server.py；mock MCP 实际执行接口和历史读取，不产生收费 | 完成 |
| AC-5 输入边界 | 空/坏/视频伪装/截断 JPEG/输入字节/像素/输出字节限制及 JPG/PNG/WebP 回归 | 完成 |
| AC-6 构建/审查/部署 | 生产 build/typecheck；独立审查 PASS；健康和公网 smoke；测试分支 push 并 0/0 对齐；代码版本 13565c0 的 GitHub CI 47994848931 success | 完成 |

按完整条目保守计数，当前 5/6（83%）；AC-2 手机回归确认前，不标记基本完成。媒体瞬时失败的定位见 ../requirements/media-preflight-errors.md；不能用本次免费预检通过替代用户真实出图验收。此处更新仅补文档，运行代码与已通过 CI 的 13565c0 一致。

## 新鲜验证记录

- RED：`/data/acceptance/try-workbench/20261208T032239Z-cfmu095y`，原版本 4 条 HEIC 测试按预期失败。
- GREEN：`/data/acceptance/try-workbench/20261208T033058Z-n6evvo2a`，10 条后端、7 条前端测试与 Next 生产构建通过。
- 公网 HEIC：`/data/acceptance/try-workbench/20261208T033525Z-yos9cbkh/reports/heic-live.json`，真实编码 HEIC → 200 JPEG，损坏文件 →400，无跳转，无收费生成。
- 媒体诊断 RED：`/data/acceptance/try-workbench/20261208T052524Z-16l79btr`，模拟超时/断连/缺字段原包装均不能准确提示。
- 媒体诊断 GREEN：`/data/acceptance/try-workbench/20261208T052805Z-s0bwj6o_`，12 条后端、7 条前端通过；覆盖不可信提交状态不得建议重试。报告位于各 run/reports。
- 工作台运行检查：systemd active、API healthy、127.0.0.1:3100；网页及 12 个静态资源、商品/历史/模特 API、SQLite quick_check 和 MCP initialize/tools/list 均通过。
- 独立代码审查：已修复截断 JPEG 像素未解码、异步素材选择覆盖、不可信提交状态误报安全重试；最终无 Critical/Important。

正式 QA 使用 try-workbench-qa 和 `/usr/local/bin/nanshuo-acceptance`，HOME/TMP/缓存、工作副本和 fixture 数据库均在数据盘。诊断增量测试复用内容未变的只读 QA Python 依赖运行时，`-B` 禁止向旧目录写字节码；新 HOME/fixture/报告仍属于独立 run。中央 acceptance-data 文档在给定旧路径缺失，已读取 /data/tools/acceptance-data 发布规则与已安装入口。

## 运维边界

- Python Dockerfile 新增 image_inputs.py，requirements-server.txt 固定 pillow-heif==1.9.0；API 部署配置同步更新 /etc/try-workbench/Dockerfile.api.deployment。
- 最大 20 MiB / 商品库 12 MiB，5000 万像素，最多两个解码并发；HEIC 主图转 JPG，不保留 EXIF/GPS；转换接口不保存原始文件。
- 数据卷、访问方式和绿色界面不变。旧镜像保留 before-heic；媒体诊断单独保留 before-preflight-diagnostics。未修改媒体 MCP 服务及 Caddy。
- CI：.github/workflows/heic-regression.yml 执行学习记录中的后端/前端回归命令和前端构建。配置入库不代表远程 CI 已成功。
- 不包含 MOV/Live Photo 动画、iPhone 全型号逐机验收、真实付费出图或媒体服务超时根因确认。

诊断日志仅包含随机参考编号、阶段、异常类型、可选状态码和耗时；不记录图片、提示词、凭据、签名 URL 或异常原文。

## 13:36 手机断连修复

编号 c5adb716ddaf 在 upload_2、10185ms 失败；对应网关请求约 10.4 MB、上传流 unexpected EOF。免费运行对照用 10,207,323 字节合成 JPEG 复现三次 ConnectionError → ProtocolError → TimeoutError。素材上传原 timeout=(10,120) 的连接设置也限制发送；调整上传为 (60,120) 后连续三张成功（累计 17.33、34.12、50.99 秒），测试资产逐张删除，没有调用收费提交。RPC 保持 (10,30)。不修改原图、媒体服务或网关。

- RED：20261208T053938Z-27pekfn1，新增上传发送预算测试因 (10,120) 不符合预期失败。
- GREEN：20261208T053955Z-r6wd00a3，13 后端 + 7 前端测试通过。
- 最终学习门禁：20261208T054121Z-3khfbmbv，13+7、中央 schema、prefinish 与 validate-learning-loop --run-commands 通过。中央脚本复制至只读数据盘辅助目录供 QA 使用，未扩大 QA 对 /home 的权限；学习记录 ID 对齐中央 LEARN-YYYY-NNN 规范。
- 独立复审 PASS，无 Critical/Important；60 秒为 socket 等待，不是全请求总时限。
- 复用现有 CI 后端全量发现测试，并将媒体学习记录提升 enforced，增加 CI 记录检查。
- 手机真实出图仍待用户重试确认，HEIC 完整验收仍保守保持 5/6（83%）。此前所有通用错误不能一律归因本次发送超时。

## 提交不确定状态误报修复

现有任务 mt_7407f623d55a49413d0df2d8451a9b84e9c986d8cb09914f 免费查询返回 SUBMISSION_UNCERTAIN、upstream_transport_error、submit。持久化 image_sync 记录约65.11秒后不确定，无上游任务号和结果。不能确认计费、成功或失败，也无法通过当前 MCP 恢复此同步任务；没有重提收费请求。

_get_image_url 原遗漏不确定和进行中状态，错误显示无图。新增七种状态的显式中文提示，在任何下载前拒绝，带任务号和勿重复提交提示；成功及额度拒绝行为保留。状态提示修复不代表上游通信根因或真实出图已解决。

RED：20261208T055015Z-3j8ez65g，七状态原实现错误进入下载；GREEN：20261208T055029Z-5lygff8l，15后端+7前端通过，中央学习门禁通过。新 LEARN-2026-003 由既有 CI runner 验证并执行后端防线。整体手机验收仍5/6（83%），本任务结果/计费需供应商侧核对。

## 同步生成等待配套调整

用户批准上游同步图像读取等待300秒；工作台submit_image等待360秒，其他RPC和上传预算不变、仍只提交一次。RED 20261208T060250Z-9exogybt在180秒配置下失败；GREEN 20261208T060325Z-ojn7p_1g及最终20261208T060529Z-qn_txckk，16后端+7前端与学习门禁通过。LEARN-2026-004接入CI；独立复审PASS。无前端改动，因此本次不重复未改变的前端生产构建；由提交CI执行既有构建。没有真实收费生成，不能代替手机出图验收，旧任务仍不确定。
