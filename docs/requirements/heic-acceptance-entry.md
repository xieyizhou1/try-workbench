# HEIC 验收工作副本

测试数据库放在本轮 db，验收结束后将虚拟环境内两个 certifi 公共 CA 包单独保留在本轮 reports。只有回收计划包含 work 且定时器能清除工作目录才算完成。不得放宽凭据和数据库保护。

测试机的本地和线上兼容性验收脚本均由 try-workbench-qa 通过 nanshuo-acceptance 执行。未从入口启动时只重入一次。管理员使用 git archive 导出已审核提交到 /data/tools/acceptance-inputs/try-workbench/<提交号>/source.tar，保存 source.sha256，current 指向该提交。入口校验提交号、摘要及脚本一致性。仅导出提交快照，不复制 Git 历史。依赖和临时工作区仅写本轮副本，日志、报告与样例独立保留。提交不可读或不匹配时终止，退出非零不得触发回收。验收使用隔离导出和模拟依赖，禁止发起付费生成或业务发布。
