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
6. **Worktree 与主分支同步规则（防 Xcode 编到旧代码）**：
   - **默认留在 `main`**：单任务开发时直接操作主仓库 `/Users/weiweng/Desktop/veyo` 的 `main` 分支，**不要**主动新建 worktree 或功能分支；仅在明确存在并行任务（或多个 agent 同时改同一仓库）时才使用独立 worktree。
   - **被运行器自动放进 worktree 时的收尾**：如果当前会话已被运行器置于 `~/.gemini/antigravity/worktrees/...` 中，完成本地 commit 并通过验证后，检查 `git -C /Users/weiweng/Desktop/veyo status --short` 与 `git worktree list`：
     - 若主仓库 `main` 工作区干净且**没有其他正在进行的并行 worktree**，自动将本次提交快进合并回主仓库 `main`（`git -C /Users/weiweng/Desktop/veyo merge --ff-only <当前分支>`），确保用户切回 Xcode 按 `⌘R` 立刻编到最新改动；
     - 若检测到**存在其他并行 worktree** 或 `main` 有未提交改动，则保持隔离不合并，并在交付摘要中明确提示分支名，等并行任务全部结束后统一合并。
