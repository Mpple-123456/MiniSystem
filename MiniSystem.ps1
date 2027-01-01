# MiniSystem - WIM/ESD 精简工具
# 用法: 右键"使用 PowerShell 运行"，或在管理员 PowerShell 中执行 .\MiniSystem.ps1
# 可选参数:
#   -WhatIf    试运行：只列出将要执行的变更，不实际执行
#   -NoBackup  关闭操作前自动备份原镜像（默认开启）
# 引擎: 挂载/组件操作 = 系统自带 DISM；重压缩/转换 = wimlib-imagex（缺失时自动下载）

param(
    [switch]$WhatIf,
    [switch]$NoBackup
)

$ErrorActionPreference = 'Stop'
$script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# ---- admin check ----
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host ""
    Write-Host "  需要管理员权限（挂载镜像、改注册表单元都要）。" -ForegroundColor Red
    Write-Host "  请右键以管理员身份运行 PowerShell，再执行本脚本。" -ForegroundColor Red
    Read-Host "按回车退出"
    exit 1
}

. (Join-Path $script:Root 'engine\common.ps1')
. (Join-Path $script:Root 'engine\wimlib.ps1')
. (Join-Path $script:Root 'engine\imaging.ps1')
. (Join-Path $script:Root 'engine\recomp.ps1')
. (Join-Path $script:Root 'engine\slim.ps1')

$script:Cfg = @{
    ImagePath    = $null
    ImageIndex   = 0
    DryRun       = [bool]$WhatIf
    BackupEnabled = (-not $NoBackup)
}

Write-Log ("start MiniSystem (dry-run=$WhatIf, backup=$(-not $NoBackup))")

function Show-Banner {
    Write-Host ""
    Write-Host "  =================================================" -ForegroundColor Cyan
    Write-Host "   MiniSystem - WIM/ESD 精简工具    (DISM + wimlib)" -ForegroundColor Cyan
    $flags = @()
    if ($script:Cfg.DryRun)        { $flags += '试运行:开' }
    if ($script:Cfg.BackupEnabled) { $flags += '备份:开' } else { $flags += '备份:关' }
    $img = if ($script:Cfg.ImagePath) { Split-Path -Leaf $script:Cfg.ImagePath } else { '未选择' }
    Write-Host ("   镜像: {0}   {1}" -f $img, ($flags -join ' | ')) -ForegroundColor Gray
    Write-Host "  =================================================" -ForegroundColor Cyan
}

function Show-MainMenu {
    Write-Host ""
    Write-Host "  当前镜像: $($script:Cfg.ImagePath)" -ForegroundColor Gray
    if ($script:Cfg.ImageIndex) { Write-Host "  当前索引: $($script:Cfg.ImageIndex)" -ForegroundColor Gray }
    Write-Host ""
    Write-Host "  [1] 选择镜像文件          (.wim / .esd / .swm)"
    Write-Host "  [2] 镜像信息与索引选择"
    Write-Host "  [3] 组件精简              (挂载后删 Appx / 禁服务 / 删计划任务 / 清理 WinSxS)"
    Write-Host "  [4] 重压缩导出            (ESD 固实 / WIM LZX / XPRESS)"
    Write-Host "  [5] 合并分卷 SWM -> WIM"
    Write-Host "  [6] 设置                  (试运行 / 备份 / wimlib 状态)"
    Write-Host "  [0] 退出"
}

function Show-SlimMenu {
    while ($true) {
        Write-Host ""
        Write-Host "  --- 组件精简 ---" -ForegroundColor Cyan
        Write-Host ("  挂载目录: {0}   {1}" -f $script:MountDir, $(if (Test-MountActive) { '[已挂载]' } else { '[未挂载]' })) -ForegroundColor Gray
        Write-Host ""
        Write-Host "  [1] 挂载镜像（ESD 会先提示转换）"
        Write-Host "  [2] 删除预装 Appx 应用"
        Write-Host "  [3] 禁用服务"
        Write-Host "  [4] 删除计划任务"
        Write-Host "  [5] WinSxS 组件存储清理"
        Write-Host "  [6] 一键执行全部预设（2+3+4）"
        Write-Host "  [7] 卸载并保存变更（写回原 WIM）"
        Write-Host "  [8] 卸载并放弃变更"
        Write-Host "  [0] 返回主菜单"
        $c = Read-MenuChoice "  选择"
        switch ($c) {
            '1' { Mount-WorkImage | Out-Null }
            '2' { Invoke-AppxSlim }
            '3' { Invoke-ServiceSlim }
            '4' { Invoke-TaskSlim }
            '5' { Invoke-WinSxSCleanup }
            '6' { Invoke-FullPresetSlim }
            '7' { Dismount-WorkImage -Mode commit | Out-Null }
            '8' { Dismount-WorkImage -Mode discard | Out-Null }
            '0' { return }
            default { }
        }
    }
}

function Show-SettingsMenu {
    while ($true) {
        Write-Host ""
        Write-Host "  --- 设置 ---" -ForegroundColor Cyan
        Write-Host ("  [1] 试运行模式 Dry-run : {0}" -f $(if ($script:Cfg.DryRun) { '开（不实际执行）' } else { '关' }))
        Write-Host ("  [2] 自动备份原镜像     : {0}" -f $(if ($script:Cfg.BackupEnabled) { '开' } else { '关' }))
        $wl = Get-WimlibPath
        Write-Host ("  [3] wimlib-imagex      : {0}" -f $(if ($wl) { $wl } else { '未安装（重压缩时自动下载）' }))
        Write-Host "  [4] 下载/安装 wimlib"
        Write-Host "  [5] 打开日志目录"
        Write-Host "  [0] 返回主菜单"
        $c = Read-MenuChoice "  选择"
        switch ($c) {
            '1' { $script:Cfg.DryRun = -not $script:Cfg.DryRun; Write-Log ("dry-run -> " + $script:Cfg.DryRun) }
            '2' { $script:Cfg.BackupEnabled = -not $script:Cfg.BackupEnabled; Write-Log ("backup -> " + $script:Cfg.BackupEnabled) }
            '4' { Install-Wimlib | Out-Null }
            '5' { if (-not (Test-Path $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }; Start-Process explorer.exe $script:LogDir }
            '0' { return }
            default { }
        }
    }
}

# ---- main loop ----
while ($true) {
    Show-Banner
    Show-MainMenu
    $c = Read-MenuChoice "  选择"
    switch ($c) {
        '1' { Select-ImageFile | Out-Null }
        '2' { Show-ImageInfo; Select-ImageIndex | Out-Null; Pause-Menu }
        '3' { Show-SlimMenu }
        '4' { Invoke-RecompExport; Pause-Menu }
        '5' {
            if (-not $script:Cfg.ImagePath) { Write-Warn "尚未选择镜像，先执行菜单 [1]" }
            else { Join-SwmToWim -FirstSwm $script:Cfg.ImagePath | Out-Null }
            Pause-Menu
        }
        '6' { Show-SettingsMenu }
        '0' {
            if (Test-MountActive) {
                Write-Warn "仍有镜像处于挂载状态，直接退出会留下挂载点"
                $ans = Read-MenuChoice "  卸载并放弃全部变更后退出? (Y=放弃变更退出 / N=返回菜单)"
                if ($ans -match '^[Yy]') {
                    Dismount-WorkImage -Mode discard | Out-Null
                    Write-Log 'exit (discard)'
                    break
                }
            } else {
                Write-Log 'exit'
                break
            }
        }
        default { }
    }
}
