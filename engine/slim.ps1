# MiniSystem - slim engine: Appx removal, service disable, scheduled task removal, WinSxS cleanup
# All operations act on the mounted image at $script:MountDir.

function Get-PresetItems {
    # Load builtin presets\*.json then merge custom\*.json (same schema, same item name overrides).
    param([string]$Kind)
    $items = @{}
    $dirs = @((Join-Path $script:Root 'presets'), (Join-Path $script:Root 'custom'))
    foreach ($dir in $dirs) {
        if (-not (Test-Path $dir)) { continue }
        $files = Get-ChildItem -Path $dir -Filter '*.json' -ErrorAction SilentlyContinue
        foreach ($f in $files) {
            try {
                $doc = Get-Content -Path $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            } catch {
                Write-Warn "清单解析失败（已跳过）：$($f.Name) - $($_.Exception.Message)"
                continue
            }
            if (-not $doc.items -or $doc.kind -ne $Kind) { continue }
            foreach ($it in $doc.items) {
                if (-not $it.name) { continue }
                $items[$it.name] = @{
                    name = $it.name
                    desc = if ($it.desc) { $it.desc } else { '' }
                    risk = if ($it.risk) { $it.risk } else { 'low' }
                }
            }
        }
    }
    return @($items.Values)
}

# ---------- Appx / UWP ----------

function Get-MountedProvisionedAppx {
    $out = Invoke-Dism -Arguments @('/Image:' + $script:MountDir, '/Get-ProvisionedAppxPackage')
    $pkgs = @()
    foreach ($line in $out) {
        if ($line -match '^PackageName\s*:\s*(.+)$') { $pkgs += $Matches[1].Trim() }
    }
    return $pkgs
}

function Invoke-AppxSlim {
    if (-not (Test-MountActive)) { Write-Warn "请先在菜单 [3] 挂载镜像"; return }
    Write-Host "  扫描预装应用中..." -ForegroundColor Gray
    $installed = Get-MountedProvisionedAppx
    if ($installed.Count -eq 0) { Write-Warn "镜像内没有预装 Appx 包"; return }

    $presets = Get-PresetItems -Kind 'appx'
    $candidates = @()
    foreach ($p in $installed) {
        $hit = $null
        foreach ($ps in $presets) { if ($p -like ($ps.name + '*')) { $hit = $ps; break } }
        if ($hit) {
            $candidates += @{ name = $p; desc = $hit.desc; risk = $hit.risk }
        }
    }
    $unlisted = @($installed | Where-Object { $c = $_; -not ($candidates | Where-Object { $_.name -eq $c }) })
    if ($unlisted.Count -gt 0) {
        Write-Host "  镜像内还有 $($unlisted.Count) 个不在清单里的包（可在 custom\appx.json 添加）" -ForegroundColor DarkGray
    }

    $sel = Select-ManyItems -Title "选择要删除的预装应用" -Items $candidates -Label { param($i) "$($i.name)  - $($i.desc)" }
    if ($sel.Count -eq 0) { return }

    $changes = $sel | ForEach-Object { "删除预装应用：$($_.name)" }
    if (-not (Show-ConfirmList -Title "将删除以下预装应用（对未来新建用户生效）" -Items $changes)) { return }

    $fail = 0
    foreach ($s in $sel) {
        try {
            Invoke-Dism -Arguments @('/Image:' + $script:MountDir, '/Remove-ProvisionedAppxPackage', "/PackageName:$($s.name)") | Out-Null
            Write-Ok "已删除 $($s.name)"
        } catch {
            $fail++
            Write-Warn "删除失败 $($s.name)（部分系统核心包 DISM 会拒绝，可忽略）"
        }
    }
    if ($fail -eq 0) { Write-Log "appx slim done: $($sel.Count) removed" }
}

# ---------- Services (offline SYSTEM hive) ----------

function Invoke-ServiceSlim {
    if (-not (Test-MountActive)) { Write-Warn "请先在菜单 [3] 挂载镜像"; return }
    $hiveName = '_MiniSys_SYS'
    $hivePath = Join-Path $script:MountDir 'Windows\System32\config\SYSTEM'
    if (-not (Test-Path $hivePath)) { Write-Err "找不到镜像内 SYSTEM 注册表单元"; return }

    $presets = Get-PresetItems -Kind 'services'
    $regBase = "HKLM:\$hiveName\ControlSet001\Services"
    $mounted = $false
    & reg.exe load ("HKLM\" + $hiveName) $hivePath | Out-Null
    if ($LASTEXITCODE -eq 0) { $mounted = $true }
    else {
        Write-Err "注册表单元加载失败（退出码 $LASTEXITCODE）。先确认没有同名单元残留：reg unload HKLM\$hiveName"
        return
    }
    try {
        $candidates = @()
        foreach ($p in $presets) {
            $key = Join-Path $regBase $p.name
            if (Test-Path $key) {
                $cur = (Get-ItemProperty -Path $key -Name Start -ErrorAction SilentlyContinue).Start
                $candidates += @{ name = $p.name; desc = $p.desc; risk = $p.risk; curStart = $cur }
            }
        }
        $sel = Select-ManyItems -Title "选择要禁用的服务（Start 改为 4）" -Items $candidates -Label {
            param($i) ("{0,-22} {1}（当前 Start={2}）" -f $i.name, $i.desc, $i.curStart)
        }
        if ($sel.Count -eq 0) { return }

        $changes = $sel | ForEach-Object { "禁用服务：$($_.name)  - $($_.desc)" }
        if (-not (Show-ConfirmList -Title "将禁用以下服务" -Items $changes)) { return }

        $sets = @('ControlSet001')
        if (Test-Path "HKLM:\$hiveName\ControlSet002") { $sets += 'ControlSet002' }
        foreach ($s in $sel) {
            foreach ($set in $sets) {
                $key = "HKLM:\$hiveName\$set\Services\$($s.name)"
                if (Test-Path $key) {
                    Set-ItemProperty -Path $key -Name Start -Value 4 -Type DWord
                }
            }
            Write-Ok "已禁用服务 $($s.name)"
        }
        Write-Log ("service slim done: " + (($sel | ForEach-Object { $_.name }) -join ','))
    } finally {
        if ($mounted) {
            [gc]::Collect(); Start-Sleep -Milliseconds 300
            & reg.exe unload ("HKLM\" + $hiveName) | Out-Null
        }
    }
}

# ---------- Scheduled tasks (file + TaskCache registry) ----------

function Invoke-TaskSlim {
    if (-not (Test-MountActive)) { Write-Warn "请先在菜单 [3] 挂载镜像"; return }
    $taskDir = Join-Path $script:MountDir 'Windows\System32\Tasks'
    if (-not (Test-Path $taskDir)) { Write-Err "找不到镜像内计划任务目录"; return }

    $presets = Get-PresetItems -Kind 'tasks'
    $allTaskFiles = @(Get-ChildItem -Path $taskDir -Recurse -File -ErrorAction SilentlyContinue)
    $candidates = @()
    foreach ($p in $presets) {
        $hits = @($allTaskFiles | Where-Object { $_.Name -eq $p.name })
        if ($hits.Count -gt 0) {
            $candidates += @{ name = $p.name; desc = $p.desc; risk = $p.risk; file = $hits[0] }
        }
    }
    if ($candidates.Count -eq 0) { Write-Warn "镜像内未命中清单中的任何计划任务"; return }

    $sel = Select-ManyItems -Title "选择要删除的计划任务" -Items $candidates -Label {
        param($i) ("{0}  - {1}" -f $i.name, $i.desc)
    }
    if ($sel.Count -eq 0) { return }

    $changes = @()
    foreach ($s in $sel) {
        $rel = $s.file.FullName.Substring($taskDir.Length + 1)
        $changes += "删除任务文件：$rel（注册表 TaskCache 条目一并清理）"
    }
    if (-not (Show-ConfirmList -Title "将删除以下计划任务" -Items $changes)) { return }

    # SOFTWARE hive for TaskCache cleanup
    $softHive = '_MiniSys_SOFT'
    $softPath = Join-Path $script:MountDir 'Windows\System32\config\SOFTWARE'
    $softLoaded = $false
    if (Test-Path $softPath) {
        & reg.exe load ("HKLM\" + $softHive) $softPath | Out-Null
        if ($LASTEXITCODE -eq 0) { $softLoaded = $true }
    }
    try {
        foreach ($s in $sel) {
            Remove-Item $s.file.FullName -Force -ErrorAction SilentlyContinue
            if ($softLoaded) {
                try {
                    $treeBase = "HKLM:\$softHive\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree"
                    $relNoExt = [IO.Path]::GetFileNameWithoutExtension($s.file.Name)
                    # walk Tree to find the task key (path fragments use subkeys)
                    $taskKey = Get-ChildItem -Path $treeBase -Recurse -ErrorAction SilentlyContinue |
                        Where-Object { $_.PSChildName -eq $relNoExt } |
                        Where-Object { (Get-ItemProperty -Path $_.PSPath -Name Id -ErrorAction SilentlyContinue).Id } |
                        Select-Object -First 1
                    if ($taskKey) {
                        $guid = (Get-ItemProperty -Path $taskKey.PSPath -Name Id).Id
                        Remove-Item -Path $taskKey.PSPath -Recurse -Force -ErrorAction SilentlyContinue
                        Remove-Item -Path ("HKLM:\$softHive\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tasks\" + $guid) -Recurse -Force -ErrorAction SilentlyContinue
                    }
                } catch { Write-Warn "TaskCache 清理未完成（任务文件已删除，不影响禁用效果）" }
            }
            Write-Ok "已删除计划任务 $($s.name)"
        }
        Write-Log ("task slim done: " + (($sel | ForEach-Object { $_.name }) -join ','))
    } finally {
        if ($softLoaded) {
            [gc]::Collect(); Start-Sleep -Milliseconds 300
            & reg.exe unload ("HKLM\" + $softHive) | Out-Null
        }
    }
}

# ---------- WinSxS component store cleanup ----------

function Invoke-WinSxSCleanup {
    if (-not (Test-MountActive)) { Write-Warn "请先在菜单 [3] 挂载镜像"; return }
    Write-Host "  此操作清理组件存储中被取代的旧版本文件，耗时可能较长。" -ForegroundColor Gray
    if (-not (Show-ConfirmList -Title "WinSxS 组件存储清理" -Items @("DISM /Cleanup-Image /StartComponentCleanup"))) { return }
    try {
        $out = Invoke-Dism -Arguments @('/Image:' + $script:MountDir, '/Cleanup-Image', '/StartComponentCleanup')
        Write-Ok "WinSxS 清理完成"
    } catch {
        Write-Warn "清理未全部完成（镜像内缺少服务堆栈时 DISM 可能拒绝，可忽略）"
    }
}

# ---------- one-shot preset ----------

function Invoke-FullPresetSlim {
    if (-not (Test-MountActive)) { Write-Warn "请先在菜单 [3] 挂载镜像"; return }
    Write-Host ""
    Write-Host "  一键预设 = Appx 预装应用 + 服务禁用 + 计划任务清理，逐项执行。" -ForegroundColor Gray
    $ans = Read-MenuChoice "  继续? (Y/N)"
    if ($ans -notmatch '^[Yy]') { return }
    Invoke-AppxSlim
    Invoke-ServiceSlim
    Invoke-TaskSlim
    Write-Host ""
    Write-Host "  全部预设执行完毕。记得执行“卸载并保存变更”才会写入镜像。" -ForegroundColor Cyan
}
