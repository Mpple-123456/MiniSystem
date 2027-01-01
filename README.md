# MiniSystem

PowerShell 菜单式 WIM/ESD 精简工具。挂载编辑走系统自带 DISM，重压缩走 wimlib——ESD 固实压缩（LZMS）的体积比 DISM 的 maximum 档更小。

针对 Win10/11 的 `install.wim` / `install.esd`，也支持 `boot.wim` 和分卷 `install.swm`。

## 功能

| 菜单 | 功能 | 引擎 |
| --- | --- | --- |
| 1 | 选择镜像（.wim / .esd / .swm） | — |
| 2 | 镜像信息与索引选择 | DISM / wimlib |
| 3 | 组件精简：删预装 Appx、禁服务、删计划任务、WinSxS 清理 | DISM + 离线注册表 |
| 4 | 重压缩导出：solid ESD（默认）/ WIM-LZX / LZX:100 / XPRESS | wimlib |
| 5 | 合并分卷 SWM → WIM | wimlib |
| 6 | 设置：Dry-run、备份开关、wimlib 状态 | — |

## 运行要求

- Windows 10/11，PowerShell 5.1（系统自带，无需安装 PS7）
- 管理员权限 PowerShell（挂载镜像和改注册表单元都需要）
- wimlib-imagex.exe：第一次用到重压缩时自动从 [wimlib.net](https://wimlib.net/downloads/) 下载，也可以手动放到 `tools\wimlib\`

## 使用

```powershell
# 管理员 PowerShell 中：
cd E:\MiniSystem
.\MiniSystem.ps1

# 试运行：只列出将要执行的变更，不实际执行
.\MiniSystem.ps1 -WhatIf

# 关闭操作前自动备份（默认开启）
.\MiniSystem.ps1 -NoBackup
```

典型流程：菜单 1 选镜像 → 菜单 2 选索引 → 菜单 3 挂载并勾选要删的组件 → 菜单 3-7 卸载保存 → 菜单 4 重压缩导出。ESD 会先提示转成 WIM 再编辑（DISM 不能挂载 ESD）。

## 精简清单

内置清单在 `presets\`，每项带风险分级（安全 / 注意 / 高危）：

- `appx.json` — 36 个预装 UWP 应用
- `services.json` — 24 个可禁用服务（WSearch 标了高危）
- `tasks.json` — 18 个计划任务（CEIP 遥测为主）

自定义：把同名文件复制到 `custom\` 目录修改即可，工具会合并两者；清单里没有的组件，按同格式加一条 name/desc/risk 就能出现在勾选列表里。

## 安全机制

- **Dry-run**：`-WhatIf` 或菜单 6 里开启，所有变更只列出不执行
- **执行前确认**：每批操作先打印编号变更清单，输入 Y 才动手
- **自动备份**：挂载编辑前把原镜像复制到 `backup\`（挂载提交会直接写回原 WIM）
- **操作日志**：`logs\MiniSystem-YYYYMM.log`

## 注意

- 计划任务只删任务文件并清理 TaskCache，不动组件本体；服务只改 Start 值，随时可改回来
- WSearch（Windows 搜索）禁用后系统搜索不可用；玩 Xbox 游戏保留 Xbox 相关服务
- 镜像内未收录的预装包会提示数量，不自动删除
- 改过的镜像装完系统缺东西，先用 `backup\` 里的原镜像重新来，别怪工具

## 目录结构

```
MiniSystem/
├── MiniSystem.ps1      # 入口，主菜单
├── engine/             # common / wimlib / imaging / slim / recomp
├── presets/            # 内置精简清单
├── custom/             # 你的自定义清单（放这里覆盖预设）
├── backup/             # 原镜像备份（运行时生成）
├── logs/               # 操作日志（运行时生成）
├── mount/              # 挂载点（运行时生成）
└── tools/wimlib/       # wimlib-imagex.exe（自动下载）
```
