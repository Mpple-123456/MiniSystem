# MiniSystem - recomp engine: wimlib based recompression / ESD-WIM conversion / SWM join

function Invoke-RecompExport {
    if (-not $script:Cfg.ImagePath) { Write-Warn "尚未选择镜像，先执行菜单 [1]"; return }
    $exe = Ensure-Wimlib
    if (-not $exe) { return }

    Write-Host ""
    Write-Host "  重压缩输出格式：" -ForegroundColor Cyan
    Write-Host "  [1] ESD 固实压缩（体积最小，适合分发；DISM 编辑前需转回 WIM）  ← 默认"
    Write-Host "  [2] WIM LZX（标准压缩，DISM 可直接挂载编辑）"
    Write-Host "  [3] WIM LZX:100（极限压缩，最慢）"
    Write-Host "  [4] WIM XPRESS（快速，体积较大）"
    $ans = Read-MenuChoice "  选择格式（回车=1）"
    $fmt = switch -Regex ($ans) {
        '^(2)$' { 'LZX' }
        '^(3)$' { 'LZX:100' }
        '^(4)$' { 'XPRESS' }
        default { 'ESD' }
    }

    # index scope
    Write-Host ""
    Write-Host "  [1] 全部索引  [2] 仅当前选定索引" -ForegroundColor Cyan
    $scope = Read-MenuChoice "  导出范围（回车=全部）"
    $idxArg = 'all'
    if ($scope -eq '2') {
        if (-not $script:Cfg.ImageIndex) {
            if (-not (Select-ImageIndex)) { return }
        }
        $idxArg = [string]$script:Cfg.ImageIndex
    }

    $src = Get-Item $script:Cfg.ImagePath
    $srcDir  = $src.DirectoryName
    $srcBase = $src.BaseName
    $outExt  = if ($fmt -eq 'ESD') { '.esd' } else { '.wim' }
    $dest = Join-Path $srcDir ($srcBase + '.slim' + $outExt)
    $n = 1
    while (Test-Path $dest) { $dest = Join-Path $srcDir ("$srcBase.slim-$n" + $outExt); $n++ }

    $wargs = @('export', $src.FullName, $idxArg, $dest)
    if ($src.Extension.ToLower() -eq '.swm') {
        $pattern = Join-Path $srcDir ($srcBase + '*.swm')
        $wargs += @("--ref=$pattern")
    }
    if ($fmt -eq 'ESD') { $wargs += '--solid' } else { $wargs += "--compress=$fmt" }
    $wargs += '--threads=0'

    Write-Host ""
    Write-Host "  输出：$dest"
    Write-Host ("  源大小：" + (Format-FileSize $src.Length) + "   预计耗时：约 {0:N1} GB/10分钟 起" -f ($src.Length / 1GB))
    if (-not (Show-ConfirmList -Title "开始重压缩导出" -Items @("wimlib export $srcBase -> $(Split-Path -Leaf $dest) [$fmt]"))) { return }

    try {
        $t0 = Get-Date
        Invoke-Wimlib -Arguments $wargs   # streams wimlib progress lines directly to console
        $t1 = Get-Date
        $inSize = (Get-Item $src.FullName).Length
        $outSize = (Get-Item $dest).Length
        Write-Host ""
        Write-Ok ("完成：{0} -> {1}（{2} -> {3}，压缩到 {4:P1}，用时 {5:hh\:mm\:ss}）" -f `
            $srcBase, (Split-Path -Leaf $dest), (Format-FileSize $inSize), (Format-FileSize $outSize), ($outSize / $inSize), ($t1 - $t0))
    } catch {
        Write-Err "导出失败：$($_.Exception.Message)"
        if (Test-Path $dest) { Write-Host "  产物不完整，已删除：$dest" -ForegroundColor Gray; Remove-Item $dest -Force -ErrorAction SilentlyContinue }
    }
}

function Convert-EsdToWim {
    # Returns the converted .wim path, or $null.
    param([Parameter(Mandatory=$true)][string]$EsdPath)
    $exe = Ensure-Wimlib
    if (-not $exe) { return $null }
    $src = Get-Item $EsdPath
    $dest = Join-Path $src.DirectoryName ($src.BaseName + '.conv.wim')
    $n = 1
    while (Test-Path $dest) { $dest = Join-Path $src.DirectoryName ($src.BaseName + ".conv-$n.wim"); $n++ }
    Write-Host "  ESD -> WIM 转换中（LZX，DISM 可直接挂载）..." -ForegroundColor Gray
    try {
        Invoke-Wimlib -Arguments @('export', $src.FullName, 'all', $dest, '--compress=LZX', '--threads=0')
        Write-Ok ("转换完成：{0}（{1}）" -f $dest, (Format-FileSize (Get-Item $dest).Length))
        return $dest
    } catch {
        Write-Err "转换失败：$($_.Exception.Message)"
        if (Test-Path $dest) { Remove-Item $dest -Force -ErrorAction SilentlyContinue }
        return $null
    }
}

function Join-SwmToWim {
    # Returns the joined .wim path, or $null.
    param([Parameter(Mandatory=$true)][string]$FirstSwm)
    $exe = Ensure-Wimlib
    if (-not $exe) { return $null }
    $src = Get-Item $FirstSwm
    $dir = $src.DirectoryName
    $base = ($src.BaseName -replace '\d+$', '')
    if ([string]::IsNullOrWhiteSpace($base)) { $base = 'joined' }
    $dest = Join-Path $dir ($base + '.wim')
    $n = 1
    while (Test-Path $dest) { $dest = Join-Path $dir ($base + "-$n.wim"); $n++ }
    $glob = Join-Path $dir ($src.BaseName + '*.swm')
    Write-Host "  SWM -> WIM 合并中..." -ForegroundColor Gray
    try {
        Invoke-Wimlib -Arguments @('join', $dest, $glob)
        Write-Ok ("合并完成：{0}（{1}）" -f $dest, (Format-FileSize (Get-Item $dest).Length))
        return $dest
    } catch {
        Write-Err "合并失败：$($_.Exception.Message)"
        if (Test-Path $dest) { Remove-Item $dest -Force -ErrorAction SilentlyContinue }
        return $null
    }
}
