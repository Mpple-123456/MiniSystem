# MiniSystem - wimlib engine: locate / auto-download / invoke wimlib-imagex.exe

$script:WimlibVersion = '1.14.5'
$script:WimlibUrl = "https://wimlib.net/downloads/wimlib-$($script:WimlibVersion)-windows-x86_64-bin.zip"
$script:WimlibDir = Join-Path $script:Root 'tools\wimlib'
$script:WimlibExe = Join-Path $script:WimlibDir 'wimlib-imagex.exe'

function Get-WimlibPath {
    if (Test-Path $script:WimlibExe) { return $script:WimlibExe }
    return $null
}

function Ensure-Wimlib {
    if (Test-Path $script:WimlibExe) { return $script:WimlibExe }

    Write-Host ""
    Write-Warn "未找到 wimlib-imagex.exe（重压缩 ESD/WIM 必需，DISM 压缩率远不如它）"
    Write-Host "  将从官方源下载：$($script:WimlibUrl)" -ForegroundColor Gray
    Write-Host "  保存到：$($script:WimlibDir)" -ForegroundColor Gray
    $ans = Read-MenuChoice "  现在自动下载? (Y/N)"
    if ($ans -notmatch '^[Yy]') {
        Write-Host "  可手动下载并解压，把 wimlib-imagex.exe 放到：$($script:WimlibDir)" -ForegroundColor Gray
        return $null
    }
    return Install-Wimlib
}

function Install-Wimlib {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        if (-not (Test-Path $script:WimlibDir)) { New-Item -ItemType Directory -Path $script:WimlibDir -Force | Out-Null }
        $zip = Join-Path $env:TEMP ("wimlib-$($script:WimlibVersion).zip")
        Write-Host "  正在下载 $script:WimlibVersion ..." -ForegroundColor Gray
        Invoke-WebRequest -Uri $script:WimlibUrl -OutFile $zip -UseBasicParsing
        $extractDir = Join-Path $env:TEMP ("wimlib-$($script:WimlibVersion)-extract")
        if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue }
        Expand-Archive -Path $zip -DestinationPath $extractDir -Force
        $exe = Get-ChildItem -Path $extractDir -Recurse -Filter 'wimlib-imagex.exe' | Select-Object -First 1
        if (-not $exe) { throw "压缩包内未找到 wimlib-imagex.exe" }
        Copy-Item $exe.FullName $script:WimlibExe -Force
        # DLLs sit next to the exe in the official zip; bring them along.
        Get-ChildItem -Path $exe.DirectoryName -Filter '*.dll' | ForEach-Object {
            Copy-Item $_.FullName $script:WimlibDir -Force
        }
        Remove-Item $zip, $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Ok "wimlib $script:WimlibVersion 安装完成"
        return $script:WimlibExe
    } catch {
        Write-Err "wimlib 下载安装失败：$($_.Exception.Message)"
        Write-Host "  手动方案：从 https://wimlib.net/downloads/ 下载 windows-x86_64-bin.zip，" -ForegroundColor Gray
        Write-Host "  解压后把 wimlib-imagex.exe（连同同目录 dll）放到 $script:WimlibDir" -ForegroundColor Gray
        return $null
    }
}

function Invoke-Wimlib {
    # Run wimlib-imagex, streaming output to console so progress lines stay visible.
    param([string[]]$Arguments)
    $exe = Get-WimlibPath
    if (-not $exe) { throw "wimlib-imagex.exe 不可用，请先在菜单里完成下载" }
    Write-Log ("wimlib " + ($Arguments -join ' '))
    & $exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "wimlib 退出码 $LASTEXITCODE" }
    return $true
}

# Collect info about indexes in a WIM/ESD/SWM via wimlib info.
# Returns array of: @{ Index=1; Name='...'; Size=[long]; Arch='x64' }
function Get-WimIndexes {
    param([string]$ImagePath)
    $exe = Get-WimlibPath
    if (-not $exe) { return $null }

    $wargs = @('info', $ImagePath)
    if ([IO.Path]::GetExtension($ImagePath).ToLower() -eq '.swm') {
        $pattern = [IO.Path]::Combine([IO.Path]::GetDirectoryName($ImagePath), (([IO.Path]::GetFileNameWithoutExtension($ImagePath)) + '*.swm'))
        $wargs += @("--ref=$pattern")
    }
    Write-Log ("wimlib " + ($wargs -join ' '))
    $out = & $exe @wargs
    $text = ($out | ForEach-Object { $_.ToString() }) -join "`n"

    # Split into per-image blocks starting at "Index: N" under "Available Images"
    $list = @()
    $blocks = $text -split '(?=Index:\s+\d+)'
    foreach ($b in $blocks) {
        if ($b -match '(?m)^Index:\s+(\d+)\s*$') {
            $idx = [int]$Matches[1]
            $name = ''
            if ($b -match '(?m)^Display Name:\s+(.*)$') { $name = $Matches[1].Trim() }
            elseif ($b -match '(?m)^Name:\s+(.*)$')    { $name = $Matches[1].Trim() }
            $arch = ''
            if ($b -match '(?m)^Architecture:\s+(.*)$') { $arch = $Matches[1].Trim() }
            $list += @{ Index = $idx; Name = $name; Arch = $arch; Size = 0 }
        }
    }
    if ($list.Count -gt 0) { return ,$list }

    # Fallback: parse DISM style output
    return (Get-DismImageIndexes -ImagePath $ImagePath)
}

# DISM-based index listing (works for wim/esd even without wimlib installed).
function Get-DismImageIndexes {
    param([string]$ImagePath)
    $out = Invoke-Dism -Arguments @('/Get-ImageInfo', "/ImageFile:$ImagePath")
    $list = @()
    $cur = $null
    foreach ($line in $out) {
        if ($line -match '^Index\s*:\s*(\d+)') {
            if ($cur) { $list += $cur }
            $cur = @{ Index = [int]$Matches[1]; Name = ''; Arch = ''; Size = 0 }
        } elseif ($cur -and $line -match '^Name\s*:\s*(.*)')   { $cur.Name = $Matches[1].Trim() }
        elseif ($cur -and $line -match '^Architecture\s*:\s*(.*)') { $cur.Arch = $Matches[1].Trim() }
    }
    if ($cur) { $list += $cur }
    return ,$list
}
