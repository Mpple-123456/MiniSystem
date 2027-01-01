# MiniSystem - imaging engine: image selection, mount/unmount, backup (DISM based)

$script:MountDir = Join-Path $script:Root 'mount'

function Test-MountActive {
    $out = Invoke-Dism -Arguments @('/Get-MountedImageInfo') -Quiet 2>$null
    if (-not $out) { return $false }
    return (($out -join "`n") -match 'Mount Dir\s*:\s*\S+')
}

function Select-ImageFile {
    while ($true) {
        Write-Host ""
        $raw = Read-MenuChoice "  输入镜像完整路径（.wim / .esd / .swm，回车=取消）"
        if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
        $raw = $raw.Trim('"').Trim()
        if (-not (Test-Path $raw)) { Write-Warn "路径不存在：$raw"; continue }
        $ext = [IO.Path]::GetExtension($raw).ToLower()
        if ($ext -notin @('.wim', '.esd', '.swm')) { Write-Warn "仅支持 .wim / .esd / .swm，当前是 $ext"; continue }
        if ($ext -eq '.swm') {
            $second = $raw -replace '\.swm$', '2.swm'
            if (-not (Test-Path $second)) { Write-Warn "分卷镜像需以第一卷开头，未找到 $second"; continue }
        }
        if ($script:Cfg.ImagePath -and (Test-MountActive)) {
            Write-Warn "当前有已挂载的镜像，换镜像前请先卸载（组件精简菜单 → 卸载）"
        }
        $script:Cfg.ImagePath = $raw
        $script:Cfg.ImageIndex = 0
        Write-Ok "已选择镜像：$raw"
        Write-Log "select image: $raw"
        return $true
    }
}

function Show-ImageInfo {
    if (-not $script:Cfg.ImagePath) { Write-Warn "尚未选择镜像，先执行菜单 [1]"; return }
    $file = Get-Item $script:Cfg.ImagePath
    Write-Host ""
    Write-Host "  文件：$($file.FullName)"
    Write-Host ("  大小：" + (Format-FileSize $file.Length))
    Write-Host ("  修改时间：" + $file.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))

    $idx = Get-WimIndexes -ImagePath $script:Cfg.ImagePath
    if ($null -eq $idx) {
        Write-Warn "wimlib 未安装，改用 DISM 读取索引（不含大小明细）"
        $idx = Get-DismImageIndexes -ImagePath $script:Cfg.ImagePath
    }
    if ($idx.Count -eq 0) { Write-Err "未能解析出任何镜像索引"; return }
    foreach ($i in $idx) {
        $archTag = if ($i.Arch) { " [$($i.Arch)]" } else { '' }
        Write-Host ("  索引 {0,-2}  {1}{2}" -f $i.Index, $i.Name, $archTag)
    }
    Write-Host "  提示：精简针对单个索引进行；重压缩导出可选择全部索引" -ForegroundColor DarkGray
}

function Select-ImageIndex {
    if (-not $script:Cfg.ImagePath) { Write-Warn "尚未选择镜像"; return $false }
    $idx = Get-WimIndexes -ImagePath $script:Cfg.ImagePath
    if ($null -eq $idx -or $idx.Count -eq 0) { $idx = Get-DismImageIndexes -ImagePath $script:Cfg.ImagePath }
    if ($idx.Count -eq 0) { Write-Err "无法读取镜像索引"; return $false }
    $sel = Select-OneItem -Title "选择要操作的镜像索引" -Items $idx -Label { param($i) ("索引 {0}  {1}" -f $i.Index, $i.Name) }
    if (-not $sel) { return $false }
    $script:Cfg.ImageIndex = $sel.Index
    Write-Ok "当前索引：$($sel.Index) - $($sel.Name)"
    return $true
}

# Copy the source image into backup\ before any operation that can mutate it.
function Backup-SourceImage {
    param([string]$Reason)
    if ($script:Cfg.DryRun) {
        Write-Warn "试运行模式：跳过备份（不会真正改动镜像）"
        return $true
    }
    if (-not $script:Cfg.BackupEnabled) {
        Write-Warn "备份已关闭，本次操作不保留原镜像副本"
        return $true
    }
    if (-not $script:Cfg.ImagePath) { return $false }
    $backupDir = Join-Path $script:Root 'backup'
    if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
    $src = Get-Item $script:Cfg.ImagePath
    $dest = Join-Path $backupDir ("{0}.{1}.{2}" -f $src.BaseName, (Get-Date -Format 'yyyyMMdd-HHmmss'), $src.Extension.TrimStart('.'))
    Write-Host "  备份原镜像（$Reason）..." -ForegroundColor Gray
    Copy-Item -Path $src.FullName -Destination $dest -Force
    if (-not (Test-Path $dest)) { Write-Err "备份失败，已中止操作"; return $false }
    $sizeText = Format-FileSize (Get-Item $dest).Length
    Write-Ok "备份完成：$dest（$sizeText）"
    return $true
}

function Mount-WorkImage {
    if (-not $script:Cfg.ImagePath) { Write-Warn "尚未选择镜像"; return $false }
    if (-not $script:Cfg.ImageIndex) { Write-Warn "尚未选择索引，先在菜单 [2] 里选定"; return $false }
    if (Test-MountActive) { Write-Warn "已有挂载的镜像，请先卸载"; return $false }

    $ext = [IO.Path]::GetExtension($script:Cfg.ImagePath).ToLower()
    if ($ext -eq '.esd') {
        Write-Warn "DISM 无法挂载 ESD，需要先转换为 WIM（wimlib，输出到镜像所在目录）"
        $ans = Read-MenuChoice "  现在转换? (Y/N)"
        if ($ans -match '^[Yy]') {
            $newPath = Convert-EsdToWim -EsdPath $script:Cfg.ImagePath
            if ($newPath) {
                $script:Cfg.ImagePath = $newPath
                Write-Ok "已切换到转换后的 WIM：$newPath"
            } else { return $false }
        } else { return $false }
    } elseif ($ext -eq '.swm') {
        Write-Warn "分卷 SWM 无法直接挂载，需要先合并为 WIM（wimlib join）"
        $ans = Read-MenuChoice "  现在合并? (Y/N)"
        if ($ans -match '^[Yy]') {
            $newPath = Join-SwmToWim -FirstSwm $script:Cfg.ImagePath
            if ($newPath) {
                $script:Cfg.ImagePath = $newPath
                Write-Ok "已切换到合并后的 WIM：$newPath"
            } else { return $false }
        } else { return $false }
    }

    if (-not (Backup-SourceImage -Reason '挂载编辑会直接写入原 WIM')) { return $false }

    if (Test-Path $script:MountDir) {
        Remove-Item $script:MountDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    New-Item -ItemType Directory -Path $script:MountDir -Force | Out-Null
    Write-Host "  挂载中（大镜像可能需要几分钟）..." -ForegroundColor Gray
    try {
        Invoke-Dism -Arguments @('/Mount-Image', "/ImageFile:$($script:Cfg.ImagePath)", "/Index:$($script:Cfg.ImageIndex)", "/MountDir:$script:MountDir") | Out-Null
    } catch {
        Write-Err "挂载失败：$($_.Exception.Message)"
        return $false
    }
    Write-Ok "已挂载到 $script:MountDir"
    return $true
}

function Dismount-WorkImage {
    param([ValidateSet('commit','discard')][string]$Mode)
    if (-not (Test-MountActive)) { Write-Warn "当前没有挂载的镜像"; return $false }
    $label = if ($Mode -eq 'commit') { '保存变更' } else { '放弃变更' }
    if ($Mode -eq 'commit') {
        $ans = Read-MenuChoice "  确认把所有变更写回原镜像（$($script:Cfg.ImagePath)）? (Y/N)"
        if ($ans -notmatch '^[Yy]') { Write-Host "  已取消，可改用“放弃变更”" ; return $false }
    }
    try {
        $flag = if ($Mode -eq 'commit') { '/Commit' } else { '/Discard' }
        Write-Host "  卸载中（$label）..." -ForegroundColor Gray
        Invoke-Dism -Arguments @('/Unmount-Image', "/MountDir:$script:MountDir", $flag) | Out-Null
    } catch {
        Write-Err "卸载失败：$($_.Exception.Message)"
        Write-Host "  可稍后重试，或用 DISM /Cleanup-Mountpoints 处理残留" -ForegroundColor Gray
        return $false
    }
    Write-Ok "卸载完成（$label）"
    return $true
}
