# AGENTS.md — Veyo Desktop

> 开工前必须先阅读根目录的 `DEV_HANDOFF.md`，只读与本次任务直接相关的文件。

## 硬约束（不可违反）
1. **低 Token 验证闭环**：每次改完代码**必须**运行 `./scripts/check.sh`（串联 `lint.sh` + `swift build`，只输出最多 25 行截断报错）；**严禁**裸跑全量构建输出几千行日志。
2. **最多自动修 2 轮**：`check.sh` 连续 2 轮仍失败时，立刻停下汇报根因与卡点，由用户决策。
3. **最小改动 + 自动本地 Commit**：单次只动一个明确模块；每完成一个新功能、新增内容或修复 bug 且通过验证后，**自动执行本地 `git commit`**（使用规范提交信息：`feat(scope): ...` / `fix(scope): ...` / `task(scope): ...`，便于后续发版自动生成更新日志），**不自动 `git push` 或发起 PR**。交付时只需输出：
   - **3 行核心改动逻辑摘要**（改了什么、为什么这么改）
   - **本次已提交的 commit hash 与 message**
   - 提醒用户在 Xcode 按 `⌘R` 或应用内按 `⌃⌥⌘R` 验收。
4. **0-Token 发版**：版本号更新、README 同步、打 tag 与推送统一走 `./scripts/release.sh`，严禁提交 `.swiftpm/` 或 `.DS_Store`。
5. **方向护栏**：服务个人摄影/视频工作流与未来批量 AI 修图/剪辑接口，不擅自扩建繁杂传统 UI。
