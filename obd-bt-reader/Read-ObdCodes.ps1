<#
.SYNOPSIS
    Чтение и стирание кодов ошибок (DTC) через ELM327 Bluetooth OBD-II адаптер.

.DESCRIPTION
    Работает на голом Windows PowerShell — ни Node.js, ни Python не требуются.
    Адаптер должен быть заранее спарен по Bluetooth (тогда Windows создаёт COM-порт).

.PARAMETER Port
    COM-порт адаптера, например COM5. Без параметра — автопоиск.

.PARAMETER Baud
    Скорость порта. По умолчанию 38400; дешёвым клонам иногда нужно 9600 или 115200.

.PARAMETER Clear
    Стереть коды ошибок и погасить лампу Check Engine (режим 04).

.PARAMETER ListPorts
    Показать доступные COM-порты и выйти.

.EXAMPLE
    .\Read-ObdCodes.ps1 -ListPorts

.EXAMPLE
    .\Read-ObdCodes.ps1 -Port COM5

.EXAMPLE
    .\Read-ObdCodes.ps1 -Port COM5 -Clear
#>
[CmdletBinding()]
param(
    [string]$Port,
    [int]$Baud = 38400,
    [switch]$Clear,
    [switch]$ListPorts
)

$ErrorActionPreference = 'Stop'

# В PowerShell 7 сборка System.IO.Ports подключается явно; в 5.1 она уже загружена.
try { Add-Type -AssemblyName System.IO.Ports -ErrorAction SilentlyContinue } catch { }

function Get-ComPortInfo {
    $names = @()
    try { $names = [System.IO.Ports.SerialPort]::GetPortNames() } catch { }

    $friendly = @{}
    try {
        Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '\((COM\d+)\)' } |
            ForEach-Object {
                if ($_.Name -match '\((COM\d+)\)') { $friendly[$Matches[1]] = $_.Name }
            }
    } catch { }

    foreach ($n in ($names | Sort-Object)) {
        [PSCustomObject]@{
            Port        = $n
            Description = $(if ($friendly.ContainsKey($n)) { $friendly[$n] } else { '' })
        }
    }
}

function Find-ObdPort {
    $ports = @(Get-ComPortInfo)
    if ($ports.Count -eq 0) { return $null }

    # Ищем упоминание Bluetooth / OBD / ELM в описании порта
    $match = $ports | Where-Object {
        $_.Description -match 'Bluetooth|Блютуз|OBD|ELM|SPP|последовательный порт по соединению'
    } | Select-Object -First 1

    if ($match) { return $match.Port }
    if ($ports.Count -eq 1) { return $ports[0].Port }
    return $null
}

# Отправляет команду адаптеру и ждёт ответа до приглашения '>'
function Send-ElmCommand {
    param(
        [System.IO.Ports.SerialPort]$Serial,
        [string]$Command,
        [int]$TimeoutMs = 8000
    )

    try { $Serial.DiscardInBuffer() } catch { }
    $Serial.Write($Command + "`r")

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $buffer = ''
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if ($Serial.BytesToRead -gt 0) {
            $buffer += $Serial.ReadExisting()
            if ($buffer.Contains('>')) { break }
        }
        else {
            Start-Sleep -Milliseconds 50
        }
    }

    if (-not $buffer.Contains('>')) {
        throw "Таймаут ожидания ответа на '$Command' (получено: '$($buffer.Trim())')"
    }
    return $buffer.Replace('>', '').Trim()
}

# Разбирает ответ режима 03/07/0A в список кодов вида P0133
function ConvertTo-DtcCodes {
    param(
        [string]$Raw,
        [string]$ResponsePrefix   # 43 для режима 03, 47 для 07, 4A для 0A
    )

    $upper = $Raw.ToUpper()
    if ($upper -match 'NO DATA|UNABLE TO CONNECT|CAN ERROR|BUS INIT|STOPPED|\?') {
        $msg = ($upper -replace "[`r`n]+", ' ').Trim()
        if ($upper -match 'NO DATA') {
            # NO DATA для режима DTC означает «ошибок нет», а не сбой связи
            return [PSCustomObject]@{ Codes = @(); Note = '' }
        }
        return [PSCustomObject]@{ Codes = @(); Note = $msg }
    }

    # Склеиваем hex из всех строк, отбрасывая служебные (номера кадров, длина ответа)
    $hex = ''
    foreach ($line in ($Raw -split "[`r`n]+")) {
        $l = $line.Trim()
        if ($l -eq '') { continue }
        if ($l -match '^(SEARCHING|BUS INIT|OK)') { continue }
        if ($l -match '^\s*[0-9A-F]\s*:\s*(.+)$') { $l = $Matches[1] }   # кадр ISO-TP "0:4304..."
        elseif ($l -match '^[0-9A-F]{3}$') { continue }                   # длина многокадрового ответа
        $hex += ($l.ToUpper() -replace '[^0-9A-F]', '')
    }

    $idx = $hex.IndexOf($ResponsePrefix)
    if ($idx -lt 0) { return [PSCustomObject]@{ Codes = @(); Note = '' } }

    $payload = $hex.Substring($idx + 2)
    if ($payload.Length -lt 2) { return [PSCustomObject]@{ Codes = @(); Note = '' } }

    $bytes = New-Object System.Collections.Generic.List[byte]
    for ($i = 0; $i + 1 -lt $payload.Length; $i += 2) {
        $bytes.Add([Convert]::ToByte($payload.Substring($i, 2), 16))
    }

    # На CAN первый байт — количество кодов; на старых протоколах его нет
    $start = 0
    if ($bytes.Count % 2 -eq 1) { $start = 1 }

    $letters = @('P', 'C', 'B', 'U')
    $codes = @()
    for ($i = $start; $i + 1 -lt $bytes.Count; $i += 2) {
        $a = $bytes[$i]
        $b = $bytes[$i + 1]
        if ($a -eq 0 -and $b -eq 0) { continue }
        $code = $letters[(($a -shr 6) -band 3)] +
                ((($a -shr 4) -band 3)).ToString() +
                ('{0:X}' -f ($a -band 0x0F)) +
                ('{0:X}' -f (($b -shr 4) -band 0x0F)) +
                ('{0:X}' -f ($b -band 0x0F))
        $codes += $code
    }

    return [PSCustomObject]@{ Codes = $codes; Note = '' }
}

# ---------------------------------------------------------------- основной ход

if ($ListPorts) {
    $ports = @(Get-ComPortInfo)
    if ($ports.Count -eq 0) {
        Write-Host 'COM-порты не найдены. Проверьте, что адаптер спарен по Bluetooth.' -ForegroundColor Yellow
    }
    else {
        $ports | Format-Table -AutoSize
    }
    return
}

if (-not $Port) {
    $Port = Find-ObdPort
    if (-not $Port) {
        Write-Host 'Не удалось определить порт адаптера автоматически.' -ForegroundColor Yellow
        Write-Host 'Доступные порты:'
        @(Get-ComPortInfo) | Format-Table -AutoSize
        Write-Host 'Запустите заново с явным портом, например:  .\Read-ObdCodes.ps1 -Port COM5'
        return
    }
    Write-Host "Автовыбор порта: $Port"
}

$serial = New-Object System.IO.Ports.SerialPort($Port, $Baud, 'None', 8, 'One')
$serial.ReadTimeout = 3000
$serial.WriteTimeout = 3000
$serial.NewLine = "`r"

try {
    Write-Host "Подключение к $Port ($Baud бод)..."
    $serial.Open()
    Start-Sleep -Milliseconds 300

    Write-Host 'Инициализация ELM327...'
    $version = Send-ElmCommand -Serial $serial -Command 'ATZ' -TimeoutMs 12000
    $versionText = ($version -replace "[`r`n]+", ' ').Trim()
    Write-Host "  Адаптер: $(if ($versionText) { $versionText } else { '(версия не получена)' })"

    Send-ElmCommand -Serial $serial -Command 'ATE0'  | Out-Null   # эхо выкл
    Send-ElmCommand -Serial $serial -Command 'ATL0'  | Out-Null   # перевод строки выкл
    Send-ElmCommand -Serial $serial -Command 'ATS0'  | Out-Null   # пробелы выкл
    Send-ElmCommand -Serial $serial -Command 'ATH0'  | Out-Null   # заголовки выкл
    Send-ElmCommand -Serial $serial -Command 'ATSP0' | Out-Null   # автоопределение протокола

    Write-Host 'Связь с ЭБУ автомобиля (зажигание должно быть включено)...'
    $probe = Send-ElmCommand -Serial $serial -Command '0100' -TimeoutMs 15000
    if ($probe -match 'UNABLE TO CONNECT|NO DATA|CAN ERROR') {
        throw "Нет связи с ЭБУ: '$(($probe -replace "[`r`n]+", ' ').Trim())'. Проверьте зажигание и что адаптер плотно вставлен в разъём OBD-II."
    }
    $proto = Send-ElmCommand -Serial $serial -Command 'ATDPN'
    Write-Host "  Протокол: $(($proto -replace "[`r`n]+", ' ').Trim())"

    if ($Clear) {
        Write-Host ''
        Write-Host 'Стирание кодов ошибок (режим 04)...' -ForegroundColor Cyan
        $res = Send-ElmCommand -Serial $serial -Command '04' -TimeoutMs 15000
        if ($res -match '44') {
            Write-Host 'Готово: коды стёрты, лампа Check Engine сброшена.' -ForegroundColor Green
        }
        else {
            Write-Host "Ответ ЭБУ: $(($res -replace "[`r`n]+", ' ').Trim())" -ForegroundColor Yellow
        }
        return
    }

    $modes = @(
        [PSCustomObject]@{ Cmd = '03'; Prefix = '43'; Title = 'Сохранённые ошибки (горит Check Engine)' },
        [PSCustomObject]@{ Cmd = '07'; Prefix = '47'; Title = 'Ожидающие ошибки (замечены, но ещё не подтверждены)' },
        [PSCustomObject]@{ Cmd = '0A'; Prefix = '4A'; Title = 'Постоянные ошибки (не стираются вручную)' }
    )

    $total = 0
    foreach ($m in $modes) {
        Write-Host ''
        Write-Host "$($m.Title):" -ForegroundColor Cyan
        try {
            $raw = Send-ElmCommand -Serial $serial -Command $m.Cmd -TimeoutMs 15000
        }
        catch {
            Write-Host "  не удалось получить: $($_.Exception.Message)" -ForegroundColor Yellow
            continue
        }

        $parsed = ConvertTo-DtcCodes -Raw $raw -ResponsePrefix $m.Prefix
        if ($parsed.Note) {
            Write-Host "  $($parsed.Note)" -ForegroundColor Yellow
        }
        elseif ($parsed.Codes.Count -eq 0) {
            Write-Host '  нет'
        }
        else {
            $total += $parsed.Codes.Count
            foreach ($c in $parsed.Codes) {
                Write-Host "  $c" -ForegroundColor Red -NoNewline
                Write-Host "   https://www.google.com/search?q=$c+obd+код+ошибки"
            }
        }
    }

    Write-Host ''
    if ($total -gt 0) {
        Write-Host "Всего кодов: $total. Чтобы стереть их — запустите скрипт с ключом -Clear" -ForegroundColor Yellow
    }
    else {
        Write-Host 'Ошибок не найдено.' -ForegroundColor Green
    }
}
catch {
    Write-Host ''
    Write-Host "Ошибка: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ''
    Write-Host 'Что попробовать:'
    Write-Host '  * убедиться, что зажигание включено'
    Write-Host '  * закрыть другие OBD-программы (Torque, ELM327 и т.п.) — они держат порт занятым'
    Write-Host '  * другая скорость:  -Baud 9600  или  -Baud 115200'
    Write-Host '  * переподключить Bluetooth-адаптер и посмотреть порты:  -ListPorts'
}
finally {
    if ($serial -and $serial.IsOpen) { $serial.Close() }
    if ($serial) { $serial.Dispose() }
}
