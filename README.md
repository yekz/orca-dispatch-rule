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
