# 调度实践记录

## 先算时间，再判断余量

Codex app-server 初始化后可只读请求 `account/rateLimits/read`。在返回的 rateLimits.primary 与 secondary 中按 windowDurationMins = 10080 识别周窗口，确认对应当前账号。resetsAt 按 Unix 秒计算。历史 Token 统计和短时用量不能代替实时周额度。

例如同样剩 20%，离重置还有 4 天时每天可用 5 个百分点，适合把明确任务外派。只剩 1 天时每天可用 20 个百分点，优先内部解决。若预计一次任务就会用完剩余额度，仍应留出验收余量。90% 和 110% 是相对整周均摊速度的可调阈值。

## 分清几个容易混淆的读数

- DSH Connect Credits 快照先看 at（原机器为毫秒时间戳）和 status，再看 groups 下各账号的 expiringSoon、current 和 limit。曾观察到 Trae 提供临期值、Qoder 返回空值。空值代表未知。快照可能滞后。
- Orca 模型目录表明渠道提供某个模型。它不能证明实际登录账号、免费资格、临期积分的抵扣顺序或本次扣费。OpenCode 的免费入口与 Go 付费入口要分开核对。其他渠道同名 HY4 也不能证明 WorkBuddy 模型可用。
- 复杂排错需要复用上下文时，内部并行定位可能节省交接和返工。批量修改且验收标准明确时，外派通常更合适。避免多个代理写同一文件。

## 派工和恢复

使用当前 Orca 提供的 CLI。以下命令只查询指南、选项和模型目录。模型 ID 可能随连接器版本变化。

```powershell
$cli = if ($env:ORCA_CLI_COMMAND) { $env:ORCA_CLI_COMMAND } else { 'orca' }
& $cli skills get orchestration
& $cli orchestration worker-start --help
& $cli agent models --agent dsh --json
& $cli agent models --agent opencode --json
```

任务说明建议写明“目标、可改范围、不得覆盖的现有改动、验收方式、需要返回的证据”。例如“只改导出器的日期格式，保留旧接口。自行选择实现和内部编排方式，返回改动文件和测试结果”。由主代理复核差异和关键测试。

区分两类失败。派工请求失败时，先按 Orca 回执恢复，防止重复创建 Worker。已运行的 Worker 因额度耗尽退出时，确认停止后检查已落盘的差异，保留通过的测试，只把剩余工作交给下一个可用模型。优先等唤醒，避免反复拉取中间日志。

## 已验证的范围

原 Windows 环境已检查 Orca 中 Codex 参数和 OpenCode 环境的持久化、DSH 专用配置合并、独立入口的配置隔离、周额度读取和模型目录。尚未完整验证所有渠道的真实扣费、嵌套编排、唤醒和额度耗尽后的自动续接。换机或升级后按 README 重新验证。

## 地区池与免费入口

DSH 负责临期积分和免费账号的选择、轮换。外层只指定地区渠道和模型。国内和国际池独立，不因一个账号限流排除整个渠道。WorkBuddy 免费 HY4 Flash 的 ID 是 hy4flash-free，勿与 hy4flash 混淆。国际池另有用户确认的 DeepSeek-V4.1 Flash 每日免费额度，默认排在临期之后、HY4 Flash 之前。目录未暴露时标明跳过，同名混合计费入口要先确认免费状态。无法归属地区的临期记录不猜测地区。

### WorkBuddy 国际模型没有出现在 Orca 时

检查 DSH 桌面端国际区的模型勾选。lastCatalog 是可见目录，enabledModelIds 是启用清单。Orca 专用 bridge 在新进程中读取桌面配置。启用后刷新 Orca 模型目录并用 select-model.ps1 -Refresh 排除旧缓存。国际区同名的 deepseek-v4.1-flash 和带 -sg 的版本计费可能不同，只按精确 ID 匹配。workbuddy-promo.cjs 使用 Node.js 和 DSH 桌面端已有的 yaml 依赖，只在普通版启用、倍率为零且零倍率活动处于有效期时返回截止时间。无法读取时不推定免费。活动期限不能证明每日剩余额度。
国际池有余额时优先用 SG 消耗积分，国际临期时按临期档处理。SG 余额耗尽后仍可使用同区普通版免费活动。两者共享地区标识，按模型顺延，勿直接排除整个国际区。
