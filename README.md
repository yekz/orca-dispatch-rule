# Orca 调度规则

在 Orca 中按任务质量、剩余周额度和交接成本，选择主代理直接完成、Harness 内部编排或 Orca 外部分派。每个受派代理自行决定如何实现和验证，上级负责验收。

- [dispatch.md](dispatch.md) 是实际给代理读取的规则。调整预算阈值、渠道顺序和异常处理时修改此文件。
- [实践记录](NOTES.md) 记录选型示例、额度来源、故障恢复和验证边界。
- [install.ps1](install.ps1) 复制规则并生成本机配置示例。调度由代理按提示执行，脚本不会启动模型，也不会自动切账号。

## 在新电脑上使用

在 PowerShell 7 中运行以下命令。已有本地仓库时直接进入该目录。

```powershell
git clone git@github.com:yekz/orca-dispatch-rule.git
Set-Location orca-dispatch-rule
./install.ps1 -WhatIf
./install.ps1
```

默认写入用户目录下的 `~/.orca/instructions/dispatch.md` 和 `opencode.json`。路径有空格时可指定 `-Directory C:/OrcaRules`。预览只打印操作和配置，正式安装后再把输出合并到下面的入口。保留原有参数、环境变量和提示词，遇到同名设置时合并内容，避免重复定义。

| Orca 入口 | 如何接入 |
| --- | --- |
| 设置 → 智能体 → Codex → 参数 | 追加脚本打印的 `-c developer_instructions=…`，按 Enter 保存。已有开发者指令时将提示合入原值。 |
| 设置 → 智能体 → OpenCode → 环境 | 添加打印的 `OPENCODE_CONFIG`。若已有专用配置，在其 instructions 数组中追加规则路径即可。 |
| DSH | 将打印的 system-prompt 片段合入 **Orca 专用** profile 的 cordis.patch.yml，已有 personaSuffix 时追加提示。 |

原机器已有专门的启动适配，将 Orca 发起的 DSH ACP 会话路由到 `~/.dsh/profiles/orca-acp/`。新机器需先确认存在相应 profile 且 Orca 确实使用它。仅创建同名目录不能完成路由。这里不分发连接器、启动适配或账号配置。没有专用入口时跳过 DSH 接入，避免修改通用配置。

## 验证与维护

1. 在 Orca 内分别新建会话，先不提示规则路径，询问“按现有调度约定，周额度偏紧时如何选型？受派代理能否自行分派？只答规则，不启动任务”。核对回答和文件来源。
2. 在 Orca 外从独立终端新开同一工具，确认没有自动引用该文件。不要用继承了 Orca 环境变量的子终端做对照。
3. 要验证真实派工，可在测试工作区明确要求 Orca 编排执行只读任务，核对 Task、Dispatch、实际渠道与返回结果。真实调用可能消耗额度。

更新时先运行 `git pull --ff-only` 和 `./install.ps1 -Update -WhatIf`。核对差异后运行 `./install.ps1 -Update`，不同的旧文件会在原目录备份后被替换。若 opencode.json 有自定义内容，请手动合并，避免覆盖。安装目录不变时通常无需重复设置入口。回退时恢复备份，或撤销各入口中新增的参数、变量和提示并新开会话。

不要把个人调度规则写入业务项目的 AGENTS.md。只同步规则和通用经验，避免提交本机配置、凭据、快照、实际余额和会话记录。

## 一次选型

安装后在 PowerShell 7 运行 `& "$HOME/.orca/instructions/select-model.ps1"`。默认一次输出预算、快照年龄、按序排列的派工参数和核实提示。加 `-Details` 可获取完整 JSON。WorkBuddy 同组多账号时，本地按两地账号池 probes 中的 accountName 精确匹配推断地区，不输出账号名。存在歧义时一并查询 OpenCode 作为备选。预算充裕时默认不查外部目录。仅做预选，不会启动 Worker、切换账号或调用推理模型。

| 参数 | 使用场景 |
| --- | --- |
| `-External` | 不论周预算如何都要查外部候选 |
| `-SkipQuota` | 已有近期周额度读数，直接查外部候选 |
| `-Refresh` | 绕过目录缓存，换账号或更新连接器后使用 |
| `-SkipProvider workbuddy,trae` | 跳过不可用的渠道，按需查下一档 |
| `-CodexPath` | 指定当前账号使用的 codex.exe。默认查 PATH 和唯一运行中的 Codex 程序。只采信与当前会话账号一致的读数 |

只在用户目录 `~/.orca/cache/dispatch` 暂存候选模型 ID、CLI 路径、版本和时间，10 分钟后重查。外部选型每次读取本机积分快照，超过 30 分钟视为过期。row 是从 1 开始的组内行号，不能用于绑定账号。仅预选已识别渠道的当前账号，未识别的渠道、非当前账号、同组多条 current、到期先后、计费和地区仍需按实际连接器确认。目录查询失败或快照过期时 OpenCode 只作备选，不能据此认定没有临期积分。不要自动执行返回的文本。
