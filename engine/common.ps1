# MiniSystem - common helpers: logging, confirmation, multi-select, formatting
# PS 5.1 compatible. No side effects except log directory creation.

$script:LogDir = Join-Path $script:Root 'logs'

function Write-Log {
    param([string]$Message, [ValidateSet('info','ok','warn','err')][string]$Level = 'info')
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level.ToUpper(), $Message
    if (-not (Test-Path $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }
    Add-Content -Path (Join-Path $script:LogDir ('MiniSystem-' + (Get-Date -Format 'yyyyMM') + '.log')) -Value $line -Encoding UTF8
}

function Write-Info  { param([string]$m) Write-Host $m }
function Write-Ok    { param([string]$m) Write-Log $m 'ok';   Write-Host "  [完成] $m" -ForegroundColor Green }
function Write-Warn  { param([string]$m) Write-Log $m 'warn'; Write-Host "  [警告] $m" -ForegroundColor Yellow }
function Write-Err   { param([string]$m) Write-Log $m 'err';  Write-Host "  [失败] $m" -ForegroundColor Red }

function Read-MenuChoice {
    param([string]$Prompt)
    return (Read-Host $Prompt).Trim()
}

function Pause-Menu {
    Write-Host ""
    Read-Host "按回车返回菜单" | Out-Null
}

# Show a numbered change list and require explicit confirmation.
# $Items: array of strings describing each change.
function Show-ConfirmList {
    param([string]$Title, [string[]]$Items)
    Write-Host ""
    Write-Host "  ┌─ $Title" -ForegroundColor Cyan
    if ($Items.Count -eq 0) {
        Write-Host "  │  (没有可执行的变更)" -ForegroundColor DarkGray
        Write-Host "  └─" -ForegroundColor Cyan
        return $false
    }
    for ($i = 0; $i -lt $Items.Count; $i++) {
        Write-Host ("  │  [{0:D2}] {1}" -f ($i + 1), $Items[$i])
    }
    Write-Host "  └─ 共 $($Items.Count) 项变更" -ForegroundColor Cyan
    if ($script:Cfg.DryRun) {
        Write-Warn "试运行模式：仅列出变更，不实际执行"
        return $false
    }
    $ans = Read-MenuChoice "  确认执行以上变更? (Y=执行 / N=取消)"
    return ($ans -match '^[Yy](es)?$')
}

# Render an interactive numbered list and let the user pick multiple entries.
# $Items: array of objects; $Label: scriptblock mapping item -> display text.
# Returns: array of selected objects. Empty array = user cancelled.
function Select-ManyItems {
    param([string]$Title, [object[]]$Items, [scriptblock]$Label)
    if ($Items.Count -eq 0) {
        Write-Warn "$Title ：扫描结果为空，没有可选项"
        return @()
    }
    Write-Host ""
    Write-Host "  $Title （共 $($Items.Count) 项）" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Items.Count; $i++) {
        $riskTag = ''
        $color = 'Gray'
        $risk = $Items[$i].risk
        if ($risk) {
            switch ($risk) {
                'low'    { $riskTag = '安全 '; $color = 'Gray' }
                'medium' { $riskTag = '注意 '; $color = 'Yellow' }
                'high'   { $riskTag = '高危 '; $color = 'Red' }
                default  { $riskTag = ''; $color = 'Gray' }
            }
        }
        $text = & $Label $Items[$i]
        Write-Host ("  [{0:D2}] " -f ($i + 1)) -NoNewline
        Write-Host "$riskTag" -ForegroundColor $color -NoNewline
        Write-Host $text
    }
    Write-Host "  输入序号可多选：1,3-5；a=全选；直接回车=取消" -ForegroundColor DarkGray
    $raw = Read-MenuChoice "  选择"
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    if ($raw -match '^[Aa](ll)?$') { return $Items }
    $picked = New-Object System.Collections.Generic.List[object]
    foreach ($tok in ($raw -split '[,，\s]+' | Where-Object { $_ })) {
        $m = [regex]::Match($tok, '^(\d+)-(\d+)$')
        if ($m.Success) {
            $a = [int]$m.Groups[1].Value; $b = [int]$m.Groups[2].Value
            if ($a -gt $b) { $t = $a; $a = $b; $b = $t }
            for ($n = $a; $n -le $b; $n++) { if ($n -ge 1 -and $n -le $Items.Count) { $picked.Add($Items[$n - 1]) } }
        } elseif ($tok -match '^\d+$') {
            $n = [int]$tok
            if ($n -ge 1 -and $n -le $Items.Count) { $picked.Add($Items[$n - 1]) }
            else { Write-Warn "序号 $n 超出范围，已跳过" }
        } else {
            Write-Warn "无法识别的输入 '$tok'，已跳过"
        }
    }
    # dedupe while preserving order
    $seen = @{}
    $out = @()
    foreach ($p in $picked) { if (-not $seen.ContainsKey($p)) { $seen[$p] = $true; $out += $p } }
    return $out
}

function Select-OneItem {
    param([string]$Title, [object[]]$Items, [scriptblock]$Label)
    if ($Items.Count -eq 0) { Write-Warn "$Title ：没有可选项"; return $null }
    Write-Host ""
    Write-Host "  $Title （共 $($Items.Count) 项）" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Items.Count; $i++) {
        Write-Host ("  [{0:D2}] {1}" -f ($i + 1), (& $Label $Items[$i]))
    }
    $raw = Read-MenuChoice "  选择序号（回车=取消）"
    if ($raw -match '^\d+$' -and [int]$raw -ge 1 -and [int]$raw -le $Items.Count) {
        return $Items[[int]$raw - 1]
    }
    return $null
}

function Format-FileSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return ('{0} B' -f $Bytes)
}

# Execute DISM and return its console output as string array; throws on non-zero exit.
function Invoke-Dism {
    param([string[]]$Arguments, [switch]$Quiet)
    Write-Log ("dism " + ($Arguments -join ' '))
    # 2>&1 turns stderr into ErrorRecords which would throw under Stop preference; relax it locally.
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & dism.exe @Arguments 2>&1
    } finally {
        $ErrorActionPreference = $oldEap
    }
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $Quiet) {
        $tail = (($out | Select-Object -Last 3 | Where-Object { "$_".Trim() }) -join ' | ')
        Write-Err ("DISM 退出码 $code ：" + $tail)
        throw "DISM 操作失败（退出码 $code）"
    }
    return ($out | ForEach-Object { $_.ToString() })
}

function Run-External {
    # Run an external exe streaming output to console; return exit code.
    param([string]$FilePath, [string[]]$Arguments)
    Write-Log ("exec " + $FilePath + " " + ($Arguments -join ' '))
    & $FilePath @Arguments
    return $LASTEXITCODE
}
