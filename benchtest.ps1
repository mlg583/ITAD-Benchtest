# ITAD bench check | Windows PowerShell 5.1 | Revision 86
& {
    $ErrorActionPreference = 'Stop'
    function Get-StorageLabel {
        try {
            $disks=@(Get-CimInstance -Namespace 'root\Microsoft\Windows\Storage' -ClassName MSFT_Disk -Property BusType,Size -OperationTimeoutSec 3 -ErrorAction Stop)
            $internal=@($disks | Where-Object {$_.BusType -in 1,3,8,10,11,13,17,18,19})
            if ($internal.Count -and -not @($internal | Where-Object {$_.Size -le 0}).Count) {
                $bytes=($internal | Measure-Object -Property Size -Sum).Sum
                return ('{0:N0} GiB storage' -f ($bytes / 1GB))
            }
        } catch {}
        return 'Storage unavailable'
    }
    function Get-OobeLabel {
        try {
            $state = [Windows.System.Profile.SystemSetupInfo,Windows.System.Profile,ContentType=WindowsRuntime]::OutOfBoxExperienceState.ToString()
            if ($state -eq 'InProgress') { return 'OOBE (Windows setup API)' }
            if ($state -eq 'Completed') { return 'Completed (Windows setup API)' }
            if ($state -eq 'NotStarted') { return 'Not started (Windows setup API)' }
        } catch { }
        $setup = Get-ItemProperty 'HKLM:\SYSTEM\Setup' -ErrorAction SilentlyContinue
        $img = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State' -ErrorAction SilentlyContinue
        if (($setup -and $setup.OOBEInProgress -eq 1) -or
        ([string]$img.ImageState -match '_RESEAL_TO_OOBE$') -or
        $env:USERNAME -in @('defaultuser0')) { return 'OOBE likely (fallback)' }
        return 'OOBE unconfirmed'
    }
    function Get-ApTransition($Event) {
        if ($null -eq $Event -or $Event.Id -ne 153) { return '' }
        $msg = [string]$Event.Message
        if ($msg -match '(?i)ProfileState_\w+\s+(?:to|->)\s+ProfileState_(\w+)\b') {return $matches[1]}
        if ($msg -match '(?i)\bto\s+ProfileState_(\w+)\b') {return $matches[1]}
        return ''
    }
    function Get-RestartStatus {
        $cbs='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing'
        $wu='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update'
        $reasons=@()
        $notes=@()
        if ($benchDriverRestart) {$reasons+='driver installer requested restart this session'}
        if (Test-Path "$cbs\RebootPending") {$reasons+='CBS RebootPending'}
        if (Test-Path "$cbs\PackagesPending") {$notes+='CBS PackagesPending'}
        try {
            $info=New-Object -ComObject Microsoft.Update.SystemInfo
            if ($info.RebootRequired) {$reasons+='Windows Update API requests restart'}
        } catch {
            $notes+='Windows Update restart query unavailable'
            if (Test-Path "$wu\RebootRequired") {$reasons+='Windows Update RebootRequired marker'}
        }
        if ($reasons.Count) {return Result 'RESTART' (($reasons+$notes) -join ', ')}
        if ($notes.Count) {return Result 'INFO' ($notes -join ', ')}
        return Result 'OK' ''
    }
    function Result($State, $Detail) {
        [pscustomobject]@{State=$State; Detail=$Detail}
    }
    function Get-ItadWidth {
        try {$width=[int]$Host.UI.RawUI.WindowSize.Width} catch {$width=80}
        if ($width -lt 1) {$width=80}
        return [Math]::Max(32,[Math]::Min(108,$width-1))
    }
    function Split-ItadText([string]$Text,[int]$Width) {
        $rest=($Text -replace '\s+',' ').Trim()
        while ($rest.Length -gt $Width) {
            $cut=$rest.LastIndexOf(' ',$Width)
            if ($cut -lt 1) {$cut=$Width}
            $rest.Substring(0,$cut).TrimEnd()
            $rest=$rest.Substring($cut).TrimStart()
        }
        if ($rest) {$rest}
    }
    function Show-ItadSection($Title) {
        $len=Get-ItadWidth
        Write-Host ''
        Write-Host "  $Title  " -ForegroundColor Cyan -NoNewline
        Write-Host ('-' * [Math]::Max(0,($len-$Title.Length-4))) -ForegroundColor DarkGray
    }
    function Show-ItadText($Text,$Color='Gray') {
        foreach ($line in (Split-ItadText $Text ((Get-ItadWidth)-2))) {Write-Host "  $line" -ForegroundColor $Color}
    }
    function Show-ItadKeys([string[]]$Items) {
        $len=Get-ItadWidth
        $pos=0
        foreach ($item in $Items) {
            $key,$label=$item -split ' ',2
            $token="[$key]"
            $size=$token.Length+$label.Length+3
            if ($pos -and $pos+$size -gt $len) {Write-Host ''; $pos=0}
            $color=if ($label -like 'Clear*') {'Yellow'} else {'Cyan'}
            Write-Host "  $token" -NoNewline -ForegroundColor $color
            Write-Host " $label" -NoNewline -ForegroundColor White
            $pos+=$size
        }
        Write-Host ''
    }
    function Show-Row($Name,$Result,[switch]$Full) {
        $width=Get-ItadWidth
        $state=[string]$Result.State
        $color=switch ($state) {'OK' {'Green'} 'EXPECTED' {'Cyan'} 'HOLD' {'Red'} 'N/A' {'Gray'} 'INFO' {'Gray'} default {'Yellow'}}
        $detail=[string]$Result.Detail
        if (-not $Full -and $state -eq 'OK') {
            if ($Name -eq 'Management') {$detail='No local AD, Entra or MDM registration detected.'}
            if ($Name -eq 'Activation') {$detail='Windows accepted activation.'}
            if ($Name -eq 'Bluetooth') {$detail=$detail -replace '^.*?\|\s*Nearby','Nearby'}
        }
        $title='  {0,-12}' -f $Name
        $badge='{0,-10}' -f $state
        Write-Host $title -NoNewline -ForegroundColor White
        Write-Host $badge -NoNewline -ForegroundColor $color
        $pad=$title.Length+$badge.Length
        if (-not $detail) {Write-Host '';return}
        if ($width -lt 56) {Write-Host '';Show-ItadText $detail;return}
        $first=$true
        foreach ($line in (Split-ItadText $detail ($width-$pad))) {
            if (-not $first) {Write-Host (' '*$pad) -NoNewline}
            Write-Host $line -ForegroundColor Gray
            $first=$false
        }
    }
    function New-ItadRecommendation($Code,$Key,$Text,$Level='Action') {
        [pscustomobject]@{Code=$Code;Key=$Key;Text=$Text;Level=$Level}
    }
    function Get-ItadRecommendedAction($Checks) {
        # Recommendations never change the bench verdict. Resolve security issues before repair.
        $a=$Checks.Autopilot
        $locks=@()
        foreach ($kind in 'Autopilot','Management','Firmware') {
            if ($Checks[$kind].State -in 'HOLD','REVIEW') {$locks+=$kind}
        }
        if ($Checks.License.State -eq 'REVIEW') {$locks+='Activation'}
        if ($locks.Count -eq 1 -and $locks[0] -eq 'Autopilot' -and $a.State -eq 'REVIEW' -and $a.Evidence.Reason -in 'ReleaseReview','ReleaseReviewAfterFailure') {
            return New-ItadRecommendation 'VerifyRelease' 'U' 'Earlier positive evidence; later empty DDS observed. Keep on HOLD. [U] Save ZIP and have lead verify tenant release; do not rely on personal sign-in alone.' 'Escalate'
        }
        if ($locks.Count) {
            return New-ItadRecommendation 'EscalateLock' 'U' ("Keep on HOLD. [U] Save ZIP; refer "+($locks -join ' / ')+" to your lead for release or lock review.") 'Escalate'
        }
        if ($Checks.Privilege -in 'Limited','Unknown') {return New-ItadRecommendation 'ElevatedRetest' 'U' 'Diagnostic-only session: use an authorized elevated PowerShell in OOBE and rerun before release.'}
        if ($Checks.ImageConcern) {return New-ItadRecommendation 'ImageReview' 'U' 'Keep on HOLD. [U] Save ZIP; review Windows image integrity with your lead, repair and retest.' 'Escalate'}
        if ($Checks.Pass) {
            if ($Checks.Servicing.State -eq 'RESTART') {return New-ItadRecommendation 'PassServicing' 'B' 'QA passed. Windows requests a restart; [B] restart and retest if needed.' 'Advisory'}
            return New-ItadRecommendation 'Pass' 'S' 'Compare CPU, storage and radios with sale label; [S] shut down when matched.' 'Pass'
        }
        $clock=$Checks.Clock
        $quality=$clock.After.Quality
        $timeIssue=$a.State -eq 'RECHECK' -and ($a.Detail -match 'time unverified|unverified-time|clock warning|clock discrepancy|clock recovered|clock correction|boot timestamp is ahead|clock warning or recovery' -or $a.Evidence.DdsScope -eq 'Time unverified')
        if ($quality -in 'Skew','Unstable' -or ($clock.BarrierPending -and $quality -ne 'Verified') -or ($quality -ne 'Verified' -and $timeIssue -and $a.Detail -notmatch 'Only older or unverified-time deployment records found\.$')) {
            return New-ItadRecommendation 'CheckClock' 'C' '[C] Verify/sync clock, then [R] recheck online. If time cannot be verified, use [N] network/time.'
        }
        $tpm=$Checks.Tpm
        $tpmHard=$tpm.State -eq 'RECHECK' -and ($tpm.Evidence.LockedOut -eq $true -or $tpm.Evidence.TpmEnabled -eq $false -or $tpm.Evidence.TpmPresent -eq $false -or $tpm.Evidence.TpmActivated -eq $false -or ($tpm.Evidence.SpecQuery -eq 'Reported' -and $tpm.Evidence.SpecVersion -notmatch '^2\.0(?:,|$)'))
        if ($Checks.DriverRestart -or $Checks.Servicing.State -eq 'RESTART' -or ($tpm.State -eq 'RECHECK' -and $tpm.Evidence.RestartPending -eq $true -and -not $tpmHard)) {
            return New-ItadRecommendation 'Restart' 'B' '[B] Restart with Ethernet connected; rerun the tool before releasing the unit.'
        }
        if ($quality -eq 'Verified' -and $a.State -eq 'RECHECK' -and ($clock.BarrierPending -or $null -ne $clock.BarrierRecord -or $a.Detail -match 'Boot timestamp is ahead|Restart connected if no new lookup appears')) {
            return New-ItadRecommendation 'RestartAfterClock' 'B' 'Clock now verified. [B] Restart connected and rerun for fresh Autopilot evidence.'
        }
        if (@($Checks.Skipped | Where-Object {$_}).Count) {return New-ItadRecommendation 'RecheckSkipped' 'R' '[R] Rerun the checks without skipping. Do not release until checks resolve.'}
        if ($Checks.Firmware.State -ne 'OK') {return New-ItadRecommendation 'ReviewFirmware' 'F' '[F] View firmware details; verify BIOS passwords and Absolute state with your lead, then retest.'}
        if ($tpmHard) {return New-ItadRecommendation 'ReviewTpm' 'F' '[F] Inspect TPM readiness and BIOS with your lead; do not clear the TPM.'}
        if ($tpm.State -eq 'RECHECK') {return New-ItadRecommendation 'RecheckTpm' 'R' 'Allow TPM initialization to finish, then [R] recheck. Inspect firmware if still unresolved.'}
        if ($Checks.Services.State -eq 'RECHECK') {return New-ItadRecommendation 'Services' 'T' '[T] Troubleshoot > Services. Review Windows service failures, then [R] recheck.'}
        if ($Checks.Inventory.State -ne 'OK') {return New-ItadRecommendation 'Inventory' 'R' '[R] Retry hardware inventory. If still incomplete, save ZIP and ask your lead.'}
        if ($Checks.Management.State -ne 'OK') {return New-ItadRecommendation 'Management' 'R' '[R] Recheck local management; if still inconclusive, [U] save ZIP for lead review.'}
        if (-not (Test-AutopilotPass $a)) {
            if ($a.InOobe -eq $false) {return New-ItadRecommendation 'SetupContext' 'U' 'Autopilot unresolved outside confirmed OOBE. [U] Save ZIP and arrange a connected setup retest with your lead.'}
            if ($a.Evidence.OobeRoute.Kind -eq 'ZdpResume') {return New-ItadRecommendation 'OobeResume' 'B' 'Setup resumed after updates. [B] Restart connected and retest; if no fresh lookup, [U] save ZIP and refer to your lead.'}
            if ($a.Evidence.Reason -eq 'LaterFailureAfterEmpty') {return New-ItadRecommendation 'FreshAutopilotRetest' 'B' 'Earlier DDS lookup completed, but a later request failed. [B] Restart connected and retest; [U] save ZIP if unresolved.'}
            if ($a.Detail -match 'download failed|failed \(826\)|network|connectivity|no active physical') {return New-ItadRecommendation 'AutopilotNetwork' 'N' '[N] Check network/time, ensure Ethernet is online, then [R] recheck; restart connected if still unresolved.'}
            return New-ItadRecommendation 'AutopilotPending' 'R' 'Connect Ethernet, allow the lookup to finish, then [R] recheck. If still held, restart connected and save ZIP for your lead.'
        }
        if ($Checks.License.State -ne 'OK') {return New-ItadRecommendation 'Activation' 'R' 'Ensure internet access and [R] retry activation. If it persists, [T] Troubleshoot > Licensing evidence.'}
        $wifiBad=$Checks.Wifi.State -notin 'OK','N/A'
        $btBad=$Checks.Bluetooth.State -notin 'OK','N/A'
        if ($btBad -and -not $wifiBad -and $Checks.Bluetooth.Detail -match 'No nearby Bluetooth signal heard|Classic discovery found no device') {
            return New-ItadRecommendation 'BluetoothSignal' 'R' 'Place a detectable Bluetooth device nearby (pairing/discovery mode), then [R] recheck.'
        }
        if ($wifiBad -or $btBad) {
            $target=if ($wifiBad -and $btBad) {'Q Quick online repair'} elseif ($wifiBad) {'W Wi-Fi'} else {'B Bluetooth'}
            return New-ItadRecommendation 'RadioRepair' 'D' ("Check radio/Device Manager state, then [D] Drivers > [$($target.Substring(0,1))] $($target.Substring(2)); retest after repair.")
        }
        return New-ItadRecommendation 'Recheck' 'R' '[R] Recheck. If still held, [U] save ZIP and ask your lead.'
    }
    function Get-ItadCurrentRecommendation($DecisionAp,$DecisionPass,$WifiResult=$w,$BluetoothResult=$b) {
        Get-ItadRecommendedAction @{
            Pass=$DecisionPass;Autopilot=$DecisionAp;Inventory=$inventory;License=$license
            Wifi=$WifiResult;Bluetooth=$BluetoothResult;Management=$management;Firmware=$firmware;Tpm=$tpmCheck
            Services=$platformCheck;Servicing=$servicing;Clock=$qaSession.Clock;DriverRestart=$benchDriverRestart
            Skipped=$qaSession.SkippedChecks;ImageConcern=$qaSession.ImageConcern;Privilege=$qaSession.Privilege
        }
    }
    function Show-ItadBench([switch]$Full) {
        Show-ItadSection 'ITAD  /  BENCH QA    r86'
        $reasons=@()
        if ($qaSession.Privilege -in 'Limited','Unknown') {$reasons+='Diagnostic-only access'}
        if (@($qaSession.SkippedChecks).Count) {$reasons+='Skipped checks'}
        if ($platformCheck.State -eq 'RECHECK' -or $qaSession.ImageConcern) {$reasons+='Windows health'}
        if ($firmware.State -ne 'OK') {$reasons+='Firmware'}
        if ($tpmCheck.State -eq 'RECHECK') {$reasons+='TPM'}
        if ($inventory.State -ne 'OK') {$reasons+='Inventory'}
        if ($license.State -ne 'OK') {$reasons+='Activation'}
        if (-not (Test-AutopilotPass $ap)) {$reasons+='Autopilot'}
        if ($management.State -ne 'OK') {$reasons+='Management'}
        if ($w.State -notin 'OK','N/A') {$reasons+='Wi-Fi'}
        if ($b.State -notin 'OK','N/A') {$reasons+='Bluetooth'}
        if ($benchDriverRestart) {$reasons+='Driver restart'}
        if ($benchPass) {Show-ItadText 'BENCH PASS   |   Compare CPU and radios with the sale label.' Green}
        else {Show-ItadText ("HOLD   |   "+($reasons -join '  /  ')) Yellow}
        $rec=Get-ItadCurrentRecommendation $ap $benchPass
        $recColor=if ($rec.Level -eq 'Escalate') {'Red'} elseif ($rec.Level -eq 'Pass') {'Green'} else {'Yellow'}
        Show-ItadText ("NEXT | "+$rec.Text) $recColor
        if ($inventory.State -eq 'OK') {
            Show-ItadText ("S/N "+$bios.SerialNumber+"   |   "+$sys.Manufacturer+" "+$sys.Model+" | "+$shape.Kind) White
            $specs=($inventory.Detail -replace '^.*?\| S/N [^|]+\|\s*','') -split ' \| '
            if ($specs.Count -eq 4) {
                Show-ItadText "$($specs[0]) | $($specs[1])"
                Show-ItadText "$($specs[2]) | $($specs[3])"
            } else {Show-ItadText ($specs -join ' | ')}
        } else {Show-Row 'System' $inventory -Full}
        Write-Host ''
        if ($qaSession.Privilege -in 'Limited','Unknown') {Show-Row 'Access' (Result RECHECK 'No verified administrator token; firmware/TPM evidence may be incomplete.') -Full:$Full}
        Show-Row 'Autopilot' $ap -Full:$Full
        if ($qaSession.Clock) {Show-Row 'Clock' (Get-ItadClockRow $qaSession.Clock) -Full:$Full}
        if ($Full -and $qaSession.Clock) {Show-ItadText ($qaSession.Clock | ConvertTo-Json -Depth 6 -Compress)}
        Show-Row 'Management' $management -Full:$Full
        Show-Row 'TPM' $tpmCheck -Full:$Full
        Show-Row 'Firmware' $firmware -Full:$Full
        if ($Full -and $firmware.AMT) {Show-Row 'Intel AMT' $firmware.AMT -Full}
        if ($Full) {Show-ItadText ($firmware | ConvertTo-Json -Depth 6 -Compress)}
        Show-Row 'Activation' $license -Full:$Full
        if ($Full -or $platformCheck.State -eq 'RECHECK') {Show-Row 'Services' $platformCheck -Full}
        if ($qaSession.ImageConcern) {Show-Row 'Image' (Result 'RECHECK' 'Confirmed concern this session; review/reimage and retest.')}
        if ($Full -and $licenseRead) {Show-ItadText ($licenseRead | ConvertTo-Json -Depth 5 -Compress)}
        if (@($qaSession.SkippedChecks).Count) {Show-ItadText ('Skipped: '+($qaSession.SkippedChecks -join ', ')+'. Press R to retest.') Yellow}
        if ($Full -and $attemptOutcome) {Show-ItadText ($attemptOutcome | ConvertTo-Json -Depth 5 -Compress)}
        Show-Row 'Wi-Fi' $w -Full:$Full
        if ($Full -and $w.Evidence) {Show-ItadText ($w.Evidence | ConvertTo-Json -Depth 5 -Compress)}
        Show-Row 'Bluetooth' $b -Full:$Full
        if ($Full -or $drivers.State -ne 'OK') {Show-Row 'Devices' $drivers -Full}
        if ($Full -or $servicing.State -ne 'OK') {Show-Row 'Servicing' $servicing -Full}
        if ($servicing.State -eq 'RESTART') {
            if ($benchDriverRestart) {Show-ItadText 'Restart required for the driver. Retest after reboot.' Yellow}
            else {Show-ItadText 'Windows servicing requests a restart. This alone does not block QA.' Yellow}
        }
        if ($Full) {Show-ItadText "Last boot $($os.LastBootUpTime)   |   Session $($qaSession.Id)"}
    }
    function Test-ItadAbortKey {
        try {
            if ($Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected) {return $false}
            while ([Console]::KeyAvailable) {
                if ([Console]::ReadKey($true).Key -eq [ConsoleKey]::Escape) {return $true}
            }
        } catch {}
        return $false
    }
    function Set-ItadAbort($Label,[bool]$Bench) {
        if ($Bench -and $qaSession) {$qaSession.SkippedChecks=@($qaSession.SkippedChecks)+@($Label)}
        Add-ItadTrace CheckAborted @{Check=$Label;Bench=$Bench}
        Write-Host "Esc: $Label cancelled. No pass inferred." -ForegroundColor Yellow
    }
    function Test-ItadSkipped($Label) {
        return ($qaSession -and $Label -in @($qaSession.SkippedChecks))
    }
    function Test-ItadHealthGate($Skipped,$Firmware,$Tpm,$Services,$ImageConcern) {
        return (-not @($Skipped | Where-Object {$_}).Count -and $Firmware.State -eq 'OK' -and $Tpm.State -ne 'RECHECK' -and $Services.State -eq 'OK' -and -not $ImageConcern)
    }
    function Wait-ItadJob($Worker,[int]$Seconds,[string]$Label,[switch]$Bench) {
        Write-Host "  $Label  [Esc] Skip" -ForegroundColor DarkCyan
        $timer=[Diagnostics.Stopwatch]::StartNew()
        # Console polling consumes only keys during the check, never in Read-Host menus.
        $interactive=$false
        try {$interactive=$Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected} catch {}
        if (Test-ItadAbortKey) {Set-ItadAbort $Label ([bool]$Bench);return 'Aborted'}
        if (-not $interactive) {
            if (Wait-Job $Worker -Timeout $Seconds) {return 'Completed'}
            return 'Timeout'
        }
        do {
            if (Test-ItadAbortKey) {Set-ItadAbort $Label ([bool]$Bench);return 'Aborted'}
            if ($Worker.State -in 'Completed','Failed','Stopped') {return 'Completed'}
            if ($Worker.State -in 'Disconnected','Blocked') {return 'Timeout'}
            Start-Sleep -Milliseconds 100
        } while ($timer.Elapsed.TotalSeconds -lt $Seconds)
        return 'Timeout'
    }
    function Invoke-ItadReadStage($Label,[int]$Seconds,[string[]]$Functions,[scriptblock]$Body,$Data,[switch]$Diagnostic) {
        # Use process jobs so an unresponsive native/COM/WMI call is not on the menu thread.
        # Only trusted functions from this script are passed; no downloaded or user-supplied code.
        $definitions=foreach ($name in $Functions) {
            $fn=Get-Command $name -CommandType Function -ErrorAction Stop
            "function $name {`n$($fn.Definition)`n}"
        }
        $code=($definitions -join "`n")+"`n"+$Body.ToString()
        $worker=$null
        try {
            $worker=Start-Job -ArgumentList $code,$Data -ScriptBlock {
                param($ScriptText,$InputData)
                $ErrorActionPreference='Stop'
                # Execute in an isolated child process, never in the caller's scope.
                $data=$InputData
                & ([scriptblock]::Create($ScriptText))
            }
            $wait=Wait-ItadJob $worker $Seconds $Label -Bench:(-not $Diagnostic)
            if ($wait -ne 'Completed') {
                Add-ItadTrace StageWait @{Stage=$Label;State=$wait}
                throw "$Label $wait"
            }
            $reply=@(Receive-Job $worker -ErrorAction Stop)
            if ($reply.Count -ne 1) {throw "$Label returned incomplete evidence."}
            return $reply[0]
        } finally {if ($worker) {Remove-Job $worker -Force -ErrorAction SilentlyContinue}}
    }
    function Read-ItadApStage($Boot,[switch]$Diagnostic) {
        $fns='Result','Get-Autopilot','Read-ApDecision','Get-ApTransition','Test-FreshEvent','Test-ServiceOutcome','Update-DdsEvidence','Test-ItadApPositive','Get-ItadDdsHistory','New-ItadApEventHold','Test-EmptyDds','Get-OobeLabel','Test-AutopilotPass','Test-DdsTenantConflict','Get-DdsTenantConflict','Get-BenchAutopilot','Get-ItadObservation','Get-ItadFlags','Add-ItadTrace','Get-ItadLookupClues','Get-ItadErrorCodes','Get-DdsCacheNote','Get-ItadOobeRouteSignal'
        $reply=Invoke-ItadReadStage 'Autopilot evidence' 15 $fns {
            $apBookmark=$data.ApBookmark;$shellBookmark=$data.ShellBookmark;$shellLog=$data.ShellLog
            $flow=@{Start=$data.Flow.Start;Evidence=$data.Flow.Evidence}
            $tpmCheck=$data.Tpm;$platformCheck=$data.Services
            $decision=Get-BenchAutopilot $data.Boot
            $clues=$null
            if ($decision.State -eq 'RECHECK') {
                $clues=Get-ItadLookupClues
                $cache=Get-Item "$env:SystemRoot\ServiceState\wmansvc\AutopilotDDSZTDFile.json" -ErrorAction SilentlyContinue
                if ($cache) {$decision.Detail+=' '+(Get-DdsCacheNote $cache)}
                if ($data.Boot) {
                    $mdm=Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin';StartTime=$data.Boot} -MaxEvents 40 -ErrorAction SilentlyContinue |
                    Where-Object {$_.Message -match 'Autopilot|ZtdDevice'} | Select-Object -First 1
                    if ($mdm) {$decision.Detail+=" MDM event $($mdm.Id), record $($mdm.RecordId)."}
                }
            }
            [pscustomobject]@{Decision=$decision;Flow=$flow;Clues=$clues}
        } @{Boot=$Boot;ApBookmark=$apBookmark;ShellBookmark=$shellBookmark;ShellLog=$shellLog;Flow=$flow;Tpm=$tpmCheck;Services=$platformCheck} -Diagnostic:$Diagnostic
        if ($qaSession -and $qaSession.Clock) {$reply.Decision=Add-ItadClockContext $reply.Decision $qaSession.Clock $Boot}
        $flow.Start=$reply.Flow.Start
        $flow.Evidence=$reply.Flow.Evidence
        if ($qaSession) {$qaSession.LastLookupClues=$reply.Clues}
        if ($reply.Clues) {Add-ItadTrace APLookupClues $reply.Clues}
        Add-ItadTrace Autopilot (Get-ItadObservation $reply.Decision)
        return $reply.Decision
    }
    function Get-ItadServiceDecision($Rows,$Coverage='OK') {
        $blocks=@()
        $notes=@()
        foreach ($row in $Rows) {
            $name=$row.Name
            $core=$name -in 'RpcSs','RpcEptMapper','DcomLaunch','EventLog','Winmgmt','CryptSvc','sppsvc'
            $bad=$row.Start -eq 'Disabled' -or $row.Status -eq 'Missing'
            if ($core -and $bad) {$blocks+="$name $($row.Status)/$($row.Start)"}
            elseif ($name -eq 'wmansvc' -and $row.Start -eq 'Disabled') {$blocks+='wmansvc disabled (Autopilot path)'}
            elseif ($bad) {$notes+="$name $($row.Status)/$($row.Start)"}
            elseif ($name -in 'RpcSs','RpcEptMapper','DcomLaunch','EventLog' -and $row.Status -ne 'Running') {$blocks+="$name $($row.Status)"}
            elseif ($row.Status -eq 'Stopped' -and $row.Start -eq 'Automatic') {$notes+="$name automatic but stopped"}
            elseif ($row.Status -eq 'Unknown' -or $row.Start -eq 'Unknown') {$notes+="$name status/start unverified"}
        }
        if ($Coverage -ne 'OK') {$blocks+='Service inventory unverified'}
        $state=if ($blocks.Count) {'RECHECK'} else {'OK'}
        $detail=if ($blocks.Count) {$blocks -join '; '} elseif ($notes.Count) {'No core service blocker; '+($notes -join '; ')} else {'No core service blocker. Demand-start services may be idle.'}
        [pscustomobject]@{State=$state;Detail=$detail;Coverage=$Coverage;Rows=@($Rows);Blockers=$blocks;Notes=$notes}
    }
    function Get-ItadServices {
        # SCM/registry only: do not depend on the WMI provider being diagnosed.
        $names='RpcSs','RpcEptMapper','DcomLaunch','EventLog','Winmgmt','CryptSvc','sppsvc','wmansvc','wlidsvc','ClipSVC','LicenseManager','W32Time','Dnscache','NlaSvc','netprofm','WlanSvc','dmwappushservice','BITS','wuauserv','UsoSvc','TrustedInstaller'
        $coverage='OK';$map=@{}
        try {foreach ($s in (Get-Service -ErrorAction Stop)) {$map[$s.Name]=$s}} catch {$coverage='Unavailable'}
        $rows=@(foreach ($name in $names) {
            $s=$map[$name]
            $status=if ($s) {[string]$s.Status} elseif ($coverage -eq 'OK') {'Missing'} else {'Unknown'}
            $start='Unknown'
            if ($s) {
                try {
                    $raw=(Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$name" -Name Start -ErrorAction Stop).Start
                    $start=switch ($raw) {0 {'Boot'} 1 {'System'} 2 {'Automatic'} 3 {'Manual'} 4 {'Disabled'} default {'Unknown'}}
                } catch {
                    if ([string]$s.StartType -in 'Automatic','Manual','Disabled','Boot','System') {$start=[string]$s.StartType}
                }
            }
            [pscustomobject]@{Name=$name;Status=$status;Start=$start}
        })
        Get-ItadServiceDecision $rows $coverage
    }
    function Get-ItadCodeHint($Code) {
        switch ($Code) {
            '0x80070422' {'Service disabled; inspect startup configuration.'}
            '0x80070426' {'Required service not started when requested; inspect SCM evidence.'}
            '0x80070002' {'File not found; inspect image and relevant component.'}
            '0x80070003' {'Path not found; inspect image/component paths.'}
            '0x80070005' {'Access denied; inspect execution context and policies.'}
            '0x80070424' {'Service not installed; inspect image.'}
            '0x800706BA' {'RPC unavailable; inspect RPC/WMI/SCM.'}
            '0x80041010' {'WMI class invalid or missing; inspect provider/image.'}
            '0x8004100E' {'WMI namespace unavailable; inspect provider/image.'}
            '0x80072EE2' {'Network operation timed out; inspect activation/AP connectivity.'}
            '0x80072EE7' {'Name resolution failed; inspect DNS.'}
            '0x80072EFD' {'Connection failed; inspect proxy/firewall.'}
            '0x80072F8F' {'Secure connection failure; inspect clock, TLS and certificates.'}
            '0xC004F074' {'KMS contact failure; review licensing channel.'}
            '0xC004F050' {'Product key rejected; review edition/key entitlement.'}
            '0xC004F012' {'Licensing data unavailable; inspect licensing services and image.'}
            '0xC004F213' {'No product key found; review edition and entitlement.'}
            default {'Unclassified code; retain for investigation.'}
        }
    }
    function Get-ItadErrorCodes($Text) {
        @([regex]::Matches([string]$Text,'(?i)\b0x[0-9a-f]{8}\b') | ForEach-Object {$_.Value.ToUpperInvariant().Replace('0X','0x')} | Sort-Object -Unique)
    }
    function Get-ItadActivationEvents($Bookmark,$Id) {
        $rows=@();$coverage='OK'
        try {
            $items=@(Get-WinEvent -FilterHashtable @{LogName='Application';ProviderName='Microsoft-Windows-Security-SPP';Id=8198} -MaxEvents 20 -ErrorAction Stop)
        } catch {
            try {$items=@(Get-WinEvent -FilterHashtable @{LogName='Application';ProviderName='Security-SPP';Id=8198} -MaxEvents 20 -ErrorAction Stop)}
            catch {if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {$coverage='NoMatches';$items=@()} else {$coverage='Unavailable';$items=@()}}
        }
        foreach ($ev in $items) {
            $msg=[string]$ev.Message
            $codes=@(Get-ItadErrorCodes $msg)
            $rows+=[pscustomobject]@{Record=$ev.RecordId;Event=$ev.Id;Utc=$ev.TimeCreated;AfterAttempt=($null -ne $Bookmark -and $ev.RecordId -gt $Bookmark);MatchesProduct=([bool]$Id -and $msg -match [regex]::Escape([string]$Id));Codes=$codes}
        }
        [pscustomobject]@{Coverage=$coverage;Rows=$rows}
    }
    function Get-ItadLookupClues {
        $coverage='OK';$rows=@()
        try {
            $events=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot';Id=160,171,172,314,753,807,815,826,809,908} -MaxEvents 12 -ErrorAction Stop)
            foreach ($event in $events) {
                $codes=@(Get-ItadErrorCodes $event.Message)
                $rows+=[pscustomobject]@{Event=$event.Id;Record=$event.RecordId;Utc=$event.TimeCreated;AfterLaunch=($null -ne $apBookmark -and $event.RecordId -gt $apBookmark);Codes=$codes;Signals=@(Get-ItadFlags $event.Message)}
            }
        } catch {
            $coverage=if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {'NoMatches'} else {'Unavailable'}
        }
        [pscustomobject]@{Coverage=$coverage;Rows=$rows}
    }
    function Get-ItadImageFiles {
        $root=Join-Path $env:SystemRoot 'System32'
        if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {$root=Join-Path $env:SystemRoot 'Sysnative'}
        @(foreach ($relative in 'sppsvc.exe','slc.dll','slcext.dll','dsregcmd.exe','winhttp.dll','crypt32.dll','wbem\wmiprvse.exe','wmansvc.dll') {
            $required=$relative -ne 'wmansvc.dll'
            try {
                $file=Get-Item -LiteralPath (Join-Path $root $relative) -ErrorAction Stop
                $state=if ($file.Length -gt 0) {'Present'} else {'Empty'}
                [pscustomobject]@{File=$relative;Required=$required;State=$state;Bytes=$file.Length;Version=$file.VersionInfo.FileVersion}
            } catch [System.Management.Automation.ItemNotFoundException] {
                [pscustomobject]@{File=$relative;Required=$required;State='Missing'}
            } catch {[pscustomobject]@{File=$relative;Required=$required;State='Unverified'}}
        })
    }
    function Get-ItadIntegrityOutcome($Tool,$Text,$ExitCode) {
        # English status strings are positive evidence only. Exit code zero alone is not.
        $line=([string]$Text).Replace([string][char]0,'') -replace '\s+',' '
        $state='Unverified'
        if ($Tool -eq 'DISM') {
            if ($line -match '(?i)component store (?:cannot be repaired|is not repairable)') {$state='Corrupt'}
            elseif ($line -match '(?i)component store is repairable|(?<!no )component store corruption detected') {$state='Corrupt'}
            elseif ($ExitCode -eq 0 -and $line -match '(?i)no component store corruption detected') {$state='NoCorruptionReported'}
        } else {
            if ($line -match '(?i)Windows Resource Protection (?:found integrity violations|found corrupt files)') {$state='Corrupt'}
            elseif ($ExitCode -eq 0 -and $line -match '(?i)Windows Resource Protection did not find any integrity violations') {$state='NoCorruptionReported'}
        }
        if ($state -eq 'Unverified' -and $ExitCode -ne 0) {$state='Failed'}
        [pscustomobject]@{State=$state;ExitCode=$ExitCode;Codes=@(Get-ItadErrorCodes $line)}
    }
    function Invoke-ItadIntegrity($Kind,$File='') {
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $tool=if ($Kind -in 'CheckHealth','ScanHealth') {'DISM'} else {'SFC'}
        $root=Join-Path $env:SystemRoot 'System32'
        if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {$root=Join-Path $env:SystemRoot 'Sysnative'}
        $exe=Join-Path $root ($tool.ToLowerInvariant()+'.exe')
        $arguments=switch ($Kind) {
            CheckHealth {@('/English','/Online','/Cleanup-Image','/CheckHealth')}
            ScanHealth {@('/English','/Online','/Cleanup-Image','/ScanHealth')}
            VerifyOnly {'/verifyonly'}
            VerifyFile {"/verifyfile=$(Join-Path (Join-Path $env:SystemRoot 'System32') $File)"}
            default {throw 'Unknown integrity operation'}
        }
        Show-ItadText "$tool $Kind $File - read-only; wait for native command to finish." Cyan
        $lines=[Collections.Generic.List[string]]::new()
        try {
            # Stream native progress and retain only classified results, not raw CBS/DISM lines.
            if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {throw 'Integrity executable unavailable'}
            $LASTEXITCODE=$null
            $ErrorActionPreference='Continue'
            & $exe @arguments 2>&1 | ForEach-Object {
                $line=([string]$_).Replace([string][char]0,'')
                Write-Host $line
                [void]$lines.Add($line)
            }
            $exit=$LASTEXITCODE
            $outcome=Get-ItadIntegrityOutcome $tool ($lines -join ' ') $exit
        } catch {$outcome=[pscustomobject]@{State='Failed';ExitCode=$null;Codes=@(Get-ItadErrorCodes $_.Exception.Message)}}
        $result=[pscustomobject]@{Kind=$Kind;File=$File;State=$outcome.State;ExitCode=$outcome.ExitCode;Codes=$outcome.Codes;Seconds=[math]::Round($timer.Elapsed.TotalSeconds,1)}
        Add-ItadTrace 'ImageIntegrity' $result
        if ($qaSession) {
            $qaSession.Integrity=@($qaSession.Integrity)+@($result)
            if ($result.State -eq 'Corrupt') {$qaSession.ImageConcern=$true}
        }
        Show-ItadText "Result: $($result.State) | exit $($result.ExitCode) | $($result.Seconds)s" Yellow
        if ($Kind -eq 'CheckHealth') {Show-ItadText 'CheckHealth only checks existing corruption flags; it is not a full scan.'}
        if ($result.State -eq 'Unverified') {Show-ItadText 'No recognized definitive result; review native output. Do not treat as clean.' Yellow}
    }
    function Open-ItadWindowsUpdate {
        try {
            Start-Process 'ms-settings:windowsupdate' -ErrorAction Stop
            Add-ItadTrace WindowsUpdateSettings @{State='LaunchRequested'}
            Show-ItadText 'Windows Update Settings launch requested. If no window appears, this OOBE/session may not support Settings. Return here and recheck after updates.' Cyan
        } catch {
            Add-ItadTrace WindowsUpdateSettings @{State='LaunchFailed';Codes=@(Get-ItadErrorCodes $_.Exception.Message)}
            Show-ItadText 'Unable to open Windows Update Settings in this session. Try from the normal desktop or audit mode if appropriate.' Yellow
        }
    }
    function Show-ItadTroubleshoot {
        while ($true) {
            Show-ItadSection 'WINDOWS / TROUBLESHOOT'
            Show-ItadText 'Read-only diagnostics. No profile reset, key replacement, service reconfiguration or image repair.'
            Show-ItadKeys @('S Services','L Licensing evidence','Q Read license only','N Activation network','A AP lookup watch','I Image quick check','V Targeted SFC','F Full SFC verify','C DISM scan','W Windows Update Settings','Enter Back')
            $choice=Read-Host '  Diagnostic'
            if (-not $choice) {return}
            switch ($choice) {
                S {
                    try {$snapshot=Invoke-ItadReadStage 'Service diagnostics' 10 @('Get-ItadServices','Get-ItadServiceDecision') {Get-ItadServices} $null -Diagnostic} catch {Show-ItadText $_.Exception.Message Yellow;continue}
                    Show-Row 'Services' $snapshot -Full
                    foreach ($row in $snapshot.Rows) {Show-ItadText ('{0,-19} {1,-14} {2}' -f $row.Name,$row.Status,$row.Start)}
                    Add-ItadTrace ServiceDiagnostics $snapshot
                    Show-ItadText 'Stopped manual/trigger-start services are not a failure by themselves.'
                }
                L {
                    Show-Row Activation $license -Full
                    Show-ItadText ("License read: "+($licenseRead | ConvertTo-Json -Depth 5 -Compress))
                    Show-ItadText ("Attempt: "+($attemptOutcome | ConvertTo-Json -Depth 5 -Compress))
                    try {
                        $evidence=Invoke-ItadReadStage 'SPP event evidence' 10 @('Get-ItadActivationEvents','Get-ItadErrorCodes') {
                            Get-ItadActivationEvents $data.Bookmark $data.Id
                        } @{Bookmark=$sppBookmark;Id=$attemptId} -Diagnostic
                    } catch {Show-ItadText 'SPP events unavailable or skipped.' Yellow;continue}
                    foreach ($r in $evidence.Rows) {
                        Show-ItadText "#$($r.Record) $($r.Utc) afterAttempt=$($r.AfterAttempt) productMatch=$($r.MatchesProduct) $($r.Codes -join ',')"
                        foreach ($code in $r.Codes) {Show-ItadText "$code $(Get-ItadCodeHint $code)" Yellow}
                    }
                    Show-ItadText "SPP event coverage: $($evidence.Coverage). Historical/unmatched events are clues only."
                    Add-ItadTrace ActivationDiagnostics @{Read=$licenseRead;Attempt=$attemptOutcome;SPP=$evidence}
                }
                Q {
                    Show-ItadKeys @('C CIM provider','W Legacy WMI provider','Enter Back')
                    $method=Read-Host '  Local status only'
                    if ($method -in 'C','W') {
                        try {
                            $read=if ($method -eq 'C') {Get-License 3 -Diagnostic} else {Get-License 12 -UseWmi -Diagnostic}
                            Show-Row 'License' $read -Full
                            Show-ItadText ($read.ReadEvidence | ConvertTo-Json -Depth 5 -Compress)
                            Add-ItadTrace ActivationReadOnlyProbe $read.ReadEvidence
                        } catch {Show-ItadText "Read unavailable: $($_.Exception.Message)" Yellow}
                        Show-ItadText 'This probes local licensing only and does not request online activation or change the bench verdict.'
                    }
                }
                N {Show-AutopilotConnectivity 'Activation'}
                W {Open-ItadWindowsUpdate}
                A {
                    Show-ItadText 'Watching up to six natural lookup observations, 5 seconds apart; Esc skips. Does not force a cloud lookup.' Cyan
                    for ($i=0;$i -lt 6;$i++) {
                        try {
                            $sample=Read-ItadApStage $os.LastBootUpTime -Diagnostic
                            Show-Row Autopilot $sample -Full
                            Add-ItadTrace APWatch (Get-ItadObservation $sample)
                            if ($sample.State -in 'HOLD','REVIEW','OK','EXPECTED') {break}
                        } catch {Add-ItadTrace APWatch @{State='Unavailable'};Show-ItadText 'Lookup evidence unavailable.' Yellow;break}
                        if ($i -lt 5) {for ($j=0;$j -lt 50;$j++) {if (Test-ItadAbortKey) {Set-ItadAbort 'AP watch' $false;return};Start-Sleep -Milliseconds 100}}
                    }
                    $clues=$qaSession.LastLookupClues
                    foreach ($row in $clues.Rows) {
                        Show-ItadText "AP $($row.Event) #$($row.Record) $($row.Utc) afterLaunch=$($row.AfterLaunch) $($row.Signals -join ', ')"
                        foreach ($code in $row.Codes) {Show-ItadText "$code $(Get-ItadCodeHint $code)" Yellow}
                    }
                    Show-ItadText 'Press R from the main screen for a new QA verdict.'
                }
                I {
                    $files=Get-ItadImageFiles
                    foreach ($f in $files) {Show-ItadText "$($f.File) $($f.State) $($f.Bytes) $($f.Version)"}
                    Add-ItadTrace ImageFiles $files
                    if (@($files | Where-Object {$_.Required -and $_.State -in 'Missing','Empty'}).Count) {$qaSession.ImageConcern=$true}
                    $qaSession.ImageFiles=$files
                    Show-ItadText 'File presence/size/version is not proof of integrity.'
                    Invoke-ItadIntegrity CheckHealth
                }
                V {
                    Show-ItadText 'Targeted verification can take several minutes. No repairs will be made.'
                    Show-ItadKeys @('1 Activation: sppsvc.exe / slc.dll / slcext.dll','2 Autopilot: wmansvc.dll / dsregcmd.exe','3 Network: winhttp.dll / crypt32.dll','Enter Back')
                    $pick=Read-Host '  File group'
                    $files=switch ($pick) {1 {'sppsvc.exe','slc.dll','slcext.dll'} 2 {'wmansvc.dll','dsregcmd.exe'} 3 {'winhttp.dll','crypt32.dll'}}
                    if ($files -and (Read-Host 'Run selected verification? [y/N]') -eq 'y') {
                        foreach ($file in $files) {Invoke-ItadIntegrity VerifyFile $file}
                    }
                }
                F {if ((Read-Host 'Full SFC verification may take 10+ minutes. Continue? [y/N]') -eq 'y') {Invoke-ItadIntegrity VerifyOnly}}
                C {if ((Read-Host 'Full DISM component scan may take 10+ minutes. Continue? [y/N]') -eq 'y') {Invoke-ItadIntegrity ScanHealth}}
            }
            if ($qaSession.ImageConcern) {Show-ItadText 'Confirmed image concern this session. Hold for image review/reimage and retest.' Red}
        }
    }
    function Get-ActivationDecision($Edition,$Description,$Licensed,$Id,$Detail) {
        if ($Edition -notin 'Professional','ProfessionalWorkstation') {return Result 'REVIEW' "$Detail | verify installed edition"}
        if ($Description -match 'KMSCLIENT|GVLK|TIMEBASED|subscription|AVMA|VIRTUAL_MACHINE_ACTIVATION') {
            return Result 'REVIEW' "$Detail | organization, host or time-dependent activation"
        }
        if ($Description -notmatch '(?i),\s*(?:RETAIL|OEM[\w:-]*|VOLUME_MAK|VOLUME_KMS[\w:-]*)\s+channel\s*$') {
            return Result 'REVIEW' "$Detail | activation authority unconfirmed"
        }
        $state=if ($Licensed) {'VERIFY'} else {'ACTIVATE'}
        $result=Result $state $Detail
        $result | Add-Member NoteProperty ActivationId $Id
        return $result
    }
    function Get-License([int]$TimeoutSeconds,[switch]$UseWmi,[switch]$Diagnostic) {
        $edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name EditionID).EditionID
        $filter = "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL AND LicenseIsAddon=FALSE"
        $method=if ($UseWmi) {'WMI'} else {'CIM'}
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $job=$null
        try {
            # Outer watchdog for both providers. CIM OperationTimeoutSec alone is not a guaranteed wall clock limit.
            $job=Start-Job -ArgumentList $filter,$method,$TimeoutSeconds -ScriptBlock {
                param($Filter,$Method,$Timeout)
                $ErrorActionPreference='Stop'
                $fields='Name','Description','LicenseStatus','LicenseStatusReason','GracePeriodRemaining','ID'
                if ($Method -eq 'WMI') {Get-WmiObject -Class SoftwareLicensingProduct -Filter $Filter -Property $fields -ErrorAction Stop | Select-Object -Property $fields}
                else {Get-CimInstance SoftwareLicensingProduct -Filter $Filter -Property $fields -OperationTimeoutSec $Timeout -ErrorAction Stop | Select-Object -Property $fields}
            }
            $wait=Wait-ItadJob $job ($TimeoutSeconds+5) "$method licensing status" -Bench:(-not $Diagnostic)
            if ($wait -eq 'Aborted') {throw "$method license read aborted"}
            if ($wait -ne 'Completed') {throw "$method license read timed out"}
            $products=@(Receive-Job $job -ErrorAction Stop)
            $rows=@($products | Where-Object {$_.Name -match ('\b'+[regex]::Escape($edition)+' edition\b')})
            $evidence=[ordered]@{Method=$method;Edition=$edition;Matches=$rows.Count;Seconds=[math]::Round($timer.Elapsed.TotalSeconds,1);Query='Completed'}
            if ($rows.Count -ne 1) {
                $decision=Result 'REVIEW' "Found $($rows.Count) matching $edition license records. Verify edition and licensing."
            } else {
                $r=$rows[0]
                $reason=if ($null -ne $r.LicenseStatusReason) {'0x{0:X8}' -f [uint32]$r.LicenseStatusReason} else {$null}
                $evidence.Status=$r.LicenseStatus
                $evidence.Reason=$reason
                $evidence.GraceMinutes=$r.GracePeriodRemaining
                $evidence.Channel=if ($r.Description -match '(?i),\s*([A-Z0-9_:-]+)\s+channel\s*$') {$Matches[1]} else {'Unknown'}
                $detail="$($r.Name) | $($r.Description) | status $($r.LicenseStatus) | reason $reason"
                $decision=Get-ActivationDecision $edition $r.Description ($r.LicenseStatus -eq 1) $r.ID $detail
            }
            $decision | Add-Member NoteProperty ReadEvidence $evidence
            Add-ItadTrace LicenseQuery $evidence
            return $decision
        } catch {
            $code='0x{0:X8}' -f [int]$_.Exception.GetBaseException().HResult
            Add-ItadTrace LicenseQuery @{Method=$method;Query=$(if ($_.Exception.Message -match 'aborted') {'Aborted'} elseif ($_.Exception.Message -match 'timed out') {'Timeout'} else {'Failed'});Code=$code;Seconds=[math]::Round($timer.Elapsed.TotalSeconds,1)}
            throw
        } finally {if ($job) {Remove-Job $job -Force -ErrorAction SilentlyContinue}}
    }
    function Start-Activation([guid]$Id) {
        Start-Job -ArgumentList $Id -ScriptBlock {
            param([guid]$ProductId)
            $ErrorActionPreference='Stop'
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BenchLicensing {
[DllImport("slc.dll", ExactSpelling=true)]
private static extern uint SLOpen(out IntPtr context);
[DllImport("slc.dll", ExactSpelling=true)]
private static extern uint SLClose(IntPtr context);
[DllImport("slcext.dll", ExactSpelling=true)]
private static extern uint SLActivateProduct(IntPtr context, ref Guid sku,
uint dataSize, IntPtr data, IntPtr info, IntPtr proxy, ushort port);
public static uint Activate(Guid sku) {
IntPtr context;
uint status = SLOpen(out context);
if (status != 0) return status;
try {
return SLActivateProduct(context, ref sku, 0, IntPtr.Zero,
IntPtr.Zero, IntPtr.Zero, 0);
} finally {
SLClose(context);
}
}
}
'@
            [BenchLicensing]::Activate($ProductId)
        }
    }
    function Get-Bookmark($Log) {
        $event=Get-WinEvent -LogName $Log -MaxEvents 1 -ErrorAction SilentlyContinue
        if ($event) {return [long]$event.RecordId}
        try {if ((Get-WinEvent -ListLog $Log).RecordCount -eq 0) {return 0L}} catch {}
    }
    function Test-FreshEvent($Event,$Bookmark,$Boot) {
        if ($null -ne $Bookmark -and $Event.RecordId -gt $Bookmark) {return $true}
        return ($Boot -and $Event.TimeCreated -ge $Boot -and $Event.TimeCreated -le (Get-Date))
    }
    function Show-ActivationEvidence($Bookmark,$Id) {
        try {
            $evidence=Invoke-ItadReadStage 'SPP event evidence' 8 @('Get-ItadActivationEvents','Get-ItadErrorCodes') {
                Get-ItadActivationEvents $data.Bookmark $data.Id
            } @{Bookmark=$Bookmark;Id=$Id}
        } catch {$evidence=@{Coverage='Unavailable';Rows=@()}}
        Add-ItadTrace ActivationSPP $evidence
        foreach ($row in @($evidence.Rows | Where-Object {$_.AfterAttempt -and $_.MatchesProduct} | Select-Object -First 3)) {
            foreach ($code in $row.Codes) {Write-Host "Software Protection $code : $(Get-ItadCodeHint $code)" -ForegroundColor Yellow}
        }
    }
    function Test-ServiceOutcome($Event,$Pattern) {
        if ($Event.Level -ne 2) {return $false}
        $details=@($Event.Message) + @($Event.Properties | ForEach-Object {$_.Value})
        $body=$details -join ' '
        if ($body -match '(?i)\b[\w.]+_(?:Start|Stop)\b') {return $false}
        return ($body -match $Pattern)
    }
    function Update-DdsEvidence($Evidence,$Event) {
        if ($Event.Id -eq 702) {
            if ($Evidence.Empty -and $Event.RecordId -gt $Evidence.Empty -and -not $Evidence.Complete -and
                $Event.Message -match '(?i)saved the new profile to.*AutopilotDDSZTDFile\.json') {
                $Evidence.Saved=$Event.RecordId
            }
            return
        }
        $signal=switch ($Event.Id) {
            703 {if ($Event.Message -match '\bDdsZtdPolicyManager\b') {$Evidence.Clear()}}
            704 {if ($Event.Message -match 'retrieved an empty profile for DdsZtdPolicyManager\b') {'Empty'}}
            153 {
                if ((Get-ApTransition $Event) -eq 'NotProvisioned') {'NotProvisioned'}
                else {$Evidence.Clear()}
            }
            161 {if ($Event.Message -match 'retrieve settings succeeded') {'Retrieved'}}
            170 {if ($Event.Message -match 'profile download is now complete') {'Complete'}}
            815 {if ($Event.Message -match 'DownloadProfile_Start') {$Evidence.Clear()}}
            826 {if ($Event.Message -notmatch 'PreassociationNotFound') {$Evidence.Clear()}}
            {$_ -in 111,160,163,171,172,314,705,753,809,908} {$Evidence.Clear()}
        }
        if (-not $signal) {return}
        # Initial 153 NotProvisioned / 170 Complete can precede the actual lookup.
        # Only a DDS-specific empty reply starts this candidate negative sequence.
        if ($signal -eq 'Empty') {$Evidence.Clear()}
        elseif (-not $Evidence.Empty) {return}
        if ($signal -eq 'Complete' -and (-not $Evidence.Retrieved -or -not $Evidence.NotProvisioned)) {return}
        $activity=[string]$Event.ActivityId
        if (-not $activity -or $activity -eq [string][guid]::Empty) {$activity='unattributed'}
        if (-not $Evidence.ContainsKey('Activity')) {$Evidence.Activity=$activity}
        elseif ($Evidence.Activity -ne $activity) {$Evidence.Ambiguous=$true}
        # Keep the first qualifying record for each stage; later repeated terminal
        # state notifications do not erase a completed lookup.
        if (-not $Evidence.ContainsKey($signal)) {$Evidence[$signal]=$Event.RecordId}
    }
    function Test-ItadApPositive($Event) {
        return ($Event.Id -in 111,163,809,908 -or
            ($Event.Id -eq 153 -and (Get-ApTransition $Event) -eq 'Available') -or
            ($Event.Id -eq 703 -and $Event.Message -match '\bDdsZtdPolicyManager\b'))
    }
    function Get-ItadDdsHistory($Events,$Bookmark,$Boot) {
        # Read-only replay of the bounded retained sample. This is context, NEVER a pass gate.
        # Split on current-window freshness changes; older sequence counts are observational.
        $candidate=@{};$lastFresh=$null;$clear=$null;$positive=$null;$lastCompleted=$null
        $seen=@{};$clearsAfter=@{};$count=0;$after=0;$lastFailure=$null;$lastDdsProfile=$null
        foreach ($row in $Events) {
            $fresh=Test-FreshEvent $row $Bookmark $Boot
            if ($lastFresh -ne $fresh) {$candidate.Clear();$clear=$null}
            $lastFresh=$fresh
            if (Test-ItadApPositive $row) {
                $positive=[pscustomobject]@{Id=$row.Id;Record=$row.RecordId;Fresh=[bool]$fresh}
                if ($row.Id -eq 703) {$lastDdsProfile=$row.RecordId}
                $after=0;$clearsAfter=@{};$clear=$null
            }
            if ($row.Id -eq 705) {
                if ($row.Message -match '\bDdsZtdPolicyManager\b') {$clear=$row.RecordId}
                # TAG-only clear is not a separate DDS acquisition.
            }
            if ($row.Id -in 171,172,314 -or ($row.Id -eq 826 -and $row.Message -notmatch 'PreassociationNotFound')) {
                $lastFailure=[pscustomobject]@{Id=$row.Id;Record=$row.RecordId;Fresh=[bool]$fresh}
                $clear=$null
            }
            if ($row.Id -eq 753) {$clear=$null}
            Update-DdsEvidence $candidate $row
            if ((Test-EmptyDds $candidate) -and -not $seen.ContainsKey([string]$candidate.Empty)) {
                $seen[[string]$candidate.Empty]=$true;$count++
                $scope=if ($fresh) {'Current window'} else {'Earlier / time unverified'}
                $lastCompleted=[pscustomobject]@{
                    Empty=$candidate.Empty;Saved=$candidate.Saved;Retrieved=$candidate.Retrieved
                    NotProvisioned=$candidate.NotProvisioned;Complete=$candidate.Complete
                    ClearRecord=$clear;Scope=$scope
                }
                if ($positive -and $candidate.Empty -gt $positive.Record) {
                    $after++
                    if ($clear -and $clear -gt $positive.Record -and $clear -lt $candidate.Empty) {$clearsAfter[[string]$clear]=$true}
                }
            }
        }
        [pscustomobject]@{
            SampleCount=@($Events).Count;CompletedCount=$count;LatestCompleted=$lastCompleted
            LatestPositive=$positive;LatestFailure=$lastFailure;LastDdsProfileRecord=$lastDdsProfile
            CompletedAfterPositive=$after;DistinctClearsAfterPositive=$clearsAfter.Count
            Scope='Bounded retained event sample; observational only, not cloud deregistration.'
        }
    }
    function New-ItadApEventHold($Detail,$Reason,$Row,$History) {
        $result=Result HOLD $Detail
        $result | Add-Member NoteProperty Evidence ([pscustomobject]@{Reason=$Reason;PositiveRecord=$Row.RecordId;LookupHistory=$History})
        return $result
    }
    function Test-EmptyDds($Evidence) {
        return ($Evidence.Empty -and $Evidence.NotProvisioned -and $Evidence.Retrieved -and
        $Evidence.Complete -and -not $Evidence.Ambiguous -and
        $Evidence.Empty -lt $Evidence.Retrieved -and $Evidence.Empty -lt $Evidence.NotProvisioned -and
        $Evidence.Retrieved -lt $Evidence.Complete -and $Evidence.NotProvisioned -lt $Evidence.Complete)
    }
    function Get-DdsCacheNote($File) {
        # Local inventory only. Cache age, identifiers and flags cannot grant a verdict.
        $stamp=$File.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        if ($File.Length -gt 262144) {return "DDS cache written $stamp (large file; skipped)."}
        try {
            $raw=Get-Content -LiteralPath $File.FullName -Raw -ErrorAction Stop
            if ([string]::IsNullOrWhiteSpace($raw) -or -not $raw.TrimStart().StartsWith('{')) {
                return "DDS cache written $stamp (no readable profile object)."
            }
            $profile=ConvertFrom-Json -InputObject $raw -ErrorAction Stop
            $labels=@()
            foreach ($field in 'CloudAssignedTenantId','ZtdRegistrationId') {
                $id=[guid]::Empty
                if ([guid]::TryParse([string]$profile.$field,[ref]$id) -and $id -ne [guid]::Empty) {
                    $labels+= if ($field -eq 'ZtdRegistrationId') {'registration ID'} else {'tenant ID'}
                }
            }
            if ($profile.DeploymentProfileName -is [string] -and $profile.DeploymentProfileName.Trim()) {$labels+='profile name'}
            if ($labels.Count) {return "DDS cache written $stamp (cached $($labels -join ', '))."}
            return "DDS cache written $stamp (no recognized identity fields)."
        } catch {return "DDS cache written $stamp (unreadable)."}
    }
    function Get-BenchChassis($Model) {
        $codes=@()
        try {$codes=@(Get-CimInstance Win32_SystemEnclosure -OperationTimeoutSec 3 -ErrorAction Stop | ForEach-Object {$_.ChassisTypes})} catch {}
        $kind='Unknown'
        if (@($codes | Where-Object {$_ -in 8,9,10,11,14,30,31,32}).Count) {$kind='Portable'}
        elseif ($codes -contains 13) {$kind='All-in-one'}
        elseif ($Model -match '\b(Micro|Tiny|Mini|MFF|DM)\b' -or $codes -contains 35) {$kind='Micro / Mini'}
        elseif ($Model -match '\b(SFF|Small Form Factor)\b' -or $codes -contains 4) {$kind='SFF / low profile'}
        elseif ($Model -match '\b(Tower|MT)\b' -or $codes -contains 6 -or $codes -contains 7) {$kind='Tower'}
        elseif ($codes -contains 3 -or $codes -contains 15 -or $codes -contains 16) {$kind='Desktop'}
        [pscustomobject]@{Kind=$kind;Codes=$codes;Portable=$kind -eq 'Portable'}
    }
    function Test-ItadPrivilegeGate($Privilege) {
        return ($Privilege -eq 'Elevated')
    }
    function Get-ItadPrivilegeStatus {
        try {
            $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
            try {
                $principal=[Security.Principal.WindowsPrincipal]::new($identity)
                if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {return 'Elevated'}
                return 'Limited'
            } finally {$identity.Dispose()}
        } catch {return 'Unknown'}
    }
    function Get-BenchTpm($Processor) {
        $legacy=$Processor -match '(?i)\bi[3579]-[2-7]\d{3}(?!\d)|\bi[357]-\d{3}(?!\d)|\b[1-7](st|nd|rd|th) Gen Intel'
        $state='RECHECK'
        $info=[ordered]@{CPU=$Processor;Legacy=$legacy;Utc=[datetime]::UtcNow.ToString('o');SpecVersion=$null;SpecQuery='Unknown';Query='Unknown'}
        try {
            $t=Get-Tpm -ErrorAction Stop
            foreach ($n in 'TpmPresent','TpmReady','TpmEnabled','TpmActivated','TpmOwned','RestartPending','AutoProvisioning','ManufacturerIdTxt','ManufacturerVersion','LockedOut','LockoutCount','LockoutMax','LockoutHealTime') {
                $info[$n]=$t.$n
            }
            $info.Query=if ($null -eq $t.TpmPresent -or $null -eq $t.TpmReady) {'Incomplete'} else {'Reported'}
            $shown=@(foreach ($key in 'TpmPresent','TpmReady','RestartPending') {
                if ($null -eq $info[$key]) {'Unknown'} else {[string]$info[$key]}
            })
            $detail="Present=$($shown[0]) Ready=$($shown[1]) Restart=$($shown[2])"
            if ($info.Query -eq 'Incomplete') {$detail+=' | Query incomplete'}
            if ($t.TpmPresent -eq $true -and $t.TpmReady -eq $true -and $t.LockedOut -ne $true -and $t.TpmEnabled -ne $false -and $t.TpmActivated -ne $false) {$state='OK'}
            if ($t.LockedOut -eq $true) {$detail+=' | Locked out'}
            if ($t.TpmPresent -eq $true) {
                try {
                    $spec=Get-CimInstance -Namespace 'root\CIMv2\Security\MicrosoftTpm' -ClassName Win32_Tpm -OperationTimeoutSec 3 -ErrorAction Stop | Select-Object -First 1
                    $info.SpecVersion=$spec.SpecVersion
                    $info.SpecQuery=if ($spec.SpecVersion -match '^\d+\.\d+') {'Reported'} else {'Unknown'}
                    if ($info.SpecQuery -eq 'Reported') {
                        $detail+=" | TPM $(($info.SpecVersion -split ',')[0])"
                        if ($info.SpecVersion -notmatch '^2\.0(?:,|$)') {$state='RECHECK'}
                    } else {$detail+=' | Spec version unverified'}
                } catch {$detail+=' | Spec query unavailable'}
            }
        } catch {$info.Query='Unavailable';$info.HResult=('{0:X8}' -f $_.Exception.HResult);$info.ErrorCategory=[string]$_.CategoryInfo.Category;$detail='TPM query unavailable'}
        if ($state -ne 'OK') {
            if ($legacy) {$state='WARN'; $detail+=' | Legacy Intel'}
            else {$detail+=' | Check firmware or wait and press R'}
        }
        [pscustomobject]@{State=$state;Detail=$detail;Evidence=$info}
    }
    function Read-BiosClass($Namespace,$Class) {
        $key="$Namespace\$Class"
        try {
            $items=@(Get-CimInstance -Namespace $Namespace -ClassName $Class -OperationTimeoutSec 3 -ErrorAction Stop)
            $fwSources[$key]=@{State=$(if ($items.Count) {'Reported'} else {'Empty'});Count=$items.Count}
            $items
        } catch {
            $fwErrors.Add($Class)
            $fwSources[$key]=@{State='Unavailable';HResult=('{0:X8}' -f $_.Exception.HResult);ErrorCategory=[string]$_.CategoryInfo.Category;ExceptionType=$_.Exception.GetType().Name}
        }
    }
    function Convert-BiosPassword($Value) {
        if ($null -eq $Value) {return 'Unknown'}
        if ([string]$Value -in '1','True','Set','Installed') {return 'Set'}
        if ([string]$Value -in '0','False','Not Set','Not Installed') {return 'Clear'}
        return 'Unknown'
    }
    function Get-BiosRowValue($Row) {
        $raw=@($Row.CurrentValue | Where-Object {$null -ne $_})
        if ($raw.Count -eq 1) {
            $v=[string]$raw[0]
            $values=@($Row.PossibleValues)
            $labels=@($Row.PossibleValuesDescription)
            if ($values.Count -eq $labels.Count) {
                for ($i=0;$i -lt $values.Count;$i++) {
                    if ([string]$values[$i] -eq $v -and $labels[$i]) {return [string]$labels[$i]}
                }
            }
            return $v
        }
        if ($raw.Count -gt 1) {return ''}
        $text=[string]$Row.Value
        if ($text -match ',') {return [string](($text -split ',' | Where-Object {$_ -match '^\*'} | Select-Object -First 1))}
        return $text
    }
    function Get-ItadAmt($Processor) {
        $state='INFO'; $detail='Provisioning unverified (Intel ME provider unavailable).'; $raw=$null; $code=$null
        if ($Processor -and $Processor -notmatch 'Intel|Core\(TM\)|\bi[3579]-') {return [pscustomobject]@{State='N/A';Detail='Non-Intel CPU'}}
        try {
            # Intel ME WMI: static read-only method. Do not supply credentials, start services or provision.
            $r=Invoke-CimMethod -Namespace 'root\Intel_ME' -ClassName OOB_Service -MethodName GetProvisioningState -OperationTimeoutSec 3 -ErrorAction Stop
            $raw=$r.state; $code=$r.ReturnValue
            if ($null -ne $code -and [string]$code -eq '0') {
                switch ([string]$raw) {
                    '0' {$state='OK';$detail='Pre-provisioning (not provisioned).'}
                    '1' {$state='REVIEW';$detail='AMT provisioning in progress. Verify release.'}
                    '2' {$state='REVIEW';$detail='AMT post-provisioning. Verify release.'}
                    default {$detail='Unexpected provisioning state.'}
                }
            } else {$detail='AMT provider did not return a successful state.'}
        } catch {}
        [pscustomobject]@{State=$state;Detail=$detail;RawState=$raw;ReturnCode=$code;Provider='root\Intel_ME/OOB_Service'}
    }
    function Get-BenchAgents {
        $agent=@();$manual=@(); $agentCoverage='Reported'
        foreach ($name in 'rpcnet.exe','rpcnetp.exe') {
            try {if (Test-Path "$env:SystemRoot\System32\$name" -ErrorAction Stop) {$agent+=$name}} catch {$manual+="Check $name"}
        }
        try {
            # Enumerate once: a missing service is a negative observation, not an exception.
            foreach ($svc in (Get-Service -ErrorAction Stop | Where-Object {$_.Name -in 'rpcnet','rpcnetp','CTES','Tanium Client','TaniumClient' -or $_.DisplayName -in 'Absolute CTES','Absolute Rpcnet','Tanium Client'})) {
                $agent+="$($svc.Name) ($($svc.Status))"
            }
        } catch {$manual+='Management service query';$agentCoverage='Unavailable'}
        [pscustomobject]@{Evidence=$agent;Coverage=$agentCoverage;Manual=$manual}
    }
    function Get-BenchFirmware($Maker,$Computer=$null,$Processor='') {
        $fwErrors=[System.Collections.Generic.List[string]]::new()
        $fwSources=[ordered]@{}
        $attrs=[ordered]@{}
        $passwords=@{}
        $passwordEvidence=[System.Collections.Generic.List[object]]::new()
        $attrEvidence=[System.Collections.Generic.List[object]]::new()
        $manual=@(); $locks=@(); $review=@(); $required=@(); $rows=@(); $hpMode=$false
        if ($Computer) {
            foreach ($key in 'AdminPasswordStatus','PowerOnPasswordStatus') {
                $v=$Computer.$key
                $attrs["SMBIOS.$key"]=$v
                if ($null -ne $v -and [string]$v -eq '1') {$locks+="SMBIOS $key enabled"}
            }
        }
        if ($Maker -match 'Dell') {
            $required=@('Admin','System')
            foreach ($p in (Read-BiosClass 'root\dcim\sysman\wmisecurity' PasswordObject)) {
                $key=if ($p.NameId) {[string]$p.NameId} else {[string]$p.Name}
                if ($key -in $required) {$passwordEvidence.Add(@{Provider='Dell native';Name=$key;Raw=$p.IsPasswordSet})}
            }
            $rows=@(Read-BiosClass 'root\dcim\sysman\biosattributes' EnumerationAttribute)
            $nativeKeys=@($passwordEvidence | Where-Object {(Convert-BiosPassword $_.Raw) -ne 'Unknown'} | ForEach-Object {$_.Name})
            if ('Admin' -notin $nativeKeys -or 'System' -notin $nativeKeys) {
                foreach ($p in (Read-BiosClass 'root\dcim\sysman' DCIM_BIOSPassword)) {
                    $key=switch ([string]$p.AttributeName) {'AdminPwd' {'Admin'} 'SystemPwd' {'System'} default {''}}
                    if ($key) {$passwordEvidence.Add(@{Provider='Dell Command Monitor';Name=$key;Raw=$p.IsSet})}
                }
            }
            if (-not @($rows | Where-Object {"$($_.AttributeName) $($_.Name)" -match 'Absolute|Computrace' -and "$($_.AttributeName) $($_.Name)" -notmatch 'Version' -and (Get-BiosRowValue $_) -match '^(Enable[d]?|Disable[d]?|Active|Activated|Locked|Activate|Deactivate[d]?|Inactive|Not Activated|Permanently ?Disabled?)$'}).Count) {
                $rows+=@(Read-BiosClass 'root\dcim\sysman' DCIM_BIOSEnumeration)
            }
        } elseif ($Maker -match '\bHP\b|Hewlett') {
            $required=@('Setup Password')
            foreach ($p in (Read-BiosClass 'root\hp\instrumentedBIOS' HP_BIOSPassword)) {
                $key=switch -Regex ([string]$p.Name) {
                    '^(Setup Password|BIOS Administrator Password|BIOS Administration Password)$' {'Setup Password';break}
                    '^(Power-On Password|Power On Password|POST Power-On Password)$' {'Power-on';break}
                    default {''}
                }
                if ($key) {$passwordEvidence.Add(@{Provider='HP';Name=$key;Raw=$p.IsSet})}
            }
            $rows=@(Read-BiosClass 'root\hp\instrumentedBIOS' HP_BIOSEnumeration)
            # Read-only state can appear in other subclasses of HP_BIOSSetting.
            $rows+=@(Read-BiosClass 'root\hp\instrumentedBIOS' HP_BIOSSetting)
        } elseif ($Maker -match 'Lenovo') {
            $required=@('Supervisor')
            foreach ($p in (Read-BiosClass 'root\wmi' Lenovo_BiosPasswordSettings)) {
                if ([string]$p.PasswordState -match '^\d+$') {
                    $bits=[long]$p.PasswordState
                    $attrs['PasswordState']=$bits
                    $passwordEvidence.Add(@{Provider='Lenovo';Name='Supervisor';Raw=[bool]($bits -band 2)})
                    if ($bits -band 1) {$locks+='Power-on password'}
                    foreach ($i in 0..3) {if ($bits -band (4 -shl $i)) {$locks+="Drive $($i+1) password"}}
                    if ($bits -band 64) {$locks+='System management password'}
                    if ($bits -band 128) {$locks+='BIOS certificate authentication'}
                    if ($bits -band (-bnot 255)) {$manual+='Other password bits'}
                }
            }
            $rows=@(Read-BiosClass 'root\wmi' Lenovo_BiosSetting)
        } else {$manual+='Unsupported BIOS provider'}
        foreach ($key in @($required+@($passwordEvidence | ForEach-Object {$_.Name}) | Select-Object -Unique)) {
            $states=@($passwordEvidence | Where-Object {$_.Name -eq $key} | ForEach-Object {Convert-BiosPassword $_.Raw})
            if ($states -contains 'Set') {$passwords[$key]='Set';$locks+="$key set"}
            elseif ($states -contains 'Clear') {$passwords[$key]='Clear'}
            else {$passwords[$key]='Unknown';if ($key -in $required) {$manual+=$key}}
        }
        # HP's generic Activation Status is only meaningful in the Absolute context.
        $hpAbsoluteContext=$Maker -match '\bHP\b|Hewlett' -and @($rows | Where-Object {"$($_.Name) $($_.AttributeName)" -match 'Absolute.*Permanent.*Disable'}).Count -gt 0
        $activationRows=@($rows | Where-Object {$_.Name -eq 'Activation Status' -or $_.AttributeName -eq 'Activation Status'})
        $absoluteObserved=$false; $absoluteConfig='Unknown'; $absoluteState='Unverified'
        foreach ($row in $rows) {
            $key=if ($row.AttributeName) {[string]$row.AttributeName} else {[string]$row.Name}
            $value=Get-BiosRowValue $row
            if ($row.CurrentSetting) {
                $pair=$row.CurrentSetting -split ',',2
                $key=$pair[0]; $value=([string]$pair[1] -split ';')[0]
            }
            if ($key -eq 'Activation Status' -and ($Maker -match '\bHP\b|Hewlett')) {
                if ([string]$row.Path -match 'Absolute' -or ($hpAbsoluteContext -and @($activationRows | ForEach-Object {Get-BiosRowValue $_} | Select-Object -Unique).Count -eq 1 -and $value -match '^(Inactive|Active|Permanently Disabled)$')) {$key='Absolute Activation Status'}
            }
            if ($key -notmatch 'Absolute|Computrace|Enhanced BIOS Authentication Mode|Sure Admin|Supervisor Password|Intel.*(AMT|Manageability)') {continue}
            $value=([string]$value).Trim().TrimStart('*')
            $attrs[$key]=$value
            $attrEvidence.Add(@{Name=$key;Value=$value;Class=$row.CimClass.CimClassName;ReadOnly=$row.IsReadOnly;RawCurrent=@($row.CurrentValue)})
            if ($key -match 'Absolute|Computrace') {
                if ($key -match 'Version') {continue}
                if ($key -match 'Permanent.*Disable' -and $value -in 'Yes','No') {
                    $absoluteObserved=$true
                    if ($value -eq 'Yes') {$absoluteConfig='Permanently disabled';if ($absoluteState -ne 'Active') {$absoluteState='Permanently disabled'}}
                    continue
                }
                if ($value -match '^(Activated|Active|Locked|Activated and Locked)$') {$locks+="$key $value";$absoluteState='Active';$absoluteObserved=$true}
                elseif ($value -match '^(Permanently ?Disabled?|Deactivate[d]?|Not Activated|Inactive)$') {
                    $absoluteObserved=$true
                    if ($absoluteState -ne 'Active') {$absoluteState=$value}
                }
                elseif ($value -match '^(Enable[d]?|Disable[d]?)$') {
                    $absoluteObserved=$true; $absoluteConfig=$value
                    # Some models expose only the toggle, not subscription state.
                } elseif ($value -eq 'Activate') {
                    $absoluteObserved=$true; $absoluteConfig=$value
                    $review+='Legacy Computrace Activate reported; verify actual activation'
                } else {$manual+="$key state"}
            } elseif ($key -match 'Sure Admin|Enhanced BIOS Authentication Mode') {
                $hpMode=$true
                if ($value -match '^(Enabled?|On|Active|1)$') {$locks+='HP Sure Admin enabled'}
                elseif ($value -notmatch '^(Disabled?|Off|Inactive|0)$') {$manual+='Sure Admin state'}
            } elseif ($key -match 'Supervisor Password' -and $value -match '^(Installed|Set|Enabled)$') {$locks+='Supervisor password'}
        }
        if (-not $absoluteObserved) {$manual+='Absolute state'}
        if ($Maker -match '\bHP\b|Hewlett' -and -not $hpMode) {$manual+='Sure Admin status'}
        $agentResult=Get-BenchAgents
        $agent=@($agentResult.Evidence); $agentCoverage=$agentResult.Coverage
        $manual+=@($agentResult.Manual)
        $amt=Get-ItadAmt $Processor
        if ($amt.State -eq 'REVIEW') {$review+=$amt.Detail}
        $state='OK'; $detail="Passwords clear in reported OEM fields | Absolute $absoluteConfig / $absoluteState"
        if ($manual.Count) {$state='RECHECK'; $detail='Check manually - '+(($manual | Select-Object -Unique) -join ', ')}
        if ($agent.Count -or $review.Count) {$state='REVIEW'; $detail=(@($review)+@($agent | ForEach-Object {"Agent evidence: $_"})) -join ', '}
        if ($locks.Count) {$state='HOLD'; $detail=($locks | Select-Object -Unique) -join ', '}
        [pscustomobject]@{State=$state;Detail=$detail;Passwords=$passwords;PasswordEvidence=$passwordEvidence.ToArray();Attributes=$attrs;AttributeEvidence=$attrEvidence.ToArray();Providers=$fwSources;Absolute=@{Configuration=$absoluteConfig;Activation=$absoluteState;Reported=$absoluteObserved};AMT=$amt;Locks=$locks;Manual=$manual;Review=$review;Agent=$agent;AgentCoverage=$agentCoverage;Unavailable=$fwErrors.ToArray()}
    }
    function Get-PortableRadio($Radio,$Service) {
        $status='Unknown'
        try {
            $s=Get-Service -Name $Service -ErrorAction Stop
            $status="$($s.Status)/$($s.StartType)"
            if ($s.StartType -eq 'Disabled' -or ($Service -eq 'WlanSvc' -and $s.Status -ne 'Running')) {if ($Radio.State -eq 'OK') {$Radio.State='RECHECK'}}
        } catch {if ($Radio.State -eq 'OK') {$Radio.State='RECHECK'}}
        $Radio.Detail="Portable | $Service $status | $($Radio.Detail)"
        return $Radio
    }
    function Get-Autopilot($Boot) {
        $pc='HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotPolicyCache'
        $cacheError=$false
        $cacheAvailability='Unknown'
        try {
            if (Test-Path $pc -ErrorAction Stop) {
                $flag=(Get-ItemProperty $pc -ErrorAction Stop).ProfileAvailable
                if ([string]$flag -eq '1') {
                    $hold=Result HOLD 'Policy cache ProfileAvailable=1. Verify release.'
                    $hold | Add-Member NoteProperty Evidence ([pscustomobject]@{Reason='PolicyCacheAvailable';ProfileAvailable=1})
                    return $hold
                }
                if ([string]$flag -ceq '0' -and $flag -isnot [array]) {$cacheAvailability='0'}
                elseif ($null -ne $flag) {$cacheError=$true}
            }
        } catch {$cacheError=$true}
        $decision=Read-ApDecision $Boot
        if ($decision.Evidence) {$decision.Evidence | Add-Member NoteProperty PolicyCacheAvailability $cacheAvailability -Force}
        if ($cacheError -and (Test-AutopilotPass $decision)) {$decision.State='RECHECK';$decision.Detail='Cannot verify policy cache. '+$decision.Detail}
        return $decision
    }
    function Read-ApDecision($Boot) {
        $path = 'HKLM:\SOFTWARE\Microsoft\Provisioning\Diagnostics\Autopilot'
        if (Test-Path "$env:SystemRoot\Provisioning\Autopilot\AutopilotConfigurationFile.json") {
            return Result 'HOLD' 'Local deployment profile present. Review image.'
        }
        $tenantHint=$false
        $forcedInvalid=$false
        $forcedRaw=$null
        $localDiag=$null
        if (Test-Path $path) {
            $policy=Get-ItemProperty $path
            $tenantHint=$policy.CloudAssignedTenantId -or $policy.CloudAssignedTenantDomain
            $forcedRaw=$policy.CloudAssignedForcedEnrollment
            $localDiag=[pscustomobject]@{
                TenantPresent=[bool]$tenantHint
                ForcedEnrollment=$(if ([string]$forcedRaw -in '0','1' -and $forcedRaw -isnot [array]) {[string]$forcedRaw} else {'Unknown'})
                ProfileNamePresent=[bool]$policy.DeploymentProfileName;MdmIdPresent=[bool]$policy.CloudAssignedMdmId
                OobeMask=$(if ($policy.CloudAssignedOobeConfig -is [int] -or $policy.CloudAssignedOobeConfig -is [uint32]) {$policy.CloudAssignedOobeConfig} else {$null})
                AuxiliaryForcedFlag=$(if ([string]$policy.isForcedEnrollmentEnabled -in '0','1' -and $policy.isForcedEnrollmentEnabled -isnot [array]) {[string]$policy.isForcedEnrollmentEnabled} else {'Unknown'})
            }
            if ($null -ne $forcedRaw) {
                if (($forcedRaw -is [int] -or $forcedRaw -is [long] -or $forcedRaw -is [uint32] -or $forcedRaw -is [string]) -and [string]$forcedRaw -ceq '1') {
                    return Result 'HOLD' 'Forced enrollment configured. Verify tenant release.'
                }
                $forcedInvalid=([string]$forcedRaw -cne '0' -or $forcedRaw -is [array])
            }
        }
        $log = 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'
        $events = @(Get-WinEvent -FilterHashtable @{LogName=$log;Id=160,111,153,161,162,163,170,171,172,314,702,703,704,705,753,807,809,815,826,908} -MaxEvents 200 -ErrorAction SilentlyContinue -ErrorVariable apReadErrors)
        if ($events.Count -ge 200) {
            # A chatty OOBE session must not hide earlier positive DDS/assignment evidence.
            # Sparse positives enlarge history only; they never supply negative sequence stages.
            $olderPos=@(Get-WinEvent -FilterHashtable @{LogName=$log;Id=703,111,163,809,908} -MaxEvents 64 -ErrorAction SilentlyContinue -ErrorVariable apHistoryErrors |
                Where-Object {$_ -and (Test-ItadApPositive $_)})
            $apReadErrors=@(@($apReadErrors)+@($apHistoryErrors) | Where-Object {$_})
            if ($Boot) {
                $older=Get-WinEvent -FilterHashtable @{LogName=$log;Id=111,153,163,171,172,703,809,908;StartTime=$Boot} -ErrorAction SilentlyContinue
                $older=@($older | Where-Object {$_ -and ($_.Id -ne 153 -or (Get-ApTransition $_) -eq 'Available')})
            } else {$older=@()}
            $events=@(@($events) + @($older) + @($olderPos) | Where-Object {$_} | Sort-Object RecordId -Descending -Unique)
        }
        $events=@($events | Where-Object {$_} | Sort-Object RecordId -Descending -Unique)
        $latestStart=$events | Where-Object Id -eq 160 | Select-Object -First 1
        if ($latestStart -and $flow.Start -ne $latestStart.RecordId) {
            $flow.Start=$latestStart.RecordId
            $flow.Evidence=''
        }
        $clockWarning=$null
        $lastFresh=$null
        $boundary=$null
        $failedRecord=$null
        $retryStart=$null
        $outcome = Result 'RECHECK' 'No current profile decision recorded.'
        $dds=@{}
        $availableRecord=$null
        $serviceOutcomeRecord=$null
        $attestationRecord=$null
        $priorEmpty=$false
        $previousFresh=$null
        [array]::Reverse($events)
        $lookupHistory=Get-ItadDdsHistory $events $apBookmark $Boot
        $decisionReason='CurrentEvidence'
        foreach ($e in $events) {
            if ($e.TimeCreated -gt (Get-Date) -and (Test-ItadApPositive $e)) {
                return New-ItadApEventHold "Future-dated Autopilot evidence ($($e.Id), record $($e.RecordId)). Check clock and assignment." 'FuturePositive' $e $lookupHistory
            }
            $fresh=Test-FreshEvent $e $apBookmark $Boot
            if ($fresh -ne $previousFresh) {$dds.Clear()}
            $previousFresh=$fresh
            Update-DdsEvidence $dds $e
            if (-not $fresh -and $e.TimeCreated -gt (Get-Date) -and $e.Id -in 171,172) {
                $attestationRecord=$e.RecordId
                $failedRecord=$e.RecordId
                $retryStart=$null
            }
            if (-not $fresh) {
                $priorEmpty=Test-EmptyDds $dds
                continue
            }
            $lastFresh=$e
            if ($e.Id -eq 160) {
                $retryStart=$e.RecordId
                $boundary=$e
                $outcome = Result 'RECHECK' 'Acquisition recorded; awaiting a completed negative lookup.'
                continue
            }
            if ($e.Id -in 171,172,314,705 -or ($e.Id -eq 815 -and $e.Message -match 'DownloadProfile_Start')) {
                $boundary=$e
                if ($e.Id -in 171,172) {$attestationRecord=$e.RecordId; $failedRecord=$e.RecordId; $retryStart=$null}
                elseif ($e.Id -eq 314) {$failedRecord=$e.RecordId; $retryStart=$null}
                elseif ($e.Id -eq 815) {$retryStart=$e.RecordId}
                if ($outcome.State -notin 'HOLD','REVIEW') {
                    $reason=switch ($e.Id) {
                        171 {'TPM attestation failed (171); verify provisioning.'}
                        172 {'Failed to mark profile available (172); verify provisioning.'}
                        314 {'Profile download failed (314); normal OOBE may be a fallback.'}
                        705 {'Cached profile cleared (705); new lookup result unconfirmed.'}
                        default {'Profile download started; awaiting outcome (815).'}
                    }
                    $outcome=Result 'RECHECK' $reason
                }
            }
            if ($e.Id -eq 826 -and $e.Message -notmatch 'PreassociationNotFound') {
                $failedRecord=$e.RecordId
                $retryStart=$null
                $boundary=$e
                if ($outcome.State -notin 'HOLD','REVIEW') {$outcome=Result 'RECHECK' 'Discovery request failed (826).'}
            }
            switch ($e.Id) {
                753 {
                    # A clock correction can invalidate the timing of earlier evidence.
                    # Require a new terminal negative or complete DDS evidence after this boundary.
                    $clockWarning=$e
                    $boundary=$e
                    if ($outcome.State -in 'OK','EXPECTED') {
                        $outcome=Result 'RECHECK' 'Clock discrepancy (753); fresh negative lookup required.'
                    } elseif ($outcome.State -eq 'RECHECK') {
                        $outcome.Detail+=' Clock discrepancy recorded (753).'
                    }
                }
                807 {if ((Test-ServiceOutcome $e '(?i)\bZtdDeviceIsNotRegistered\b') -and $outcome.State -eq 'RECHECK') {$outcome = Result 'OK' 'Service reported device unregistered this lookup (807).';$serviceOutcomeRecord=$e.RecordId}}
                815 {
                    if (-not (Test-ServiceOutcome $e '(?i)\bZtdDeviceHasNoAssignedProfile\b|\bno profile assigned to the device.{0,30}no default profile')) {continue}
                    if ($outcome.State -notin 'HOLD','REVIEW') {
                        $outcome=Result 'REVIEW' 'No assigned/default profile (815). Device may remain registered; verify tenant release.'
                    }
                }
                703 {if (Test-ItadApPositive $e) {return New-ItadApEventHold "Nonempty DDS profile retrieved (703, record $($e.RecordId)). Verify tenant release." 'DdsProfileRetrieved' $e $lookupHistory}}
                809 {return New-ItadApEventHold 'Assignment error (809). Route for registration review.' 'AssignmentError' $e $lookupHistory}
                908 {return New-ItadApEventHold 'Device identity mismatch (908). Route for registration review.' 'IdentityMismatch' $e $lookupHistory}
                111 {return New-ItadApEventHold 'Organization settings retrieved (111).' 'OrganizationSettings' $e $lookupHistory}
                163 {return New-ItadApEventHold 'Existing profile present (163).' 'ExistingProfile' $e $lookupHistory}
                153 {if ((Get-ApTransition $e) -eq 'Available') {$availableRecord=$e.RecordId; $availableActivity=[string]$e.ActivityId; $outcome=Result 'RECHECK' 'Deployment profile available (153).'}}
            }
        }
        $completeSet=Test-EmptyDds $dds
        $emptyConfirmed=$previousFresh -and $completeSet
        $scope='Incomplete'
        if ($completeSet) {
            $firstRecord=($dds.Empty,$dds.Retrieved,$dds.NotProvisioned,$dds.Complete | Measure-Object -Minimum).Minimum
            $scope=if (-not $previousFresh) {'Time unverified'} elseif ($null -ne $apBookmark -and $firstRecord -gt $apBookmark) {'After launch'} elseif ($null -ne $apBookmark -and ($dds.Empty,$dds.Retrieved,$dds.NotProvisioned,$dds.Complete | Where-Object {$_ -gt $apBookmark})) {'Across launch'} else {'Boot window'}
        }
        # A complete-looking DDS sequence after an explicit failure is not enough by itself.
        # Require evidence of a newer acquisition, or a newer explicit service outcome.
        if ($failedRecord -and (-not $retryStart -or $retryStart -le $failedRecord)) {
            if ($emptyConfirmed -and $outcome.State -eq 'RECHECK') {
                $outcome.Detail+=" Empty DDS signals followed a failed request (record $failedRecord); no new acquisition recorded."
            }
            $emptyConfirmed=$false
        }
        if ($availableRecord -and $emptyConfirmed) {
            $newLookup=$boundary -and $boundary.RecordId -gt $availableRecord
            $sameActivity=$dds.Activity -eq $availableActivity
            $unattributed=$dds.Activity -eq 'unattributed' -and
            (-not $availableActivity -or $availableActivity -eq [string][guid]::Empty)
            if ($newLookup -or $sameActivity -or $unattributed) {
                $decisionReason='ContradictoryEvidence'
                $lastProof=$lookupHistory.LatestCompleted
                if ($lastProof.Empty -eq $dds.Empty -and $lastProof.ClearRecord -gt $availableRecord -and $lastProof.ClearRecord -lt $dds.Empty -and -not $tenantHint) {
                    $decisionReason='ReleaseReview'
                    $outcome=Result REVIEW "Earlier Available #$availableRecord; DDS cache cleared #$($lastProof.ClearRecord), then empty DDS #$($dds.Empty) completed. Apparent release transition; verify with lead."
                } else {
                    $outcome=Result REVIEW "Profile available (153, record $availableRecord) followed by empty DDS. Contradictory evidence. Restart connected and verify release."
                }
            }
        }
        if ($availableRecord -and $decisionReason -notin 'ReleaseReview','ContradictoryEvidence') {
            $hold=New-ItadApEventHold "Deployment profile available (153, record $availableRecord)." 'ProfileAvailableEvent' (@{RecordId=$availableRecord}) $lookupHistory
            $hold | Add-Member NoteProperty RetryAvailable (-not $tenantHint)
            return $hold
        }
        if (-not $lastFresh) {
            if (@($apReadErrors | Where-Object {$_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*'}).Count) {
                $outcome.Detail='Autopilot event log unavailable.'
            } elseif ($events.Count) {$outcome.Detail='Only older or unverified-time deployment records found.'}
        } elseif ($outcome.State -eq 'RECHECK') {
            if ($lastFresh.Id -eq 162) {
                $outcome.Detail+=' Windows reports not provisioned (162), not a new negative cloud result.'
                if ($priorEmpty) {$outcome.Detail+=' Earlier records show a completed empty DDS lookup.'}
            }
            $outcome.Detail+=" Latest event $($lastFresh.Id), record $($lastFresh.RecordId)."
            if ($failedRecord -and (-not $retryStart -or $retryStart -le $failedRecord)) {
                $outcome.Detail+=" Last failed request record $failedRecord; fresh acquisition unconfirmed."
            }
        }
        if ($emptyConfirmed -and $outcome.State -eq 'RECHECK' -and -not $tenantHint) {
            $outcome=Result 'EXPECTED' "$scope | Personal setup likely. DDS #$($dds.Empty) empty, retrieval OK, not provisioned, complete. Cloud release unverified."
            if ($dds.Saved) {$outcome.Detail+=" DDS save #$($dds.Saved)."}
            if ($dds.Activity -eq 'unattributed') {$outcome.Detail+=' No activity ID.'}
            if ($lastFresh.Id -eq 162) {$outcome.Detail+=' 162: no new lookup.'}
        }
        if ($attestationRecord -and (-not $retryStart -or $retryStart -le $attestationRecord) -and $outcome.State -in 'OK','EXPECTED','RECHECK') {
            $outcome=Result RECHECK "TPM/profile availability failure (171/172, record $attestationRecord); restart connected if still unresolved. Fresh acquisition required."
        }
        $oobeRoute=$null
        if ($outcome.State -in 'RECHECK','OK','EXPECTED','REVIEW') {
            $namingSeen=$false
            $earlyHint=$false
            $noProfileSeen=$false
            $shell=Get-WinEvent -LogName $shellLog -MaxEvents 160 -ErrorAction SilentlyContinue
            $named="*[EventData[Data='CommercialOOBE_Autopilot_Profile_Available' or Data='CommercialOOBE_Autopilot_Profile_Unavailable' or Data='DeviceNamingDebug']]"
            $namedEvents=Get-WinEvent -LogName $shellLog -FilterXPath $named -MaxEvents 32 -ErrorAction SilentlyContinue
            $routeEvents=Get-WinEvent -LogName $shellLog -FilterXPath "*[EventData[Data='AutoPilotPrefetch' or Data='AppResuming']]" -MaxEvents 24 -ErrorAction SilentlyContinue
            $shell=@(@($shell) + @($namedEvents) + @($routeEvents) | Where-Object {$_} | Sort-Object RecordId -Descending -Unique)
            foreach ($entry in $shell) {
                if (-not (Test-FreshEvent $entry $shellBookmark $Boot)) {continue}
                $payload=($entry.Properties | ForEach-Object {$_.Value}) -join ' '
                if (-not $oobeRoute) {$oobeRoute=Get-ItadOobeRouteSignal $entry}
                if ($payload -match 'CommercialOOBE_Autopilot_Profile_Available') {
                    return New-ItadApEventHold 'OOBE detected an organization profile.' 'ShellOrganizationProfile' $entry $lookupHistory
                }
                if ($payload -match 'CommercialOOBE_Autopilot_Profile_Unavailable|No Autopilot profile available') {
                    # Shell observations are UI evidence, NOT a service result.
                    # Never let them erase a failure or replace stronger deployment evidence.
                    $noProfileSeen=$true
                }
                if (-not $namingSeen -and $payload -match '\bDeviceNamingDebug\b') {
                    $namingSeen=$true
                    $earlyHint=($payload -match '"isMsaAllowed"\s*:\s*true\b' -and
                    $payload -match '"isCloudAssignedTenantDomainPolicyConfigured"\s*:\s*false\b')
                }
            }
            if ($outcome.State -eq 'RECHECK') {
                if ($oobeRoute.Kind -eq 'ZdpResume') {$outcome.Detail+=' OOBE resumed after updates; fresh DDS lookup not confirmed.'}
                if ($noProfileSeen) {$outcome.Detail+=' OOBE reports no profile; this does not confirm a negative cloud lookup.'}
                elseif ($earlyHint -and -not $tenantHint) {$outcome.Detail+=' OOBE allows personal accounts; cloud lookup still unconfirmed.'}
            }
        }
        if (-not $clockWarning -and $outcome.State -eq 'RECHECK') {
            # A clock adjustment can move old event timestamps across the boot-time boundary.
            # Show historical context without treating it as a current error or pass.
            $olderClock=$events | Where-Object Id -eq 753 | Sort-Object RecordId -Descending | Select-Object -First 1
            if ($olderClock) {$outcome.Detail+=" Older/unverified clock warning (753, record $($olderClock.RecordId)); check time if needed."}
        }
        if ($clockWarning -and $outcome.State -eq 'RECHECK') {
            $outcome.Detail+=" Clock warning (753, record $($clockWarning.RecordId)); check UTC/time sync. Current UTC: $([datetime]::UtcNow.ToString('u'))."
        } elseif ($clockWarning -and $outcome.State -in 'OK','EXPECTED') {
            $outcome.Detail+=" Negative evidence followed clock warning (753, record $($clockWarning.RecordId)); current clock not independently verified."
        }
        if ($outcome.State -in 'OK','EXPECTED' -and @($apReadErrors | Where-Object {$_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*'}).Count) {
            $outcome=Result 'RECHECK' 'Autopilot event log read was incomplete; negative-looking evidence is insufficient.'
        }
        if ($tenantHint -and $outcome.State -notin 'HOLD','REVIEW') {
            $outcome=Result 'REVIEW' 'Tenant metadata present; no corroborating profile decision.'
            $decisionReason='TenantMetadata'
        }
        if ($forcedInvalid) {
            $outcome.Detail+=" Unexpected forced enrollment value ($forcedRaw); not treated as enabled."
        }
        $olderPositive=@($events | Where-Object {(-not (Test-FreshEvent $_ $apBookmark $Boot)) -and (Test-ItadApPositive $_)} | Select-Object -Last 6 | ForEach-Object {@{Id=$_.Id;Record=$_.RecordId}})
        if ($outcome.State -eq 'EXPECTED' -and $olderPositive.Count) {
            $outcome=Result REVIEW "Earlier positive Autopilot evidence (record $($olderPositive[-1].Record)) followed by empty DDS #$($dds.Empty). Verify cloud release or stale image."
            $decisionReason='ReleaseReview'
        }
        $lastProof=$lookupHistory.LatestCompleted
        if ($outcome.State -in 'REVIEW','RECHECK' -and $lastProof -and $lookupHistory.LatestPositive -and
            $lastProof.Empty -gt $lookupHistory.LatestPositive.Record -and $failedRecord -gt $lastProof.Complete) {
            # A later failure does not erase history, but history cannot certify the current request.
            if ($outcome.State -eq 'RECHECK') {
                $outcome.State='REVIEW'
                $decisionReason='ReleaseReviewAfterFailure'
            }
            $outcome.Detail+=" Earlier positive #$($lookupHistory.LatestPositive.Record); completed empty DDS #$($lastProof.Empty), then failure #$failedRecord. Cloud release unverified."
        } elseif ($outcome.State -eq 'RECHECK' -and $lastProof -and $failedRecord -gt $lastProof.Complete) {
            $decisionReason='LaterFailureAfterEmpty'
            $outcome.Detail+=" Earlier completed empty DDS #$($lastProof.Empty); later failure #$failedRecord requires fresh evidence."
        }
        if ($decisionReason -eq 'ReleaseReview' -and $lookupHistory.CompletedAfterPositive -gt 0) {
            $outcome.Detail+=" Retained completed empty sequences after last positive: $($lookupHistory.CompletedAfterPositive) (DDS clears: $($lookupHistory.DistinctClearsAfterPositive))."
        }
        if ($dds.Empty -and -not $completeSet -and $outcome.State -eq 'RECHECK') {
            $outcome.Detail+=" Empty DDS #$($dds.Empty) lacks an ordered retrieval/state/completion sequence."
        }
        if ($completeSet -and -not $previousFresh -and $outcome.State -eq 'RECHECK') {
            $outcome.Detail="Time unverified | Empty DDS #$($dds.Empty), retrieval OK, not provisioned, complete. Check UTC and retest online. "+$outcome.Detail
        }
        # Non-sensitive evidence identifiers for an optional QA receipt.
        $outcome | Add-Member NoteProperty Evidence ([pscustomobject]@{
            Reason=$decisionReason
            LocalPolicy=$localDiag
            LookupHistory=$lookupHistory
            AvailableRecord=$availableRecord
            ServiceOutcomeRecord=$(if ($outcome.State -eq 'OK') {$serviceOutcomeRecord} else {$null})
            DdsScope=$scope
            OobeRoute=$oobeRoute
            DdsRecords=[pscustomobject]@{Empty=$dds.Empty;Saved=$dds.Saved;Retrieved=$dds.Retrieved;NotProvisioned=$dds.NotProvisioned;Complete=$dds.Complete;Ordered=[bool]$completeSet;Mixed=[bool]$dds.Ambiguous;HasActivity=[bool]($dds.Activity -and $dds.Activity -ne 'unattributed')}
            AttestationRecord=$attestationRecord
            HistoricalPositive=$olderPositive
            LastEvent=$(if ($lastFresh) {$lastFresh.Id} else {$null})
            LastRecord=$(if ($lastFresh) {$lastFresh.RecordId} else {$null})
            EmptyDdsRecord=$(if ($emptyConfirmed) {$dds.Empty} else {$null})
            FailureRecord=$failedRecord
            ClockRecord=$(if ($clockWarning) {$clockWarning.RecordId} else {$null})
        })
        return $outcome
    }
    function Test-AutopilotPass($ApResult) {
        return ($ApResult.State -in 'OK','EXPECTED')
    }
    function Test-DdsTenantConflict($Profile) {
        # A bare registration ID, an empty object, or a profile-name-only cache is insufficient.
        # Require corroborating organization metadata; this is a review condition, not proof of current lock.
        $tenant=[guid]::Empty
        $validTenant=[guid]::TryParse([string]$Profile.CloudAssignedTenantId,[ref]$tenant) -and $tenant -ne [guid]::Empty
        $domain=$Profile.CloudAssignedTenantDomain
        $name=$Profile.DeploymentProfileName
        $validDomain=$domain -is [string] -and $domain -match '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'
        $validName=$name -is [string] -and -not [string]::IsNullOrWhiteSpace($name)
        return ($validTenant -and ($validDomain -or $validName))
    }
    function Get-DdsTenantConflict {
        # The location has varied across Windows versions. Never delete or rewrite these files.
        foreach ($path in @(
            "$env:SystemRoot\ServiceState\wmansvc\AutopilotDDSZTDFile.json",
            "$env:SystemRoot\ServiceState\Autopilot\AutopilotDDSZTDFile.json"
        )) {
            try {
                $file=Get-Item -LiteralPath $path -ErrorAction Stop
                if ($file.Length -gt 262144) {continue}
                $raw=Get-Content -LiteralPath $file.FullName -Raw -ErrorAction Stop
                if (-not $raw.TrimStart().StartsWith('{')) {continue}
                $profile=ConvertFrom-Json -InputObject $raw -ErrorAction Stop
                if (Test-DdsTenantConflict $profile) {
                    return "Conflicting cached DDS tenant/profile metadata (written $($file.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))); verify release or stale image."
                }
            } catch {}
        }
        return ''
    }
    function Get-BenchAutopilot($Boot) {
        $ap=Get-Autopilot $Boot
        $sessionLabel=Get-OobeLabel
        $inOobe=$sessionLabel -in 'OOBE (Windows setup API)','OOBE likely (fallback)'
        if ($ap.State -in 'HOLD','REVIEW') {$flow.Evidence=''}
        elseif (-not $inOobe -and (Test-AutopilotPass $ap)) {
            $ap.State='RECHECK'
            $ap.Detail="OOBE session unconfirmed. $sessionLabel. Earlier negative evidence is not a current OOBE verdict. "+$ap.Detail
        }
        if (Test-AutopilotPass $ap) {
            $cacheConflict=Get-DdsTenantConflict
            if ($cacheConflict) {
                # Preserve the negative lookup evidence rather than asserting a lock from a cached profile.
                $ap.State='REVIEW'
                $ap.Detail+=" $cacheConflict"
            }
        }
        if ($ap.State -eq 'RECHECK' -and $flow.Evidence) {
            $ap.Detail+=" $($flow.Evidence)"
        }
        if ((Test-AutopilotPass $ap) -and $tpmCheck.State -eq 'RECHECK') {
            $ap.State='RECHECK'
            $ap.Detail="TPM readiness unverified. $($ap.Detail)"
        }
        if ((Test-AutopilotPass $ap) -and @($platformCheck.Blockers | Where-Object {$_ -match '^wmansvc |^EventLog |^Rpc|^DcomLaunch'}).Count) {
            $ap.State='RECHECK'
            $ap.Detail='Autopilot service infrastructure unavailable. '+$ap.Detail
        }
        $ap | Add-Member NoteProperty InOobe $inOobe
        $ap | Add-Member NoteProperty SetupContext $sessionLabel
        Add-ItadTrace 'Autopilot' (Get-ItadObservation $ap)
        return $ap
    }
    function Start-LocalManagementCheck {
        # Read-only native local queries. No tenant lookup, enrollment change, or UPN requested.
        # Run in a job so a stuck management service cannot stall the bench indefinitely.
        Start-Job -ScriptBlock {
            $ErrorActionPreference='Stop'
            function Resolve-ItadDsregStatus($Lines,$ExitCode) {
                if ($null -eq $ExitCode -or $ExitCode -ne 0) {return 'UNKNOWN'}
                $seen=@{}
                $invalid=$false; $workplaceSeen=$false
                foreach ($line in $Lines) {
                    if ($line -match '^\s*(AzureAdJoined|EnterpriseJoined|DomainJoined|WorkplaceJoined)\s*:\s*(.*?)\s*$') {
                        $key=$Matches[1]
                        $value=$Matches[2]
                        if ($value -eq 'YES' -and $key -ne 'WorkplaceJoined') {return 'DEVICE_OR_DOMAIN'}
                        if ($seen.ContainsKey($key) -or $value -notin 'YES','NO') {$invalid=$true}
                        if ($value -eq 'YES') {$workplaceSeen=$true}
                        $seen[$key]=$value
                    }
                }
                if ($workplaceSeen) {return 'WORKPLACE'}
                if ($invalid -or $seen.Count -ne 4) {return 'UNKNOWN'}
                return 'NONE'
            }
            $reply=[pscustomobject]@{Mdm='UNKNOWN'; Join='UNKNOWN'; MdmError=''; JoinError=''; JoinSource='Native'}
            try {
                Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ItadLocalManagementR64 {
[DllImport("MDMRegistration.dll", ExactSpelling=true)]
public static extern int IsDeviceRegisteredWithManagement(out int registered, uint cchUPN, IntPtr upn);
[DllImport("Netapi32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
public static extern int NetGetAadJoinInformation(string tenantId, out IntPtr joinInfo);
[DllImport("Netapi32.dll", ExactSpelling=true)]
public static extern void NetFreeAadJoinInformation(IntPtr joinInfo);
}
'@
            } catch {
                $reply.MdmError=$reply.JoinError='Native management API initialization failed.'
                return $reply
            }
            try {
                [int]$registered=0
                $hr=[ItadLocalManagementR64]::IsDeviceRegisteredWithManagement([ref]$registered,0,[IntPtr]::Zero)
                if ($hr -eq 0) {$reply.Mdm=if ($registered -ne 0) {'REGISTERED'} else {'NONE'}}
                else {$reply.MdmError=('MDM HRESULT 0x{0:X8}' -f [int]$hr)}
            } catch {$reply.MdmError='MDM query failed.'}
            $info=[IntPtr]::Zero
            $joinHr=-1
            try {
                $joinHr=[ItadLocalManagementR64]::NetGetAadJoinInformation('',[ref]$info)
                if ($joinHr -eq 1 -and $info -eq [IntPtr]::Zero) {
                    $reply.JoinSource='S_FALSE + dsregcmd'
                    $reply.JoinError='Entra S_FALSE. Could not verify all four local join flags.'
                    try {
                        $statusLines=@(& "$env:SystemRoot\System32\dsregcmd.exe" /status 2>$null)
                        $reply.Join=Resolve-ItadDsregStatus $statusLines $LASTEXITCODE
                        if ($reply.Join -ne 'UNKNOWN') {$reply.JoinError=''}
                    } catch {$reply.Join='UNKNOWN'}
                } elseif ($joinHr -eq 0) {
                    if ($info -eq [IntPtr]::Zero) {$reply.Join='NONE'}
                    else {
                        # DSREG_JOIN_INFO begins with DSREG_JOIN_TYPE (32-bit enum).
                        switch ([Runtime.InteropServices.Marshal]::ReadInt32($info)) {
                            1 {$reply.Join='DEVICE'}
                            2 {$reply.Join='WORKPLACE'}
                            default {$reply.JoinError='Unknown Entra join type.'}
                        }
                    }
                } else {$reply.JoinError=('Entra HRESULT 0x{0:X8}' -f [int]$joinHr)}
            } catch {$reply.JoinError='Entra join query failed.'}
            finally {
                if ($joinHr -in 0,1 -and $info -ne [IntPtr]::Zero) {
                    [ItadLocalManagementR64]::NetFreeAadJoinInformation($info)
                }
            }
            return $reply
        }
    }
    function Receive-LocalManagementCheck($Worker) {
        if (-not $Worker) {return $null}
        try {
            if ((Wait-ItadJob $Worker 6 'Local management' -Bench) -ne 'Completed') {return $null}
            $reply=@(Receive-Job $Worker -ErrorAction Stop)
            if ($reply.Count -ne 1) {return $null}
            return $reply[0]
        } catch {return $null}
        finally {Remove-Job $Worker -Force -ErrorAction SilentlyContinue}
    }
    function Get-LocalManagementDecision($DomainJoined,$Reply) {
        if ($DomainJoined -is [bool] -and $DomainJoined) {return Result 'HOLD' 'Windows is joined to an Active Directory domain.'}
        if ($Reply -and $Reply.Mdm -eq 'REGISTERED') {return Result 'HOLD' 'Local Windows MDM registration detected.'}
        if ($Reply -and $Reply.Join -eq 'DEVICE_OR_DOMAIN') {return Result 'HOLD' 'dsregcmd reported an Entra, enterprise or domain join.'}
        if ($Reply -and $Reply.Join -eq 'DEVICE') {return Result 'HOLD' 'Local Microsoft Entra device join detected.'}
        if ($Reply -and $Reply.Join -eq 'WORKPLACE') {return Result 'REVIEW' 'A work/school registration exists in the current context; verify release.'}
        if ($DomainJoined -isnot [bool] -or -not $Reply -or $Reply.Mdm -ne 'NONE' -or $Reply.Join -ne 'NONE') {
            $detail='Local management check incomplete (domain, Entra or MDM).'
            if ($Reply) {$detail+=" $($Reply.MdmError) $($Reply.JoinError)"}
            else {$detail+=' Native query unavailable or timed out.'}
            return Result 'RECHECK' ($detail.Trim())
        }
        if ($Reply.JoinSource -eq 'S_FALSE + dsregcmd') {return Result 'OK' 'All four dsregcmd join flags NO. No local AD join or MDM registration.'}
        return Result 'OK' 'No local AD join, Entra join/workplace registration, or Windows MDM registration detected.'
    }
    function Test-BenchPass($Inventory,$License,$Ap,$Wifi,$Bt,$Management,[bool]$DriverRestartPending) {
        if ($Inventory.State -ne 'OK' -or $Management.State -ne 'OK' -or $DriverRestartPending) {return $false}
        if (-not (Test-AutopilotPass $Ap)) {return $false}
        return ($License.State -eq 'OK' -and $Wifi.State -in 'OK','N/A' -and $Bt.State -in 'OK','N/A')
    }
    function Invoke-ItadTimeCommand([string]$Arguments,[int]$Seconds) {
        # Fixed Windows utility and fixed arguments only. Drain both pipes and cap runtime.
        $process=[Diagnostics.Process]::new()
        $process.StartInfo.FileName=Join-Path $env:SystemRoot 'System32\w32tm.exe'
        $process.StartInfo.Arguments=$Arguments
        $process.StartInfo.UseShellExecute=$false
        $process.StartInfo.CreateNoWindow=$true
        $process.StartInfo.RedirectStandardOutput=$true
        $process.StartInfo.RedirectStandardError=$true
        try {
            if (-not $process.Start()) {throw 'Unable to start w32tm'}
            $out=$process.StandardOutput.ReadToEndAsync()
            $err=$process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit($Seconds*1000)) {
                try {$process.Kill()} catch {}
                return [pscustomobject]@{State='Timeout';ExitCode=$null;Lines=@()}
            }
            if (-not $out.Wait(500) -or -not $err.Wait(500)) {return [pscustomobject]@{State='Timeout';ExitCode=$null;Lines=@()}}
            return [pscustomobject]@{State='Completed';ExitCode=$process.ExitCode;Lines=@(($out.Result+[Environment]::NewLine+$err.Result) -split '[\r\n]+')}
        } catch {return [pscustomobject]@{State='Unavailable';ExitCode=$null;Lines=@()}}
        finally {$process.Dispose()}
    }
    function Get-ItadNtpAssessment($Run) {
        $values=@(foreach ($line in $Run.Lines) {
            if ([string]$line -match '([+-]\d+(?:[.,]\d+)?)s\s*$') {
                $number=0.0
                if ([double]::TryParse($Matches[1].Replace(',','.'),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$number) -and -not [double]::IsInfinity($number) -and -not [double]::IsNaN($number)) {$number}
            }
        })
        $quality='Unverified';$offset=$null;$spread=$null
        if ($Run.State -eq 'Completed' -and $Run.ExitCode -eq 0 -and $values.Count -ge 2) {
            $stats=$values | Measure-Object -Minimum -Maximum -Average
            $spread=[math]::Round($stats.Maximum-$stats.Minimum,3)
            $offset=[math]::Round($stats.Average,3)
            if ($spread -gt 2) {$quality='Unstable'}
            elseif (@($values | Where-Object {[math]::Abs($_) -gt 5}).Count -eq 0) {$quality='Verified'}
            elseif (@($values | Where-Object {$_ -gt 5}).Count -eq $values.Count -or @($values | Where-Object {$_ -lt -5}).Count -eq $values.Count) {$quality='Skew'}
            else {$quality='Unstable'}
        }
        [pscustomobject]@{Quality=$quality;Host='time.windows.com';OffsetSeconds=$offset;SampleCount=$values.Count;SpreadSeconds=$spread;Samples=@($values);CommandState=$Run.State;ExitCode=$Run.ExitCode}
    }
    function Get-ItadClockMeasurement {
        $beforeRecord=$null
        try {$beforeRecord=Get-Bookmark 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'} catch {}
        $measure=Get-ItadNtpAssessment (Invoke-ItadTimeCommand '/stripchart /computer:time.windows.com /period:1 /samples:2 /dataonly' 6)
        $status='Unknown';$start='Unknown';$zone='Unknown';$context='Unknown';$record=$null
        try {$svc=Get-Service -Name W32Time -ErrorAction Stop;$status=[string]$svc.Status;$start=[string]$svc.StartType} catch {}
        try {$zone=(Get-TimeZone -ErrorAction Stop).Id} catch {}
        try {$context=Get-OobeLabel} catch {}
        # A bookmark taken after measurement can establish a safe boundary after recovery.
        try {$record=Get-Bookmark 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'} catch {}
        [pscustomobject]@{Quality=$measure.Quality;OffsetSeconds=$measure.OffsetSeconds;Reference=$measure;Utc=[datetime]::UtcNow.ToString('o');Local=(Get-Date).ToString('o');Zone=$zone;TimeService=$status;ServiceStart=$start;Context=$context;WarningThroughRecord=$beforeRecord;ApRecord=$record}
    }
    function Invoke-ItadConfiguredTimeSync {
        $status='Unavailable';$started=$false;$before='Unknown';$start='Unknown';$reply=$null
        try {
            $svc=Get-Service -Name W32Time -ErrorAction Stop
            $before=[string]$svc.Status;$start=[string]$svc.StartType
            if ($start -eq 'Disabled') {$status='ServiceDisabled'}
            elseif ($before -ne 'Running') {
                Start-Service -Name W32Time -ErrorAction Stop
                $started=$true
            }
            if ($status -ne 'ServiceDisabled') {
                $reply=Invoke-ItadTimeCommand '/resync' 9
                $status=if ($reply.State -ne 'Completed') {$reply.State} elseif ($reply.ExitCode -eq 0) {'Requested'} else {'Failed'}
            }
        } catch {$status='ServiceOrSyncFailed'}
        [pscustomobject]@{State=$status;ServiceBefore=$before;StartType=$start;ServiceStarted=$started;ExitCode=$(if ($reply) {$reply.ExitCode} else {$null});Codes=$(if ($reply) {@(Get-ItadErrorCodes ($reply.Lines -join ' '))} else {@()})}
    }
    function Test-ItadClockSyncAllowed($Measurement,$DomainJoined,[bool]$SuspectClock) {
        # Workstations outside OOBE get a read-only measurement. Do not modify service
        # startup type, time zone, NTP peers, registry, or domain-managed time settings.
        return ($DomainJoined -is [bool] -and -not $DomainJoined -and $Measurement.Context -in 'OOBE (Windows setup API)','OOBE likely (fallback)' -and $Measurement.ServiceStart -ne 'Disabled' -and ($Measurement.Quality -eq 'Skew' -or ($SuspectClock -and $Measurement.Quality -eq 'Unverified')))
    }
    function Read-ItadClockSnapshot([switch]$Diagnostic) {
        try {
            Invoke-ItadReadStage 'Clock verification' 11 @('Invoke-ItadTimeCommand','Get-ItadNtpAssessment','Get-ItadClockMeasurement','Get-OobeLabel','Get-Bookmark') {Get-ItadClockMeasurement} $null -Diagnostic:$Diagnostic
        } catch {
            [pscustomobject]@{Quality=$(if ($_.Exception.Message -match 'Aborted') {'Skipped'} else {'Unverified'});OffsetSeconds=$null;Reference=$null;Utc=[datetime]::UtcNow.ToString('o');Context='Unknown';TimeService='Unknown';ServiceStart='Unknown';ApRecord=$null}
        }
    }
    function Update-ItadClockBoundary($Session,$Measurement,[bool]$Invalidated) {
        if ($Invalidated -or $Measurement.Quality -eq 'Skew') {
            $Session.ClockNeedsBoundary=$true
            $Session.ClockBarrierRecord=$null
        }
        if ($Session.ClockNeedsBoundary -and $Measurement.Quality -eq 'Verified' -and $null -ne $Measurement.ApRecord) {
            $Session.ClockBarrierRecord=[long]$Measurement.ApRecord
            $Session.ClockNeedsBoundary=$false
        }
    }
    function Invoke-ItadBenchClock($DomainJoined,[bool]$SuspectClock,[switch]$Diagnostic,[switch]$NoSync) {
        $before=Read-ItadClockSnapshot -Diagnostic:$Diagnostic
        $after=$before;$sync=$null
        Update-ItadClockBoundary $qaSession $before $false
        if (-not $NoSync -and (Test-ItadClockSyncAllowed $before $DomainJoined $SuspectClock)) {
            # The previous clock/evidence relationship is suspect even if the service ultimately fails.
            Update-ItadClockBoundary $qaSession $before $true
            try {
                $sync=Invoke-ItadReadStage 'Windows Time synchronization' 20 @('Invoke-ItadTimeCommand','Invoke-ItadConfiguredTimeSync','Get-ItadErrorCodes') {Invoke-ItadConfiguredTimeSync} $null -Diagnostic:$Diagnostic
            } catch {$sync=[pscustomobject]@{State=$(if ($_.Exception.Message -match 'Aborted') {'Aborted'} else {'Unavailable'})}}
            Add-ItadTrace ClockSync $sync
            if ($sync.State -ne 'Aborted') {
                $after=Read-ItadClockSnapshot -Diagnostic:$Diagnostic
                Update-ItadClockBoundary $qaSession $after $false
            }
        }
        $qaSession.Clock=[pscustomobject]@{Before=$before;After=$after;Sync=$sync;BarrierPending=[bool]$qaSession.ClockNeedsBoundary;BarrierRecord=$qaSession.ClockBarrierRecord}
        Add-ItadTrace ClockVerification $qaSession.Clock
        return $qaSession.Clock
    }
    function Get-ItadClockRow($Clock) {
        if (-not $Clock) {return Result INFO 'Not measured.'}
        $m=$Clock.After
        if ($m.Quality -eq 'Verified') {
            $detail="UTC verified | offset $($m.OffsetSeconds) s"
            if ($Clock.Sync) {$detail+=" | sync $($Clock.Sync.State)"}
            if ($null -ne $Clock.BarrierRecord) {$detail+=" | new AP evidence after #$($Clock.BarrierRecord) required"}
            if ($Clock.BarrierPending) {return Result RECHECK "$detail | AP time boundary unavailable"}
            return Result OK $detail
        }
        if ($m.Quality -in 'Skew','Unstable' -or $Clock.BarrierPending) {
            $detail="UTC $($m.Quality) | offset $($m.OffsetSeconds) s"
            if ($Clock.Sync) {$detail+=" | sync $($Clock.Sync.State)"}
            elseif ($m.ServiceStart -eq 'Disabled') {$detail+=' | W32Time disabled; manual review'}
            elseif ($m.Context -notin 'OOBE (Windows setup API)','OOBE likely (fallback)') {$detail+=' | outside confirmed OOBE; read-only'}
            $detail+=' | check BIOS/time network.'
            return Result RECHECK $detail
        }
        return Result NOTE "UTC $($m.Quality) | NTP reference unavailable or skipped; no independent time verification."
    }
    function Add-ItadClockContext($Ap,$Clock,$Boot) {
        if (-not $Clock -or -not $Ap) {return $Ap}
        $m=$Clock.After
        # Positive/contradictory deployment evidence is always preserved.
        if ($Ap.State -in 'HOLD','REVIEW') {return $Ap}
        $clockRecord=$Ap.Evidence.ClockRecord
        $through=if ($m.PSObject.Properties['WarningThroughRecord']) {$m.WarningThroughRecord} else {$m.ApRecord}
        $lateWarning=$clockRecord -and ($null -eq $through -or $clockRecord -gt $through)
        $timeIssue=$lateWarning -or $clockRecord -or $Ap.Evidence.DdsScope -eq 'Time unverified' -or $Ap.Detail -match 'clock (warning|discrepancy)|time unverified|unverified-time'
        $reason=''
        if ($m.Quality -in 'Skew','Unstable' -or $Clock.BarrierPending) {$reason='Clock correction/verification unresolved.'}
        elseif ($m.Quality -ne 'Verified' -and ($timeIssue -or $null -ne $Clock.BarrierRecord)) {$reason='Clock warning or recovery not independently verified.'}
        elseif ($lateWarning) {$reason='New clock warning after last verification; recheck time.'}
        elseif ($null -ne $Clock.BarrierRecord) {
            $proof=@()
            if ($Ap.State -eq 'OK') {$proof=@($Ap.Evidence.ServiceOutcomeRecord)}
            elseif ($Ap.State -eq 'EXPECTED') {$proof=@($Ap.Evidence.DdsRecords.Empty,$Ap.Evidence.DdsRecords.Retrieved,$Ap.Evidence.DdsRecords.NotProvisioned,$Ap.Evidence.DdsRecords.Complete)}
            if ((Test-AutopilotPass $Ap) -and (-not $proof.Count -or @($proof | Where-Object {$null -eq $_ -or [long]$_ -le [long]$Clock.BarrierRecord}).Count)) {$reason="Clock recovered; fresh AP decision after #$($Clock.BarrierRecord) required."}
        }
        if ($reason -and (Test-AutopilotPass $Ap)) {$Ap.State='RECHECK'}
        if ($reason) {$Ap.Detail="$reason $($Ap.Detail)"}
        if ($timeIssue -or $reason -or $null -ne $Clock.BarrierRecord) {
            if ($m.Quality -eq 'Verified' -and -not $lateWarning) {
                $Ap.Detail=$Ap.Detail -replace 'current clock not independently verified\.',"current UTC verified (offset $($m.OffsetSeconds) s)."
                if ($Ap.Detail -notmatch 'UTC verified') {$Ap.Detail+=" UTC verified (offset $($m.OffsetSeconds) s)."}
                if ($Ap.State -eq 'RECHECK' -and $Boot -and $Boot -gt (Get-Date)) {$Ap.Detail+=' Boot timestamp is ahead of current clock; restart connected if no new lookup appears.'}
                elseif ($Ap.State -eq 'RECHECK' -and $null -ne $Clock.BarrierRecord) {$Ap.Detail+=' Restart connected if no new lookup appears.'}
            }
            elseif ($m.Quality -ne 'Verified') {$Ap.Detail+=" UTC $($m.Quality)."}
        }
        return $Ap
    }
    function Test-ItadClockFollowup($Clock,$Ap,$Boot) {
        if (-not $Clock -or $Clock.After.Quality -eq 'Skipped' -or $Clock.Sync) {return $false}
        $m=$Clock.After
        $warn=$Ap.Evidence.ClockRecord
        $through=if ($m.PSObject.Properties['WarningThroughRecord']) {$m.WarningThroughRecord} else {$m.ApRecord}
        if ($warn -and ($null -eq $through -or $warn -gt $through)) {return $true}
        return ($m.Quality -eq 'Unverified' -and ($Ap.Evidence.DdsScope -eq 'Time unverified' -or $Ap.Detail -match 'clock (warning|discrepancy)' -or ($Boot -and $Boot -gt (Get-Date))))
    }
    function Show-AutopilotConnectivity($Scope='AP') {
        # Generic endpoint diagnostics. No device identifiers, authentication or certificate validation bypass.
        Write-Host "Local UTC: $([datetime]::UtcNow.ToString('o'))"
        Add-ItadTrace Connectivity @{LocalUtc=[datetime]::UtcNow.ToString('o');Scope=$Scope}
        $worker=$null
        try {
            $worker=Start-Job -ArgumentList $Scope -ScriptBlock {
                param($Scope)
                $hosts=if ($Scope -eq 'Activation') {'activation.sls.microsoft.com','activation-v2.sls.microsoft.com','validation.sls.microsoft.com','licensing.mp.microsoft.com'} else {'ztd.dds.microsoft.com','login.live.com','login.microsoftonline.com'}
                foreach ($hostName in $hosts) {
                    $dns='Unknown';$tcpState='Not tested';$tlsState='Not tested';$tcp=$null;$tls=$null
                    try {
                        $lookup=[System.Net.Dns]::GetHostAddressesAsync($hostName)
                        if ($lookup.Wait(2500) -and $lookup.Result.Count) {$dns='OK'} else {$dns='Timeout'}
                    } catch {$dns='Failed'}
                    if ($dns -eq 'OK') {
                        try {
                            $tcp=[System.Net.Sockets.TcpClient]::new()
                            $task=$tcp.ConnectAsync($hostName,443)
                            if ($task.Wait(2500) -and $tcp.Connected) {
                                $tcpState='OK'
                                try {
                                    $tls=[System.Net.Security.SslStream]::new($tcp.GetStream(),$false)
                                    $handshake=$tls.AuthenticateAsClientAsync($hostName)
                                    if ($handshake.Wait(2500) -and $tls.IsAuthenticated) {$tlsState='OK'} else {$tlsState='Timeout'}
                                } catch {$tlsState='Failed'}
                            } else {$tcpState='Timeout'}
                        } catch {$tcpState='Failed'}
                        finally {if ($tls) {$tls.Dispose()};if ($tcp) {$tcp.Dispose()}}
                    }
                    [pscustomobject]@{Kind='Endpoint';Endpoint=$hostName;DNS=$dns;TCP443=$tcpState;TLS=$tlsState}
                }
                # Do not record internal proxy addresses or bypass lists in QA exports.
                try {
                    $proxy=[string](netsh.exe winhttp show proxy 2>&1 | Out-String)
                    $p=if ($proxy -match 'Direct access \(no proxy server\)') {'Direct'} elseif ($proxy -match 'Proxy Server') {'Configured'} else {'Unverified'}
                    [pscustomobject]@{Kind='Proxy';WinHttp=$p}
                } catch {[pscustomobject]@{Kind='Proxy';WinHttp='Unavailable'}}
                $svc=Get-Service -Name W32Time -ErrorAction SilentlyContinue
                [pscustomobject]@{Kind='TimeService';Status=[string]$svc.Status}
                if ($svc.Status -eq 'Running') {w32tm.exe /query /status 2>&1 | ForEach-Object {[string]$_}}
                # Read-only NTP measurement. Does not set the clock or depend on W32Time running.
                $samples=@(w32tm.exe /stripchart /computer:time.windows.com /samples:1 /dataonly 2>&1 | ForEach-Object {[string]$_})
                $offset=@($samples | ForEach-Object {if ($_ -match '([+-]\d+(?:[.,]\d+)?)s\s*$') {$Matches[1]}} | Select-Object -Last 1)
                [pscustomobject]@{Kind='Ntp';Host='time.windows.com';OffsetSeconds=$(if ($offset.Count) {$offset[0]} else {$null});Status=$(if ($offset.Count) {'Measured'} else {'Unverified'})}
            }
            $wait=Wait-ItadJob $worker $(if ($Scope -eq 'Activation') {42} else {32}) 'Network / time'
            $completed=$wait -eq 'Completed'
            foreach ($item in @(Receive-Job $worker -ErrorAction SilentlyContinue)) {
                switch ($item.Kind) {
                    Endpoint {Write-Host "$($item.Endpoint) DNS=$($item.DNS) TCP=$($item.TCP443) TLS=$($item.TLS)";Add-ItadTrace Connectivity @{Endpoint=$item.Endpoint;DNS=$item.DNS;TCP443=$item.TCP443;TLS=$item.TLS}}
                    Proxy {Write-Host "WinHTTP proxy: $($item.WinHttp)";Add-ItadTrace Connectivity @{WinHttp=$item.WinHttp}}
                    TimeService {Write-Host "Windows Time service: $($item.Status)";Add-ItadTrace Connectivity @{TimeService=$item.Status}}
                    Ntp {
                        Write-Host "NTP $($item.Status) offset $($item.OffsetSeconds) s"
                        $offset=0.0
                        $skew=$item.Status -eq 'Measured' -and [double]::TryParse(([string]$item.OffsetSeconds).Replace(',','.'),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$offset) -and [math]::Abs($offset) -ge 120
                        if ($skew) {Show-ItadText 'Clock differs from reference by at least 2 minutes. Check BIOS clock, UTC and time synchronization, then retry. This is a QA heuristic.' Yellow}
                        Add-ItadTrace Connectivity @{Ntp=$item.Status;Host=$item.Host;OffsetSeconds=$item.OffsetSeconds;SkewAdvisory=[bool]$skew}
                    }
                    default {Write-Host $item}
                }
            }
            if (-not $completed) {Write-Host "Diagnostic ${wait}. Unreported checks remain unverified." -ForegroundColor Yellow;Add-ItadTrace Connectivity @{Status=$wait}}
        } catch {Write-Host 'Connectivity diagnostic unavailable.' -ForegroundColor Yellow;Add-ItadTrace Connectivity @{Status='Unavailable'}}
        finally {if ($worker) {Remove-Job $worker -Force -ErrorAction SilentlyContinue}}
        Write-Host 'Direct endpoint tests do not prove service-context connectivity or a device-specific cloud response.'
    }
    function Add-ItadTrace($Kind,$Data) {
        if ($null -eq $qaSession) {return}
        try {
            $row=[ordered]@{Sequence=$qaSession.Rows.Count+1;Session=$qaSession.Id;Utc=[datetime]::UtcNow.ToString('o');ElapsedMs=$qaSession.Timer.ElapsedMilliseconds;Kind=$Kind;Data=$Data}
            [void]$qaSession.Rows.Add(($row | ConvertTo-Json -Compress -Depth 9 -ErrorAction Stop))
        } catch {$qaSession.Errors++}
    }
    function Get-ItadFlags($Text) {
        $pattern='(?i)\b(?:ProfileState_[A-Za-z_]+|PreassociationNotFound|ZtdDeviceIsNotRegistered|ZtdDeviceHasNoAssignedProfile|ZtdDeviceHasNoDefaultProfile|CommercialOOBE_Autopilot_Profile_(?:Un)?Available|DdsZtdPolicyManager|TagPolicyManager|DownloadProfile_Start|0x[0-9a-f]{8}|empty profile|not provisioned|download failed|profile download is now complete|retrieve settings succeeded|no profile|clock warning|profile present|forced enrollment|tenant metadata|no current profile decision recorded|profile download failed|earlier records|download is not required|cleared the local profile|not a new negative cloud result|unconfirmed|acquisition recorded|profile available|lookup pending|older or unverified-time|local deployment profile|existing profile|organization profile|no assigned profile|not provisioned|incomplete|cache|older|unverified|timed out|not activated|activation succeeded|BLE|classic|nearby|disconnected|restart|unavailable|S_FALSE)\b'
        [regex]::Matches([string]$Text,$pattern) | ForEach-Object {$_.Value} | Sort-Object -Unique
    }
    function Get-ItadObservation($Item) {
        [ordered]@{State=$Item.State;Evidence=$Item.Evidence;Signals=@(Get-ItadFlags $Item.Detail)}
    }
    function Get-ItadState {
        $keys=foreach ($path in @('HKLM:\SOFTWARE\Microsoft\Provisioning\Diagnostics\Autopilot','HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotPolicyCache','HKLM:\SOFTWARE\Microsoft\Enrollments','HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo','HKLM:\SYSTEM\Setup','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE')) {
            $reg=[ordered]@{Path=$path;Status='Unknown';Values=[ordered]@{}}
            try {
                $key=Get-Item -LiteralPath $path -ErrorAction Stop
                $reg.Status='Present'
                $reg.ChildCount=$key.SubKeyCount
                foreach ($n in $key.GetValueNames()) {
                    if ($n -in 'OOBEInProgress','SystemSetupInProgress','SetupPhase','SetupType','OOBEInProgressFlag','SkipMachineOOBE','SkipUserOOBE','OOBECompleted','HideEULAPage','CloudAssignedForcedEnrollment','CloudAssignedOobeConfig','CloudAssignedDomainJoinMethod','CloudAssignedDeviceName','CloudAssignedTenantId','CloudAssignedTenantDomain','TenantMatched','IsAutopilotDisabled','CloudAssignedMdmId','ProfileAvailable','DeploymentProfileName','isForcedEnrollmentEnabled','ImageState') {
                        $v=$key.GetValue($n,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                        if ($n -eq 'ImageState' -and $v -cmatch '^IMAGE_STATE_[A-Z_]+$') {$reg.Values[$n]=[string]$v}
                        elseif ($n -notmatch 'TenantId|Domain$|DeviceName|ProfileName|MdmId' -and $v -is [int]) {$reg.Values[$n]=$v}
                        else {$reg.Values[$n]=if ([string]::IsNullOrWhiteSpace([string]$v)) {'empty'} else {'present-redacted'}}
                    }
                }
            } catch [System.Management.Automation.ItemNotFoundException] {$reg.Status='Missing'}
            catch {$reg.Status='ReadError'}
            $reg
        }
        $cache=foreach ($relative in 'ServiceState\wmansvc\AutopilotDDSZTDFile.json','ServiceState\Autopilot\AutopilotDDSZTDFile.json','Provisioning\Autopilot\AutopilotConfigurationFile.json') {
            $entry=[ordered]@{Path=$relative;Status='Unknown'}
            try {
                $f=Get-Item -LiteralPath "$env:SystemRoot\$relative" -ErrorAction Stop
                $entry.ModifiedUtc=$f.LastWriteTimeUtc.ToString('o')
                $entry.Bytes=$f.Length
                if ($f.Length -gt 262144) {$entry.Status='SizeLimit'}
                else {
                    $obj=Get-Content -LiteralPath $f.FullName -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                    $entry.Status='Parsed'
                    $entry.NonemptyFields=@(foreach ($n in 'CloudAssignedTenantId','CloudAssignedTenantDomain','DeploymentProfileName','ZtdRegistrationId','CloudAssignedForcedEnrollment','CloudAssignedOobeConfig') {
                        if (-not [string]::IsNullOrWhiteSpace([string]$obj.$n)) {$n}
                    })
                    $entry.TenantConflict=[bool](Test-DdsTenantConflict $obj)
                }
            } catch [System.Management.Automation.ItemNotFoundException] {$entry.Status='Missing'}
            catch {$entry.Status='ReadError'}
            $entry
        }
        [ordered]@{Registry=@($keys);Profiles=@($cache);UtcOffsetMinutes=[datetimeoffset]::Now.Offset.TotalMinutes}
    }
    function Get-ItadOobeRouteSignal($Event) {
        $values=@($Event.Properties | ForEach-Object {[string]$_.Value})
        $kind=$null
        if ($Event.Id -eq 62404 -and $values -contains 'AutoPilotPrefetch') {$kind='Prefetch'}
        elseif ($Event.Id -eq 62403 -and $values -contains 'AppResuming' -and $values -contains 'OobeWirelessAfterZDPReboot') {$kind='ZdpResume'}
        if ($kind) {return [pscustomobject]@{Kind=$kind;Record=$Event.RecordId}}
    }
    function Get-ItadShellHints([string]$Text) {
        if ($Text -match 'AutoPilotPrefetch') {'prefetch'}
        if ($Text -match 'AppResuming' -and $Text -match 'OobeWirelessAfterZDPReboot') {'ZDP-resume'}
        if ($Text -match 'CommercialOOBE_AutopilotPreFetch_PolicyCache_(Started|Cleared|Returned|Success)') {"prefetch-$($Matches[1])"}
        if ($Text -match 'populateAutoPilotPolicy') {'populate'}
        if ($Text -match '0x800705B4') {'0x800705B4'}
        if ($Text -match 'CommercialOOBE_Autopilot_Profile_Available') {'profile+'}
        if ($Text -match 'CommercialOOBE_Autopilot_Profile_Unavailable|No Autopilot profile available') {'profile-'}
        if ($Text -match '"isMsaAllowed"\s*:\s*(true|false)') {"MSA=$($Matches[1])"}
        if ($Text -match '"isCloudAssignedTenantDomainPolicyConfigured"\s*:\s*(true|false)') {"domainPolicy=$($Matches[1])"}
    }
    function Convert-ItadMask($Value) {
        if ($null -eq $Value -or $Value -is [bool] -or [string]$Value -notmatch '^(?:-?[0-9]{1,10}|0x[0-9a-f]{1,8})$') {return 'absent/invalid'}
        [long]$n=$Value
        if ($n -lt -2147483648 -or $n -gt 4294967295) {return 'out-of-range'}
        $n=$n -band 4294967295L
        $bits=@(foreach ($i in 0..31) {if ($n -band (1L -shl $i)) {$i}})
        $names=@('CortanaSkip','StdUser','ExpressSkip','OEMskip','EULAskip')
        $set=@(foreach ($i in $bits) {if ($i -lt 5) {$names[$i]}})
        [ordered]@{Hex=('{0:X8}' -f $n);Binary=[Convert]::ToString($n,2).PadLeft(32,'0');Bits=$bits;Flags=$set;Unknown=('{0:X8}' -f ($n -band 4294967264L))}
    }
    function Get-ItadPolicyExtras {
        $out=[ordered]@{}
        foreach ($leaf in 'Diagnostics\Autopilot','AutopilotPolicyCache') {
            $root="HKLM:\SOFTWARE\Microsoft\Provisioning\$leaf"
            $prefix=if ($leaf -eq 'Diagnostics\Autopilot') {'D'} else {'P'}
            try {
                $key=Get-Item -LiteralPath $root -ErrorAction Stop
                foreach ($name in ($key.GetValueNames() | Sort-Object)) {
                    if ($name -notmatch '^[A-Za-z][A-Za-z0-9_]{0,70}$' -or $name -match 'Secret|Password|Token|ProductKey|Email|UPN|Serial|UserName|TenantId|Domain$|DeviceName|ProfileName|MdmId') {continue}
                    if ($key.GetValueKind($name) -ne 'DWord') {continue}
                    $v=$key.GetValue($name)
                    if ($v -is [int]) {$out["$prefix.$name"]='{0:X8}' -f $v}
                }
            } catch {$out["$prefix.Read"]='missing/unreadable'}
        }
        return $out
    }
    function Format-ItadTime($Value,$Pattern='MMdd/HH:mm:ss') {
        if ($null -eq $Value -or -not $Value) {return '-'}
        try {return ([datetimeoffset]$Value).UtcDateTime.ToString($Pattern,[Globalization.CultureInfo]::InvariantCulture)} catch {return '?'}
    }
    function Get-ItadField($Bag,$Field) {
        if ($null -eq $Bag) {return '-'}
        if ($Bag -is [Collections.IDictionary]) {$x=$Bag[$Field]} else {$x=$Bag.$Field}
        if ($null -eq $x) {return '-'}
        if ($x -eq 'present-redacted') {return '+'}
        if ($x -eq 'empty') {return 'e'}
        return [string]$x
    }
    function New-ItadPhoto($State,$History,$Meta,$Extra,$Context,$Service,$Width=100) {
        $all=@($History | Where-Object {$_.Source -eq 'Autopilot'} | Sort-Object Record)
        $diag=$State.Registry[0].Values
        $pol=$State.Registry[1].Values
        $setup=$State.Registry[4].Values
        $mg=$Meta.LocalManagement
        $ev=$Meta.AutopilotEvidence
        $mask=Convert-ItadMask $diag.CloudAssignedOobeConfig
        $lines=[Collections.Generic.List[string]]::new()
        $lines.Add("AP86 $($Meta.Serial) b$($Meta.Build) QA=$($Meta.Checks.Autopilot) | $Context")
        $lines.Add("UTC $(Format-ItadTime $Meta.CaptureUtc) boot $(Format-ItadTime $Meta.LastBootUtc) tz=$($State.UtcOffsetMinutes)m W32=$Service")
        if ($Meta.Clock) {
            $c=$Meta.Clock
            $lines.Add("CLK $($c.Before.Quality)>$($c.After.Quality) off=$($c.Before.OffsetSeconds)>$($c.After.OffsetSeconds)s sync=$($c.Sync.State) boundary=$($c.BarrierRecord) pending=$($c.BarrierPending)")
        }
        $lines.Add("SET OOBE=$(Get-ItadField $setup OOBEInProgress) setup=$(Get-ItadField $setup SystemSetupInProgress) phase=$(Get-ItadField $setup SetupPhase) $(Get-ItadField $State.Registry[5].Values ImageState)")
        $lines.Add("MG $($Meta.Checks.Management) AD=$(Get-ItadField $mg ADJoined) AAD=$(Get-ItadField $mg Entra) MDM=$(Get-ItadField $mg MDM) EnrollKeys=$(Get-ItadField $State.Registry[2] ChildCount) Join=$(Get-ItadField $State.Registry[3] ChildCount)")
        $lines.Add("D $($State.Registry[0].Status) TenantID=$(Get-ItadField $diag CloudAssignedTenantId) Domain=$(Get-ItadField $diag CloudAssignedTenantDomain) Name=$(Get-ItadField $diag DeploymentProfileName) Match=$(Get-ItadField $diag TenantMatched) MDM=$(Get-ItadField $diag CloudAssignedMdmId)")
        $forced=Get-ItadField $diag CloudAssignedForcedEnrollment
        if ($forced -match '^-?[0-9]+$') {
            $forcedHex=Convert-ItadMask $forced
            $forced=if ($forced -in '1','0') {$forced} else {"0x$($forcedHex.Hex)!"}
        }
        $lines.Add("D Forced=$forced Disabled=$(Get-ItadField $diag IsAutopilotDisabled) JoinMethod=$(Get-ItadField $diag CloudAssignedDomainJoinMethod) | P $($State.Registry[1].Status) Available=$(Get-ItadField $pol ProfileAvailable)")
        if ($null -eq $diag.CloudAssignedOobeConfig) {$mask='absent'}
        if ($mask -is [string]) {$lines.Add("OOBE mask $mask | - absent   e empty   + present/redacted")}
        else {
            $lines.Add("OOBE 0x$($mask.Hex) $($mask.Binary) unknown=0x$($mask.Unknown)")
            $lines.Add("bits $($mask.Bits -join ',') | $($mask.Flags -join ',')")
        }
        foreach ($i in 0..2) {
            $f=$State.Profiles[$i]
            $src=@('DDS','ALT','OFFLINE')[$i]
            if ($i -gt 0 -and $f.Status -eq 'Missing') {continue}
            $lines.Add("$src $($f.Status) $($f.Bytes)B $(Format-ItadTime $f.ModifiedUtc) fields=$(@($f.NonemptyFields | Where-Object {$_}).Count) conflict=$(Get-ItadField $f TenantConflict)")
        }
        if ($tpmCheck -or $firmware) {
            $lines.Add("TPM $($tpmCheck.State) ready=$($tpmCheck.Evidence.TpmReady) spec=$($tpmCheck.Evidence.SpecVersion) | FW $($firmware.State) APersist=$($firmware.Absolute.Activation) AMT=$($firmware.AMT.State)")
        }
        $lines.Add("QA last=$(Get-ItadField $ev LastEvent)#$(Get-ItadField $ev LastRecord) empty#$(Get-ItadField $ev EmptyDdsRecord) fail#$(Get-ItadField $ev FailureRecord) clock#$(Get-ItadField $ev ClockRecord) launch#$(Get-ItadField $Meta ApBookmark)")
        if ($ev.DdsRecords) {
            $d=$ev.DdsRecords
            $lines.Add("DDS ordered=$($d.Ordered) E#$($d.Empty) S#$($d.Saved) R#$($d.Retrieved) N#$($d.NotProvisioned) C#$($d.Complete)")
        }
        if ($ev.LocalPolicy) {
            $lp=$ev.LocalPolicy
            $lines.Add("LOCAL P=$($ev.PolicyCacheAvailability) Forced=$($lp.ForcedEnrollment) Tenant=$($lp.TenantPresent) residual Name=$($lp.ProfileNamePresent) MDM=$($lp.MdmIdPresent) auxF=$($lp.AuxiliaryForcedFlag)")
        }
        if ($ev.LookupHistory) {
            $h=$ev.LookupHistory;$p=$h.LatestCompleted
            $lines.Add("HIST $($ev.Reason) pos#$($h.LatestPositive.Record) 703#$($h.LastDdsProfileRecord) E#$($p.Empty) R#$($p.Retrieved) N#$($p.NotProvisioned) C#$($p.Complete) fail#$($h.LatestFailure.Record)")
            $lines.Add("DDS hist n=$($h.CompletedCount) afterPos=$($h.CompletedAfterPositive) clears=$($h.DistinctClearsAfterPositive) | $($p.Scope)")
        }
        if ($ev.OobeRoute) {$lines.Add("Shell path $($ev.OobeRoute.Kind) #$($ev.OobeRoute.Record) (observed)")}
        $jumps=@()
        for ($i=1;$i -lt $all.Count;$i++) {
            $delta=([datetimeoffset]$all[$i].Utc - [datetimeoffset]$all[$i-1].Utc).TotalSeconds
            if ($delta -lt -1) {$jumps+="#$($all[$i-1].Record)>#$($all[$i].Record) $([math]::Round($delta))s"}
        }
        $clock=$all | Where-Object Event -eq 753 | Select-Object -Last 1
        if ($clock) {
            $pair=@($clock.Times | Select-Object -First 2 | ForEach-Object {Format-ItadTime $_ 'HH:mm:ss'})
            $lines.Add("753 #$($clock.Record) times=$($pair -join '/') last UTC reversal $($jumps | Select-Object -Last 1)")
        } elseif ($jumps.Count) {$lines.Add("Last UTC reversal $($jumps[-1])")}
        $other=@(foreach ($key in $Extra.Keys) {
            if ($key -notmatch '^(D\.(CloudAssignedForcedEnrollment|CloudAssignedDomainJoinMethod|IsAutoPilotDisabled|TenantMatched|CloudAssignedOobeConfig)|P\.ProfileAvailable)$') {"$key=$($Extra[$key])"}
        })
        if ($other.Count) {$lines.Add("DWORD $($other -join ' ')")}
        $hints=@(foreach ($sh in ($History | Where-Object Source -eq 'Shell' | Sort-Object Record)) {
            $tokens=@($sh.ShellHints | Where-Object {$_})
            if (-not $tokens.Count) {$tokens=@(Get-ItadShellHints ($sh.Signals -join ' '))}
            if ($tokens.Count) {"#$($sh.Record) $(Format-ItadTime $sh.Utc 'HH:mm:ss') $($tokens -join ',')"}
        })
        if ($hints.Count) {$lines.Add("Shell "+(($hints | Select-Object -Last 2) -join ' '))}
        else {$lines.Add("Shell $($Meta.Events.Shell.Status) no selected hints | Entra=$(Get-ItadField $mg EntraSource)")}
        $tail=@($all | Select-Object -Last 12)
        if ($tail.Count) {$lines.Add("IDs #$($tail[0].Record)-#$($tail[-1].Record) "+(($tail | ForEach-Object {$_.Event}) -join ','))}
        $coverage=$Meta.Events.Autopilot
        $lines.Add("LOG $($coverage.Status) n=$($all.Count) skipped=$($coverage.Skipped) | + after launch  B boot window  ? other")
        $names=@{314='download failed';705='cache cleared';753='clock skew';162='no download';170='complete';171='TPM attestation failed';172='profile availability failed';161='retrieve OK';163='existing profile';160='acquisition';111='org settings';809='assignment error';908='ID mismatch'}
        $groups=@{}
        $events=@(foreach ($item in $all) {
            $id=[int]$item.Event
            $mark='?'
            $ts=[datetimeoffset]$item.Utc
            if ($item.AfterLaunchBookmark) {$mark='+'}
            elseif ($Meta.LastBootUtc -and $ts -ge [datetimeoffset]$Meta.LastBootUtc -and $ts -le [datetimeoffset]$Meta.CaptureUtc) {$mark='B'}
            $group='-'
            if ($item.Activity -and $item.Activity -ne [guid]::Empty.ToString()) {
                if (-not $groups.ContainsKey($item.Activity)) {$groups[$item.Activity]=$groups.Count+1}
                $group=$groups[$item.Activity]
            }
            $hint=(@($item.Signals) -join ' ') -replace 'ProfileState_','' -replace 'DdsZtdPolicyManager','DDS'
            if ($names.ContainsKey($id)) {$hint=$names[$id]+' '+(@($item.Signals | Where-Object {$_ -match '^0x'}) -join ' ')}
            if ($id -eq 703 -and $item.Signals -contains 'DdsZtdPolicyManager') {$hint='DDS nonempty profile'}
            if ($id -eq 704 -and $item.Signals -contains 'TagPolicyManager') {$hint='TAG empty (not DDS)'}
            if ($id -eq 705 -and $item.Signals -contains 'DdsZtdPolicyManager') {$hint='DDS cache cleared'}
            elseif ($id -eq 705 -and $item.Signals -contains 'TagPolicyManager') {$hint='TAG cache cleared'}
            if ($item.Transition) {$hint="to $($item.Transition)"}
            if ($item.PolicyName) {$hint="$($item.PolicyName) $($item.PolicyValue)"}
            if ($item.MessageUnavailable) {$hint+=' [message unavailable]'}
            '{0} {1,5} {2} {3,4} a{4,-2} {5}' -f $mark,$item.Record,(Format-ItadTime $item.Utc),$id,$group,$hint.Trim()
        })
        $keyEvents=@(for ($i=0;$i -lt $all.Count;$i++) {if ($all[$i].Event -in 111,153,160,161,162,163,170,171,172,314,703,704,705,753,807,809,815,826,908) {$events[$i]}})
        if (-not $keyEvents.Count) {$keyEvents=$events}
        $headCount=$lines.Count
        $lines.AddRange([string[]]@($keyEvents | Select-Object -Last 7))
        [ordered]@{Overview=$lines.ToArray();HeadCount=$headCount;History=$events;PolicyDwords=$Extra;OobeMask=$mask;Context=$Context;Shell=$hints;TimeService=$Service;ClockReversals=$jumps}
    }
    function Get-ItadTimeState {
        try {return (Get-Service -Name W32Time -ErrorAction Stop).Status.ToString()} catch {return 'Unknown'}
    }
    function Show-ItadPhoto {
        $view='A'
        $offset=0
        while ($true) {
            if ($view -eq 'A') {
                $cov=[ordered]@{}
                $stateNow=Get-ItadState
                $recordsNow=@(Get-ItadEvents $cov -ApOnly | ForEach-Object {ConvertFrom-Json -InputObject $_})
                $metaNow=@{Serial=$bios.SerialNumber;Build=$os.BuildNumber;Checks=@{Autopilot=$ap.State;Management=$management.State};CaptureUtc=[datetime]::UtcNow;LastBootUtc=$os.LastBootUpTime;LocalManagement=$management.Evidence;AutopilotEvidence=$ap.Evidence;ApBookmark=$apBookmark;Events=$cov;Clock=$qaSession.Clock}
                $report=New-ItadPhoto $stateNow $recordsNow $metaNow (Get-ItadPolicyExtras) (Get-OobeLabel) (Get-ItadTimeState)
                $offset=0
            }
            $screenWidth=Get-ItadWidth
            if ($view -eq 'K') {
                Show-ItadSection 'POLICY / REGISTRY'
                foreach ($reg in $stateNow.Registry) {
                    Show-ItadText "$($reg.Path) [$($reg.Status)]" Cyan
                    foreach ($n in $reg.Values.Keys) {Show-ItadText "$n = $($reg.Values[$n])"}
                }
                foreach ($k in $report.PolicyDwords.Keys) {Show-ItadText "$k = $($report.PolicyDwords[$k])"}
                foreach ($f in $stateNow.Profiles) {Show-ItadText "$($f.Path) $($f.Status) $($f.NonemptyFields -join ',')"}
                Show-ItadText 'Bit labels per Microsoft Autopilot troubleshooting FAQ. Unknown bits are preserved.'
                Show-ItadText 'D=Diagnostics/Autopilot  P=AutopilotPolicyCache. Registry counts do not establish enrollment.' Yellow
            } elseif ($view -in 'E','P') {
                $last=$report.History.Count-$offset
                $start=[Math]::Max(0,$last-16)
                Show-ItadSection "AP RECORDS $start..$last / $($report.History.Count)"
                for ($i=$start;$i -lt $last;$i++) {Show-ItadText $report.History[$i]}
                foreach ($h in ($report.Shell | Select-Object -Last 6)) {Show-ItadText "Shell $h" Cyan}
                Show-ItadText '[P] Older  [E] Newest   a# groups activity IDs'
            } else {
                $limit=21
                try {if ($Host.UI.RawUI.WindowSize.Height -gt 10) {$limit=$Host.UI.RawUI.WindowSize.Height-2}} catch {}
                $display=@($report.Overview)
                if ($display.Count -gt $limit) {
                    $head=[Math]::Min($report.HeadCount,$limit-2)
                    $display=@($display | Select-Object -First $head)+@($display | Select-Object -Last ($limit-$head))
                }
                foreach ($line in $display) {
                    $color=if ($line -match '^AP86|^LOG ') {'Cyan'} elseif ($line -match 'download failed|clock skew|reversal|mismatch|conflict=True') {'Yellow'} else {'Gray'}
                    if ($line.Length -gt $screenWidth) {$line=$line.Substring(0,$screenWidth-3)+'...'}
                    Write-Host $line -ForegroundColor $color
                }
            }
            $view=Read-Host '[A] Refresh data  [K] Keys  [E] Events  [Enter] Back'
            if (-not $view) {return}
            if ($view -eq 'P' -and $offset+16 -lt $report.History.Count) {$offset+=16}
            if ($view -eq 'E') {$offset=0}
        }
    }
    function Get-ItadEvents($Coverage,[switch]$ApOnly) {
        $sources=[ordered]@{
            Autopilot=@{LogName='Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'}
            MDM=@{LogName='Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'}
            Registration=@{LogName='Microsoft-Windows-User Device Registration/Admin'}
            Shell=@{LogName='Microsoft-Windows-Shell-Core/Operational'}
            Clock=@{LogName='System';ProviderName='Microsoft-Windows-Kernel-General';Id=1,12,13}
            TimeService=@{LogName='System';ProviderName='Microsoft-Windows-Time-Service'}
            TPM=@{LogName='Microsoft-Windows-TPM-WMI/Operational'}
            TPMSystem=@{LogName='System';ProviderName='Microsoft-Windows-TPM-WMI'}
            Licensing=@{LogName='Application';ProviderName='Microsoft-Windows-Security-SPP'}
            ServiceControl=@{LogName='System';ProviderName='Service Control Manager';Id=7000,7001,7009,7011,7023,7024,7031,7034,7040}
            WMI=@{LogName='Microsoft-Windows-WMI-Activity/Operational';Id=5857,5858,5859,5860,5861}
            ServicingLog=@{LogName='Setup';ProviderName='Microsoft-Windows-Servicing'}
            Updates=@{LogName='Microsoft-Windows-WindowsUpdateClient/Operational'}
            PnP=@{LogName='Microsoft-Windows-Kernel-PnP/Configuration'}
            Wifi=@{LogName='Microsoft-Windows-WLAN-AutoConfig/Operational'}
        }
        foreach ($name in $sources.Keys) {
            if ($ApOnly -and $name -notin 'Autopilot','Shell') {continue}
            $limit=if ($name -eq 'Autopilot') {512} else {100}
            $c=[ordered]@{Log=$sources[$name].LogName;Limit=$limit;Status='ReadError';Saved=0;Skipped=0}
            $Coverage[$name]=$c
            try {
                $items=@(Get-WinEvent -FilterHashtable $sources[$name] -MaxEvents ($limit+1) -ErrorAction Stop)
                $c.Status=if ($items.Count -gt $limit) {'Capped'} else {'OK'}
                foreach ($ev in ($items | Select-Object -First $limit | Sort-Object RecordId)) {
                    try {
                        $e=[ordered]@{Source=$name;Record=$ev.RecordId;Event=$ev.Id;Level=$ev.Level;Utc=$ev.TimeCreated.ToUniversalTime().ToString('o');Activity=[string]$ev.ActivityId;Serial=$bios.SerialNumber}
                        if ($name -in 'Autopilot','Shell','MDM','Licensing','Registration','Clock','TPM','TPMSystem') {
                            try {$msg=[string]$ev.Message} catch {$msg='';$e.MessageUnavailable=$true}
                            if ($name -eq 'Shell') {$msg+=' '+(($ev.Properties | ForEach-Object {$_.Value}) -join ' ')}
                            $e.Signals=@(Get-ItadFlags $msg)
                            if ($name -eq 'Shell') {
                                $e.ShellHints=@(Get-ItadShellHints $msg)
                            }
                            if ($name -eq 'Autopilot') {
                                if ($ev.Id -eq 153 -and $msg -match '(?i)(?:to|->)\s+ProfileState_(Available|NotProvisioned|Unknown|Assigned|Provisioned)\b') {$e.Transition=$Matches[1]}
                                if ($ev.Id -in 100,101 -and $msg -match '\[((?:CloudAssigned|IsAutoPilot|TenantMatched|ProfileAvailable)[a-zA-Z0-9_]{0,55})\]') {
                                    $e.PolicyName=$Matches[1]
                                    if ($ev.Id -eq 101 -and $msg -match '(?i)value\s*=\s*\[(-?\d{1,10}|0x[0-9a-f]{1,8})\]') {$e.PolicyValue=$Matches[1]}
                                }
                            }
                            if ($name -eq 'Clock' -or ($name -eq 'Autopilot' -and $ev.Id -eq 753)) {
                                try {$xmlText=$ev.ToXml()} catch {$xmlText='';$e.XmlUnavailable=$true}
                                $e.Times=@([regex]::Matches(($msg+' '+$xmlText),'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z') | ForEach-Object {$_.Value} | Select-Object -Unique)
                            }
                        }
                        if ($name -in 'ServiceControl','WMI','ServicingLog') {
                            try {$msg=[string]$ev.Message} catch {$msg=''}
                            $e.Codes=@(Get-ItadErrorCodes $msg)
                            if ($name -eq 'ServiceControl') {
                                $e.RelevantServices=@([regex]::Matches($msg,'(?i)\b(?:Software Protection|Windows Management Service|Windows Management Instrumentation|Windows Event Log|Remote Procedure Call|Cryptographic Services|Windows Time|Windows Update|sppsvc|wmansvc|winmgmt|EventLog|RpcSs|CryptSvc|W32Time|wuauserv)\b') | ForEach-Object {$_.Value} | Sort-Object -Unique)
                            }
                        }
                        if ($name -eq 'Autopilot') {$e.AfterLaunchBookmark=if ($null -ne $apBookmark) {$ev.RecordId -gt $apBookmark} else {$null}}
                        $e | ConvertTo-Json -Depth 5 -Compress -ErrorAction Stop
                        $c.Saved++
                    } catch {$c.Skipped++}
                }
            } catch {if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {$c.Status='NoMatches'}}
        }
    }
    function Find-ItadUsb {
        $folders=@(foreach ($root in [IO.Directory]::GetLogicalDrives()) {
            if ($root -notmatch '^[A-Z]:\\$' -or $root.Substring(0,2) -eq $env:SystemDrive) {continue}
            $drive=[IO.DriveInfo]::new($root)
            if ([string]$drive.DriveType -notin 'Fixed','Removable' -or -not $drive.IsReady) {continue}
            $folder=$root+'ITAD-QA'
            if (-not [IO.Directory]::Exists($folder)) {continue}
            if (([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) -ne 0) {continue}
            $ns='root\Microsoft\Windows\Storage'
            $parts=@(Get-CimInstance -Namespace $ns -ClassName MSFT_Partition -OperationTimeoutSec 3 -ErrorAction Stop | Where-Object {[string]$_.DriveLetter -eq $root.Substring(0,1)})
            if ($parts.Count -ne 1 -or $null -eq $parts[0].DiskNumber) {continue}
            $disk=@(Get-CimInstance -Namespace $ns -ClassName MSFT_Disk -Filter ("Number = "+[int]$parts[0].DiskNumber) -OperationTimeoutSec 3 -ErrorAction Stop)
            if ($disk.Count -eq 1 -and $disk[0].BusType -eq 7 -and -not $disk[0].IsBoot -and -not $disk[0].IsSystem) {$folder}
        })
        if ($folders.Count -gt 1) {throw 'Multiple ITAD-QA USB drives. Leave just one connected.'}
        if ($folders.Count -eq 1) {return $folders[0]}
    }
    function Write-ItadArchive($Folder,$Base,$Files) {
        Add-Type -AssemblyName System.IO.Compression
        $dest=[IO.Path]::Combine($Folder,$Base+'.zip')
        $tmp=$dest+'.partial'
        $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {
            try {
                $zip=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Create,$true)
                try {
                    foreach ($n in $Files.Keys) {
                        $entry=$zip.CreateEntry($n).Open()
                        try {
                            $bytes=[Text.Encoding]::UTF8.GetBytes([string]$Files[$n])
                            $entry.Write($bytes,0,$bytes.Length)
                        } finally {$entry.Dispose()}
                    }
                } finally {$zip.Dispose()}
                $stream.Flush($true)
            } finally {$stream.Dispose()}
            [IO.File]::Move($tmp,$dest)
        } catch {
            try {[IO.File]::Delete($tmp)} catch {}
            throw
        }
        return $dest
    }
    function Get-ItadApHistorySummary($Rows) {
        $apRows=@($Rows | Where-Object {$_.Source -eq 'Autopilot'} | Sort-Object Record)
        $positives=@($apRows | Where-Object {$_.Event -in 111,163,809,908 -or ($_.Event -eq 153 -and $_.Transition -eq 'Available')})
        $tagEmpty=@($apRows | Where-Object {$_.Event -eq 704 -and $_.Signals -contains 'TagPolicyManager' -and $_.Signals -contains 'empty profile'})
        $ddsEmpty=@($apRows | Where-Object {$_.Event -eq 704 -and $_.Signals -contains 'DdsZtdPolicyManager' -and $_.Signals -contains 'empty profile'})
        $ddsProfile=@($apRows | Where-Object {$_.Event -eq 703 -and $_.Signals -contains 'DdsZtdPolicyManager'})
        $stamp={param($item) if ($item) {[ordered]@{Record=$item.Record;Event=$item.Event;Utc=$item.Utc;Transition=$item.Transition}}}
        $firstRetained=$null;$lastRetained=$null;$firstPositive=$null;$lastPositive=$null
        if ($apRows.Count) {
            $firstRetained=& $stamp ($apRows[0])
            $lastRetained=& $stamp ($apRows[-1])
        }
        if ($positives.Count) {
            $firstPositive=& $stamp ($positives[0])
            $lastPositive=& $stamp ($positives[-1])
        }
        [ordered]@{
            Retained=$apRows.Count
            FirstRetained=$firstRetained
            LastRetained=$lastRetained
            PositiveEvidenceCount=$positives.Count
            FirstPositive=$firstPositive
            LastPositive=$lastPositive
            TagEmptyCount=$tagEmpty.Count;DdsEmptyCount=$ddsEmpty.Count;Dds703Count=$ddsProfile.Count
            FirstDdsProfile=$(& $stamp ($ddsProfile | Select-Object -First 1))
            LastDdsProfile=$(& $stamp ($ddsProfile | Select-Object -Last 1))
            Scope='Retained exported records, ordered by record ID. Device clock may have changed. Not original QA verdict or cloud assignment history.'
        }
    }
    function Export-ItadBundle($Stage,$DecisionAp,$DecisionPass,$Required=$false) {
        try {
            $folder=Find-ItadUsb
            if (-not $folder) {
                if ($Required -or $qaSession.Used) {throw 'Insert one USB drive with an ITAD-QA folder at its root.'}
                return $true
            }
            $qaSession.Used=$true
            $tag=([string]$bios.SerialNumber).Trim()
            if (-not $tag) {throw 'BIOS serial missing. Cannot match this unit.'}
            $safe=[regex]::Replace($tag,'[^A-Za-z0-9_-]','_')
            $safe=$safe.Substring(0,[Math]::Min(64,$safe.Length))
            $stamp=[datetime]::UtcNow
            $verdict=if ($DecisionPass) {'PASS'} else {'HOLD'}
            $qaSession.Exports++
            $base='{0}_ITAD_{1}_{2}_{3}_{4:D3}_{5}' -f $safe,$stamp.ToString('yyyyMMdd_HHmmssZ'),$qaSession.Id.Substring(0,12),$Stage,$qaSession.Exports,$verdict
            Write-Host "Saving diagnostics for $tag to $folder ... Leave USB connected."
            $coverage=[ordered]@{}
            $events=@(Get-ItadEvents $coverage)
            $state=Get-ItadState
            $historyRows=@($events | Where-Object {$_ -match '"Source":"Autopilot"'} | ForEach-Object {ConvertFrom-Json -InputObject $_})
            $apHistory=Get-ItadApHistorySummary $historyRows
            $checks=[ordered]@{Inventory=$inventory.State;Activation=$license.State;Autopilot=$DecisionAp.State;Management=$management.State;Wifi=$w.State;Bluetooth=$b.State;Devices=$drivers.State;Servicing=$servicing.State}
            $checks.Firmware=$firmware.State
            $checks.TPM=$tpmCheck.State
            $checks.Services=$platformCheck.State
            $checks.Image=if ($qaSession.ImageConcern) {'RECHECK'} else {'Not fully verified'}
            $summary=[ordered]@{
                RecommendedAction=(Get-ItadCurrentRecommendation $DecisionAp $DecisionPass);AutopilotHistory=$apHistory;Privilege=$qaSession.Privilege;SetupContext=$DecisionAp.SetupContext
                FormFactor=$shape;Firmware=$firmware;TPM=$tpmCheck
                Schema=2;Revision='1.0.44-r86';Serial=$tag;Model=$sys.Model;Manufacturer=$sys.Manufacturer;Cpu=$cpu.Name;RamBytes=$sys.TotalPhysicalMemory;Windows=$os.Caption;Build=$os.BuildNumber;Bios=$bios.SMBIOSBIOSVersion
                Session=$qaSession.Id;Export=$qaSession.Exports;StartedUtc=$qaSession.Start;CaptureUtc=$stamp.ToString('o');Stage=$Stage;Verdict=$verdict;Storage=[regex]::Match([string]$inventory.Detail,'[0-9,.]+ GiB storage').Value
                LastBootUtc=$(if ($os.LastBootUpTime) {$os.LastBootUpTime.ToUniversalTime().ToString('o')} else {$null})
                Checks=$checks;SkippedChecks=@($qaSession.SkippedChecks);Oobe=$DecisionAp.InOobe;PersonalScreenObserved=[bool]$flow.Evidence;AutopilotEvidence=$DecisionAp.Evidence;LocalManagement=$management.Evidence;WifiEvidence=$w.Evidence
                Clock=$qaSession.Clock;ApBookmark=$apBookmark;ShellBookmark=$shellBookmark;Events=$coverage;TraceErrors=$qaSession.Errors;DriverRestart=[bool]$benchDriverRestart
                Scope='Local bench evidence only. Cloud deregistration and shipment are unverified. Times use the device clock.'
            }
            $notes=@("ITAD QA   $tag   $($sys.Model)","$verdict   $Stage   $($summary.CaptureUtc)","Session $($qaSession.Id)   Export $($qaSession.Exports)   r86","$($os.Caption) $($os.BuildNumber)   $($cpu.Name)   $([math]::Round($sys.TotalPhysicalMemory/1GB,1)) GiB RAM",'')
            $notes+="NEXT | $($summary.RecommendedAction.Text)"
            if ($apHistory.FirstPositive) {$notes+="First retained positive AP evidence: record #$($apHistory.FirstPositive.Record), event $($apHistory.FirstPositive.Event), $($apHistory.FirstPositive.Utc) (device clock)."}
            $notes+="AP history: $($apHistory.Retained) retained; $($apHistory.PositiveEvidenceCount) positive indicators; Tag empty $($apHistory.TagEmptyCount); DDS empty $($apHistory.DdsEmptyCount)."
            $notes+=''
            foreach ($k in $checks.Keys) {$notes+="$k   $($checks[$k])"}
            $notes+=@('',"Personal setup reported by technician   $($summary.PersonalScreenObserved)",'EXPECTED means personal setup was expected during this check.',$summary.Scope,'Only FINAL_SHUTDOWN records a shutdown request after the final decision.','Event history may include previous boots. See summary.json for coverage.','')
            foreach ($k in $coverage.Keys) {$notes+="$k   $($coverage[$k].Status)   saved $($coverage[$k].Saved)   skipped $($coverage[$k].Skipped)"}
            try {
                $apRows=@($events | Where-Object {$_ -match '"Source":"(Autopilot|Shell)"'} | ForEach-Object {ConvertFrom-Json -InputObject $_})
                $photo=New-ItadPhoto $state $apRows $summary (Get-ItadPolicyExtras) (Get-OobeLabel) (Get-ItadTimeState)
            } catch {$photo=@{Overview=@('Advanced snapshot unavailable. See events.jsonl and state.json.');Error='CaptureFailed'}}
            $files=[ordered]@{
                'clock.json'=($qaSession.Clock | ConvertTo-Json -Depth 8)
                'wifi.json'=($w.Evidence | ConvertTo-Json -Depth 5)
                'drivers.jsonl'=(@($qaSession.Rows | Where-Object {$_ -match '"Kind":"Driver'}) -join [Environment]::NewLine)
                'windows-health.json'=(@{Services=$platformCheck;LicenseRead=$licenseRead;ActivationAttempt=$attemptOutcome;ImageFiles=$qaSession.ImageFiles;Integrity=$qaSession.Integrity;ImageConcern=[bool]$qaSession.ImageConcern;SkippedChecks=@($qaSession.SkippedChecks);LookupClues=$lookupClues} | ConvertTo-Json -Depth 8)
                'firmware.json'=(@{Firmware=$firmware;Chassis=$shape;TPM=$tpmCheck} | ConvertTo-Json -Depth 6)
                'autopilot.txt'=($photo.Overview -join [Environment]::NewLine)
                'autopilot.json'=($photo | ConvertTo-Json -Depth 7)
                'SUMMARY.txt'=($notes -join [Environment]::NewLine)
                'summary.json'=($summary | ConvertTo-Json -Depth 10)
                'session.jsonl'=($qaSession.Rows -join [Environment]::NewLine)
                'events.jsonl'=($events -join [Environment]::NewLine)
                'state.json'=($state | ConvertTo-Json -Depth 9)
            }
            if ((Find-ItadUsb) -ne $folder) {throw 'USB destination changed during capture.'}
            $day=Get-ItadDayFolder $folder $stamp
            $saved=Write-ItadArchive $day $base $files
            Show-ItadText "USB saved   $([IO.Path]::GetFileName($saved))" Cyan
            return $true
        } catch {
            Write-Host "QA export failed. $($_.Exception.Message) Press U to retry." -ForegroundColor Yellow
            return $false
        }
    }
    function Read-ItadAction($Prompt,$CurrentAp,$CurrentPass,$Snapshot) {
        $roots=[IO.Directory]::GetLogicalDrives() -join ','
        if ($Snapshot) {
            if (@($qaSession.SkippedChecks | Where-Object {$_}).Count) {
                Show-ItadText 'Skipped checks recorded. Press U to export diagnostics (full log capture may take longer).' Yellow
            } else {[void](Export-ItadBundle 'SNAPSHOT' $CurrentAp $CurrentPass)}
        }
        Show-ItadSection 'ACTIONS'
        Show-ItadKeys $Prompt
        Show-ItadKeys @('S Shut down','B Restart','Enter Exit')
        if ($Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected) {return Read-Host '  Choice'}
        try {
            while (-not [Console]::KeyAvailable) {
                Start-Sleep -Milliseconds 300
                $nowRoots=[IO.Directory]::GetLogicalDrives() -join ','
                if ($nowRoots -ne $roots) {
                    $roots=$nowRoots
                    Start-Sleep -Milliseconds 750
                    [void](Export-ItadBundle 'INSERT' $CurrentAp $CurrentPass)
                }
            }
        } catch {Write-Host 'USB monitoring paused. Press U to export.'}
        return Read-Host '  Choice'
    }
    function Write-BenchReceipt($Directory,$BiosSerial,$SystemModel,$OsBuild,$Boot,$Pass,$Inventory,$License,$Ap,$Wifi,$Bt,$Management,$Servicing,$Stage='MANUAL_SNAPSHOT') {
        if ([string]::IsNullOrWhiteSpace($Directory) -or -not (Test-Path -LiteralPath $Directory -PathType Container)) {
            throw 'Choose an existing technician-controlled USB or network folder.'
        }
        if ([string]::IsNullOrWhiteSpace($BiosSerial)) {throw 'Serial number unavailable; no receipt written.'}
        $safeSerial=[regex]::Replace($BiosSerial,'[^A-Za-z0-9_-]','_')
        $safeSerial=$safeSerial.Substring(0,[Math]::Min($safeSerial.Length,64))
        $receipt=[ordered]@{
            Schema=1; Revision='1.0.44-r86'; Utc=[datetime]::UtcNow.ToString('o')
            Serial=$BiosSerial; Model=$SystemModel; OsBuild=$OsBuild
            LastBootUtc=$(if ($Boot) {$Boot.ToUniversalTime().ToString('o')} else {$null})
            Stage=$Stage; Privilege=$qaSession.Privilege; SetupContext=$Ap.SetupContext; SkippedChecks=@($qaSession.SkippedChecks); Verdict=$(if ($Pass) {'PASS'} else {'HOLD'})
            Inventory=$Inventory.State; Activation=$License.State; Autopilot=$Ap.State
            RecommendedAction=(Get-ItadCurrentRecommendation $Ap $Pass $Wifi $Bt)
            AutopilotEvidence=$Ap.Evidence; LocalManagement=$Management.State; LocalManagementEvidence=$Management.Evidence
            Wifi=$Wifi.State; Bluetooth=$Bt.State; Servicing=$Servicing.State
            PersonalScreenObserved=[bool]$flow.Evidence
            # No cloud tenant identifiers, emails, keys, raw event messages, or customer files.
        }
        $name='ITAD_{0}_{1}_{2}.json' -f $safeSerial,([datetime]::UtcNow.ToString('yyyyMMdd_HHmmss')),([guid]::NewGuid().ToString('N').Substring(0,8))
        $dest=Join-Path $Directory $name
        $receipt | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $dest -Encoding UTF8 -ErrorAction Stop
        Write-Host "QA receipt saved: $dest"
    }
    # Capture primitive values inside the worker: formatted CIM/enum properties can
    # be lost or represented differently after crossing a PowerShell job boundary.
    function Convert-ItadNetRow($Adapter) {
        [pscustomobject]@{
            InterfaceDescription=[string]$Adapter.InterfaceDescription
            InterfaceGuid=[string]$Adapter.InterfaceGuid
            PnPDeviceID=[string]$Adapter.PnPDeviceID
            Status=[string]$Adapter.Status
            NdisPhysicalMedium=[string]$Adapter.NdisPhysicalMedium
            PhysicalMediaType=[string]$Adapter.PhysicalMediaType
            InterfaceType=[string]$Adapter.InterfaceType
            InterfaceAdminStatus=[string]$Adapter.InterfaceAdminStatus
            InterfaceOperationalStatus=[string]$Adapter.InterfaceOperationalStatus
            MediaConnectState=[string]$Adapter.MediaConnectState
            MediaDisconnected=[bool]$Adapter.OperationalStatusDownMediaDisconnected
            DriverVersion=[string]$Adapter.DriverVersion
        }
    }
    function Test-ItadWifiName($Name) {
        return ([string]$Name -match '802[. _-]?11|Wi[ -]?Fi|WLAN|Wireless[ -]?(?:LAN|AC|AX|N\b|G\b)|(?:Dual[ -]Band|Centrino).*Wireless|Killer.*Wireless|Wireless Network Adapter' -and [string]$Name -notmatch 'Virtual|Wi-Fi Direct|Hosted Network|Bluetooth|WWAN|Mobile Broadband|Wireless WAN|VPN')
    }
    function Test-ItadWifiAdapter($Row) {
        if ($Row.InterfaceDescription -match 'Virtual|Wi-Fi Direct|Hosted Network|Bluetooth|WWAN|Mobile Broadband|Wireless WAN|VPN') {return $false}
        return ([string]$Row.NdisPhysicalMedium -match '^(?:1|9|(?:NdisPhysicalMedium)?Wireless[ _-]?Lan|(?:NdisPhysicalMedium)?Native[ _-]?802[._ -]?11)$' -or
            [string]$Row.InterfaceType -eq '71' -or (Test-ItadWifiName ($Row.PhysicalMediaType+' '+$Row.InterfaceDescription)))
    }
    function Test-ItadWifiPnpFault($Row) {
        return ([string]$Row.Status -in 'Error','Degraded','Disabled' -or
            ([string]$Row.Problem -match '^CM_PROB_' -and [string]$Row.Problem -notin 'CM_PROB_NONE','CM_PROB_UNKNOWN') -or
            ([string]$Row.Problem -match '^\d+$' -and [string]$Row.Problem -ne '0') -or
            ([string]$Row.ConfigManagerErrorCode -match '^\d+$' -and [string]$Row.ConfigManagerErrorCode -ne '0'))
    }
    function Get-ItadWlanInterfaces {
        # Read-only Native WLAN enumeration; does not scan, connect, request location
        # or collect SSIDs/BSSIDs. Run only in the bounded inventory worker.
        if (-not ('ItadWlan78' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Collections.Generic;
public static class ItadWlan78 {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct Row {
        public Guid Guid;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=256)] public string Description;
        public int State;
    }
    [DllImport("wlanapi.dll")] static extern uint WlanOpenHandle(uint version, IntPtr reserved, out uint negotiated, out IntPtr handle);
    [DllImport("wlanapi.dll")] static extern uint WlanEnumInterfaces(IntPtr handle, IntPtr reserved, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanCloseHandle(IntPtr handle, IntPtr reserved);
    [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr list);
    public static Row[] Read() {
        IntPtr handle=IntPtr.Zero, list=IntPtr.Zero; uint negotiated;
        uint rc=WlanOpenHandle(2, IntPtr.Zero, out negotiated, out handle);
        if(rc!=0) throw new System.ComponentModel.Win32Exception((int)rc);
        try {
            rc=WlanEnumInterfaces(handle, IntPtr.Zero, out list);
            if(rc!=0) throw new System.ComponentModel.Win32Exception((int)rc);
            int count=Marshal.ReadInt32(list);
            if(count<0 || count>256) throw new InvalidOperationException("Unexpected WLAN interface count");
            var rows=new List<Row>();
            int stride=Marshal.SizeOf(typeof(Row));
            for(int i=0;i<count;i++)
                rows.Add((Row)Marshal.PtrToStructure(IntPtr.Add(list,8+i*stride),typeof(Row)));
            return rows.ToArray();
        } finally {
            if(list!=IntPtr.Zero) WlanFreeMemory(list);
            WlanCloseHandle(handle,IntPtr.Zero);
        }
    }
}
'@
        }
        foreach ($row in [ItadWlan78]::Read()) {
            [pscustomobject]@{InterfaceGuid=$row.Guid.ToString();InterfaceDescription=$row.Description;State=[int]$row.State}
        }
    }
    function Get-ItadWifiDecision($Snapshot,[bool]$AbsenceConfirmed) {
        $net=@($Snapshot.Net | Where-Object {$_ -and (Test-ItadWifiAdapter $_)})
        $pnp=@($Snapshot.Pnp | Where-Object {$_ -and ($_.InstanceId -match '^(PCI|USB|SD|ACPI)\\') -and ($_.Class -eq 'Net' -or $_.FriendlyName -match '^Network Controller$') -and ((Test-ItadWifiName $_.FriendlyName) -or $_.FriendlyName -match '^Network Controller$')})
        $wlan=@($Snapshot.Wlan | Where-Object {$_ -and $_.InterfaceDescription -notmatch 'Virtual|Wi-Fi Direct|Hosted Network|Bluetooth|WWAN|Mobile Broadband|Wireless WAN|VPN'})
        $faults=@($pnp | Where-Object {Test-ItadWifiPnpFault $_})
        $evidence=[ordered]@{
            NetQuery=$Snapshot.NetQuery;PnpQuery=$Snapshot.PnpQuery;WlanQuery=$Snapshot.WlanQuery;WlanService=$Snapshot.WlanService
            Adapters=@($net | Select-Object InterfaceDescription,Status,NdisPhysicalMedium,PhysicalMediaType,InterfaceType,InterfaceAdminStatus,InterfaceOperationalStatus,MediaConnectState,MediaDisconnected,DriverVersion)
            Pnp=@($pnp | Select-Object FriendlyName,Class,Status,Problem,ConfigManagerErrorCode)
            Wlan=@($wlan | Select-Object InterfaceDescription,State)
            Source='None'
        }
        $ready=@();$blocked=@();$unclear=@()
        foreach ($row in $net) {
            $name=$row.InterfaceDescription
            $matched=@($faults | Where-Object {($_.FriendlyName -eq $name) -or ($row.PnPDeviceID -and $_.InstanceId -eq $row.PnPDeviceID)})
            $adminDown=[string]$row.InterfaceAdminStatus -in '2','Down','Disabled'
            if ($matched.Count -or $adminDown -or $row.Status -in 'Disabled','Not Present','Hardware Not Present','Hardware Malfunction','Error') {
                $blocked+="$name [$($row.Status); admin=$($row.InterfaceAdminStatus)]"
                continue
            }
            # Up/Disconnected remains the normal fast path. Raw admin/operational
            # fields are independent of the formatted Status display property.
            if ($row.Status -in 'Up','Disconnected' -or
                ([string]$row.InterfaceAdminStatus -in '1','Up' -and
                    ([string]$row.InterfaceOperationalStatus -in '1','Up' -or
                     ([string]$row.InterfaceOperationalStatus -in '2','Down' -and $row.MediaDisconnected)))) {
                $ready+=$name
            } else {$unclear+="$name [status=$($row.Status); admin=$($row.InterfaceAdminStatus); op=$($row.InterfaceOperationalStatus)]"}
        }
        $nativeReady=@()
        foreach ($row in $wlan) {
            # Associate with a real physical adapter or healthy hardware PnP entry.
            # WLAN state cannot rescue a disabled/faulted matching adapter.
            $correlated=@($Snapshot.Net | Where-Object {$_ -and (($_.InterfaceDescription -eq $row.InterfaceDescription) -or ($_.InterfaceGuid -and $row.InterfaceGuid -and ([string]$_.InterfaceGuid).Trim('{}') -eq ([string]$row.InterfaceGuid).Trim('{}')))})
            $pnpMatch=@($Snapshot.Pnp | Where-Object {$_ -and $_.Class -eq 'Net' -and $_.InstanceId -match '^(PCI|USB|SD|ACPI)\\' -and $_.FriendlyName -eq $row.InterfaceDescription})
            $matchedFault=@($pnpMatch | Where-Object {Test-ItadWifiPnpFault $_})
            $badNet=@($correlated | Where-Object {$_.Status -in 'Disabled','Not Present','Hardware Not Present','Hardware Malfunction','Error' -or [string]$_.InterfaceAdminStatus -in '2','Down','Disabled'})
            if ($badNet.Count -or $matchedFault.Count) {continue}
            if ($row.State -in 1,2,3,4,5,6,7 -and ($correlated.Count -or @($pnpMatch | Where-Object Status -eq 'OK').Count)) {$nativeReady+=$row.InterfaceDescription}
        }
        $result=$null
        if ($ready.Count -or $nativeReady.Count) {
            $evidence.Source=if ($ready.Count) {'NetAdapter'} else {'NativeWLAN'}
            $names=(@($ready)+@($nativeReady) | Select-Object -Unique) -join ', '
            $result=Result OK "$names | adapter ready (connection not required)."
            if ($Snapshot.WlanService -match 'Disabled|Stopped|Missing') {$result=Result RECHECK "$names | WLAN AutoConfig $($Snapshot.WlanService)."}
            # A ready card must not conceal a second known faulty Wi-Fi card.
            elseif ($blocked.Count -or $faults.Count) {$result=Result RECHECK "$names ready; additional Wi-Fi/Network Controller fault detected."}
        } elseif ($blocked.Count -or $faults.Count) {
            $evidence.Source='ExplicitFault'
            $names=(@($blocked)+@($faults | ForEach-Object {"$($_.FriendlyName) [$($_.Status)/$($_.Problem)]"}) | Select-Object -Unique) -join ', '
            $result=Result HOLD "$names - disabled or hardware/driver fault."
        } elseif ($net.Count -or $pnp.Count -or $wlan.Count) {
            $evidence.Source='Ambiguous'
            $names=(@($unclear)+@($pnp.FriendlyName)+@($wlan | ForEach-Object {"$($_.InterfaceDescription) [WLAN=$($_.State)]"}) | Where-Object {$_} | Select-Object -Unique) -join ', '
            $result=Result RECHECK "$names | Wi-Fi readiness unverified. WLAN $($Snapshot.WlanQuery); service $($Snapshot.WlanService)."
        } elseif ($Snapshot.NetQuery -ne 'OK' -or $Snapshot.PnpQuery -ne 'OK') {
            $result=Result RECHECK 'Wi-Fi inventory incomplete; hardware absence not verified.'
        } elseif ($AbsenceConfirmed) {
            $result=Result 'N/A' 'Absent as configured.'
        } elseif ($Snapshot.WlanQuery -eq 'OK') {
            $result=Result HOLD 'Expected onboard Wi-Fi not detected by network, PnP or WLAN inventory.'
        } else {
            $result=Result RECHECK "Expected Wi-Fi not detected; WLAN enumeration $($Snapshot.WlanQuery)."
        }
        $result | Add-Member NoteProperty Evidence $evidence -Force
        return $result
    }
    function Get-ItadRadioSnapshot {
        $pnp=@();$net=@();$wlan=@();$pq='OK';$nq='OK';$wq='Not needed';$svc='Unknown'
        try {
            $pnp=@(Get-PnpDevice -PresentOnly -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{Class=[string]$_.Class;InstanceId=[string]$_.InstanceId;FriendlyName=[string]$_.FriendlyName;Status=[string]$_.Status;Problem=[string]$_.Problem;ConfigManagerErrorCode=[string]$_.ConfigManagerErrorCode}
            })
            if (-not $pnp.Count) {$pq='Empty'}
        } catch {$pq='Unavailable'}
        try {$net=@(Get-NetAdapter -Physical -ErrorAction Stop | ForEach-Object {Convert-ItadNetRow $_})} catch {$nq='Unavailable'}
        try {$s=Get-Service WlanSvc -ErrorAction Stop;$svc="$($s.Status)/$($s.StartType)"} catch {}
        $snapshot=[pscustomobject]@{Pnp=$pnp;Net=$net;Wlan=$wlan;PnpQuery=$pq;NetQuery=$nq;WlanQuery=$wq;WlanService=$svc}
        if ((Get-ItadWifiDecision $snapshot $false).State -ne 'OK') {
            try {$snapshot.Wlan=@(Get-ItadWlanInterfaces);$snapshot.WlanQuery='OK'} catch {$snapshot.WlanQuery='Unavailable'}
        }
        return $snapshot
    }
    function Get-Radio($Devices,$Working,$AbsenceConfirmed,$Label) {
        if ($Working.Count) {return Result 'OK' $Label}
        if ($Devices.Count) {return Result 'HOLD' "$Label - inspect driver or disabled device."}
        if ($AbsenceConfirmed) {return Result 'N/A' 'Absent as configured.'}
        return Result 'HOLD' 'Expected onboard radio missing. Check driver, BIOS, or card.'
    }
    function Wait-RadioOperation($Operation, [type]$ResultType) {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $asTask=[System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and
            $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        } | Select-Object -First 1
        $task=$asTask.MakeGenericMethod($ResultType).Invoke($null,@($Operation))
        $timer=[Diagnostics.Stopwatch]::StartNew()
        while (-not $task.IsCompleted -and $timer.ElapsedMilliseconds -lt 3500) {
            if (Test-ItadAbortKey) {Set-ItadAbort 'Bluetooth radio' $true;throw 'Windows radio request aborted.'}
            Start-Sleep -Milliseconds 100
        }
        if (-not $task.IsCompleted) {throw 'Windows radio request timed out.'}
        return $task.GetAwaiter().GetResult()
    }
    function Get-BluetoothRadios {
        try {
            $radioType=[Windows.Devices.Radios.Radio,Windows,ContentType=WindowsRuntime]
            $resultType=$radioType.GetMethod('GetRadiosAsync').ReturnType.GetGenericArguments()[0]
            Wait-RadioOperation ($radioType::GetRadiosAsync()) $resultType | Where-Object Kind -eq 'Bluetooth'
        } catch {
            Write-Verbose "Could not read the Windows Bluetooth switch: $($_.Exception.GetBaseException().Message)"
        }
    }
    function Enable-BluetoothRadio($Radio) {
        if ($Radio.State -eq 'On') {return}
        if ($Radio.State -ne 'Off') {throw "Bluetooth radio state is $($Radio.State)."}
        $radioType=[Windows.Devices.Radios.Radio,Windows,ContentType=WindowsRuntime]
        $accessType=[Windows.Devices.Radios.RadioAccessStatus,Windows,ContentType=WindowsRuntime]
        $access=Wait-RadioOperation ($radioType::RequestAccessAsync()) $accessType
        if ($access -ne 'Allowed') {throw "Windows radio access: $access."}
        $on=[Windows.Devices.Radios.RadioState,Windows,ContentType=WindowsRuntime]::On
        $status=Wait-RadioOperation ($Radio.SetStateAsync($on)) $accessType
        if ($status -ne 'Allowed') {throw "Windows radio change: $status."}
        $timer=[Diagnostics.Stopwatch]::StartNew()
        while ($Radio.State -eq 'Off' -and $timer.ElapsedMilliseconds -lt 2500) {
            Start-Sleep -Milliseconds 150
        }
        if ($Radio.State -ne 'On') {throw "Bluetooth radio state is $($Radio.State) after the request."}
    }
    function Find-BluetoothDevice($Adapter) {
        try {
            if (-not ('ItadBench.BluetoothDiscoveryR58' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace ItadBench
{
public sealed class BluetoothDiscoveryR58
{
public volatile bool AdvertisementReceived;
public void OnAdvertisement<TSender, TArgs>(TSender sender, TArgs args)
{
AdvertisementReceived = true;
}
[StructLayout(LayoutKind.Sequential)]
private struct SearchParameters
{
public int Size, Authenticated, Remembered, Unknown, Connected, IssueInquiry;
public byte TimeoutMultiplier;
public IntPtr Radio;
}
[StructLayout(LayoutKind.Sequential)]
private struct SystemTime
{
public ushort Year, Month, DayOfWeek, Day, Hour, Minute, Second, Millisecond;
public bool SeenSince(DateTime start)
{
return Year != 0 &&
new DateTime(Year, Month, Day, Hour, Minute, Second, Millisecond,
DateTimeKind.Utc) >= start;
}
}
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
private struct DeviceInfo
{
public int Size;
public ulong Address;
public int ClassOfDevice, Connected, Remembered, Authenticated;
public SystemTime LastSeen, LastUsed;
[MarshalAs(UnmanagedType.ByValTStr, SizeConst = 248)]
public string Name;
}
[DllImport("bthprops.cpl", SetLastError = true)]
private static extern IntPtr BluetoothFindFirstDevice(
ref SearchParameters search, ref DeviceInfo device);
[DllImport("bthprops.cpl", SetLastError = true)]
private static extern bool BluetoothFindNextDevice(IntPtr handle, ref DeviceInfo device);
[DllImport("bthprops.cpl")]
private static extern bool BluetoothFindDeviceClose(IntPtr handle);
public static bool RunClassicInquiry()
{
var search = new SearchParameters {
Size = Marshal.SizeOf(typeof(SearchParameters)),
Authenticated = 1, Remembered = 1, Unknown = 1, Connected = 1,
IssueInquiry = 1, TimeoutMultiplier = 3
};
var device = new DeviceInfo { Size = Marshal.SizeOf(typeof(DeviceInfo)) };
var now = DateTime.UtcNow;
var start = now.AddTicks(-(now.Ticks % TimeSpan.TicksPerSecond));
var handle = BluetoothFindFirstDevice(ref search, ref device);
if (handle == IntPtr.Zero)
return NoMoreDevices(Marshal.GetLastWin32Error());
try
{
do
{
if (device.LastSeen.SeenSince(start))
return true;
}
while (BluetoothFindNextDevice(handle, ref device));
return NoMoreDevices(Marshal.GetLastWin32Error());
}
finally { BluetoothFindDeviceClose(handle); }
}
private static bool NoMoreDevices(int error)
{
if (error == 259 || error == 1168)
return false;
throw new Win32Exception(error);
}
}
}
'@
            }
            $bleError=$null
            $watcher=$null
            $handlerAdded=$false
            try {
                $watcherType=[Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementWatcher,Windows,ContentType=WindowsRuntime]
                $watcher=[Activator]::CreateInstance($watcherType)
                $signal=New-Object ItadBench.BluetoothDiscoveryR58
                $received=$watcherType.GetEvent('Received')
                $handlerType=$received.EventHandlerType
                $method=$signal.GetType().GetMethod('OnAdvertisement').MakeGenericMethod($handlerType.GetGenericArguments())
                $callback=[Delegate]::CreateDelegate($handlerType,$signal,$method)
                $token=$received.GetAddMethod().Invoke($watcher,[object[]]@($callback))
                $handlerAdded=$true
                $watcher.Start()
                $timer=[Diagnostics.Stopwatch]::StartNew()
                while (-not $signal.AdvertisementReceived -and [string]$watcher.Status -in 'Created','Started' -and $timer.ElapsedMilliseconds -lt 3500) {
                    Start-Sleep -Milliseconds 100
                }
                $watchState=[string]$watcher.Status
                Add-ItadTrace 'BleScan' @{State=$watchState;Received=$signal.AdvertisementReceived;ElapsedMs=$timer.ElapsedMilliseconds}
                if ($signal.AdvertisementReceived) {return Result 'OK' "$($Adapter.Detail) | Nearby Bluetooth LE signal received."}
                if ($watchState -ne 'Started') {$bleError="BLE scan status: $watchState."}
            } catch {
                Add-ItadTrace 'BleError' @{HResult=('{0:X8}' -f $_.Exception.GetBaseException().HResult)}
                $bleError="BLE scan: $($_.Exception.GetBaseException().Message)"
            } finally {
                if ($watcher) {
                    try {if ($watcher.Status -eq 'Started') {$watcher.Stop()}} catch {}
                }
                if ($handlerAdded) {
                    try {[void]$received.GetRemoveMethod().Invoke($watcher,[object[]]@($token))} catch {}
                }
            }
            $classic=[ItadBench.BluetoothDiscoveryR58]::RunClassicInquiry()
            Add-ItadTrace 'ClassicScan' @{Received=$classic;BleError=[bool]$bleError}
            if ($classic) {
                return Result 'OK' "$($Adapter.Detail) | Nearby Bluetooth Classic device discovered."
            }
            if ($bleError) {
                return Result 'RECHECK' "$($Adapter.Detail) | Classic discovery found no device. $bleError"
            }
            return Result 'RECHECK' "$($Adapter.Detail) | No nearby Bluetooth signal heard. Check discovery and retry."
        } catch {
            $reason=$_.Exception.GetBaseException()
            $hint=if ($reason -is [ComponentModel.Win32Exception] -and $reason.NativeErrorCode -eq 6) {
                ' Verify Bluetooth is on in Windows Settings, then press R.'
            } else {''}
            return Result 'RECHECK' "$($Adapter.Detail) | Discovery unavailable: $($reason.Message)$hint"
        }
    }
    function Get-ItadDayFolder($Root,$Stamp) {
        $dir=[IO.Path]::Combine($Root,$Stamp.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture))
        $item=[IO.Directory]::CreateDirectory($dir)
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Refusing a linked QA folder.'}
        return $dir
    }
    function Get-ItadReportList($Root,$OnlyTag='') {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $dirs=@($Root)+@([IO.Directory]::GetDirectories($Root) | Where-Object {[IO.Path]::GetFileName($_) -match '^\d{4}-\d\d-\d\d$'})
        foreach ($dir in $dirs) {
            if ([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) {continue}
            foreach ($p in [IO.Directory]::EnumerateFiles($dir,'*.zip')) {
                $name=[IO.Path]::GetFileName($p)
                if ($name -notmatch '^([a-z0-9_-]{1,64})_ITAD_(\d{8}_\d{6}Z)_([a-f0-9]{12})_(SNAPSHOT|INSERT|MANUAL|FINAL_SHUTDOWN|PRE_RESTART|CANCELLED)_(\d{3,})_(PASS|HOLD)\.zip$') {continue}
                $m=$Matches
                if ($OnlyTag -and $m[1] -ne ([regex]::Replace($OnlyTag,'[^A-Za-z0-9_-]','_'))) {continue}
                try {
                    $fi=[IO.FileInfo]::new($p)
                    if ($fi.Attributes -band [IO.FileAttributes]::ReparsePoint) {continue}
                    $z=[IO.Compression.ZipFile]::OpenRead($p)
                    try {
                        $entry=$z.GetEntry('summary.json')
                        if (-not $entry -or $entry.Length -gt 131072 -or -not $z.GetEntry('session.jsonl') -or -not $z.GetEntry('SUMMARY.txt')) {continue}
                        $reader=[IO.StreamReader]::new($entry.Open())
                        try {$meta=$reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop} finally {$reader.Dispose()}
                    } finally {$z.Dispose()}
                    if ($meta.Schema -ne 2 -or $meta.Revision -notmatch '^1\.0\.\d+-r\d+$' -or $meta.Session -notmatch '^[a-f0-9]{32}$' -or
                        $meta.Session.Substring(0,12) -ne $m[3] -or $meta.Stage -ne $m[4] -or [int]$meta.Export -ne [int]$m[5] -or $meta.Verdict -ne $m[6] -or
                        [regex]::Replace($meta.Serial,'[^A-Za-z0-9_-]','_') -ne $m[1] -or ($OnlyTag -and $meta.Serial -ne $OnlyTag)) {continue}
                    [pscustomobject]@{Serial=$meta.Serial;Model=$meta.Model;UTC=$m[2];Stage=$meta.Stage;Verdict=$meta.Verdict;Autopilot=$meta.Checks.Autopilot;Management=$meta.Checks.Management;Bluetooth=$meta.Checks.Bluetooth;Wifi=$meta.Checks.Wifi;Activation=$meta.Checks.Activation;Session=$meta.Session;Export=$meta.Export;File=$p.Substring($Root.Length+1);Bytes=$fi.Length;Ticks=$fi.LastWriteTimeUtc.Ticks}
                } catch {Write-Host "Skipped unreadable archive $name" -ForegroundColor Yellow}
            }
        }
    }
    function Write-ItadIndex($Root,$Rows) {
        $file=Join-Path $Root ('QA-Index_'+[datetime]::UtcNow.ToString('yyyyMMdd_HHmmss')+'_'+[guid]::NewGuid().ToString('N').Substring(0,6)+'.csv')
        $Rows | Sort-Object Serial,UTC,Session,Export | ForEach-Object {
            $row=[ordered]@{}
            foreach ($prop in $_.PSObject.Properties) {
                if ($prop.Name -eq 'Ticks') {continue}
                $value=[string]$prop.Value
                if ($value -match '^\s*[=+@-]|[\r\n\t]') {$value="'"+($value -replace '[\r\n\t]',' ')}
                $row[$prop.Name]=$value
            }
            [pscustomobject]$row
        } | Export-Csv -LiteralPath $file -Encoding UTF8 -NoTypeInformation -NoClobber -ErrorAction Stop
        Write-Host "Index saved   $file"
    }
    function Clear-ItadReports($Root,$Tag) {
        if ([string]::IsNullOrWhiteSpace($Tag) -or $Tag -match '^(0+|unknown|default string|to be filled by o.e.m.|none|system serial number)$') {throw 'Valid serial required to clear archives.'}
        Show-ItadSection 'CLEAR REPORTS'
        Show-ItadText "Only ZIPs for $Tag on $Root" Yellow
        Show-ItadKeys @('T Snapshots and inserts','A All including finals','Enter Cancel')
        $scope=Read-Host '  Scope'
        if ($scope -notin 'A','T') {return}
        $rows=@(Get-ItadReportList $Root $Tag | Where-Object {$scope -eq 'A' -or $_.Stage -in 'SNAPSHOT','INSERT'})
        if (-not $rows.Count) {Write-Host 'No matching archives.';return}
        foreach ($row in $rows) {Write-Host $row.File}
        Write-Host "Permanently delete $($rows.Count) ZIPs from $Root. Existing indexes and separate receipts stay." -ForegroundColor Yellow
        if ((Read-Host "Type CLEAR $Tag to confirm") -cne "CLEAR $Tag") {Write-Host 'Cancelled.';return}
        if ((Find-ItadUsb) -ne $Root) {throw 'USB changed. Cancelled.'}
        $removed=0
        foreach ($row in $rows) {
            $p=Join-Path $Root $row.File
            $fi=[IO.FileInfo]::new($p)
            if (-not $fi.Exists -or $fi.Length -ne $row.Bytes -or $fi.LastWriteTimeUtc.Ticks -ne $row.Ticks -or
                (($fi.Attributes -bor $fi.Directory.Attributes) -band [IO.FileAttributes]::ReparsePoint)) {throw "File changed. Stopped after $removed deletions."}
            [IO.File]::Delete($p)
            $removed++
        }
        Write-Host "Cleared $removed reports. New exports remain enabled."
    }
    function Show-ItadLogs {
        while ($true) {
            try {
                Show-ItadSection 'LOGS  /  USB'
                $root=Find-ItadUsb
                if ($root) {Write-Host "QA USB   $root   |   Service tag $($bios.SerialNumber)"}
                else {Write-Host 'No marked USB. Create ITAD-QA at the drive root.'}
                Show-ItadKeys @('U Export ZIP','L JSON receipt','I Build CSV index')
                Show-ItadKeys @('C Clear this serial','Enter Back')
                $choice=Read-Host '  Logs'
                if (-not $choice) {return}
                if ($choice -eq 'L') {
                    $directory=Read-Host 'Existing USB or network folder (Enter to cancel)'
                    if ($directory) {Write-BenchReceipt $directory $bios.SerialNumber $sys.Model $os.BuildNumber $os.LastBootUpTime $benchPass $inventory $license $ap $w $b $management $servicing}
                } elseif ($choice -eq 'U') {[void](Export-ItadBundle 'MANUAL' $ap $benchPass $true)}
                elseif ($root -and $choice -eq 'I') {
                    Write-Host 'Reading QA archive summaries...'
                    $rows=@(Get-ItadReportList $root)
                    if ($rows.Count -and (Find-ItadUsb) -eq $root) {Write-ItadIndex $root $rows}
                    else {Write-Host 'No reports found or USB changed.'}
                } elseif ($root -and $choice -eq 'C') {Clear-ItadReports $root ([string]$bios.SerialNumber).Trim()}
            } catch {Write-Host $_.Exception.Message -ForegroundColor Yellow;return}
        }
    }
    function Get-ItadInstallMode($Package) {
        # Microsoft documents CanRequestUserInput as permission to prompt, not a requirement to prompt.
        # Treat both that flag and missing/invalid metadata conservatively as individual WUA attempts.
        try {
            $behavior=$Package.InstallationBehavior
            if ($null -eq $behavior) {return 'Unknown'}
            $inputFlag=$behavior.CanRequestUserInput
            if ($inputFlag -is [bool] -and $inputFlag) {return 'Interactive'}
            if ($inputFlag -isnot [bool]) {
                switch ([string]$inputFlag) {
                    'True' {return 'Interactive'}
                    '1' {return 'Interactive'}
                    '-1' {return 'Interactive'}
                    'False' {}
                    '0' {}
                    default {return 'Unknown'}
                }
            }
            $impact=$behavior.Impact
            if ($null -eq $impact -or [string]$impact -notmatch '^[012]$') {return 'Unknown'}
            if ([int]$impact -eq 2) {return 'Exclusive'}
            return 'Batch'
        } catch {return 'Unknown'}
    }
    function Get-ItadInstallModeLabel($Mode) {
        switch ($Mode) {
            Batch {'Batch'}
            Exclusive {'Exclusive / solo'}
            Interactive {'May prompt / solo'}
            default {'Behavior unknown / solo'}
        }
    }
    function New-ItadProgressCallback {
        if (-not ('Itad.WuCallback71' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Itad {
[ComVisible(true), InterfaceType(ComInterfaceType.InterfaceIsIDispatch)]
public interface IWuCallback71 {
    [DispId(0)] void Invoke(object job, object args);
}
[ComVisible(true), ClassInterface(ClassInterfaceType.None), ComDefaultInterface(typeof(IWuCallback71))]
public sealed class WuCallback71 : IWuCallback71 {
    public void Invoke(object job, object args) {}
}
}
'@ -ErrorAction Stop
        }
        return [Itad.WuCallback71]::new()
    }
    function Show-ItadQueue($Done,$Total,$Label) {
        $pct=[int][math]::Floor(100*$Done/[math]::Max(1,$Total))
        Write-Progress -Id 71 -Activity "Driver repair   $Done/$Total processed" -Status $Label -PercentComplete $pct -ErrorAction SilentlyContinue
    }
    function Invoke-ItadWuTask($Agent,$Phase,$Packages) {
        $job=$null
        $install=$Phase -eq 'Install'
        $count=$Packages.Count
        $activity="$Phase   $count package(s)"
        $watch=[Diagnostics.Stopwatch]::StartNew()
        try {
            Write-Progress -Id 72 -ParentId 71 -Activity $activity -Status 'Starting Windows Update' -PercentComplete -1 -ErrorAction SilentlyContinue
            $begin=if ($install) {'BeginInstall'} else {'BeginDownload'}
            if ($Agent.PSObject.Methods[$begin]) {
                try {$callback=New-ItadProgressCallback} catch {$callback=$null}
                if ($callback) {
                    try {
                        if ($install) {$job=$Agent.BeginInstall($callback,$callback,$null)}
                        else {$job=$Agent.BeginDownload($callback,$callback,$null)}
                        if ($null -eq $job) {throw 'Windows Update did not return a job. Check update status before retrying.'}
                    } catch {
                        if (('{0:X8}' -f $_.Exception.GetBaseException().HResult) -notin '80004001','80004002','80070057','80020003','80020005') {throw}
                    }
                }
            }
            if ($null -eq $job) {
                Write-Host 'Using synchronous Windows Update. Progress advances when this group finishes.' -ForegroundColor DarkGray
                if ($install) {return $Agent.Install()}
                return $Agent.Download()
            }
            while (-not $job.IsCompleted) {
                $pct=-1
                $caption='Waiting for Windows Update'
                try {
                    $progress=$job.GetProgress()
                    if ($null -ne $progress.PercentComplete) {$pct=[math]::Min(100,[math]::Max(0,[int]$progress.PercentComplete))}
                    $i=[int]$progress.CurrentUpdateIndex
                    if ($i -ge 0 -and $i -lt $count) {$caption="$($i+1)/$count  $($Packages.Item($i).Title)"}
                } catch {}
                $elapsed=$watch.Elapsed.ToString('hh\:mm\:ss')
                Write-Progress -Id 72 -ParentId 71 -Activity $activity -Status "$elapsed   $caption" -PercentComplete $pct -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 350
            }
            if ($install) {return $Agent.EndInstall($job)}
            return $Agent.EndDownload($job)
        } finally {
            if ($job) {try {if ($job.IsCompleted) {[void]$job.CleanUp()}} catch {}}
            Write-Progress -Id 72 -ParentId 71 -Activity $activity -Completed -ErrorAction SilentlyContinue
        }
    }
    function Write-ItadDeferred($Package,$Reason) {
        Show-ItadText "Deferred | $($Package.Title) | $Reason" Yellow
        Add-ItadTrace 'DriverDeferred' @{UpdateId=[string]$Package.Identity.UpdateID;Reason=$Reason}
    }
    function Set-ItadWuPromptMode($Installer,[bool]$AllowPrompts,[bool]$PreferQuiet) {
        # Source prompts and ForceQuiet are independent WUA options. Some COM
        # clients may not expose IUpdateInstaller2; retain the ordinary native
        # install path if the quiet setting is unavailable.
        $requestedQuiet=$PreferQuiet -and -not $AllowPrompts
        $source='Unverified';$quiet='Unverified'
        try {
            $Installer.AllowSourcePrompts=$AllowPrompts
            if ($Installer.AllowSourcePrompts -is [bool]) {$source=[string]$Installer.AllowSourcePrompts}
        } catch {}
        try {
            $Installer.ForceQuiet=$requestedQuiet
            if ($Installer.ForceQuiet -is [bool]) {$quiet=[string]$Installer.ForceQuiet}
        } catch {}
        # If setting throws but the getter is usable, record the actual state.
        if ($quiet -eq 'Unverified') {try {if ($Installer.ForceQuiet -is [bool]) {$quiet=[string]$Installer.ForceQuiet}} catch {}}
        if ($source -eq 'Unverified') {try {if ($Installer.AllowSourcePrompts -is [bool]) {$source=[string]$Installer.AllowSourcePrompts}} catch {}}
        $mode=[pscustomobject]@{AllowPrompts=$AllowPrompts;RequestedQuiet=$requestedQuiet;SourcePrompts=$source;ForceQuiet=$quiet}
        Add-ItadTrace DriverPromptMode $mode
        return $mode
    }
    function Test-ItadWuPromptFallback($Hex,$PromptMode,[bool]$AlreadyInteractive) {
        if ($AlreadyInteractive) {return $false}
        # CANREQUIREINPUT is an explicit input requirement. DOESNOTSUPPORTACTION
        # can mean quiet installation is unsupported only if quiet was enabled.
        return ($Hex -eq '8024200A' -or ($Hex -eq '80242004' -and $PromptMode.ForceQuiet -eq 'True'))
    }
    function Invoke-ItadRepairQueue($Selected,$Session,$Installer,$Target,$Devices) {
        $regular=@()
        $singles=@()
        $promptable=0
        $unknownBehavior=0
        $manual=0
        foreach ($u in $Selected) {
            if (-not (Test-ItadHardwareOffer $u)) {Write-ItadDeferred $u 'Firmware or unsupported class';$manual++;continue}
            $mode=Get-ItadInstallMode $u
            if ($mode -eq 'Interactive') {$promptable++}
            if ($mode -eq 'Unknown') {$unknownBehavior++}
            if ($mode -eq 'Batch') {$regular+=$u} else {$singles+=$u}
            $review=Get-ItadQuickInfo $u $Devices
            $flag=if ($review.Rank -eq 0) {'WU only'} else {$review.Label}
            Show-ItadText "$(Get-ItadInstallModeLabel $mode) | $flag | $($u.Title) | $($u.DriverHardwareID)" Cyan
        }
        $total=$regular.Count+$singles.Count
        Show-ItadText "$($regular.Count) batch   $($singles.Count) individual ($promptable may prompt, $unknownBehavior unknown behavior)   $manual excluded" Yellow
        if (-not $total) {return}
        if ($promptable -or $unknownBehavior) {
            Show-ItadText 'Windows Update attempts these individually and unattended first. If WUA explicitly needs input or rejects quiet mode, it may retry that failed package once with prompts allowed. Stay at the bench. No forced install or policy bypass.' Yellow
        }
        if ((Read-Host "Install $total package(s), including individual attempts, then rerun QA? [y/N]") -ne 'y') {return}
        $ready=@()
        $needed=New-Object -ComObject Microsoft.Update.UpdateColl
        foreach ($u in ($regular+$singles)) {
            try {
                if (-not $u.EulaAccepted) {
                    Write-Host $u.Title
                    Write-Host $u.EulaText
                    if ((Read-Host 'Authorized to accept these terms? [y/N]') -ne 'y') {Write-ItadDeferred $u 'Terms declined';continue}
                    $u.AcceptEula()
                }
                if (-not $u.IsDownloaded) {[void]$needed.Add($u)}
                $ready+=$u
                Add-ItadTrace 'DriverChosen' @{Target=$Target;UpdateId=[string]$u.Identity.UpdateID;Revision=$u.Identity.RevisionNumber;Downloaded=$u.IsDownloaded;Class=$u.DriverClass;Mode=(Get-ItadInstallMode $u)}
            } catch {Write-ItadDeferred $u 'Package preparation failed'}
        }
        $downloadOK=@{}
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $done=0
        $success=0
        $failed=0
        try {
            Show-ItadQueue 0 $total 'Preparing packages'
            if ($needed.Count) {
                Write-Host "Downloading $($needed.Count) package(s)..."
                try {
                    $download=$Session.CreateUpdateDownloader()
                    $download.Updates=$needed
                    $dr=Invoke-ItadWuTask $download 'Download' $needed
                    [void](Read-ItadPackageResults 'Download' $dr $needed $timer)
                    for ($i=0;$i -lt $needed.Count;$i++) {
                        if ($dr.GetUpdateResult($i).ResultCode -eq 2) {$downloadOK[$needed.Item($i).Identity.UpdateID]=$true}
                    }
                } catch {
                    Write-ItadWuResult 'Download' -1 $_.Exception.GetBaseException().HResult $timer.Elapsed.TotalSeconds.ToString('F1')
                    Write-Host 'Checking which packages are already downloaded.' -ForegroundColor Yellow
                }
            }
            $groups=[Collections.Queue]::new()
            $batch=@()
            $solo=@()
            foreach ($u in $ready) {
                if (-not ($u.IsDownloaded -or $downloadOK[$u.Identity.UpdateID])) {Write-ItadDeferred $u 'Download incomplete';continue}
                if ((Get-ItadInstallMode $u) -eq 'Batch') {$batch+=$u} else {$solo+=$u}
            }
            if ($batch.Count) {$groups.Enqueue(@{Packages=$batch;Interactive=$false})}
            foreach ($u in $solo) {$groups.Enqueue(@{Packages=@($u);Interactive=$false})}
            $done=$total-$batch.Count-$solo.Count
            while ($groups.Count) {
                $block=Get-ItadInstallBlock $Installer ($benchDriverRestart -or $qaSession.DriverReboot)
                if ($block) {
                    while ($groups.Count) {foreach ($u in $groups.Dequeue().Packages) {Write-ItadDeferred $u $block}}
                    break
                }
                $entry=$groups.Dequeue()
                $group=@($entry.Packages)
                $interactive=[bool]$entry.Interactive
                # Known noninteractive packages keep the ordinary WUA path with source
                # prompts off. Potentially interactive/unknown packages try ForceQuiet
                # first where supported, avoiding an unnecessary installer window.
                $preferQuiet=($group.Count -eq 1 -and (Get-ItadInstallMode $group[0]) -in 'Interactive','Unknown')
                $promptMode=Set-ItadWuPromptMode $Installer $interactive $preferQuiet
                if ($interactive -and ($promptMode.ForceQuiet -eq 'True' -or $promptMode.SourcePrompts -eq 'False')) {
                    Write-ItadDeferred $group[0] 'Could not enable interactive installer options. Use Windows Update Settings or vendor installer.'
                    $failed++;$done++
                    continue
                }
                if ($interactive) {
                    Show-ItadText "Windows Update requested interaction for $($group[0].Title). Allowing its native installer prompts; watch this machine." Yellow
                    Add-ItadTrace DriverInteractiveAttempt @{UpdateId=[string]$group[0].Identity.UpdateID;PromptMode=$promptMode}
                }
                $updates=New-Object -ComObject Microsoft.Update.UpdateColl
                foreach ($u in $group) {[void]$updates.Add($u)}
                $Installer.Updates=$updates
                $timer.Restart()
                Show-ItadQueue $done $total "Installing $($updates.Count) package(s)"
                Write-Host "Installing $($updates.Count) package(s). Keep the machine powered on."
                $qaSession.RepairAttempt=$true
                try {
                    $installed=Invoke-ItadWuTask $Installer 'Install' $updates
                } catch {
                    $hr=$_.Exception.GetBaseException().HResult
                    Write-ItadWuResult 'Install' -1 $hr $timer.Elapsed.TotalSeconds.ToString('F1')
                    if (('{0:X8}' -f $hr) -eq '80240019' -and $updates.Count -gt 1) {
                        Write-Host 'Windows reported an exclusive conflict. Retrying this group individually.' -ForegroundColor Yellow
                        foreach ($u in $group) {$groups.Enqueue(@{Packages=@($u);Interactive=$false})}
                        continue
                    }
                    $hex='{0:X8}' -f $hr
                    if ($updates.Count -eq 1 -and (Test-ItadWuPromptFallback $hex $promptMode $interactive)) {
                        # A single, uncompleted package was explicitly rejected; let
                        # remaining unattended work finish before the interactive retry.
                        $groups.Enqueue(@{Packages=@($group[0]);Interactive=$true})
                        Add-ItadTrace DriverInteractiveDeferred @{UpdateId=[string]$group[0].Identity.UpdateID;HResult=$hex;Source='Call'}
                        Show-ItadText 'Unattended invocation rejected. Queued one prompt-enabled retry.' Yellow
                        continue
                    }
                    if ($updates.Count -eq 1 -and $hex -in '80240017','80240020','80240043','80242004','8024200A') {
                        Show-ItadText "Individual attempt failed: $($group[0].Title). $(Get-ItadWuHint $hex)" Yellow
                        Add-ItadTrace DriverIndividualFailed @{UpdateId=[string]$group[0].Identity.UpdateID;HResult=$hex}
                        $failed++;$done++
                        Show-ItadQueue $done $total "$success succeeded, $failed failed or partial"
                        continue
                    }
                    foreach ($u in $group) {Write-ItadDeferred $u "Install call failed (0x$hex). $(Get-ItadWuHint $hex)"}
                    # Other exceptions may mean the installer or servicing state is uncertain.
                    # Do not retry blindly or enqueue more work after a shared failure.
                    break
                }
                [void](Read-ItadPackageResults 'Install' $installed $updates $timer)
                for ($i=0;$i -lt $updates.Count;$i++) {
                    $one=$installed.GetUpdateResult($i)
                    $code='{0:X8}' -f $one.HResult
                    if ($one.ResultCode -eq 2) {$success++;$done++;continue}
                    if ($one.ResultCode -eq 4 -and -not $qaSession.DriverReboot -and
                        (Test-ItadWuPromptFallback $code $promptMode $interactive)) {
                        $u=$updates.Item($i)
                        $groups.Enqueue(@{Packages=@($u);Interactive=$true})
                        Add-ItadTrace DriverInteractiveDeferred @{UpdateId=[string]$u.Identity.UpdateID;HResult=$code;Source='PerPackage'}
                        Show-ItadText "Unattended attempt rejected for $($u.Title). Queued one prompt-enabled retry." Yellow
                        continue
                    }
                    # Success, partial, aborted and unrelated failures are never reinstalled
                    # merely to show a UI. A restart also takes precedence over any retry.
                    $failed++;$done++
                }
                Show-ItadQueue $done $total "$success succeeded, $failed failed or partial"
            }
        } finally {
            Write-Progress -Id 71 -Activity 'Driver repair' -Completed -ErrorAction SilentlyContinue
            $deferred=$Selected.Count-$success-$failed
            Show-ItadText "Repair | $success installed | $failed failed or partial | $deferred deferred" Cyan
            Add-ItadTrace 'DriverSummary' @{Succeeded=$success;FailedOrPartial=$failed;Deferred=$deferred;Reboot=[bool]$qaSession.DriverReboot}
            if ($qaSession.DriverReboot) {Write-Host 'Driver requested restart. Restart and rescan for remaining packages.' -ForegroundColor Yellow}
        }
    }
    function Get-ItadQuickInfo($Offer,$Devices) {
        $id=([string]$Offer.DriverHardwareID).Trim()
        $class=([string]$Offer.DriverClass).Trim()
        $family=([string]$Offer.Title -replace '\s*[- ]?\d+(?:\.\d+){1,3}\s*$','').Trim()
        $groups=@("$class|$id")
        if (-not $id) {$groups=@("$class|title:$family")}
        $names=@()
        $problem=$false; $unrelated=$false
        $rank=0
        for ($j=0;$j -lt $Devices.Count;$j++) {
            $dev=$Devices[$j]
            if (-not $id) {break}
            if ($dev.HardwareID -contains $id) {$rank=2}
            elseif ($dev.CompatibleID -contains $id) {$rank=[math]::Max($rank,1)}
            else {continue}
            $groups+="$class|device:$j"
            $names+=[string]$dev.Name
            if ($dev.PNPClass -in 'Display','Monitor','Media','Camera','AudioEndpoint' -or $dev.CompatibleID -match '^PCI\\CC_(03|01|0403|0200)') {$unrelated=$true}
            if ($dev.ConfigManagerErrorCode -gt 0 -or $dev.Name -match 'Unknown device|Network Controller|Other device') {$problem=$true}
        }
        $desc="$($Offer.Title) $($Offer.DriverModel) $($names -join ' ')"
        $label='Unknown'
        if ($problem) {$label='Problem device'}
        elseif ($rank -gt 0 -and $class -in 'Bluetooth','Net') {$label='Radio / network'}
        elseif ($Offer.AutoSelectOnWebSites -eq $true) {$label='WU automatic'}
        $radio=$class -eq 'Bluetooth' -or "$($Offer.Title) $($Offer.DriverModel)" -match 'Bluetooth|Wi[ -]?Fi|WLAN|802\.11|Wireless[- ](AC|AX|N|LAN)'
        # A generic Network Controller can have no driver/class name; use its matched PCI class.
        if ($rank -gt 0 -and $class -in 'Net','OtherHardware','Unknown') {
            foreach ($dev in $Devices) {
                if ($id -and ($dev.HardwareID -contains $id -or $dev.CompatibleID -contains $id) -and $dev.CompatibleID -match '^PCI\\CC_0280') {$radio=$true;break}
            }
        }
        $mode=Get-ItadInstallMode $Offer
        $hard=''
        if (-not (Test-ItadHardwareOffer $Offer)) {$hard='Firmware or unsupported class'}
        # Interactive and unreadable behavior is reviewable, not automatically excluded.
        $skip=$hard
        if (-not $hard) {
            if ($class -in 'Display','Media','Camera','Image','AudioEndpoint','HIDClass','Sensor') {$skip="Outside A - $class"}
            elseif ($id -match '^(HDAUDIO|DISPLAY|MONITOR|BTHENUM|BTHLEDEVICE)\\|^PCI\\CC_(03|01|0403|0200)') {$skip='Outside A - peripheral or wired'}
            elseif ($radio) {$label='Wireless'}
            elseif ($unrelated) {$skip='Outside A - unrelated device'}
            elseif ($desc -match 'display|graphics|geforce|radeon|nvidia|monitor|audio|sound|realtek hd|speaker|microphone|camera|webcam|imaging|printer|fingerprint|biometric|touchpad|keyboard|mouse|touchscreen|pen input|card reader|ethernet|gigabit|\bGbE\b|\bLAN controller\b|WWAN|cellular|storage controller|\bRAID\b|\bNVMe\b|\bSATA\b') {$skip="Outside A - $($Matches[0])"}
            if (-not $id) {$label+=' / no target ID'}
            if ($mode -ne 'Batch') {$label+=' / '+(Get-ItadInstallModeLabel $mode)}
        }
        $date=0L
        try {if ($Offer.DriverVerDate) {$date=([datetime]$Offer.DriverVerDate).Date.Ticks}} catch {}
        $version=[version]'0.0'
        if ($Offer.Title -match '(?<![\d.])(\d+(?:\.\d+){1,3})\s*$') {
            try {$version=[version]$Matches[1]} catch {}
        }
        [pscustomobject]@{Groups=$groups;Hard=$hard;Mode=$mode;Skip=$skip;Label=$label;Rank=$rank;Date=$date;Version=$version;Auto=[bool]$Offer.AutoSelectOnWebSites}
    }
    function Set-ItadQuickSelection($View,$Rows,$Preset='A') {
        $View.Preset=$Preset
        $View.Why=@{}
        $View.Marked.Clear()
        $taken=@{}
        $unknown=0
        $individual=0
        $mayPrompt=0
        $eligible=@(for ($i=0;$i -lt $Rows.Count;$i++) {
            $q=$Rows[$i].Quick
            $reason=if ($Preset -eq 'X') {$q.Hard} else {$q.Skip}
            if ($reason) {$View.Why[$i]=$reason}
            if ($q -and -not $reason) {
                [pscustomobject]@{Index=$i;Date=$q.Date;Version=$q.Version;Rank=$q.Rank;Auto=$q.Auto}
            }
        })
        $sorted=@($eligible | Sort-Object -Property @{Expression='Date';Descending=$true},@{Expression='Version';Descending=$true},@{Expression='Rank';Descending=$true},@{Expression='Auto';Descending=$true},Index)
        foreach ($item in $sorted) {
            $q=$Rows[$item.Index].Quick
            $duplicate=$q.Groups | Where-Object {$taken.ContainsKey($_)} | Select-Object -First 1
            if ($duplicate) {$View.Why[$item.Index]="Overlap with #$($taken[$duplicate])";continue}
            foreach ($g in $q.Groups) {$taken[$g]=$item.Index+1}
            $View.Marked[$item.Index]=$true
            if ($q.Label -like 'Unknown*' -or $q.Mode -eq 'Unknown') {$unknown++}
            if ($q.Mode -ne 'Batch') {$individual++}
            if ($q.Mode -eq 'Interactive') {$mayPrompt++}
        }
        foreach ($i in $View.Why.Keys) {
            Add-ItadTrace DriverSkip @{Preset=$Preset;Index=$i+1;Reason=$View.Why[$i];Title=$Rows[$i].Title}
        }
        $View.Note="$Preset picked $($View.Marked.Count) | $individual solo ($mayPrompt may prompt) | $($eligible.Count-$View.Marked.Count) overlaps | $($Rows.Count-$eligible.Count) excluded"
        if (-not $View.Marked.Count) {
            $common=@($View.Why.Values | Group-Object | Sort-Object Count -Descending | Select-Object -First 2 | ForEach-Object {"$($_.Count)x $($_.Name)"})
            if ($common.Count) {$View.Note="No picks: "+($common -join '; ')+'. Inspect reasons or use N.'}
        }
    }
    function Test-ItadOverlap($Left,$Right) {
        foreach ($g in $Left.Quick.Groups) {if ($Right.Quick.Groups -contains $g) {return $true}}
        return ($Left.Id -and $Right.Id -and $Left.Group -eq $Right.Group)
    }
    function Get-ItadPickerRows($Offers,$DeviceNames,$Hardware=@()) {
        for ($i=0; $i -lt $Offers.Count; $i++) {
            $offer=$Offers[$i]
            $size='Size unknown'
            try {
                if ($offer.IsDownloaded) {$size='Cached'}
                elseif ($offer.MaxDownloadSize -gt 0) {$size=('{0:N1} MB' -f ($offer.MaxDownloadSize / 1MB))}
            } catch {}
            [pscustomobject]@{
                Title=[string]$offer.Title; Class=[string]$offer.DriverClass
                Device=[string]$DeviceNames[$i]; Id=[string]$offer.DriverHardwareID
                Group="$($offer.DriverClass)|$($offer.DriverHardwareID)"
                Quick=Get-ItadQuickInfo $offer $Hardware
                Date=[string]$offer.DriverVerDate; Size=$size
            }
        }
    }
    function Update-ItadPicker($View,$Rows,$Key) {
        $last=$Rows.Count-1
        $idx=$View.Index
        if ($Key -notin 'UpArrow','DownArrow','PageUp','PageDown','Home','End') {$View.Note=''}
        switch ($Key) {
            'UpArrow' {$View.Index=[Math]::Max(0,$idx-1)}
            'DownArrow' {$View.Index=[Math]::Min($last,$idx+1)}
            'PageUp' {$View.Index=[Math]::Max(0,$idx-$View.Page)}
            'PageDown' {$View.Index=[Math]::Min($last,$idx+$View.Page)}
            'Home' {$View.Index=0}
            'End' {$View.Index=$last}
            'A' {Set-ItadQuickSelection $View $Rows}
            'X' {Set-ItadQuickSelection $View $Rows X}
            'C' {$View.Marked.Clear();$View.Why=@{}}

            'Spacebar' {
                if ($Rows[$idx].Quick.Hard) {$View.Note=$Rows[$idx].Quick.Hard;break}
                $View.Why=@{}
                if ($View.Marked.ContainsKey($idx)) {$View.Marked.Remove($idx)}
                else {
                    foreach ($old in @($View.Marked.Keys)) {
                        if (Test-ItadOverlap $Rows[$old] $Rows[$idx]) {
                            $View.Marked.Remove($old)
                            $View.Note="Replaced competing package #$($old+1)."
                        }
                    }
                    $View.Marked[$idx]=$true
                }
            }
            'Enter' {
                if ($View.Marked.Count) {$View.Action='Review'}
                else {$View.Note='Select a package with Space first.'}
            }
            'Escape' {$View.Action='Back'}
            'N' {$View.Action='Numbers'}
        }
        if ($View.Index -lt $View.Top) {$View.Top=$View.Index}
        if ($View.Index -ge $View.Top+$View.Page) {$View.Top=$View.Index-$View.Page+1}
    }
    function New-ItadPickerLine($Text,$Width,$Color='Gray',$Focus=$false) {
        $line=([string]$Text -replace '[\x00-\x1f\x7f]',' ')
        if ($line.Length -gt $Width) {$line=$line.Substring(0,$Width-3)+'...'}
        [pscustomobject]@{Text=$line.PadRight($Width);Color=$(if ($Focus) {'White'} else {$Color});Background=$(if ($Focus) {'DarkBlue'} else {''})}
    }
    function Get-ItadPickerFrame($View,$Rows,$Width) {
        $row=$Rows[$View.Index]
        New-ItadPickerLine ("  DRIVERS   {0}/{1}   |   {2} selected" -f ($View.Index+1),$Rows.Count,$View.Marked.Count) $Width Cyan
        for ($i=$View.Top;$i -lt $View.Top+$View.Page;$i++) {
            if ($i -ge $Rows.Count) {New-ItadPickerLine '' $Width;continue}
            $active=$i -eq $View.Index
            $pointer=if ($active) {'>'} else {' '}
            $check=if ($View.Marked.ContainsKey($i)) {'[x]'} else {'[ ]'}
            $color=if ($Rows[$i].Quick.Hard) {'DarkGray'} elseif ($View.Marked.ContainsKey($i)) {'Green'} else {'Gray'}
            $prefix='{0} {1} {2,2}  ' -f $pointer,$check,($i+1)
            $size='  '+$Rows[$i].Size.PadLeft(12)
            $room=$Width-$prefix.Length-$size.Length
            $title=$Rows[$i].Title
            if ($title.Length -gt $room) {$title=$title.Substring(0,$room-3)+'...'}
            New-ItadPickerLine ($prefix+$title.PadRight($room)+$size) $Width $color $active
        }
        $label=if ($View.Marked.ContainsKey($View.Index)) {$row.Quick.Label} elseif ($View.Why -and $View.Why[$View.Index]) {$View.Why[$View.Index]} elseif ($row.Quick.Skip) {$row.Quick.Skip} else {$row.Quick.Label}
        New-ItadPickerLine "  $label | $($row.Class) | $($row.Device)" $Width Cyan
        New-ItadPickerLine "  $($row.Id) | $($row.Date)" $Width
        New-ItadPickerLine "  $($row.Title)" $Width White
        New-ItadPickerLine "  $($View.Note)" $Width Yellow
        New-ItadPickerLine '  A Best+unknown  X All eligible  Space toggle  C clear' $Width Cyan
        New-ItadPickerLine '  Up/Down  PgUp/PgDn  Enter review  Esc back  N numbers' $Width Cyan
    }
    function Get-ItadPickerChangedRows($Previous,$Current) {
        for ($i=0;$i -lt $Current.Count;$i++) {
            if ($i -ge $Previous.Count -or $Previous[$i].Text -cne $Current[$i].Text -or
                $Previous[$i].Color -ne $Current[$i].Color -or $Previous[$i].Background -ne $Current[$i].Background) {$i}
        }
    }
    function Read-ItadPicker($Offers,$DeviceNames,$Hardware=@(),$QuickRun=$false) {
        $rows=@(Get-ItadPickerRows $Offers $DeviceNames $Hardware)
        if (-not $rows.Count) {return ''}
        $v=@{Index=0;Top=0;Marked=@{};Action='';Note='';Why=@{}}
        foreach ($r in $rows) {
            Add-ItadTrace DriverOffer @{Title=$r.Title;Class=$r.Class;HardwareID=$r.Id;Date=$r.Date;Size=$r.Size;MatchRank=$r.Quick.Rank;Mode=$r.Quick.Mode;ExcludedA=$r.Quick.Skip;ExcludedX=$r.Quick.Hard}
        }
        if ($QuickRun) {
            Set-ItadQuickSelection $v $rows
            Show-ItadText $v.Note Yellow
            if ($v.Marked.Count) {return ((@($v.Marked.Keys | Sort-Object | ForEach-Object {$_+1})) -join ',')}
            Write-Host 'No quick picks. Inspect reasons or use X for wider selection.'
        }
        $top=$null;$height=0;$cursorSaved=$false;$colorsSaved=$false;$pickerFallback=$false
        try {
            if ($Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
                $width=[Math]::Min(110,[Console]::WindowWidth-2)
                $v.Page=[Math]::Min([int]$rows.Count,[Math]::Min(12,[Console]::WindowHeight-9))
                if ($width -ge 44 -and $v.Page -ge 1) {
                    $height=$v.Page+7
                    $winWidth=[Console]::WindowWidth
                    $winHeight=[Console]::WindowHeight
                    $foreground=[Console]::ForegroundColor;$background=[Console]::BackgroundColor
                    $colorsSaved=$true
                    # Hide the cursor for the entire picker session, not on every keypress.
                    $cursor=[Console]::CursorVisible;$cursorSaved=$true
                    [Console]::CursorVisible=$false
                    for ($j=0;$j -lt $height;$j++) {[Console]::WriteLine()}
                    $top=[Console]::CursorTop-$height
                    if ($top -lt 0) {throw 'No cursor positioning.'}
                    $previous=@()
                    while (-not $v.Action) {
                        if ([Console]::WindowWidth -ne $winWidth -or [Console]::WindowHeight -ne $winHeight -or $top+$height -ge [Console]::BufferHeight) {throw 'Console was resized.'}
                        $frame=@(Get-ItadPickerFrame $v $rows $width)
                        foreach ($i in @(Get-ItadPickerChangedRows $previous $frame)) {
                            $line=$frame[$i]
                            [Console]::SetCursorPosition(0,$top+$i)
                            [Console]::ForegroundColor=[ConsoleColor]$line.Color
                            [Console]::BackgroundColor=if ($line.Background) {[ConsoleColor]$line.Background} else {$background}
                            [Console]::Write($line.Text)
                        }
                        $previous=$frame
                        $key=[Console]::ReadKey($true).Key.ToString()
                        Update-ItadPicker $v $rows $key
                        if ($key -in 'UpArrow','DownArrow','PageUp','PageDown','Home','End') {
                            # Merge queued navigation repeats into one frame; process action keys once.
                            Start-Sleep -Milliseconds 20
                            for ($n=0;$n -lt 64 -and -not $v.Action -and [Console]::KeyAvailable;$n++) {
                                $key=[Console]::ReadKey($true).Key.ToString()
                                Update-ItadPicker $v $rows $key
                                if ($key -notin 'UpArrow','DownArrow','PageUp','PageDown','Home','End') {break}
                            }
                        }
                    }
                    if ($v.Action -eq 'Back') {return ''}
                    if ($v.Action -eq 'Review') {return ((@($v.Marked.Keys | Sort-Object | ForEach-Object {$_+1})) -join ',')}
                }
            }
        } catch {$pickerFallback=$true}
        finally {
            if ($colorsSaved) {
                try {[Console]::ForegroundColor=$foreground;[Console]::BackgroundColor=$background} catch {}
            }
            if ($null -ne $top -and $top -ge 0) {
                try {[Console]::SetCursorPosition(0,[math]::Min([Console]::BufferHeight-1,$top+$height))} catch {}
            }
            if ($cursorSaved) {try {[Console]::CursorVisible=$cursor} catch {}}
        }
        if ($pickerFallback) {Write-Host 'Switching to numbered input.' -ForegroundColor Yellow}
        for ($i=0;$i -lt $rows.Count;$i++) {
            $r=$rows[$i]
            $check=if ($v.Marked.ContainsKey($i)) {'[x]'} else {'[ ]'}
            Show-ItadText "$check [$($i+1)] $($r.Title) | $($r.Size)" Cyan
            Show-ItadText "$($r.Class) | $($r.Device) | $($r.Date) | $($r.Id) | $(Get-ItadInstallModeLabel $r.Quick.Mode) | $($r.Quick.Skip)"
        }
        while ($true) {
            $prompt=if ($v.Marked.Count) {'  [A] Best + unknown, [X] All eligible, numbers; [Y] Review marked; Enter back'} else {'  [A] Best + unknown, [X] All eligible or numbers e.g. 1,3; Enter back'}
            $answer=Read-Host $prompt
            if ($answer -eq 'Y' -and $v.Marked.Count) {return ((@($v.Marked.Keys | Sort-Object | ForEach-Object {$_+1})) -join ',')}
            if ($answer -in 'A','X') {
                Set-ItadQuickSelection $v $rows $answer
                foreach ($i in $v.Why.Keys) {Write-Host "Skipped #$($i+1) $($v.Why[$i])"}
                Show-ItadText $v.Note Yellow
                if ($v.Marked.Count) {return ((@($v.Marked.Keys | Sort-Object | ForEach-Object {$_+1})) -join ',')}
                continue
            }
            return $answer
        }
    }
    function Select-ItadPackages($Choices,$Pick,$Hardware=@()) {
        if (-not $Pick) {return}
        $order=@()
        $seen=@{}
        foreach ($n in ($Pick -split ',')) {
            $n=$n.Trim()
            if ($n -notmatch '^[1-9][0-9]{0,3}$' -or [int]$n -gt $Choices.Count) {Write-Host 'Invalid package number.';return}
            $u=$Choices[([int]$n-1)]
            $q=Get-ItadQuickInfo $u $Hardware
            if ($q.Hard) {Write-Host "Package $n excluded: $($q.Hard)";return}
            foreach ($key in $q.Groups) {
                if ($seen[$key]) {Write-Host 'Choose one package per class and device to avoid competing versions.';return}
                $seen[$key]=$true
            }
            $order+=$u
        }
        $order | Sort-Object {switch ($_.DriverClass) {'Extension' {1} 'SoftwareComponent' {2} default {0}}}
    }
    function Read-ItadPackageResults($Phase,$Outcome,$Packages,$Timer) {
        $isInstall=$Phase -eq 'Install'
        $t=$Timer.Elapsed.TotalSeconds.ToString('F1')
        if ($isInstall -and $Outcome.RebootRequired) {$qaSession.DriverReboot=$true}
        Write-ItadWuResult "$Phase overall" $Outcome.ResultCode $Outcome.HResult $t ($isInstall -and $Outcome.RebootRequired)
        $ok=$Outcome.ResultCode -eq 2
        for ($i=0;$i -lt $Packages.Count;$i++) {
            $u=$Packages.Item($i)
            $one=$Outcome.GetUpdateResult($i)
            if ($one.ResultCode -ne 2) {$ok=$false}
            $restart=$isInstall -and $one.RebootRequired
            if ($restart) {$qaSession.DriverReboot=$true}
            Write-Host "$($u.Title)   Restart=$restart"
            Write-ItadWuResult "$Phase $($u.Identity.UpdateID)" $one.ResultCode $one.HResult $t $restart
        }
        return $ok
    }
    function Test-ItadHardwareOffer($Offer) {
        if ($Offer.DriverClass -notin 'Net','Bluetooth','Extension','SoftwareComponent','System','USB','HIDClass','Media','Display','Camera','Image','Sensor','AudioEndpoint','Unknown','OtherHardware') {return $false}
        return ($Offer.Title -notmatch 'Firmware|\bBIOS\b|UEFI|System Firmware' -and $Offer.DriverHardwareID -notmatch '^UEFI\\')
    }
    function Get-ItadDriverMatch($Offer,$Devices,$Target) {
        $id=([string]$Offer.DriverHardwareID).Trim()
        if (-not $id -or $id -notmatch '^(PCI\\VEN_|USB\\VID_|ACPI\\|UART\\)') {return}
        $cls=[string]$Offer.DriverClass
        if ($Target -eq 'B' -and $cls -notin 'Bluetooth','OtherHardware','Unknown') {return}
        if ($Target -eq 'W' -and $cls -notin 'Net','OtherHardware','Unknown') {return}
        foreach ($dev in $Devices) {
            if ($dev.HardwareID -notcontains $id -and $dev.CompatibleID -notcontains $id) {continue}
            $isBt=$dev.PNPClass -eq 'Bluetooth' -or $dev.CompatibleID -match '^USB\\Class_E0&SubClass_01&Prot_01' -or ($id -match '^USB\\VID_' -and $Offer.Title -match 'Bluetooth' -and $dev.ConfigManagerErrorCode -ne 0)
            $isWifi=$dev.Name -match 'Wireless|Wi[ -]?Fi|WLAN|802\.11' -or $dev.CompatibleID -match '^PCI\\CC_0280' -or ($Offer.Title -match 'Wi[ -]?Fi|WLAN|802\.11' -and $dev.ConfigManagerErrorCode -ne 0)
            if (($Target -eq 'B' -and $isBt) -or ($Target -eq 'W' -and $isWifi -and -not $isBt -and $dev.Name -notmatch 'Ethernet|WWAN|Cellular')) {return $dev}
        }
    }
    function Get-ItadInstallBlock($Installer,$Pending) {
        if ($Pending) {return 'Driver installation already requested a restart. Restart and retest.'}
        if ($Installer.IsBusy) {return 'Another installation is running. Wait for it to finish and retry.'}
        if ($Installer.RebootRequiredBeforeInstallation) {return 'Windows Update requires a restart before another installation.'}
        return ''
    }
    function Get-ItadWuHint($Hex) {
        switch ($Hex) {
            '80240016' {return 'Another installation or a required restart blocked setup.'}
            '80240017' {return 'No longer applicable. Refresh the driver search.'}
            '80240019' {return 'Exclusive package conflict. Attempt individually.'}
            '80240020' {return 'Windows requires an interactive user for this package. Try Windows Update/vendor installer from audit mode.'}
            '80240043' {return 'Windows Update UI unavailable in this context. Retry from audit mode if appropriate.'}
            '80242004' {return 'Update handler does not support this action (may reject forced quiet). Use the vendor driver or Windows Update UI if the normal attempt fails.'}
            '8024200A' {return 'Windows Update reports that the package requires user input.'}
            '80242007' {return 'Installer exceeded its time limit. Review servicing and retry after checking status.'}
            '80240024' {return 'No updates available.'}
            '80240032' {return 'Search criteria rejected.'}
            '8024402C' {return 'Check DNS and proxy.'}
            '80072EE2' {return 'Network timeout. Check connectivity before retrying.'}
            '80072EE7' {return 'Name resolution failed.'}
            '80070070' {return 'Insufficient disk space.'}
            '80070005' {return 'Access denied. Check policy and elevation.'}
            default {return ''}
        }
    }
    function Write-ItadWuResult($Phase,$Code,$Hr,$Seconds,$Reboot=$false) {
        $hex=if ($null -eq $Hr) {'Unavailable'} else {'{0:X8}' -f $Hr}
        $label=switch ([int]$Code) {0 {'Not started'} 1 {'In progress'} 2 {'Succeeded'} 3 {'Succeeded with errors'} 4 {'Failed'} 5 {'Aborted'} default {'Exception'}}
        $display=if ($null -eq $Hr) {''} else {"0x$hex"}
        Write-Host "$Phase   $label   $display   $Seconds s   $(Get-ItadWuHint $hex)" 
        Add-ItadTrace 'DriverResult' @{Phase=$Phase;Result=$label;HResult=$hex;Seconds=$Seconds;Restart=[bool]$Reboot}
    }
    function Show-ItadRecentDrivers($Searcher,$Pending) {
        try {
            $n=[math]::Min(60,[int]$Searcher.GetTotalHistoryCount())
            if ($n -le 0) {return}
            $recent=@($Searcher.QueryHistory(0,$n) | Where-Object {
                $_.Operation -eq 1 -and $_.Date -ge (Get-Date).AddDays(-7) -and $_.Title -match 'Bluetooth|WLAN|Wi[ -]?Fi|Wireless|802\.11| - Net - '
            } | Select-Object -First 6)
            foreach ($entry in $recent) {
                $status=switch ([int]$entry.ResultCode) {2 {'Installed'} 3 {'Partial'} 4 {'Failed'} 5 {'Aborted'} default {'Unconfirmed'}}
                Show-ItadText "  $($entry.Date) | $status | $($entry.Title)"
                Add-ItadTrace DriverHistory @{Title=$entry.Title;Date=[string]$entry.Date;Result=$status;RestartState=$Pending.State}
            }
        } catch {Add-ItadTrace DriverHistory @{Status='Unavailable'}}
    }
    function Repair-Radios {
        $phase='Inventory'
        $timer=[Diagnostics.Stopwatch]::StartNew()
        try {
            Show-ItadSection 'DRIVER REPAIR'
            Show-Row 'Wi-Fi' $w -Full
            Show-Row 'Bluetooth' $b -Full
            Show-ItadText 'For a quiet Bluetooth scan, try a device in pairing mode and recheck first.'
            Show-ItadKeys @('Q Quick online repair','W Wi-Fi','B Bluetooth','H Hardware + extensions','S Windows Update Settings','Enter Back')
            $target=Read-Host '  Scope'
            if ($target -eq 'S') {Open-ItadWindowsUpdate;return}
            $quickRun=$target -eq 'Q'
            if ($quickRun) {$target='H'}
            if ($target -notin 'B','W','H') {return}
            $devices=@(Get-CimInstance Win32_PnPEntity -Filter 'Present=TRUE' -Property Name,HardwareID,CompatibleID,PNPClass,ConfigManagerErrorCode -OperationTimeoutSec 8 -ErrorAction Stop)
            foreach ($dev in $devices) {
                if (($dev.PNPClass -in 'Bluetooth','Net' -and $dev.HardwareID -match '^(USB|PCI|ACPI|UART)\\') -or ($dev.ConfigManagerErrorCode -and $dev.ConfigManagerErrorCode -ne 0)) {
                    Write-Host "$($dev.Name)   Device Manager code $($dev.ConfigManagerErrorCode)"
                    switch ([int]$dev.ConfigManagerErrorCode) {
                        22 {Show-ItadText 'Device disabled. Check Device Manager / firmware and enable if intended; a new driver alone may not resolve this.' Yellow}
                        28 {Show-ItadText 'No driver installed. Search online or use H for hardware + extensions.' Yellow}
                        10 {Show-ItadText 'Device cannot start. Try current matching driver, restart/retest; then inspect hardware.' Yellow}
                        43 {Show-ItadText 'Device reported a problem. Check driver, firmware and hardware.' Yellow}
                    }
                }
            }
            $session=New-Object -ComObject Microsoft.Update.Session
            $session.ClientApplicationID='ITAD Radio QA'
            $installer=$session.CreateUpdateInstaller()
            $pending=Get-RestartStatus
            if ($pending.State -ne 'OK') {Write-Host "Servicing   $($pending.Detail)"}
            $block=Get-ItadInstallBlock $installer $benchDriverRestart
            if ($block) {Write-Host "$block Search is still available." -ForegroundColor Yellow}
            if ($target -eq 'H') {Write-Host 'Broader Windows Update offers may be unrelated to the radio. Review every selection. Firmware and OS patches excluded.' -ForegroundColor Yellow}
            $searcher=$session.CreateUpdateSearcher()
            if ($pending.State -eq 'RESTART' -or $installer.RebootRequiredBeforeInstallation) {
                Show-ItadText 'Restart pending. Restart and retest first. History cannot identify which package needs restart.' Yellow
                Show-ItadRecentDrivers $searcher $pending
                if ($quickRun) {Write-Host 'Quick repair paused. Use H to inspect offers.';return}
            }
            $base="IsInstalled=0 and IsHidden=0 and Type='Driver'"
            $criteria="($base and DeploymentAction='Installation') or ($base and DeploymentAction='OptionalInstallation')"
            $search=$null
            while ($true) {
                $reuse=if ($search -and $search.ResultCode -eq 2 -and $target -ne 'H') {'  [H] Broaden last results instantly'} else {''}
                Show-ItadSection 'DRIVER SEARCH'
                $opts=@('C Cached','O Online + optional','S Windows Update Settings')
                if ($reuse) {$opts+='H Broaden last results'}
                $opts+='Enter Back'
                if ($quickRun) {$mode='O';$quickRun=$false;$fastPick=$true}
                else {$fastPick=$false;Show-ItadKeys $opts;$mode=Read-Host '  Search'}
                if ($mode -eq 'S') {Open-ItadWindowsUpdate;continue}
                if ($mode -eq 'H' -and $reuse) {
                    $target='H'
                    Write-Host 'Reusing search. Some offers may be unrelated to the radio. Review each one.' -ForegroundColor Yellow
                } else {
                    if ($mode -notin 'C','O') {return}
                    $searcher.Online=($mode -eq 'O')
                    $sourceMode=$mode
                    $phase="Search $mode"
                    $timer.Restart()
                    Write-Host 'Checking Windows Update driver offers...'
                    try {$search=$searcher.Search($criteria)}
                    catch {
                        if (('{0:X8}' -f $_.Exception.GetBaseException().HResult) -ne '80240032') {throw}
                        Write-Host 'Optional query rejected. Using default driver offers.'
                        $search=$searcher.Search($base)
                    }
                    Write-ItadWuResult $phase $search.ResultCode $null $timer.Elapsed.TotalSeconds.ToString('F1')
                    if ($search.ResultCode -ne 2) {
                        foreach ($warning in $search.Warnings) {Write-ItadWuResult 'Search warning' 3 $warning.HResult 0}
                        Write-Host 'Incomplete search. No installation attempted.'
                        continue
                    }
                }
                $choices=@()
                $deviceLabels=@()
                $seen=@{}
                foreach ($candidate in $search.Updates) {
                    $uid=[string]$candidate.Identity.UpdateID
                    if (-not $uid) {continue}
                    if (-not $seen.ContainsKey($uid) -or [int]$candidate.Identity.RevisionNumber -gt [int]$seen[$uid].Identity.RevisionNumber) {$seen[$uid]=$candidate}
                }
                foreach ($offer in $search.Updates) {
                    if (-not (Test-ItadHardwareOffer $offer)) {continue}
                    if ($target -eq 'H') {
                        $hw=[string]$offer.DriverHardwareID
                        $device=$devices | Where-Object {$hw -and ($_.HardwareID -contains $hw -or $_.CompatibleID -contains $hw)} | Select-Object -First 1
                        if (-not $device) {$device=[pscustomobject]@{Name='WU offer only. Local hardware match unverified'}}
                    } else {$device=Get-ItadDriverMatch $offer $devices $target}
                    $uid=[string]$offer.Identity.UpdateID
                    if (-not $device -or -not $seen.ContainsKey($uid) -or [int]$offer.Identity.RevisionNumber -ne [int]$seen[$uid].Identity.RevisionNumber) {continue}
                    $seen.Remove($uid)
                    $choices+=$offer
                    $deviceLabels+=[string]$device.Name
                }
                Add-ItadTrace 'DriverSearch' @{Mode=$sourceMode;Target=$target;Offers=$search.Updates.Count;Matches=$choices.Count}
                if (-not $choices.Count) {Write-Host 'No matches for this scope. Try online or H for broader hardware. The update source follows Windows policy.';continue}
                Show-ItadSection 'SELECT DRIVERS'
                Show-ItadText 'A Best + unknown | X All eligible including display. Solo attempts include may-prompt drivers. Review WU-only matches.' Yellow
                $pick=Read-ItadPicker $choices $deviceLabels $devices $fastPick
                $selected=@(Select-ItadPackages $choices $pick $devices)
                Add-ItadTrace DriverSelection @{Quick=$fastPick;Picks=$pick;Updates=@($selected | ForEach-Object {@{Title=$_.Title;Id=$_.Identity.UpdateID;Revision=$_.Identity.RevisionNumber}})}
                if (-not $selected.Count) {continue}
                $block=Get-ItadInstallBlock $installer $benchDriverRestart
                if ($block) {Write-Host $block;Add-ItadTrace 'DriverBlocked' @{Reason=$block};return}
                $phase='Repair queue'
                Invoke-ItadRepairQueue $selected $session $installer $target $devices
                return
            }
        } catch {
            $err=$_.Exception.GetBaseException()
            Write-ItadWuResult $phase -1 $err.HResult $timer.Elapsed.TotalSeconds.ToString('F1')
            Write-Host $err.Message -ForegroundColor Yellow
        }
    }
    # OOBE observer: independent of bench checks; no network requests, service changes,
    # scheduled tasks, OOBE progression, or writes to provisioning/Windows event logs.
    function Add-OobeTraceRawEvent($Root,$Source,$Event,$Segment,$Epoch) {
        # Full provider records are a separate, explicit R&D option, never routine QA.
        if ($Source -in 'MDM','Registration') {return}
        $p=[IO.Path]::Combine($Root,'raw-events.jsonl')
        if ([IO.File]::Exists($p) -and ([IO.FileInfo]::new($p)).Length -ge 96MB) {
            $flag=[IO.Path]::Combine($Root,'raw-limit.flag')
            if (-not [IO.File]::Exists($flag)) {
                [IO.File]::WriteAllText($flag,'Raw event limit reached.')
                Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source='RawEvents';Status='SizeLimit'}
            }
            return
        }
        $xml='';$message=''
        try {$xml=$Event.ToXml()} catch {}
        try {$message=[string]$Event.Message} catch {}
        $truncated=($xml.Length -gt 262144 -or $message.Length -gt 262144)
        if ($xml.Length -gt 262144) {$xml=$xml.Substring(0,262144)}
        if ($message.Length -gt 262144) {$message=$message.Substring(0,262144)}
        Add-OobeTraceRow $Root 'raw-events.jsonl' @{Source=$Source;Record=[long]$Event.RecordId;Epoch=$Epoch;Segment=$Segment;Xml=$xml;Message=$message;Truncated=$truncated}
    }
    function Save-OobeTraceSetupFiles($Root,$Phase) {
        # Archive exact local configuration and log bytes, before/after. No answer files or user profiles.
        Add-Type -AssemblyName System.IO.Compression
        $dest=[IO.Path]::Combine($Root,"setup-$Phase.zip")
        $tmp=$dest+'.tmp'
        $manifest=[Collections.Generic.List[object]]::new()
        $paths=[ordered]@{}
        $cxh='SystemApps\Microsoft.Windows.CloudExperienceHost_cw5n1h2txyewy\data\prod'
        $paths['CloudExperienceHost/navigation.json']=Join-Path $env:SystemRoot ($cxh+'\navigation.json')
        try {
            $dir=Join-Path $env:SystemRoot $cxh
            foreach ($file in @(Get-ChildItem -LiteralPath $dir -File -Filter '*.json' -ErrorAction Stop | Select-Object -First 64)) {
                if ($file.Name -match '^[a-zA-Z0-9_.-]{1,100}\.json$') {$paths["CloudExperienceHost/$($file.Name)"]=$file.FullName}
            }
        } catch {}
        $package=Join-Path $env:SystemRoot 'SystemApps\Microsoft.Windows.CloudExperienceHost_cw5n1h2txyewy'
        # Locally installed OOBE navigation/orchestration resources for offline analysis.
        # Preserve original relative paths, no full package/binaries or user-writable data.
        foreach ($sub in 'webapps\inclusiveOobe','js','data\prod') {
            try {
                $dir=Join-Path $package $sub
                if ([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) {continue}
                foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Recurse -ErrorAction Stop | Where-Object {
                    $_.Extension -in '.js','.json','.html' -and $_.Name -match '(?i)autopilot|oobe|reboot|zdp|update|network|navigation|provision|selector|device.?name'
                } | Select-Object -First 200)) {
                    $rel=$f.FullName.Substring($package.Length+1).Replace('\','/')
                    if ($rel -match '^[a-zA-Z0-9_./-]{1,240}$' -and $rel -notmatch '(?:^|/)\.\.(?:/|$)' -and -not ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                        $paths["CloudExperienceHost/$rel"]=$f.FullName
                    }
                }
            } catch {}
        }
        foreach ($relative in 'Panther\setupact.log','Panther\setuperr.log','Panther\UnattendGC\setupact.log','Panther\UnattendGC\setuperr.log','Panther\diagerr.xml','Panther\diagwrn.xml','Logs\MoSetup\BlueBox.log','Logs\CBS\CBS.log','Logs\DISM\dism.log','INF\setupapi.dev.log') {
            $paths[$relative.Replace('\','/')]=Join-Path $env:SystemRoot $relative
        }
        $out=[IO.File]::Open($tmp,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {
            $zip=[IO.Compression.ZipArchive]::new($out,[IO.Compression.ZipArchiveMode]::Create,$true)
            try {
                [long]$total=0
                foreach ($name in $paths.Keys) {
                    $p=$paths[$name]
                    $entry=[ordered]@{Name=$name;Status='Unavailable'}
                    try {
                        $fi=[IO.FileInfo]::new($p)
                        if (-not $fi.Exists) {$entry.Status='Missing';continue}
                        $entry.Bytes=$fi.Length;$entry.ModifiedUtc=$fi.LastWriteTimeUtc.ToString('o')
                        if (($fi.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $fi.Length -gt 64MB -or ($total+$fi.Length) -gt 128MB) {$entry.Status='LinkedOrSizeLimit';continue}
                        $inputStream=[IO.File]::Open($p,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
                        try {
                            # Bound copy to bytes present at open; setup may append concurrently.
                            $length=$inputStream.Length
                            if ($length -gt 64MB -or ($total+$length) -gt 128MB) {$entry.Status='SizeLimit';continue}
                            $entryStream=$zip.CreateEntry($name).Open()
                            try {
                                $buf=New-Object byte[] 65536
                                [long]$remaining=$length
                                while ($remaining -gt 0) {
                                    $n=$inputStream.Read($buf,0,[int][Math]::Min($buf.Length,$remaining))
                                    if ($n -le 0) {break}
                                    $entryStream.Write($buf,0,$n);$remaining-=$n;$total+=$n
                                }
                                $entry.CopiedBytes=$length-$remaining
                                $entry.Status=if ($remaining -eq 0) {'Copied'} else {'ChangedDuringCapture'}
                            } finally {$entryStream.Dispose()}
                        } finally {$inputStream.Dispose()}
                    } catch {$entry.Status='ReadError'}
                    finally {$manifest.Add($entry)}
                }
                $m=$zip.CreateEntry('manifest.json').Open()
                try {$bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject @($manifest.ToArray()) -Depth 5));$m.Write($bytes,0,$bytes.Length)} finally {$m.Dispose()}
            } finally {$zip.Dispose()}
            $out.Flush($true)
        } finally {$out.Dispose()}
        if ([IO.File]::Exists($dest)) {[IO.File]::Replace($tmp,$dest,[NullString]::Value)} else {[IO.File]::Move($tmp,$dest)}
    }
    function Save-OobeTraceEvtx($Root) {
        # Retained native log channels (not Security/Application or credential/registration stores).
        $sources=Get-OobeTraceSources
        [long]$total=0
        foreach ($name in $sources.Keys) {
            if ($name -in 'MDM','Registration') {continue}
            $log=$sources[$name]
            $dest=[IO.Path]::Combine($Root,"full-$name.evtx")
            $status='Unavailable'
            try {
                $info=Get-WinEvent -ListLog $log -ErrorAction Stop
                if ($info.FileSize -gt 64MB -or ($total+[long]$info.FileSize) -gt 160MB) {$status='SizeLimit';continue}
                # Only named, fixed channels and a controlled destination. No event-log mutations.
                $exe=Join-Path $env:SystemRoot 'System32\wevtutil.exe'
                $args=@('epl',('"{0}"' -f $log),('"{0}"' -f $dest),'/ow:true')
                $proc=Start-Process -FilePath $exe -ArgumentList $args -PassThru -WindowStyle Hidden -ErrorAction Stop
                if (-not $proc.WaitForExit(12000)) {
                    try {$proc.Kill();[void]$proc.WaitForExit(2000)} catch {}
                    $status='Timeout';[IO.File]::Delete($dest);continue
                }
                if ($proc.ExitCode -ne 0 -or -not [IO.File]::Exists($dest)) {$status='ExportFailed';[IO.File]::Delete($dest);continue}
                $len=([IO.FileInfo]::new($dest)).Length
                if ($len -gt 64MB -or ($total+$len) -gt 160MB) {$status='SizeLimit';[IO.File]::Delete($dest);continue}
                $total+=$len;$status='Exported'
            } catch {$status='ReadError';try {[IO.File]::Delete($dest)} catch {}}
            finally {Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Source=$name;Status=$status;Kind='NativeEvtx'}}
        }
    }
    function Write-OobeTraceArchive($Folder,$Base,$Root,$Readme) {
        Add-Type -AssemblyName System.IO.Compression
        $dest=[IO.Path]::Combine($Folder,$Base+'.zip')
        $tmp=$dest+'.partial'
        $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try {
            try {
                $zip=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Create,$true)
                try {
                    $names=@('meta.json','navigation.json','events.jsonl','state.jsonl','segments.jsonl','markers.jsonl','polls.jsonl','coverage.jsonl','cursors.json','heartbeat.json','raw-events.jsonl','setup-start.zip','setup-finish.zip')+@(foreach ($key in (Get-OobeTraceSources).Keys) {"full-$key.evtx"})
                    $names+=@([IO.Directory]::EnumerateFiles($Root,'setup-resume-*.zip') | ForEach-Object {[IO.Path]::GetFileName($_)} | Where-Object {$_ -match '^setup-resume-0[1-3]\.zip$'})
                    foreach ($name in $names) {
                        $path=[IO.Path]::Combine($Root,$name)
                        if (-not [IO.File]::Exists($path)) {continue}
                        $src=[IO.File]::OpenRead($path)
                        try {$entry=$zip.CreateEntry($name).Open();try {$src.CopyTo($entry)} finally {$entry.Dispose()}} finally {$src.Dispose()}
                    }
                    $entry=$zip.CreateEntry('README.txt').Open()
                    try {$bytes=[Text.Encoding]::UTF8.GetBytes($Readme);$entry.Write($bytes,0,$bytes.Length)} finally {$entry.Dispose()}
                } finally {$zip.Dispose()}
                $stream.Flush($true)
            } finally {$stream.Dispose()}
            [IO.File]::Move($tmp,$dest)
        } catch {try {[IO.File]::Delete($tmp)} catch {};throw}
        $dest
    }
    function Get-OobeTraceRoot {
        if (-not $env:ProgramData) {throw 'ProgramData unavailable.'}
        $root=[IO.Path]::Combine($env:ProgramData,'ITAD-OOBE-Trace')
        if ([IO.Directory]::Exists($root)) {
            if ([IO.File]::GetAttributes($root) -band [IO.FileAttributes]::ReparsePoint) {throw 'Linked trace folder refused.'}
            foreach ($p in [IO.Directory]::EnumerateFileSystemEntries($root)) {
                if ([IO.File]::GetAttributes($p) -band [IO.FileAttributes]::ReparsePoint) {throw 'Linked trace entry refused.'}
            }
        }
        $root
    }
    function Write-OobeTraceJson($Path,$Value) {
        $json=ConvertTo-Json -InputObject $Value -Depth 12 -Compress
        $tmp=$Path+'.tmp'
        [IO.File]::WriteAllText($tmp,$json,[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) {[IO.File]::Replace($tmp,$Path,[NullString]::Value)} else {[IO.File]::Move($tmp,$Path)}
    }
    function Add-OobeTraceRow($Root,$Name,$Row) {
        $line=ConvertTo-Json -InputObject $Row -Depth 12 -Compress
        [IO.File]::AppendAllText([IO.Path]::Combine($Root,$Name),($line+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
    }
    function Read-OobeTraceJson($Root,$Name) {
        $p=[IO.Path]::Combine($Root,$Name)
        if ([IO.File]::Exists($p)) {
            $fs=[IO.File]::Open($p,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            $reader=[IO.StreamReader]::new($fs)
            try {ConvertFrom-Json -InputObject $reader.ReadToEnd()} finally {$reader.Dispose()}
        }
    }
    function Get-OobeTraceIdentity {
        $tag=([string](Get-CimInstance Win32_BIOS -Property SerialNumber -OperationTimeoutSec 3 -ErrorAction Stop).SerialNumber).Trim()
        if (-not $tag) {throw 'BIOS serial unavailable; trace not identified.'}
        $os=Get-CimInstance Win32_OperatingSystem -Property BuildNumber,LastBootUpTime -OperationTimeoutSec 3 -ErrorAction Stop
        $sys=Get-CimInstance Win32_ComputerSystem -Property Manufacturer,Model -OperationTimeoutSec 3 -ErrorAction Stop
        [ordered]@{Serial=$tag;Build=[string]$os.BuildNumber;Model=[string]$sys.Model;Manufacturer=[string]$sys.Manufacturer;BootUtc=$os.LastBootUpTime.ToUniversalTime().ToString('o')}
    }
    function Get-OobeTraceSources {
        [ordered]@{
            Autopilot='Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'
            Shell='Microsoft-Windows-Shell-Core/Operational'
            CloudExperience='Microsoft-Windows-CloudExperienceHost/Operational'
            Provisioning='Microsoft-Windows-Provisioning-Diagnostics-Provider/Admin'
            KernelBoot='Microsoft-Windows-Kernel-Boot/Operational'
            NetworkProfile='Microsoft-Windows-NetworkProfile/Operational'
            NCSI='Microsoft-Windows-NCSI/Operational'
            Updates='Microsoft-Windows-WindowsUpdateClient/Operational'
            UpdateOrchestrator='Microsoft-Windows-UpdateOrchestrator/Operational'
            Setup='Setup'
            System='System'
            MDM='Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'
            Registration='Microsoft-Windows-User Device Registration/Admin'
            TPM='Microsoft-Windows-TPM-WMI/Operational'
            Time='Microsoft-Windows-Time-Service/Operational'
        }
    }
    function Get-OobeTraceHints($Text) {
        $pattern='(?i)\b(?:AutoPilotPrefetch|AutopilotActivation|populateAutoPilotPolicy|CommercialOOBE_Autopilot_Profile_(?:Un)?Available|OobeZdp|OobeNDUP|AutopilotUpdate|AutopilotDeviceRename|OobeWirelessAfterZDPReboot|OobeWirelessAfterRebootZtd|OobeProvisioningRebootAfterConnectivity|RebootZtd|UnifiedEnrollment_ProvisioningProgressPage_CoalescedRebootRequired|CoalescedRebootRequired|NavigationSucceed|NavigationFailed|AppResuming|OobeDeviceNameReboot|OobeDeviceName|ExpectedReboot|RebootCoalescing|StartSelector|OobeSettingsSelector|OobeAAD|OobeMSA|OobeNetworkLogging|OobeNetwork|OobeRegion|OobeKeyboard|OobeEula|OobeLocalAccount|CloudDomainJoin|FRXINCLUSIVE|FRXOOBELITE|ZeroDayPatch|DynamicUpdate|RebootRequired|RestartRequired|KB[0-9]{5,8})\b'
        @([regex]::Matches([string]$Text,$pattern) | ForEach-Object {$_.Value} | Sort-Object -Unique)
    }
    function Convert-OobeTraceEvent($Source,$Event,$Segment,$Elapsed,$Epoch) {
        # Never export whole event messages, XML, user names, tenant names, tokens or account identifiers.
        if ($Source -eq 'System' -and $Event.Id -notin 12,13,41,104,1074,6005,6006,6008,1,19,20,21,22,43,44,107,109,7036,7040) {return}
        $msg=''
        try {$msg=[string]$Event.Message} catch {}
        try {$msg+=' '+(($Event.Properties | ForEach-Object {$_.Value}) -join ' ')} catch {}
        $utc=$null;try {$utc=$Event.TimeCreated.ToUniversalTime().ToString('o')} catch {}
        $provider=if ([string]$Event.ProviderName -match '^[a-zA-Z0-9_. -]{1,100}$') {[string]$Event.ProviderName} else {'unknown'}
        $row=[ordered]@{Source=$Source;Epoch=$Epoch;Record=[long]$Event.RecordId;Event=[int]$Event.Id;Provider=$provider;Level=$Event.Level;EventUtc=$utc;CapturedUtc=[datetime]::UtcNow.ToString('o');Segment=$Segment;ElapsedMs=$Elapsed}
        $aid=[guid]::Empty
        if ([guid]::TryParse([string]$Event.ActivityId,[ref]$aid) -and $aid -ne [guid]::Empty) {$row.Activity=$aid.ToString()}
        $row.Hints=@(Get-OobeTraceHints $msg)
        $row.Signals=@(Get-ItadFlags $msg)
        $row.Codes=@(Get-ItadErrorCodes $msg)
        if ($Source -eq 'Autopilot') {
            if ($Event.Id -eq 153 -and $msg -match '(?i)(?:to|->)\s+ProfileState_(Available|NotProvisioned|Unknown|Assigned|Provisioned)\b') {$row.Transition=$Matches[1]}
            if ($Event.Id -in 100,101 -and $msg -match '\[((?:CloudAssigned|IsAutoPilot|TenantMatched|ProfileAvailable)[a-zA-Z0-9_]{0,55})\]') {$row.Policy=$Matches[1]}
            if ($Event.Id -eq 101 -and $msg -match '(?i)value\s*=\s*\[(-?\d{1,10}|0x[0-9a-f]{1,8})\]') {$row.PolicyValue=$Matches[1]}
        }
        if ($Source -eq 'Shell' -or $Source -eq 'CloudExperience') {$row.ShellHints=@(Get-ItadShellHints $msg);$row.CxhIds=@([regex]::Matches($msg,'(?i)\b(?:Oobe[A-Za-z0-9_]{1,70}|Autopilot[A-Za-z0-9_]{1,70}|RebootZtd|FRXINCLUSIVE|FRXOOBELITE)\b') | ForEach-Object {$_.Value} | Sort-Object -Unique | Select-Object -First 60)}
        if ($Source -eq 'Time' -or ($Source -eq 'Autopilot' -and $Event.Id -eq 753) -or ($Source -eq 'System' -and $Event.Id -eq 1)) {
            try {$msg+=' '+$Event.ToXml()} catch {}
            $row.Times=@([regex]::Matches($msg,'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z') | ForEach-Object {$_.Value} | Sort-Object -Unique)
        }
        if ($Source -eq 'System' -and $Event.Id -eq 1074) {
            $row.RebootRequester='other/unknown'
            try {
                $request=[string]$Event.Properties[0].Value
                if ($request -match '(?i)\b(shutdown|Explorer|svchost|MoUsoCoreWorker|UsoClient|oobe|msoobe|CloudExperienceHostBroker|CloudExperienceHost|RuntimeBroker|winlogon|setuphost|setup|TiWorker|TrustedInstaller|windeploy)\.exe\b') {$row.RebootRequester=$Matches[1]+'.exe'}
                $row.ReasonCodes=@(Get-ItadErrorCodes ((@($Event.Properties | ForEach-Object {$_.Value})) -join ' '))
                if ($msg -match '(?i)shutdown type:\s*(restart|shutdown|power off)') {$row.RebootType=$Matches[1]}
            } catch {}
        }
        $row
    }
    function Get-OobeTraceSnapshot {
        $services=[ordered]@{}
        foreach ($n in 'wmansvc','wuauserv','UsoSvc','WaaSMedicSvc','BITS','W32Time','CryptSvc','sppsvc','EventLog','TokenBroker','wlidsvc','TrustedInstaller','Schedule') {
            try {$services[$n]=[string](Get-Service -Name $n -ErrorAction Stop).Status} catch {$services[$n]='unavailable'}
        }
        $procs= @('CloudExperienceHostBroker','CloudExperienceHost','msoobe','oobe','OOBENetworkConnectionFlow','MoUsoCoreWorker','UsoClient','TiWorker','TrustedInstaller','setuphost','RuntimeBroker','UserOOBEBroker','windeploy')
        $seen=@(Get-Process -Name $procs -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ProcessName -Unique)
        $net=@()
        try {$net=@([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {$_.NetworkInterfaceType -in 'Ethernet','Wireless80211'} | ForEach-Object {[ordered]@{Status=[string]$_.OperationalStatus;Medium=[string]$_.NetworkInterfaceType}})} catch {}
        [ordered]@{Oobe=(Get-OobeLabel);State=(Get-ItadState);Policy=(Get-ItadPolicyExtras);Services=$services;Processes=$seen;PhysicalLinks=$net}
    }
    function Get-OobeTraceNavigation {
        $relative='SystemApps\Microsoft.Windows.CloudExperienceHost_cw5n1h2txyewy\data\prod\navigation.json'
        $p=Join-Path $env:SystemRoot $relative
        $r=[ordered]@{Path=$relative;Status='Unavailable';Nodes=@();Edges=@()}
        try {
            $f=Get-Item -LiteralPath $p -ErrorAction Stop
            $r.Bytes=$f.Length;$r.ModifiedUtc=$f.LastWriteTimeUtc.ToString('o')
            if ($f.Length -gt 2MB) {$r.Status='SizeLimit';return $r}
            $r.SHA256=(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
            $raw=[IO.File]::ReadAllText($p)
            $r.Nodes=@(Get-OobeTraceHints $raw)
            # Collect only recognized node-to-node hints on the same line of formatted JSON.
            # This is a clue, not a parsed navigation graph or proof that a branch ran.
            $r.Edges=@($(foreach ($line in ($raw -split '\r?\n')) {
                $h=@(Get-OobeTraceHints $line)
                if ($h.Count -ge 2 -and $line.Length -lt 500) {($h -join ' / ')}
            }) | Select-Object -First 200 -Unique)
            $r.Status='Read'
        } catch {}
        $r
    }
    function Get-OobeTraceLock($Root) {
        try {return [IO.File]::Open([IO.Path]::Combine($Root,'worker.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)} catch {return $null}
    }
    function Test-OobeTraceRunning($Root) {
        if (-not [IO.Directory]::Exists($Root)) {return $false}
        $lock=Get-OobeTraceLock $Root
        if (-not $lock) {return $true}
        $lock.Dispose();return $false
    }
    function Get-OobeTraceBytes($Root,[switch]$CompactOnly) {
        [long]$total=0
        foreach ($p in [IO.Directory]::EnumerateFiles($Root)) {
            if ($CompactOnly -and [IO.Path]::GetFileName($p) -match '^(?:raw-events\.jsonl|full-.*\.evtx|setup-.*\.zip(?:\.tmp)?)$') {continue}
            try {$total+=([IO.FileInfo]::new($p)).Length} catch [IO.FileNotFoundException] {} catch [IO.DirectoryNotFoundException] {}
        }
        $total
    }
    function Get-OobeTraceXPath([long]$After,[long]$Through) {
        "*[System[(EventRecordID > $After) and (EventRecordID <= $Through)]]"
    }
    function Invoke-OobeTraceEvents($Root,$Cursors,$Segment,$Timer,[switch]$Boundary,[switch]$FullEvents) {
        $sources=Get-OobeTraceSources
        $backlog=$false
        foreach ($name in $sources.Keys) {
            $log=$sources[$name]
            if ((Get-OobeTraceBytes $Root -CompactOnly) -ge 24MB) {return $false}
            $old=$Cursors[$name]
            $priorStatus=if ($old) {$old.Status} else {''}
            $epoch=if ($old) {[int]$old.Epoch} else {0}
            $after=if ($old) {[long]$old.Record} else {0}
            if ($old -and $old.Uninitialized) {$old=$null}
            try {
                $head=Get-WinEvent -LogName $log -MaxEvents 1 -ErrorAction Stop
                $end=[long]$head.RecordId
                $reset=($old -and $end -lt $after)
                if ($reset) {
                    Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source=$name;Status='RecordIdReset';Prior=$after;Head=$end}
                    $epoch++;$old=$null;$after=0
                }
                if ($Boundary -and $old -and $end -gt $after) {
                    $first=Get-WinEvent -LogName $log -Oldest -MaxEvents 1 -ErrorAction Stop
                    if ([long]$first.RecordId -gt ($after+1)) {
                        Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source=$name;Status='PossibleRetentionGap';Prior=$after;FirstRetained=$first.RecordId}
                    }
                }
                if ($old -and $end -eq $after) {continue}
                if (-not $old) {
                    # Pre-start history is bounded. All post-bookmark batches continue in ID order.
                    $limit=if ($name -in 'Shell','Autopilot','CloudExperience') {512} else {128}
                    $items=@(Get-WinEvent -LogName $log -MaxEvents ($limit+1) -ErrorAction Stop | Sort-Object RecordId)
                    $capped=$items.Count -gt $limit
                    if ($capped) {$items=@($items | Select-Object -Last $limit)}
                    Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source=$name;Status=$(if ($capped) {'InitialHistoryCapped'} else {'InitialHistory'});First=$items[0].RecordId;Head=$end;Phase='BeforeOrAtFirstObservation'}
                    # The descending query may see events newer than the head read; honor the observed batch.
                    $through=[long]$items[-1].RecordId
                } else {
                    $items=@(Get-WinEvent -LogName $log -FilterXPath (Get-OobeTraceXPath $after $end) -Oldest -MaxEvents 513 -ErrorAction Stop)
                    if ($items.Count -gt 512) {$items=@($items | Select-Object -First 512);$backlog=$true}
                    $through=[long]$items[-1].RecordId
                    if ([long]$items[0].RecordId -gt ($after+1)) {Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source=$name;Status='RecordGap';Prior=$after;First=$items[0].RecordId}}
                    if ($through -lt $end) {$backlog=$true}
                }
                foreach ($event in $items) {
                    if ((Get-OobeTraceBytes $Root -CompactOnly) -ge 24MB) {
                        Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source=$name;Status='CompactSizeLimit';Prior=$after;Next=$event.RecordId}
                        return $false
                    }
                    $row=Convert-OobeTraceEvent $name $event $Segment $Timer.ElapsedMilliseconds $epoch
                    if ($row) {
                        Add-OobeTraceRow $Root 'events.jsonl' $row
                        if ($FullEvents) {Add-OobeTraceRawEvent $Root $name $event $Segment $epoch}
                    }
                }
                $Cursors[$name]=[ordered]@{Record=$through;Epoch=$epoch;Status='OK'}
                Write-OobeTraceJson ([IO.Path]::Combine($Root,'cursors.json')) $Cursors
            } catch {
                $status=if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {'NoRecordsOrQueryGap'} else {'UnavailableOrReadError'}
                # Repeat failures are recorded at segment boundaries or on status changes.
                if ($Boundary -or $priorStatus -ne $status) {
                    Add-OobeTraceRow $Root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Segment=$Segment;Source=$name;Status=$status;Prior=$after;Codes=@(Get-ItadErrorCodes $_.Exception.Message)}
                }
                # Never advance the bookmark on an error. Missing channels can recover.
                if ($old) {$old.Status=$status;$Cursors[$name]=$old}
                else {$Cursors[$name]=[ordered]@{Record=0;Epoch=$epoch;Status=$status;Uninitialized=$true}}
                if ($Boundary -or $priorStatus -ne $status) {Write-OobeTraceJson ([IO.Path]::Combine($Root,'cursors.json')) $Cursors}
            }
        }
        return $backlog
    }
    function Invoke-OobeTraceWorker($Root,$Segment,[switch]$Once) {
        $lock=Get-OobeTraceLock $Root
        if (-not $lock) {return}
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $reason='Stopped';$boundary=$true
        try {
            $meta=Read-OobeTraceJson $Root 'meta.json'
            $identity=Get-OobeTraceIdentity
            if (-not $meta -or $meta.Serial -ne $identity.Serial) {throw 'Trace identity mismatch.'}
            $cursors=[ordered]@{}
            $saved=Read-OobeTraceJson $Root 'cursors.json'
            if ($saved) {foreach ($x in $saved.PSObject.Properties) {$cursors[$x.Name]=$x.Value}}
            Add-OobeTraceRow $Root 'segments.jsonl' @{Kind='Start';Segment=$Segment;Utc=[datetime]::UtcNow.ToString('o');BootUtc=$identity.BootUtc;Once=[bool]$Once;Build=$identity.Build;PID=$PID}
            Write-OobeTraceJson ([IO.Path]::Combine($Root,'heartbeat.json')) @{Segment=$Segment;State='Running';Utc=[datetime]::UtcNow.ToString('o')}
            $last=''
            do {
                if ((Get-OobeTraceBytes $Root -CompactOnly) -ge 24MB) {$reason='SizeLimit';break}
                if ($timer.Elapsed.TotalMinutes -ge 60) {$reason='SegmentTimeLimit';break}
                $snapshot=$null;$changed=$false
                try {$snapshot=Get-OobeTraceSnapshot} catch {}
                if ($snapshot) {
                    $stable=ConvertTo-Json -InputObject $snapshot -Depth 12 -Compress
                    $changed=$stable -cne $last
                    if ($changed -or $boundary -or $Once) {
                        Add-OobeTraceRow $Root 'state.jsonl' @{Segment=$Segment;ElapsedMs=$timer.ElapsedMilliseconds;Utc=[datetime]::UtcNow.ToString('o');Changed=$changed;Snapshot=$snapshot}
                        $last=$stable
                    }
                } else {Add-OobeTraceRow $Root 'coverage.jsonl' @{Segment=$Segment;Utc=[datetime]::UtcNow.ToString('o');Source='Snapshot';Status='ReadError'}}
                # Poll marker is intentionally small; absence during reboot is explicit evidence of a capture gap.
                Add-OobeTraceRow $Root 'polls.jsonl' @{Segment=$Segment;ElapsedMs=$timer.ElapsedMilliseconds;Utc=[datetime]::UtcNow.ToString('o');SnapshotRead=[bool]$snapshot;Changed=[bool]$changed}
                $backlog=Invoke-OobeTraceEvents $Root $cursors $Segment $timer -Boundary:$boundary -FullEvents:([bool]$meta.FullEvents)
                $boundary=$false
                Write-OobeTraceJson ([IO.Path]::Combine($Root,'heartbeat.json')) @{Segment=$Segment;State='Running';Utc=[datetime]::UtcNow.ToString('o');ElapsedMs=$timer.ElapsedMilliseconds;Backlog=$backlog}
                if ($Once -and -not $backlog) {$reason='FinalCapture';break}
                if ($Once -and $timer.Elapsed.TotalSeconds -ge 90) {$reason='FinalCaptureBacklog';break}
                if ([IO.File]::Exists([IO.Path]::Combine($Root,'stop.request'))) {break}
                if (-not $backlog) {Start-Sleep -Seconds 4}
            } while ($true)
        } catch {
            $reason='WorkerError'
            try {Add-OobeTraceRow $Root 'coverage.jsonl' @{Segment=$Segment;Utc=[datetime]::UtcNow.ToString('o');Source='Worker';Status='Error';Codes=@(Get-ItadErrorCodes $_.Exception.Message)}} catch {}
        } finally {
            try {
                Add-OobeTraceRow $Root 'segments.jsonl' @{Kind='End';Segment=$Segment;Utc=[datetime]::UtcNow.ToString('o');ElapsedMs=$timer.ElapsedMilliseconds;Reason=$reason}
                Write-OobeTraceJson ([IO.Path]::Combine($Root,'heartbeat.json')) @{Segment=$Segment;State=$reason;Utc=[datetime]::UtcNow.ToString('o')}
            } catch {}
            $lock.Dispose()
        }
    }
    function New-OobeTraceWorkerScript {
        $names=@('Add-OobeTraceRawEvent','Write-OobeTraceJson','Add-OobeTraceRow','Read-OobeTraceJson','Get-OobeTraceIdentity','Get-OobeTraceSources','Get-OobeTraceHints','Convert-OobeTraceEvent','Get-OobeTraceSnapshot','Get-OobeTraceLock','Get-OobeTraceBytes','Get-OobeTraceXPath','Invoke-OobeTraceEvents','Invoke-OobeTraceWorker','Get-OobeLabel','Get-ItadState','Get-ItadPolicyExtras','Test-DdsTenantConflict','Get-ItadShellHints','Get-ItadFlags','Get-ItadErrorCodes','Get-OobeTraceRoot')
        $defs=foreach ($name in $names) {"function $name {`n$((Get-Command $name -CommandType Function -ErrorAction Stop).Definition)`n}"}
        @('param([string]$Segment,[switch]$Once)','$ErrorActionPreference = ''Stop''',($defs -join "`n"),'Invoke-OobeTraceWorker (Get-OobeTraceRoot) $Segment -Once:$Once') -join "`n"
    }
    function Start-OobeTraceWorker($Root,[switch]$Once) {
        if (Test-OobeTraceRunning $Root) {throw 'Recorder is already running.'}
        [IO.File]::Delete([IO.Path]::Combine($Root,'stop.request'))
        $path=[IO.Path]::Combine($Root,'worker.ps1')
        [IO.File]::WriteAllText($path,(New-OobeTraceWorkerScript),[Text.UTF8Encoding]::new($true))
        $segment=[guid]::NewGuid().ToString('N')
        $args=@('-NoProfile','-NonInteractive','-WindowStyle','Hidden','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $path),'-Segment',$segment)
        if ($Once) {$args+='-Once'}
        $exe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $proc=Start-Process -FilePath $exe -ArgumentList $args -PassThru -WindowStyle Hidden -ErrorAction Stop
        $timer=[Diagnostics.Stopwatch]::StartNew()
        do {
            $hb=Read-OobeTraceJson $Root 'heartbeat.json'
            if ($hb -and $hb.Segment -eq $segment) {
                if ($Once -and $hb.State -ne 'Running' -and -not (Test-OobeTraceRunning $Root)) {return $hb.State}
                if (-not $Once -and $hb.State -eq 'Running') {return 'Running'}
                if ($hb.State -eq 'WorkerError') {throw 'Recorder reported an error; trace retained.'}
            }
            if ($proc.HasExited) {
                if ($hb -and $hb.Segment -eq $segment -and $hb.State -ne 'Running') {return $hb.State}
                throw 'Recorder exited without a completion marker; trace retained.'
            }
            Start-Sleep -Milliseconds 250
        } while ($timer.Elapsed.TotalSeconds -lt $(if ($Once) {100} else {15}))
        if ($Once) {throw 'Final capture still running. Wait, then retry export.'}
        throw 'Recorder startup not confirmed. Check trace status again before proceeding.'
    }
    function Stop-OobeTraceWorker($Root) {
        if (-not (Test-OobeTraceRunning $Root)) {return $true}
        [IO.File]::WriteAllText([IO.Path]::Combine($Root,'stop.request'),'stop')
        $timer=[Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 250
            if (-not (Test-OobeTraceRunning $Root)) {return $true}
        } while ($timer.Elapsed.TotalSeconds -lt 15)
        return $false
    }
    function Add-OobeTraceMarker($Root,$Page,$Kind='Page') {
        Add-OobeTraceRow $Root 'markers.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Kind=$Kind;Page=$Page}
    }
    function Read-OobeTracePage([switch]$NetworkMarker) {
        Write-Host '  1 Region / keyboard    2 Network    3 Checking for updates'
        Write-Host '  4 Name your PC         5 Setup type (personal/work)    6 Personal Microsoft sign-in'
        Write-Host '  7 Organization / school sign-in    8 Error / other    9 Restart observed'
        if ($NetworkMarker) {Write-Host '  10 Ethernet connected    11 Ethernet disconnected (mark just after action)'}
        $page=Read-Host '  Page / marker (Enter = cancel)'
        switch ($page) {
            '1' {'RegionKeyboard'} '2' {'Network'} '3' {'CheckingUpdates'} '4' {'DeviceName'}
            '5' {'SetupType'} '6' {'PersonalMicrosoftSignIn'} '7' {'OrganizationSignIn'}
            '8' {'OtherOrError'} '9' {'RestartObserved'}
            '10' {if ($NetworkMarker) {'EthernetConnected'}}
            '11' {if ($NetworkMarker) {'EthernetDisconnected'}}
        }
    }
    function Clear-OobeTraceLocal($Root) {
        if (Test-OobeTraceRunning $Root) {throw 'Recorder still running; cannot clear.'}
        $known=@('meta.json','navigation.json','events.jsonl','state.jsonl','segments.jsonl','markers.jsonl','polls.jsonl','coverage.jsonl','cursors.json','heartbeat.json','worker.ps1','worker.lock','stop.request','raw-events.jsonl','raw-limit.flag','setup-start.zip','setup-finish.zip','setup-start.zip.tmp','setup-finish.zip.tmp')+@(foreach ($key in (Get-OobeTraceSources).Keys) {"full-$key.evtx"})
        $known+=@('setup-resume-01.zip','setup-resume-02.zip','setup-resume-03.zip','setup-resume-01.zip.tmp','setup-resume-02.zip.tmp','setup-resume-03.zip.tmp')
        foreach ($p in [IO.Directory]::EnumerateFileSystemEntries($Root)) {
            $n=[IO.Path]::GetFileName($p)
            if ($n -notin $known -and $n -notin @('meta.json.tmp','navigation.json.tmp','cursors.json.tmp','heartbeat.json.tmp')) {throw 'Unexpected file in trace folder; no cleanup performed.'}
            if ([IO.File]::GetAttributes($p) -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) {throw 'Unexpected directory or linked file; no cleanup performed.'}
        }
        foreach ($p in [IO.Directory]::EnumerateFiles($Root)) {[IO.File]::Delete($p)}
        [IO.Directory]::Delete($Root,$false)
    }
    function Export-OobeTrace($Root,$Meta) {
        $usb=Find-ItadUsb
        if (-not $usb) {throw 'Insert one USB drive with ITAD-QA in its root. Local trace retained.'}
        $stamp=[datetime]::UtcNow
        $tag=[regex]::Replace([string]$Meta.Serial,'[^A-Za-z0-9_-]','_')
        $tag=$tag.Substring(0,[Math]::Min(64,$tag.Length))
        $base='{0}_OOBE_TRACE_{1}_{2}_{3}' -f $tag,$stamp.ToString('yyyyMMdd_HHmmssZ'),$Meta.Id.Substring(0,12),([guid]::NewGuid().ToString('N').Substring(0,6))
        $readme=@"
ITAD OOBE experiment | $($Meta.Serial) | $($Meta.Id) | r86
This is diagnostic evidence, not a QA pass or cloud release certificate.
Order within one event channel by Epoch and Record, not UTC.
Within a segment use ElapsedMs. Across segments compare boot, event records and manual markers.
Initial history is capped; Windows channels can be unavailable or lose records.
No live registry snapshots are possible while the OS is rebooting or before manual resume.
Duplicate events may occur after an interrupted checkpoint. Deduplicate by Source/Epoch/Record.
Navigation hints are observed strings, not proof of actual transitions.
If FullEvents=true, raw-events.jsonl and full-*.evtx contain potentially sensitive identifiers.
setup-start.zip, setup-resume-*.zip and setup-finish.zip contain exact selected configuration, OOBE resources and log bytes with manifests.
Do not distribute without authorization. Answer files, credential stores and raw MDM/registration channels are excluded.
state.jsonl records changed state and segment boundaries; polls.jsonl records polling heartbeat.
coverage.jsonl records missing logs, retention warnings and errors. segments.jsonl marks start/end.
An unclosed segment can mean reboot, abrupt termination or power loss. Consult System events.
"@
        $dest=Write-OobeTraceArchive (Get-ItadDayFolder $usb $stamp) $base $Root $readme
        return $dest
    }
    function Show-OobeTraceMode {
        try {
            $root=Get-OobeTraceRoot
            while ($true) {
                $meta=Read-OobeTraceJson $root 'meta.json'
                Show-ItadSection 'OOBE TRACE / LAB MODE r86'
                Write-Host '  Observe setup normally. This does not run activation, sync time, or change provisioning.'
                if (-not $meta) {
                    Write-Host '  [S] Start from current screen    [Enter] Exit'
                    if ((Read-Host '  Choice') -ne 'S') {return}
                    $identity=Get-OobeTraceIdentity
                    Write-Host '  R&D full capture includes raw event XML, EVTX, OOBE configuration and Windows Setup logs.' -ForegroundColor Yellow
                    Write-Host '  Raw logs can contain organization, device, network or user information. Use authorized USB; do not enter credentials.' -ForegroundColor Yellow
                    $full=(Read-Host '  Full forensic capture? [Y/n]') -ne 'n'
                    if ([IO.Directory]::Exists($root) -and @([IO.Directory]::EnumerateFileSystemEntries($root)).Count) {throw 'Existing incomplete trace folder; inspect before starting another.'}
                    [void][IO.Directory]::CreateDirectory($root)
                    $meta=[ordered]@{Schema=1;Revision='r86';Id=[guid]::NewGuid().ToString('N');Serial=$identity.Serial;Model=$identity.Model;Manufacturer=$identity.Manufacturer;Build=$identity.Build;StartedUtc=[datetime]::UtcNow.ToString('o');BootUtc=$identity.BootUtc;FullEvents=$full}
                    Write-OobeTraceJson ([IO.Path]::Combine($root,'meta.json')) $meta
                    Write-OobeTraceJson ([IO.Path]::Combine($root,'navigation.json')) (Get-OobeTraceNavigation)
                    Add-OobeTraceMarker $root 'Start' 'Start'
                    $status=Start-OobeTraceWorker $root
                    if ($full) {Write-Host '  Saving initial OOBE configuration/setup logs...';try {Save-OobeTraceSetupFiles $root 'start'} catch {Add-OobeTraceRow $root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Source='SetupFiles';Status='InitialArchiveError'};Write-Host '  Setup archive incomplete; live recorder is still active.' -ForegroundColor Yellow}}
                    $page=Read-OobeTracePage
                    if ($page) {Add-OobeTraceMarker $root $page}
                    Write-Host "  Recorder: $status. Close this menu and continue OOBE normally." -ForegroundColor Cyan
                    continue
                }
                if ($meta.Id -notmatch '^[a-f0-9]{32}$' -or $meta.Serial -ne (Get-OobeTraceIdentity).Serial) {throw 'Trace metadata invalid or serial mismatch.'}
                $running=Test-OobeTraceRunning $root
                $hb=Read-OobeTraceJson $root 'heartbeat.json'
                Write-Host ("  S/N {0} | {1} | {2:N2} MiB | {3}" -f $meta.Serial,$meta.Id.Substring(0,8),((Get-OobeTraceBytes $root)/1MB),$(if ($running) {'RUNNING'} else {'STOPPED / RESUME AVAILABLE'}))
                if ($hb) {Write-Host "  Last recorder: $($hb.State)  $($hb.Utc)"}
                Write-Host '  [R] Resume / catch up  [M] Mark page / Ethernet  [P] Pause  [F] Finish + USB'
                Write-Host '  [X] Discard trace  [Enter] Exit menu (recorder continues if running)'
                switch ((Read-Host '  Choice').ToUpperInvariant()) {
                    'R' {
                        if (-not $running) {
                            Add-OobeTraceMarker $root 'ManualResume' 'Resume'
                            Write-Host "  Recorder: $(Start-OobeTraceWorker $root)." -ForegroundColor Cyan
                            if ($meta.FullEvents) {
                                $resumeCount=@([IO.Directory]::EnumerateFiles($root,'setup-resume-*.zip')).Count
                                if ($resumeCount -lt 3) {
                                    Write-Host '  Saving post-reboot setup files...'
                                    Save-OobeTraceSetupFiles $root ('resume-{0:D2}' -f ($resumeCount+1))
                                } else {Add-OobeTraceRow $root 'coverage.jsonl' @{Utc=[datetime]::UtcNow.ToString('o');Source='SetupFiles';Status='ResumeSnapshotLimit'}}
                            }
                            Write-Host '  Press Enter to return to OOBE.'
                        } else {Write-Host '  Already recording.'}
                    }
                    'M' {
                        $page=Read-OobeTracePage -NetworkMarker
                        if ($page) {
                            $kind=if ($page -in 'EthernetConnected','EthernetDisconnected') {'NetworkChange'} else {'Page'}
                            Add-OobeTraceMarker $root $page $kind
                            Write-Host "  Recorded: $page"
                        }
                    }
                    'P' {if (Stop-OobeTraceWorker $root) {Add-OobeTraceMarker $root 'Pause' 'Pause';Write-Host '  Paused. Data retained.'} else {Write-Host '  Waiting for recorder to stop; try again.' -ForegroundColor Yellow}}
                    'F' {
                        $page=Read-OobeTracePage
                        if (-not $page) {continue}
                        Add-OobeTraceMarker $root $page 'FinishRequested'
                        if (-not (Stop-OobeTraceWorker $root)) {Write-Host '  Recorder is still stopping. Data retained; retry.' -ForegroundColor Yellow;continue}
                        try {
                            Write-Host '  Capturing final state and retained event records...'
                            $status=Start-OobeTraceWorker $root -Once
                            if ($status -notin 'FinalCapture','FinalCaptureBacklog','SizeLimit') {throw "Final capture: $status. Data retained."}
                            if ($status -ne 'FinalCapture') {Write-Host "  Final capture limited: $status; coverage recorded." -ForegroundColor Yellow}
                            Add-OobeTraceMarker $root $page 'Finish'
                            if ($meta.FullEvents) {
                                Write-Host '  Saving final setup files and native event logs... (may take a minute)'
                                Save-OobeTraceSetupFiles $root 'finish'
                                Save-OobeTraceEvtx $root
                            }
                            $dest=Export-OobeTrace $root $meta
                            Write-Host "  Saved: $dest" -ForegroundColor Green
                            try {Clear-OobeTraceLocal $root;Write-Host '  Recorder and local trace removed.' -ForegroundColor Green}
                            catch {Write-Host "  ZIP saved but local cleanup incomplete: $($_.Exception.Message)" -ForegroundColor Yellow}
                            return
                        } catch {Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow}
                    }
                    'X' {
                        if ((Read-Host '  Permanently discard the local experiment? Type DISCARD') -ceq 'DISCARD') {
                            if (Stop-OobeTraceWorker $root) {Clear-OobeTraceLocal $root;Write-Host '  Trace removed.';return}
                            Write-Host '  Recorder still stopping; retry.' -ForegroundColor Yellow
                        }
                    }
                    '' {return}
                }
            }
        } catch {Write-Host "  OOBE trace: $($_.Exception.Message)" -ForegroundColor Yellow}
    }

    # Early entry avoids normal bench activity, especially activation and automatic time recovery.
    try {
        $traceRoot=Get-OobeTraceRoot
        if ($env:ITAD_OOBE_TRACE -eq '1' -or [IO.File]::Exists([IO.Path]::Combine($traceRoot,'meta.json'))) {
            Remove-Item Env:ITAD_OOBE_TRACE -ErrorAction SilentlyContinue
            Show-OobeTraceMode
            return
        }
    } catch {
        Write-Host "OOBE trace preflight unavailable: $($_.Exception.Message)" -ForegroundColor Yellow
        return
    }
    $qaSession=@{Id=[guid]::NewGuid().ToString('N');Start=[datetime]::UtcNow.ToString('o');Timer=[Diagnostics.Stopwatch]::StartNew();Rows=[Collections.Generic.List[string]]::new();Errors=0;Exports=0;Used=$false;SkippedChecks=@();Integrity=@();ImageConcern=$false}
    $qaSession.Privilege=Get-ItadPrivilegeStatus
    $benchDriverRestart=$false
    $apBookmark=Get-Bookmark 'Microsoft-Windows-ModernDeployment-Diagnostics-Provider/Autopilot'
    $shellLog='Microsoft-Windows-Shell-Core/Operational'
    $shellBookmark=Get-Bookmark $shellLog
    Add-ItadTrace 'Start' @{Session=$qaSession.Id;Privilege=$qaSession.Privilege;ApBookmark=$apBookmark;ShellBookmark=$shellBookmark;State=(Get-ItadState)}
    $expectOnboardRadios = $null
    $activation = $null
    $attemptId=''
    $verifiedId=''
    $attemptDetail=''
    $attemptOutcome=$null
    $licenseRead=$null
    $attemptTimer=$null
    $lookupClues=$null
    $flow=@{Start=$null; Evidence=''}
    $settleOnce=$true
    $preferWmi=$false
    $inventory=$null
    $shape=[pscustomobject]@{Kind='Unknown';Portable=$false}
    $managementWorker=$null
    Write-Host '  ITAD  /  BENCH QA    1.0.44 (r86)    Checking hardware and setup...' -ForegroundColor Cyan
    try {
        while ($true) {
            $qaSession.SkippedChecks=@()
            $skipped=Result 'RECHECK' 'Not checked this run.'
            $license=$ap=$w=$b=$drivers=$management=$firmware=$tpmCheck=$servicing=$platformCheck=$skipped
            $canConfirm=$false;$inOobe=$false;$lookupClues=$null;$bad=@();$net=@();$link=$null
            $licenseRead=$null
            $qaSession.LastLookupClues=$null
            if (-not $managementWorker) {
                try {$managementWorker=Start-LocalManagementCheck}
                catch {$managementWorker=$null}
            }
            if (-not $inventory -or $inventory.State -ne 'OK') {
                $os=$null
                $inventory=Result 'OK' ''
                try {
                    $inv=Invoke-ItadReadStage 'System inventory' 18 @('Get-StorageLabel') {
                        $sys=Get-CimInstance Win32_ComputerSystem -OperationTimeoutSec 3
                        $bios=Get-CimInstance Win32_BIOS -OperationTimeoutSec 3
                        $cpu=Get-CimInstance Win32_Processor -OperationTimeoutSec 3 | Select-Object -First 1
                        $os=Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 3
                        if (-not ($sys.Model -and $bios.SerialNumber -and $cpu.Name -and $os.Caption)) {throw 'Incomplete inventory'}
                        [pscustomobject]@{Sys=$sys;Bios=$bios;Cpu=$cpu;Os=$os;Storage=(Get-StorageLabel)}
                    } $null
                    $sys=$inv.Sys;$bios=$inv.Bios;$cpu=$inv.Cpu;$os=$inv.Os
                    $inventory.Detail=('{0} {1} | S/N {2} | {3} | {4:N0} GiB RAM | {7} | {5} ({6})' -f $sys.Manufacturer,$sys.Model,$bios.SerialNumber,$cpu.Name,($sys.TotalPhysicalMemory/1GB),$os.Caption,$os.BuildNumber,$inv.Storage)
                } catch {$inventory=Result 'RECHECK' $_.Exception.Message}
            }
            try {$platformCheck=Invoke-ItadReadStage 'Service health' 10 @('Get-ItadServices','Get-ItadServiceDecision') {Get-ItadServices} $null}
            catch {$platformCheck=Result RECHECK "Service health unavailable: $($_.Exception.Message)"}
            Add-ItadTrace ServiceHealth $platformCheck
            # Verify UTC before the licensing request or deployment-profile interpretation.
            # NTP unavailability alone is advisory unless we have a clock warning or measured skew.
            $suspectClock=[bool]($os.LastBootUpTime -and $os.LastBootUpTime -gt (Get-Date).AddSeconds(5))
            if ($qaSession.ClockReuse) {
                $qaSession.ClockReuse=$false
                if ($qaSession.Clock.After.Quality -eq 'Skipped') {$qaSession.SkippedChecks+=@('Clock verification')}
                if ($qaSession.Clock.Sync.State -eq 'Aborted') {$qaSession.SkippedChecks+=@('Windows Time synchronization')}
            } else {[void](Invoke-ItadBenchClock $sys.PartOfDomain $suspectClock)}
            Show-Row 'Clock' (Get-ItadClockRow $qaSession.Clock)
            try {
                $fw=Invoke-ItadReadStage 'Firmware' 24 @('Result','Get-BenchChassis','Get-BenchTpm','Read-BiosClass','Convert-BiosPassword','Get-BiosRowValue','Get-ItadAmt','Get-BenchAgents','Get-BenchFirmware') {
                    $shape=Get-BenchChassis $data.Sys.Model
                    $firmware=Get-BenchFirmware $data.Sys.Manufacturer $data.Sys $data.Cpu
                    [pscustomobject]@{Shape=$shape;Firmware=$firmware}
                } @{Sys=$sys;Cpu=$cpu.Name}
                $shape=$fw.Shape;$firmware=$fw.Firmware
                if ($shape.Portable) {$expectOnboardRadios=$true}
            } catch {$firmware=Result RECHECK "Firmware query incomplete: $($_.Exception.Message)"}
            try {$tpmCheck=Invoke-ItadReadStage 'TPM' 12 @('Get-BenchTpm') {Get-BenchTpm $data} $cpu.Name}
            catch {$tpmCheck=Result RECHECK "TPM unverified: $($_.Exception.Message)"}
            Add-ItadTrace TPMReadiness $tpmCheck.Evidence
            $licenseRead=$null
            try {
                if ($preferWmi) {$license=Get-License 12 -UseWmi}
                else {
                    try {$license=Get-License 3} catch {
                        if (Test-ItadSkipped 'CIM licensing status') {throw}
                        $license=Get-License 12 -UseWmi
                        $preferWmi=$true
                    }
                }
                $licenseRead=$license.ReadEvidence
            } catch {
                $preferWmi=$false
                $licenseRead=@{Query=$(if ((Test-ItadSkipped 'CIM licensing status') -or (Test-ItadSkipped 'WMI licensing status')) {'Aborted'} else {'Failed'});Codes=@(Get-ItadErrorCodes $_.Exception.Message)}
                $license=Result 'RECHECK' ('Windows licensing read unavailable. '+$_.Exception.Message)
            }
            if ($license.State -in 'VERIFY','ACTIVATE' -and -not (Test-ItadSkipped 'CIM licensing status') -and -not (Test-ItadSkipped 'WMI licensing status')) {
                if ($attemptId -ne $license.ActivationId -and -not $activation) {
                    $attemptId=$license.ActivationId
                    $verifiedId=''
                    $attemptDetail=''
                    $sppBookmark=Get-Bookmark 'Application'
                    $attemptTimer=[Diagnostics.Stopwatch]::StartNew()
                    $attemptOutcome=[pscustomobject]@{State='Requested'}
                    Add-ItadTrace 'ActivationRequested' @{}
                    try {$activation=Start-Activation $attemptId}
                    catch {
                        $attemptDetail=$_.Exception.Message
                        $attemptOutcome=[pscustomobject]@{State='LaunchFailed';Codes=@(Get-ItadErrorCodes $attemptDetail)}
                        Add-ItadTrace ActivationOutcome $attemptOutcome
                    }
                }
                if ($license.State -eq 'VERIFY' -and $verifiedId -eq $license.ActivationId) {
                    $license=Result 'OK' 'Activated. Windows accepted the activation request.'
                } elseif ($license.State -eq 'ACTIVATE') {
                    $license=Result 'HOLD' ("Windows reports this installation is not activated. "+$attemptDetail)
                } else {
                    $license=Result 'RECHECK' ("Locally licensed. "+$attemptDetail)
                }
            }
            if ($license.State -in 'RECHECK','HOLD' -and -not $activation) {
                $sppRow=$platformCheck.Rows | Where-Object Name -eq 'sppsvc' | Select-Object -First 1
                if ($sppRow.Start -eq 'Disabled' -or $sppRow.Status -eq 'Missing') {$license.Detail+=' Software Protection service disabled/missing; inspect image.'}
                elseif ($sppRow.Status -eq 'Stopped') {$license.Detail+=' Software Protection idle/stopped; inspect service events (not proof of failure).'}
                if ($licenseRead.Reason -and $licenseRead.Reason -ne '0x00000000') {$license.Detail+=" $($licenseRead.Reason) $(Get-ItadCodeHint $licenseRead.Reason)"}
            }
            $license | Add-Member NoteProperty Evidence @{Read=$licenseRead;Attempt=$attemptOutcome} -Force
            Add-ItadTrace 'Activation' (Get-ItadObservation $license)
            $canConfirm=$false
            $inOobe=$false
            $link=$null
            try {
                $ap=Read-ItadApStage $os.LastBootUpTime
                $inOobe=$ap.InOobe
            } catch {$ap=Result 'RECHECK' $_.Exception.Message; $flow.Evidence=''}
            try {
                $radios=Invoke-ItadReadStage 'PnP / network inventory' 16 @('Result','Convert-ItadNetRow','Test-ItadWifiName','Test-ItadWifiAdapter','Test-ItadWifiPnpFault','Get-ItadWlanInterfaces','Get-ItadWifiDecision','Get-ItadRadioSnapshot') {
                    Get-ItadRadioSnapshot
                } $null
                $pnp=@($radios.Pnp)
                if (-not $pnp.Count) {throw 'PnP inventory unavailable'}
                $bad=@($pnp | Where-Object Status -ne 'OK')
                $drivers=if ($bad.Count) {Result 'NOTE' (($bad | Select-Object -First 3 -ExpandProperty FriendlyName) -join ', ')} else {Result 'OK' 'Present devices report healthy.'}
                $bt=@($pnp | Where-Object {$_.Class -eq 'Bluetooth' -and $_.InstanceId -match '^(USB|PCI|ACPI|UART)\\'})
                $net=@($radios.Net)
                $w=Get-ItadWifiDecision $radios $false
                $bg=@($bt | Where-Object Status -eq 'OK')
                if ($null -eq $expectOnboardRadios -and ($w.State -ne 'OK' -or -not $bg.Count)) {
                    do {
                        $answer=(Read-Host 'Is this unit supposed to have onboard Wi-Fi and Bluetooth? [Y/n]').Trim()
                    } until ($answer -in '','y','yes','n','no')
                    $expectOnboardRadios=$answer -notin 'n','no'
                }
                $w=Get-ItadWifiDecision $radios ($false -eq $expectOnboardRadios)
                $link=@($net | Where-Object Status -eq 'Up')
                $b=Get-Radio $bt $bg ($false -eq $expectOnboardRadios) ($(if ($bg.Count) {$bg.FriendlyName} else {$bt.FriendlyName}) -join ', ')
            } catch {$w=$b=$drivers=Result 'RECHECK' "Hardware inventory incomplete. $($_.Exception.Message)"}
            if ($activation) {
                if ($activation.State -notin 'Completed','Failed','Stopped') {
                    Write-Host 'Checking Windows activation...'
                    $left=[math]::Max(1,40-[int]$attemptTimer.Elapsed.TotalSeconds)
                    $wait=Wait-ItadJob $activation $left 'Online activation' -Bench
                    if ($wait -ne 'Completed') {
                        Remove-Job $activation -Force
                        $activation=$null
                        $attemptDetail="Activation request ${wait}."
                        $attemptOutcome=[pscustomobject]@{State=$wait;Seconds=[math]::Round($attemptTimer.Elapsed.TotalSeconds,1)}
                        Add-ItadTrace ActivationOutcome $attemptOutcome
                        if ($wait -ne 'Aborted') {Show-ActivationEvidence $sppBookmark $attemptId}
                    }
                }
                }
            if ($activation -and $activation.State -in 'Completed','Failed','Stopped') {
                $verifiedId=''
                try {
                    $reply=@(Receive-Job $activation -ErrorAction Stop)
                    if ($reply.Count -ne 1 -or $null -eq $reply[0]) {throw 'Missing activation result'}
                    $code='0x{0:X8}' -f [uint32]$reply[0]
                    $attemptOutcome=[pscustomobject]@{State=$(if ([uint32]$reply[0] -eq 0) {'Accepted'} else {'Rejected'});Code=$code;Seconds=[math]::Round($attemptTimer.Elapsed.TotalSeconds,1)}
                    if ([uint32]$reply[0] -ne 0) {throw "Activation returned ${code}: $(Get-ItadCodeHint $code)"}
                    $verifiedId=$attemptId
                    $attemptDetail='Activation succeeded; checking local status.'
                } catch {
                    $attemptDetail='Online activation unconfirmed. '+$_.Exception.Message
                    if (-not $attemptOutcome -or $attemptOutcome.State -eq 'Requested') {
                        $attemptOutcome=[pscustomobject]@{State='Failed';Codes=@(Get-ItadErrorCodes $_.Exception.Message);Seconds=[math]::Round($attemptTimer.Elapsed.TotalSeconds,1)}
                    }
                }
                Add-ItadTrace ActivationOutcome $attemptOutcome
                if (-not $verifiedId) {Show-ActivationEvidence $sppBookmark $attemptId}
                Remove-Job $activation -Force
                $activation=$null
            }

            if ($verifiedId -and $license.State -in 'RECHECK','HOLD' -and -not (Test-ItadSkipped 'Online activation') -and -not (Test-ItadSkipped 'CIM licensing status') -and -not (Test-ItadSkipped 'WMI licensing status') -and $licenseRead.Query -eq 'Completed') {
                try {
                    $again=if ($preferWmi) {Get-License 12 -UseWmi} else {Get-License 3}
                    $licenseRead=$again.ReadEvidence
                    if ($again.State -eq 'VERIFY' -and $again.ActivationId -eq $verifiedId) {
                        $license=Result 'OK' 'Activated. Windows accepted the activation request.'
                    } elseif ($again.State -eq 'ACTIVATE') {$license=Result HOLD 'Online request accepted, but local Windows still reports unlicensed.'}
                    else {$license=Result RECHECK 'Online request accepted; local licensing verification incomplete.'}
                } catch {$licenseRead=@{Query='Incomplete';Codes=@(Get-ItadErrorCodes $_.Exception.Message)};$license=Result RECHECK 'Online request accepted; local licensing read incomplete.'}
            } elseif ($attemptOutcome -and $attemptOutcome.State -in 'Timeout','Aborted','Rejected','Failed','LaunchFailed' -and $license.State -in 'HOLD','RECHECK') {
                $license.Detail+=" $attemptDetail"
            }
            $license | Add-Member NoteProperty Evidence @{Read=$licenseRead;Attempt=$attemptOutcome} -Force
            Add-ItadTrace Activation (Get-ItadObservation $license)
            if ($settleOnce -and -not (Test-ItadSkipped 'Autopilot evidence') -and ($ap.RetryAvailable -or $ap.State -eq 'RECHECK')) {
                $settleOnce=$false
                $delay=if ($ap.RetryAvailable) {50} else {20}
                Write-Host 'Waiting briefly for Autopilot evidence... [Esc] Skip'
                for ($i=0;$i -lt $delay;$i++) {
                    if (Test-ItadAbortKey) {Set-ItadAbort 'Autopilot evidence' $true;break}
                    Start-Sleep -Milliseconds 100
                }
            }
            if ($b.State -eq 'OK') {
                Write-Host '  Bluetooth radio  [Esc] Skip' -ForegroundColor DarkCyan
                $windowsBluetooth=@(Get-BluetoothRadios)
                $onRadios=@($windowsBluetooth | Where-Object State -eq 'On')
                if (Test-ItadSkipped 'Bluetooth radio') {$b=Result RECHECK 'Bluetooth radio check skipped.'}
                if ($b.State -eq 'OK' -and -not $onRadios.Count) {
                    $offRadio=$windowsBluetooth | Where-Object State -eq 'Off' | Select-Object -First 1
                    if ($offRadio) {
                        Write-Host 'Bluetooth is off in Windows. Turning it on...'
                        try {
                            Enable-BluetoothRadio $offRadio
                            $b.Detail+=' | Bluetooth turned on automatically.'
                        } catch {
                            $reason=$_.Exception.GetBaseException().Message
                            $b=Result 'RECHECK' "$($b.Detail) | Could not turn on Bluetooth. $reason Check Settings > Bluetooth & devices, then press R."
                        }
                    } elseif ($windowsBluetooth.Count -and -not @($windowsBluetooth | Where-Object State -ne 'Disabled').Count) {
                        $b=Result 'DISABLED' "$($b.Detail) | Windows reports the radio disabled. Check airplane mode, hardware switch, or BIOS."
                    }
                }
                if (Test-ItadSkipped 'Bluetooth radio') {$b=Result RECHECK 'Bluetooth radio check skipped.'}
                if ($b.State -eq 'OK') {
                    # Run the potentially blocking native classic inquiry off the menu thread.
                    try {
                        $discovery=Invoke-ItadReadStage 'Bluetooth discovery' 14 @('Result','Find-BluetoothDevice','Add-ItadTrace') {
                            $qaSession=@{Id='worker';Timer=[Diagnostics.Stopwatch]::StartNew();Rows=[Collections.Generic.List[string]]::new();Errors=0}
                            $result=Find-BluetoothDevice $data
                            [pscustomobject]@{Result=$result;Rows=@($qaSession.Rows)}
                        } $b
                        $b=$discovery.Result
                        foreach ($raw in $discovery.Rows) {try {$row=ConvertFrom-Json $raw;Add-ItadTrace $row.Kind $row.Data} catch {}}
                        Add-ItadTrace BluetoothDiscovery (Get-ItadObservation $b)
                    } catch {$b=Result RECHECK "Bluetooth discovery incomplete: $($_.Exception.Message)"}
                }
            }
            # Wireless/activation work can give OOBE time to retrieve more information.
            # Re-read at the end, even when the early Autopilot result was green.
            if (-not (Test-ItadSkipped 'Autopilot evidence') -and ($ap.State -notin 'HOLD','REVIEW' -or $ap.RetryAvailable)) {
                if ($tpmCheck.State -eq 'RECHECK' -and -not (Test-ItadSkipped 'TPM')) {
                    try {$tpmCheck=Invoke-ItadReadStage 'TPM recheck' 12 @('Get-BenchTpm') {Get-BenchTpm $data} $cpu.Name; Add-ItadTrace TPMReadiness $tpmCheck.Evidence}
                    catch {$tpmCheck=Result RECHECK 'TPM recheck incomplete.'}
                }
                try {$ap=Read-ItadApStage $os.LastBootUpTime;$inOobe=$ap.InOobe}
                catch {
                    if ($ap.State -in 'HOLD','REVIEW') {$ap.Detail+=' Follow-up evidence unavailable; earlier positive evidence retained.'}
                    else {$ap=Result 'RECHECK' $_.Exception.Message; $inOobe=$false}
                }
            }
            # OOBE can adjust UTC or produce a new clock warning while other tests run.
            # One bounded follow-up only. Never retry a sync indefinitely.
            $tlsClockHint=(@($attemptOutcome.Code)+@($attemptOutcome.Codes)+@($licenseRead.Reason)) -contains '0x80072F8F'
            if (-not (Test-ItadSkipped 'Autopilot evidence') -and ($ap.State -notin 'HOLD','REVIEW') -and
                ((Test-ItadClockFollowup $qaSession.Clock $ap $os.LastBootUpTime) -or
                 ($tlsClockHint -and $qaSession.Clock.After.Quality -eq 'Unverified' -and -not $qaSession.Clock.Sync))) {
                $clockClue=[bool]($suspectClock -or $ap.Evidence.ClockRecord -or $ap.Evidence.DdsScope -eq 'Time unverified' -or $ap.Detail -match 'clock (warning|discrepancy)')
                [void](Invoke-ItadBenchClock $sys.PartOfDomain $clockClue)
                Show-Row 'Clock' (Get-ItadClockRow $qaSession.Clock)
                try {$ap=Read-ItadApStage $os.LastBootUpTime;$inOobe=$ap.InOobe}
                catch {$ap=Result RECHECK "Autopilot follow-up unavailable: $($_.Exception.Message)"}
                if ($qaSession.Clock.Sync -and $license.State -in 'HOLD','RECHECK') {$license.Detail+=' Time recovery attempted; press R to retry activation.'}
            }
            if ((Test-ItadSkipped 'Autopilot evidence') -and $ap.State -notin 'HOLD','REVIEW') {$ap.State='RECHECK';$ap.Detail+=' Autopilot check skipped.'}
            $canConfirm=$inOobe -and -not (Test-ItadSkipped 'Autopilot evidence') -and $ap.State -eq 'RECHECK' -and -not $flow.Evidence
            $lookupClues=$null
            if ($ap.State -eq 'RECHECK' -and -not (Test-ItadSkipped 'Autopilot evidence')) {
                $lookupClues=$qaSession.LastLookupClues
                $latestCode=@($lookupClues.Rows | Where-Object {$_.AfterLaunch -and $_.Codes.Count} | Select-Object -First 1)
                if ($latestCode.Count) {foreach ($c in $latestCode[0].Codes) {$ap.Detail+=" Recent event $($latestCode[0].Event): $c $(Get-ItadCodeHint $c)"}}
                if ($null -ne $link -and -not $link.Count) {$ap.Detail+=' No active physical network link.'}
            }
            $localReply=Receive-LocalManagementCheck $managementWorker
            $managementWorker=$null
            $management=Get-LocalManagementDecision $sys.PartOfDomain $localReply
            $management | Add-Member NoteProperty Evidence ([pscustomobject]@{
                ADJoined=$sys.PartOfDomain
                Entra=$(if ($localReply) {$localReply.Join} else {'UNKNOWN'})
                EntraSource=$(if ($localReply) {$localReply.JoinSource} else {'UNKNOWN'})
                MDM=$(if ($localReply) {$localReply.Mdm} else {'UNKNOWN'})
            })
            if ($shape.Portable) {
                $b=Get-PortableRadio (Result $b.State $b.Detail) bthserv
            }
            try {
                $servicing=Invoke-ItadReadStage 'Servicing / restart status' 10 @('Result','Get-RestartStatus') {
                    $benchDriverRestart=$data
                    Get-RestartStatus
                } $benchDriverRestart
            } catch {$servicing=Result RECHECK 'Servicing status unavailable.'}
            $benchPass=Test-BenchPass $inventory $license $ap $w $b $management $benchDriverRestart
            if (-not (Test-ItadHealthGate $qaSession.SkippedChecks $firmware $tpmCheck $platformCheck $qaSession.ImageConcern) -or -not (Test-ItadPrivilegeGate $qaSession.Privilege)) {$benchPass=$false}
            Show-ItadBench
            $traceState=$null
            if (-not @($qaSession.SkippedChecks | Where-Object {$_}).Count) {$traceState=Get-ItadState}
            Add-ItadTrace 'BenchResult' ([ordered]@{
                RecommendedAction=(Get-ItadCurrentRecommendation $ap $benchPass)
                Serial=$bios.SerialNumber;Pass=$benchPass;Inventory=$inventory.State;Activation=(Get-ItadObservation $license);Autopilot=(Get-ItadObservation $ap)
                Wifi=(Get-ItadObservation $w);Bluetooth=(Get-ItadObservation $b);Management=(Get-ItadObservation $management);Servicing=$servicing.State
                Clock=$qaSession.Clock;Firmware=$firmware;TPM=$tpmCheck;Chassis=$shape;Services=$platformCheck;ImageConcern=[bool]$qaSession.ImageConcern
                RadioExpected=$expectOnboardRadios;PersonalScreenObserved=[bool]$flow.Evidence;DeviceState=$drivers.State
                Problems=@($bad | ForEach-Object {[ordered]@{Class=$_.Class;Status=$_.Status;Problem=[string]$_.Problem}})
                Links=@($net | ForEach-Object {[ordered]@{Status=[string]$_.Status;Medium=[string]$_.NdisPhysicalMedium;Driver=$_.DriverVersion}})
                SkippedChecks=@($qaSession.SkippedChecks);State=$traceState
            })
            $actions=@('R Recheck','D Drivers','L Logs / USB','U Save ZIP','F Full details','A AP evidence')
            $actions+=@('N Network / time','C Clock / sync','T Troubleshoot','O OOBE R&D trace')
            if ($canConfirm) {$actions+='V Note personal setup'}
            $firstPrompt=$true
            while ($true) {
                $action=Read-ItadAction $actions $ap $benchPass $firstPrompt
                $firstPrompt=$false
                if (-not $action) {break}
                if ($action -eq 'A') {
                    try {Show-ItadPhoto} catch {Write-Host "AP diagnostics unavailable. $($_.Exception.Message)" -ForegroundColor Yellow}
                    continue
                }
                if ($action -eq 'F') {Show-ItadBench -Full;continue}
                if ($action -eq 'O') {Show-OobeTraceMode;return}
                if ($action -eq 'T') {
                    try {Show-ItadTroubleshoot} catch {Show-ItadText "Diagnostic unavailable: $($_.Exception.Message)" Yellow}
                    if ($platformCheck.State -eq 'RECHECK' -or $qaSession.ImageConcern) {$benchPass=$false}
                    Show-ItadBench
                    [void](Export-ItadBundle 'DIAGNOSTIC' $ap $benchPass)
                    continue
                }
                if ($action -notin 'U','S','B','R','D','N','C','V','L') {continue}
                Add-ItadTrace 'Action' @{Key=$action}
                if ($action -eq 'L') {Show-ItadLogs;Show-ItadBench;continue}
                if ($action -eq 'U') {[void](Export-ItadBundle 'MANUAL' $ap $benchPass $true);continue}
                if ($action -eq 'N') {
                    Show-AutopilotConnectivity
                    Show-Row 'Clock' (Get-ItadClockRow $qaSession.Clock) -Full
                    Show-ItadText 'Press C on the main menu to measure UTC again and attempt configured Windows time sync if needed.' Cyan
                    continue
                }
                if ($action -eq 'C') {
                    $clockClue=[bool]($suspectClock -or $ap.Evidence.ClockRecord -or $ap.Evidence.DdsScope -eq 'Time unverified' -or $ap.Detail -match 'clock (warning|discrepancy)')
                    [void](Invoke-ItadBenchClock $sys.PartOfDomain $clockClue)
                    Show-Row 'Clock' (Get-ItadClockRow $qaSession.Clock) -Full
                    if ($qaSession.Clock.After.Quality -eq 'Skipped' -or (Test-ItadSkipped 'Windows Time synchronization')) {$benchPass=$false}
                    # Always recompute the bench verdict after this potentially changing operation.
                    # Reuse this just-measured sample on the immediately following sweep.
                    $qaSession.ClockReuse=$true
                    $action='R'
                    break
                }
                if ($action -eq 'D') {
                    $qaSession.RepairAttempt=$false
                    Repair-Radios
                    if ($qaSession.DriverReboot) {$benchDriverRestart=$true}
                    if (-not $qaSession.RepairAttempt) {Show-ItadBench;continue}
                }
                if ($action -eq 'V' -and -not $canConfirm) {continue}
                break
            }
            if (-not $action) {break}
            try {
                if ($action -eq 'V' -and $canConfirm) {
                    $answer=Read-Host 'On this unit, do you see Set up for personal use, or did you select it and reach personal Microsoft sign-in? [y/N]'
                    Add-ItadTrace 'PersonalScreen' @{Confirmed=($answer -eq 'y')}
                    if ($answer -eq 'y') {$flow.Evidence='Technician observed personal setup; cloud lookup still unconfirmed.'}
                    continue
                }
                if ($action -eq 'N') {Show-AutopilotConnectivity; continue}
                if ($action -eq 'S') {
                    if ($benchPass) {
                        try {$platformCheck=Invoke-ItadReadStage 'Final service health' 10 @('Get-ItadServices','Get-ItadServiceDecision') {Get-ItadServices} $null}
                        catch {$platformCheck=Result RECHECK 'Final service status unavailable.'}
                        Add-ItadTrace ServiceHealthFinal $platformCheck
                        if ($platformCheck.State -eq 'RECHECK' -or $qaSession.ImageConcern) {
                            $benchPass=$false
                            [void](Export-ItadBundle 'CANCELLED' $ap $false)
                            Show-Row 'Services' $platformCheck -Full
                            Show-ItadText 'Windows health changed; shutdown cancelled. Press R.' Yellow
                            continue
                        }
                        try {$tpmCheck=Invoke-ItadReadStage 'Final TPM' 12 @('Get-BenchTpm') {Get-BenchTpm $data} $cpu.Name; Add-ItadTrace TPMReadiness $tpmCheck.Evidence; $finalAp=Read-ItadApStage $os.LastBootUpTime}
                        catch {$finalAp=Result 'RECHECK' $_.Exception.Message}
                        if (@($qaSession.SkippedChecks).Count -or -not (Test-AutopilotPass $finalAp)) {
                            Add-ItadTrace 'ShutdownCancelled' (Get-ItadObservation $finalAp)
                            [void](Export-ItadBundle 'CANCELLED' $finalAp $false)
                            Show-Row 'Autopilot' $finalAp
                            Write-Host 'Final Autopilot recheck changed the verdict. HOLD FOR RECHECK; shutdown cancelled.' -ForegroundColor Yellow
                            continue
                        }
                        $lateAgents=Get-BenchAgents
                        Add-ItadTrace FirmwareAgentRecheck $lateAgents
                        if ($lateAgents.Evidence.Count -or $lateAgents.Manual.Count) {
                            $firmware.State=if ($lateAgents.Evidence.Count) {'REVIEW'} else {'RECHECK'}
                            $firmware.Agent=$lateAgents.Evidence
                            $firmware.AgentCoverage=$lateAgents.Coverage
                            $firmware.Manual=@($firmware.Manual)+@($lateAgents.Manual)
                            $firmware.Detail=(@($lateAgents.Evidence)+@($lateAgents.Manual)) -join ', '
                            $benchPass=$false
                            [void](Export-ItadBundle 'CANCELLED' $finalAp $false)
                            Show-Row 'Firmware' $firmware -Full
                            Write-Host 'Final agent check changed the verdict. Shutdown cancelled. Press R.' -ForegroundColor Yellow
                            continue
                        }
                        if ($finalAp.State -ne $ap.State -or $finalAp.Detail -ne $ap.Detail) {Show-Row 'Autopilot' $finalAp}
                    } else {
                        Write-Host 'Shutting down a held unit; do not mark it passed.' -ForegroundColor Yellow
                    }
                    if ($env:ITAD_QA_LOG_DIR) {
                        $receiptAp=if ($benchPass) {$finalAp} else {$ap}
                        try {
                            Write-BenchReceipt $env:ITAD_QA_LOG_DIR $bios.SerialNumber $sys.Model $os.BuildNumber $os.LastBootUpTime $benchPass $inventory $license $receiptAp $w $b $management $servicing 'FINAL_SHUTDOWN'
                        } catch {
                            Write-Host "QA receipt not saved: $($_.Exception.Message). Shutdown cancelled; correct the log folder or unset ITAD_QA_LOG_DIR." -ForegroundColor Yellow
                            continue
                        }
                    }
                    $shutdownAp=if ($benchPass) {$finalAp} else {$ap}
                    Add-ItadTrace 'ShutdownRequest' @{Pass=$benchPass;Autopilot=(Get-ItadObservation $shutdownAp)}
                    if (-not (Export-ItadBundle 'FINAL_SHUTDOWN' $shutdownAp $benchPass)) {
                        if ((Read-Host 'USB log missing. Shut down without final USB export? [y/N]') -ne 'y') {continue}
                    }
                    shutdown.exe /s /t 0
                    break
                }
                if ($action -eq 'B') {
                    if (-not (Export-ItadBundle 'PRE_RESTART' $ap $benchPass)) {
                        if ((Read-Host 'USB log missing. Restart without USB export? [y/N]') -ne 'y') {continue}
                    }
                    shutdown.exe /r /t 0; break
                }
                if ($action -eq 'R' -and (@($qaSession.SkippedChecks).Count -or $license.State -in 'RECHECK','HOLD')) {$attemptId='';$settleOnce=$true}
            } catch {Write-Host $_.Exception.Message -ForegroundColor Yellow}
        }
    } finally {
        if ($activation) {Remove-Job $activation -Force}
        if ($managementWorker) {Remove-Job $managementWorker -Force -ErrorAction SilentlyContinue}
    }
}
