[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$InputZip,
    [Parameter(Mandatory=$true)][string]$OutputFolder,
    [string]$ModRootInZip = '',
    [string]$PackageZip = '',
    [switch]$SkipLegacyAssets
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-SafeRelativePath([string]$Path) {
    $normalized = $Path.Replace('\','/').TrimStart('/')
    if ([string]::IsNullOrWhiteSpace($normalized) -or $normalized -match '^[A-Za-z]:' ) { return $null }
    $parts = @($normalized -split '/')
    if ($parts -contains '..') { return $null }
    return ($parts | Where-Object { $_ -and $_ -ne '.' }) -join '/'
}

function Write-Json([string]$RelativePath, $Value) {
    $target = Join-Path $script:outputPath ($RelativePath.Replace('/', [IO.Path]::DirectorySeparatorChar))
    [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target))
    $json = ConvertTo-Json -InputObject $Value -Depth 100
    [IO.File]::WriteAllText($target, $json + "`n", [Text.UTF8Encoding]::new($false))
}

function Read-EntryText([IO.Compression.ZipArchiveEntry]$Entry) {
    $stream = $Entry.Open()
    try {
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

function Copy-EntryToFile([IO.Compression.ZipArchiveEntry]$Entry, [string]$RelativePath) {
    $safe = Get-SafeRelativePath $RelativePath
    if (-not $safe) { $script:report.warnings.Add("Пропущен небезопасный путь: $RelativePath"); return $false }
    $target = Join-Path $script:outputPath ($safe.Replace('/', [IO.Path]::DirectorySeparatorChar))
    if (Test-Path -LiteralPath $target) { return $true }
    [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target))
    $source = $Entry.Open()
    try {
        $destination = [IO.File]::Open($target, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $source.CopyTo($destination, 1048576) } finally { $destination.Dispose() }
    } finally { $source.Dispose() }
    return $true
}

function Get-RootCandidates([string]$EntryName) {
    $path = $EntryName.Replace('\','/')
    $results = [Collections.Generic.List[object]]::new()
    if ($path -match '^(?<root>(?:.*/)?)(?<relative>data/(?:songs/)?[^/]+/(?:charts/)?[^/]+\.json)$') {
        $relative = $Matches.relative
        if ($relative -notmatch '^data/(?:weeks|characters|stages|events)/') {
            $results.Add(@{ root=$Matches.root; relative=$relative })
        }
    }
    if ($path -match '^(?<root>(?:.*/)?)(?<relative>songs/[^/]+/charts/[^/]+\.json)$') {
        $results.Add(@{ root=$Matches.root; relative=$Matches.relative })
    }
    return @($results)
}

function Get-ChartShape($Document) {
    if ($null -eq $Document) { return $null }
    if ($Document -is [System.Collections.IDictionary] -and $Document.chartVersion) { return $null }
    $song = $Document
    if ($Document -is [System.Collections.IDictionary] -and $Document.metadata -is [System.Collections.IDictionary]) {
        $song = @{} + $Document.metadata
        foreach ($key in $Document.Keys) { $song[$key] = $Document[$key] }
    } elseif ($Document -is [System.Collections.IDictionary] -and $Document.song -is [System.Collections.IDictionary]) {
        $song = $Document.song
    }
    if ($song.notes -is [array] -and @($song.notes | Where-Object { $_ -is [System.Collections.IDictionary] -and $_.sectionNotes -is [array] }).Count -gt 0) { return @{ song=$song; format='legacy' } }
    if ($song.sections -is [array] -and @($song.sections | Where-Object { $_ -is [System.Collections.IDictionary] -and ($_.sectionNotes -is [array] -or $_.notes -is [array]) }).Count -gt 0) { return @{ song=$song; format='sections' } }
    if ($song.strumLines -is [array] -or $song.strumlines -is [array] -or $song.noteData -is [array] -or $song.notes -is [array]) { return @{ song=$song; format='modern' } }
    return $null
}

function Convert-EventList($SourceEvents) {
    $result = [Collections.Generic.List[object]]::new()
    foreach ($event in @($SourceEvents)) {
        if ($event -is [array]) {
            $time = Num $event[0]
            foreach ($item in @($event[1])) {
                if ($item -is [array] -and $item.Count -gt 0) {
                    $result.Add(@{ t=$time; e=[string]$item[0]; v=@{ value1=if($item.Count -gt 1){[string]$item[1]}else{''}; value2=if($item.Count -gt 2){[string]$item[2]}else{''} } })
                }
            }
        } elseif ($event -is [System.Collections.IDictionary]) {
            $values = $event.v
            if ($null -eq $values) { $values = $event.values }
            if ($values -is [array]) { $values = @{ value1=if($values.Count -gt 0){[string]$values[0]}else{''}; value2=if($values.Count -gt 1){[string]$values[1]}else{''} } }
            if ($null -eq $values) { $values = @{} }
            $result.Add(@{ t=(Num $(if($null -ne $event.t){$event.t}else{$event.time})); e=[string]$(if($event.e){$event.e}else{$event.name}); v=$values })
        }
    }
    return @($result | Sort-Object { $_.t })
}

function Convert-PsychEventToVSlice($Event) {
    $name=[string]$Event.e
    $value1=[string]$Event.v.value1
    $value2=[string]$Event.v.value2
    switch -Regex ($name.Trim().ToLowerInvariant()) {
        '^(focuscamera|playanimation)$' { return $Event }
        '^play animation$' {
            $target=switch -Regex ($value2.Trim().ToLowerInvariant()) {
                '^(bf|boyfriend|player)$' {'boyfriend';break}
                '^(dad|opponent)$' {'dad';break}
                '^(gf|girlfriend)$' {'girlfriend';break}
                default {if($value2.Trim()){$value2.Trim()}else{'boyfriend'}}
            }
            return @{t=$Event.t;e='PlayAnimation';v=@{anim=$value1;target=$target;force=$false}}
        }
        '^camera follow pos$' {
            $x=0.0;$y=0.0
            $validX=[double]::TryParse($value1,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$x)
            $validY=[double]::TryParse($value2,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$y)
            if($validX -and $validY -and -not [double]::IsInfinity($x) -and -not [double]::IsInfinity($y)){
                return @{t=$Event.t;e='FocusCamera';v=@{char=-1;x=$x;y=$y;ease='INSTANT'}}
            }
            $script:report.unsupported.Add(@{type='song-event';name=$name;time=$Event.t;reason='Psych empty-coordinate camera reset cannot be inferred safely; event data preserved.';suggestedFix='Set explicit coordinates or target Player/Opponent/Girlfriend with a V-Slice FocusCamera event.'})
            return $Event
        }
        default {
            $script:report.unsupported.Add(@{type='song-event';name=$name;time=$Event.t;reason='Psych event was preserved without behavior translation.';suggestedFix='Use a V-Slice built-in event or implement a ScriptedSongEvent .hxc.'})
            return $Event
        }
    }
}

function Num($Value, [double]$Fallback = 0) {
    if ($null -eq $Value) { return $Fallback }
    try { $parsed = [double]$Value; if ([double]::IsNaN($parsed) -or [double]::IsInfinity($parsed)) { return $Fallback }; return $parsed } catch { return $Fallback }
}

function Normalize-Id([string]$Value) {
    $id = ($Value.Normalize([Text.NormalizationForm]::FormKD).ToLowerInvariant() -replace '[^a-z0-9_-]+','-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($id)) { return 'converted-song' }
    return $id
}

function Get-Difficulty([string]$Path, $Song) {
    $name = [IO.Path]::GetFileNameWithoutExtension($Path).ToLowerInvariant().Replace('_','-')
    if ($name -match '(?:^|[-. ])(easy|normal|hard|erect|nightmare)(?:$|[-. ])') { return $Matches[1] }
    $custom = if ($Song.difficultyName) { $Song.difficultyName } elseif ($Song.difficulty) { $Song.difficulty } else { $null }
    if ($custom -is [string] -and $custom.Trim()) { return Normalize-Id $custom }
    $tail = ($name -replace '-chart$','').Split('-')[-1]
    if ($name.Contains('-') -and $tail -notin @('chart','notes','json')) { return Normalize-Id $tail }
    return 'normal'
}

function Get-NoteKind($Value, $Song) {
    if ($Value -is [string]) { if ($Value -eq 'normal') { return '' }; return $Value }
    if ($null -eq $Value) { return '' }
    $index = [int](Num $Value -1)
    $legacyTypes = @('', 'Alt Animation', 'Hey!', 'Hurt Note', 'GF Sing', 'No Animation')
    if ($Song.noteTypes -is [array] -and $index -ge 0 -and $index -lt $Song.noteTypes.Count) { return [string]$Song.noteTypes[$index] }
    if ($index -ge 0 -and $index -lt $legacyTypes.Count) { return $legacyTypes[$index] }
    return ''
}

function Convert-Chart($Song, [string]$Format, [string]$Difficulty, [string]$SourcePath, [object[]]$SeparateEvents) {
    $notes = [Collections.Generic.List[object]]::new()
    $events = [Collections.Generic.List[object]]::new()
    foreach ($event in (Convert-EventList $Song.events)) { $events.Add($event) }
    foreach ($event in $SeparateEvents) { $events.Add($event) }
    $baseBpm = Num $Song.bpm 100
    if ($baseBpm -le 0) { $baseBpm = 100 }
    $signature = if ($Song.timeSignature -is [array]) { $Song.timeSignature } else { @(4,4) }
    $changes = [Collections.Generic.List[object]]::new()
    $changes.Add(@{ t=0; bpm=$baseBpm; n=[int](Num $signature[0] 4); d=[int](Num $signature[1] 4); bt=@(4,4,4,4) })
    $warnings = [Collections.Generic.List[string]]::new()

    if ($Format -in @('legacy','sections')) {
        $sectionTime = 0.0; $currentBpm = $baseBpm; $lastMustHit = $false
        foreach ($section in @($(if($Song.notes){$Song.notes}else{$Song.sections}))) {
            if ($null -eq $section) { continue }
            if ($section.changeBPM -and (Num $section.bpm) -gt 0) {
                $currentBpm = Num $section.bpm
                $changes.Add(@{ t=$sectionTime; bpm=$currentBpm; n=4; d=4; bt=@(4,4,4,4) })
            }
            $beats = Num $(if($null -ne $section.sectionBeats){$section.sectionBeats}elseif($null -ne $section.beats){$section.beats}else{(Num $section.lengthInSteps 16)/4}) 4
            if ($beats -le 0) { $beats = 4 }
            $denominator = [int](Num $(if($section.sectionDenominator){$section.sectionDenominator}else{$section.denominator}) 4)
            if ($denominator -le 0) { $denominator = 4 }
            if ($section.changeTimeSignature -or $denominator -ne 4) { $changes.Add(@{ t=$sectionTime; bpm=$currentBpm; n=[int]$beats; d=$denominator; bt=@(4,4,4,4) }) }
            $mustHit = [bool]$section.mustHitSection
            if ($mustHit -ne $lastMustHit) { $events.Add(@{ t=$sectionTime; e='FocusCamera'; v=@{ char=if($mustHit){0}else{1} } }); $lastMustHit=$mustHit }
            if ($section.gfSection) { $warnings.Add('GF section/camera focus needs a manual check.') }
            if ($section.altAnim) { $warnings.Add('Section altAnim is retained in source only; verify its note animations.') }
            if ($section.changeScrollSpeed) { $warnings.Add('Per-section scroll speed is not represented in V-Slice chart data.') }
            $sectionNotes = if ($section.sectionNotes -is [array]) { $section.sectionNotes } elseif ($section.notes -is [array]) { $section.notes } else { @() }
            foreach ($note in $sectionNotes) {
                if ($note -is [array] -and $note.Count -ge 2) {
                    $lane = [int](Num $note[1]); $time = Num $note[0]
                    if ($lane -lt 0) {
                        $events.Add(@{ t=$time; e=[string]$note[2]; v=@{ value1=[string]$(if($note.Count -gt 3){$note[3]}else{''}); value2=[string]$(if($note.Count -gt 4){$note[4]}else{''}) } })
                        continue
                    }
                    $player = if ($lane -ge 4) { -not $mustHit } else { $mustHit }
                    $kind = Get-NoteKind $(if($note.Count -gt 3){$note[3]}else{$null}) $Song
                    $row = @{ t=$time; d=(($lane % 4 + 4) % 4) + $(if($player){0}else{4}) }
                    $length = Num $(if($note.Count -gt 2){$note[2]}else{0})
                    if ($length -gt 0) { $row.l=$length }; if ($kind) { $row.k=$kind }
                    $notes.Add($row)
                } elseif ($note -is [System.Collections.IDictionary]) {
                    $lane = [int](Num $(if($null -ne $note.data){$note.data}elseif($null -ne $note.id){$note.id}else{$note.d}))
                    $player = if ($null -ne $note.mustHit) { [bool]$note.mustHit } elseif ($null -ne $note.isPlayer) { [bool]$note.isPlayer } else { $mustHit }
                    $kind = Get-NoteKind $(if($null -ne $note.type){$note.type}elseif($null -ne $note.kind){$note.kind}else{$note.k}) $Song
                    $row = @{ t=(Num $(if($null -ne $note.time){$note.time}else{$note.t})); d=(($lane % 4 + 4) % 4) + $(if($player){0}else{4}) }
                    $length = Num $(if($null -ne $note.length){$note.length}elseif($null -ne $note.sLen){$note.sLen}else{$note.l})
                    if ($length -gt 0) { $row.l=$length }; if ($kind) { $row.k=$kind }
                    $notes.Add($row)
                }
            }
            $sectionTime += 60000 / $currentBpm * $beats * (4 / $denominator)
        }
    } else {
        $lines = if ($Song.strumLines -is [array]) { $Song.strumLines } else { $Song.strumlines }
        $flatNotes = @($Song.notes | Where-Object { $_ -is [System.Collections.IDictionary] -and ($_.Contains('s') -or $_.Contains('strumLine')) }).Count -gt 0
        if ($lines -is [array] -and $flatNotes) {
            foreach ($note in $Song.notes) {
                $lineIndex = [int](Num $(if($null -ne $note.s){$note.s}else{$note.strumLine}))
                $line = if ($lineIndex -ge 0 -and $lineIndex -lt $lines.Count) { $lines[$lineIndex] } else { @{} }
                $player = ([int](Num $line.type -1) -eq 1) -or ($null -eq $line.type -and $line.isPlayer -eq $true)
                if ($lineIndex -gt 1) { $warnings.Add('Additional Psych v2 strumline was folded onto the opponent side.') }
                if ((Num $line.keyCount 4) -gt 4) { $warnings.Add('Strumline has more than four keys; lane mapping needs manual review.') }
                $kindValue = if ($null -ne $note.k) { $note.k } else { $note.type }
                if (-not $kindValue -and $note.g -eq $true) { $kindValue='GF Sing' } elseif (-not $kindValue -and $note.a -eq $true) { $kindValue='Alt Animation' }
                $kind = Get-NoteKind $kindValue $Song
                $row = @{ t=(Num $(if($null -ne $note.t){$note.t}else{$note.time})); d=(([int](Num $(if($null -ne $note.d){$note.d}else{$note.data})) % 4 + 4) % 4) + $(if($player){0}else{4}) }
                $length = Num $(if($null -ne $note.l){$note.l}else{$note.length})
                if ($length -gt 0) { $row.l=$length }; if ($kind) { $row.k=$kind }
                $notes.Add($row)
                if ($note.a -eq $true -and $note.g -eq $true -and -not $note.k) { $warnings.Add('A Psych v2 note has both GF and alt-animation flags; only GF Sing was mapped.') }
            }
            $sectionTime=0.0; $currentBpm=$baseBpm
            foreach ($section in @($Song.sections)) {
                $ts = if ($section.timeSignature -is [array]) { $section.timeSignature } else { @() }
                $beats = Num $(if($section.beats){$section.beats}elseif($ts.Count -gt 0){$ts[0]}else{4}) 4
                $denominator = Num $(if($section.denominator){$section.denominator}elseif($ts.Count -gt 1){$ts[1]}else{4}) 4
                $bpm = Num $section.bpm $currentBpm
                $bpmChanged = [bool]$section.changeBPM -or [math]::Abs($bpm-$currentBpm) -gt 0.0001
                if ($bpmChanged) { $currentBpm=$bpm }
                if ($bpmChanged -or $section.changeTimeSignature -or $beats -ne 4 -or $denominator -ne 4) { $changes.Add(@{ t=$sectionTime; bpm=$currentBpm; n=[int]$beats; d=[int]$denominator; bt=@(4,4,4,4) }) }
                if ($section.changeSpeed -or $section.changeScrollVelocity -or $section.changeKeyCount) { $warnings.Add('Section has scroll/key-count changes which need a manual V-Slice port.') }
                $sectionTime += 60000 / $currentBpm * $beats * (4 / $denominator)
            }
        } elseif ($lines -is [array]) {
            for ($lineIndex=0; $lineIndex -lt $lines.Count; $lineIndex++) {
                $line=$lines[$lineIndex]; $role=[string]$(if($null -ne $line.type){$line.type}elseif($line.position){$line.position}else{$line.role})
                $player=($role.ToLowerInvariant() -in @('player','boyfriend','bf','1')) -or ([int](Num $line.type -1) -eq 1)
                $opponent=($role.ToLowerInvariant() -in @('opponent','dad','0')) -or ([int](Num $line.type -1) -eq 0)
                if (-not $player -and -not $opponent) { $warnings.Add("Additional strumline $($lineIndex+1) was folded onto the opponent side.") }
                if ((Num $line.keyCount 4) -gt 4) { $warnings.Add("Strumline $($lineIndex+1) has more than four keys; review lane mapping.") }
                foreach ($note in @($line.notes)) {
                    $lane=[int](Num $(if($null -ne $note.id){$note.id}elseif($null -ne $note.data){$note.data}else{$note.direction}))
                    $kind=Get-NoteKind $(if($null -ne $note.type){$note.type}else{$note.kind}) $Song
                    $row=@{ t=(Num $(if($null -ne $note.time){$note.time}else{$note.t})); d=(($lane%4+4)%4)+$(if($player){0}else{4}) }
                    $length=Num $(if($null -ne $note.sLen){$note.sLen}else{$note.length}); if($length -gt 0){$row.l=$length}; if($kind){$row.k=$kind}; $notes.Add($row)
                }
            }
        } else {
            foreach ($note in @($(if($Song.noteData){$Song.noteData}else{$Song.notes}))) {
                if ($note -is [array] -and $note.Count -ge 2) {
                    $lane=[int](Num $note[1]); $player=if($lane -ge 4){$true}else{$true}; $kind=Get-NoteKind $(if($note.Count -gt 3){$note[3]}else{$null}) $Song
                    $row=@{t=(Num $note[0]);d=(($lane%4+4)%4)+$(if($player){0}else{4})}; $length=Num $(if($note.Count -gt 2){$note[2]}else{0}); if($length -gt 0){$row.l=$length}; if($kind){$row.k=$kind}; $notes.Add($row)
                } elseif ($note -is [System.Collections.IDictionary]) {
                    $lane=[int](Num $(if($null -ne $note.data){$note.data}elseif($null -ne $note.direction){$note.direction}else{$note.id})); $player=if($null -ne $note.mustHit){[bool]$note.mustHit}elseif($null -ne $note.isPlayer){[bool]$note.isPlayer}else{$true}; $kind=Get-NoteKind $(if($null -ne $note.type){$note.type}else{$note.kind}) $Song
                    $row=@{t=(Num $(if($null -ne $note.time){$note.time}else{$note.t}));d=(($lane%4+4)%4)+$(if($player){0}else{4})}; $length=Num $(if($null -ne $note.length){$note.length}else{$note.sLen}); if($length -gt 0){$row.l=$length}; if($kind){$row.k=$kind}; $notes.Add($row)
                }
            }
        }
    }

    $retainedEvents=[Collections.Generic.List[object]]::new()
    foreach($event in $events){
        if($event.e -eq 'BPM Change' -and (Num $event.v.value1) -gt 0){$changes.Add(@{t=$event.t;bpm=(Num $event.v.value1);n=4;d=4;bt=@(4,4,4,4)})}
        else{$retainedEvents.Add((Convert-PsychEventToVSlice $event))}
    }
    $changeMap=@{}; foreach($change in ($changes | Sort-Object { $_.t })) { $key=([string]$change.t); if($changeMap.ContainsKey($key)){$merged=@{}+ $changeMap[$key];foreach($k in $change.Keys){$merged[$k]=$change[$k]};$changeMap[$key]=$merged}else{$changeMap[$key]=$change} }
    $sortedChanges=@($changeMap.Values | Sort-Object { $_.t })
    $sortedEvents=@($retainedEvents | Sort-Object { $_.t } | Group-Object { "$($_.t)|$($_.e)|$(ConvertTo-Json -InputObject $_.v -Compress -Depth 20)" } | ForEach-Object { $_.Group[0] })
    return @{ id=$null; difficulty=$Difficulty; notes=@($notes | Sort-Object { $_.t }); events=$sortedEvents; changes=$sortedChanges; speed=(Num $Song.speed 1); bpm=$baseBpm; song=$Song; warnings=@($warnings); source=$SourcePath }
}

function Get-ChartSongId($Song, [string]$RelativePath) {
    $name = if ($Song.song -is [string]) { $Song.song } elseif ($Song.songName -is [string]) { $Song.songName } elseif ($Song.name -is [string]) { $Song.name } else { $null }
    if (-not $name) {
        $parts=$RelativePath.Split('/')
        if ($parts.Length -gt 2 -and $parts[0] -eq 'data' -and $parts[1] -eq 'songs') { $name=$parts[2] }
        elseif ($parts.Length -gt 1 -and $parts[0] -eq 'data') { $name=$parts[1] }
        elseif ($parts.Length -gt 2 -and $parts[0] -eq 'songs') { $name=$parts[1] }
    }
    if (-not $name) { $name=[IO.Path]::GetFileNameWithoutExtension($RelativePath) -replace '-(easy|normal|hard|erect|nightmare)$','' }
    return Normalize-Id ([string]$name)
}

function Get-OutputAudioEntries([string]$SongId) {
    $suffix = "songs/$SongId/"
    $matches = @($script:entries | Where-Object { $_.FullName -match '(?i)(?:^|/)songs/[^/]+/[^/]+\.(ogg|mp3|wav|mp4|webm)$' -and $_.FullName.Replace('\','/').ToLowerInvariant().EndsWith($suffix.ToLowerInvariant()+[IO.Path]::GetFileName($_.FullName).ToLowerInvariant()) })
    if ($matches.Count -eq 0) {
        $escaped=[regex]::Escape($SongId)
        $matches=@($script:entries | Where-Object { $_.FullName.Replace('\','/') -match "(?i)(?:^|/)songs/$escaped/[^/]+\.(ogg|mp3|wav|mp4|webm)$" })
    }
    return $matches
}

function Get-ScriptMigrationReport([object[]]$Entries, [string]$RootPrefix) {
    $items = [Collections.Generic.List[object]]::new()
    foreach($entry in $Entries){
        $name = $entry.FullName.Replace('\\','/')
        if($RootPrefix -and -not $name.StartsWith($RootPrefix,[StringComparison]::OrdinalIgnoreCase)){continue}
        $relative = if($RootPrefix){$name.Substring($RootPrefix.Length)}else{$name}
        $safe = Get-SafeRelativePath $relative
        if(-not $safe){continue}
        $extension = [IO.Path]::GetExtension($safe).ToLowerInvariant()
        if($extension -notin @('.lua','.hx','.hxc','.hscript','.frag','.vert')){continue}
        $text = Read-EntryText $entry
        $lineCount = [regex]::Matches($text,'(?m)^').Count
        $callbacks = @([regex]::Matches($text,'(?i)\bfunction\s+(on[A-Za-z0-9_]+)\s*\(') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $allCalls = @([regex]::Matches($text,'(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)\s*\(') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $psychApi = @($allCalls | Where-Object { $_ -match '^(getProperty|setProperty|doTween|cancelTween|runTimer|cancelTimer|makeLua|makeAnimatedLua|addLua|removeLua|playAnim|addAnimationByPrefix|setObjectCamera|screenCenter|callMethod|callMethodFromClass|createInstance|runHaxeCode|setPropertyFromClass|getPropertyFromClass|triggerEvent|startVideo|debugPrint|noteTween|strumTween|setBlendMode)' })
        $imports = @([regex]::Matches($text,'(?m)^\s*import\s+([^;\r\n]+)') | ForEach-Object { $_.Groups[1].Value.Trim() } | Sort-Object -Unique)
        $uniforms = @([regex]::Matches($text,'(?m)^\s*uniform\s+\w+\s+(\w+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $kind = switch($extension){'.lua' {'Psych Lua'} '.hx' {'Psych Haxe'} '.hxc' {'HScript/Haxe'} '.hscript' {'HScript'} '.frag' {'Fragment shader'} '.vert' {'Vertex shader'}}
        $risk = if($extension -in @('.frag','.vert')){'Shader uniforms/runtime binding need validation'} elseif($psychApi -contains 'runHaxeCode' -or $psychApi -contains 'callMethodFromClass' -or $psychApi -contains 'createInstance'){'High: direct Psych/Flixel runtime API'} elseif($psychApi.Count -gt 0){'High: Psych Lua API calls require porting'} elseif($extension -eq '.hx'){'High: Haxe class/API compatibility must be reviewed'}else{'Manual port required'}
        $items.Add([ordered]@{file=$safe;language=$kind;lines=$lineCount;callbacks=$callbacks;psychApiCalls=$psychApi;imports=$imports;shaderUniforms=$uniforms;portRisk=$risk;target='Create or update an official V-Slice .hxc scripted class; map each callback and API against the V-Slice scripting docs.'})
    }
    return @($items)
}

function Compress-Output([string]$Destination) {
    if (Test-Path -LiteralPath $Destination) { throw "Package already exists: $Destination" }
    $destinationStream=[IO.File]::Open($Destination,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try {
        $archive=[IO.Compression.ZipArchive]::new($destinationStream,[IO.Compression.ZipArchiveMode]::Create,$false)
        try {
            $files=Get-ChildItem -LiteralPath $script:outputPath -Recurse -File
            $fileIndex=0
            foreach($file in $files){
                $relative=$file.FullName.Substring($script:outputPath.Length).TrimStart('\','/').Replace('\','/')
                $entry=$archive.CreateEntry($relative,[IO.Compression.CompressionLevel]::NoCompression)
                $source=[IO.File]::OpenRead($file.FullName)
                try{$target=$entry.Open();try{$source.CopyTo($target,1048576)}finally{$target.Dispose()}}finally{$source.Dispose()}
                $fileIndex++
                if($fileIndex % 50 -eq 0 -or $fileIndex -eq $files.Count){Write-Progress -Activity 'Building output ZIP' -Status "$fileIndex / $($files.Count) files" -PercentComplete ([int](100*$fileIndex/[math]::Max(1,$files.Count)))}
            }
        } finally { $archive.Dispose() }
    } finally { $destinationStream.Dispose() }
}

$inputPath=(Resolve-Path -LiteralPath $InputZip).Path
$script:outputPath=[IO.Path]::GetFullPath($OutputFolder)
if(Test-Path -LiteralPath $script:outputPath){throw "Output folder already exists: $script:outputPath"}
if($PackageZip){
    $packagePath=[IO.Path]::GetFullPath($PackageZip)
    if($packagePath.StartsWith($script:outputPath+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw 'PackageZip must be outside OutputFolder.'}
    if(Test-Path -LiteralPath $packagePath){throw "Package already exists: $packagePath"}
}

$zip=[IO.Compression.ZipFile]::OpenRead($inputPath)
$script:timer=[Diagnostics.Stopwatch]::StartNew()
$script:report=[ordered]@{
    tool='Psych Engine to V-Slice large archive converter'; version='1.2.0'; source=[IO.Path]::GetFileName($inputPath); sourceRoot='';
    sourceEngine='Psych Engine'; target='Friday Night Funkin V-Slice / Polymod';
    sources=@('https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/backend/Song.hx','https://github.com/ShadowMario/FNF-PsychEngine/blob/main/source/states/editors/content/VSlice.hx','https://github.com/MeguminBOT/FNF-PsychEngine/blob/master/source/backend/SongChart.hx','https://github.com/FunkinCrew/Funkin/blob/main/docs/FNFC-SPEC.md','https://github.com/FunkinCrew/Funkin/blob/main/source/funkin/data/story/level/LevelData.hx');
    counts=[ordered]@{charts=0;notes=0;events=0;audioFiles=0;assetFiles=0;sourceFiles=0;codeFiles=0;shaderFiles=0;standaloneEventFiles=0;standaloneEventsApplied=0;inputEntries=$zip.Entries.Count;inputBytes=(Get-Item -LiteralPath $inputPath).Length;levels=1};
    songs=[Collections.Generic.List[object]]::new(); warnings=[Collections.Generic.List[string]]::new(); unsupported=[Collections.Generic.List[object]]::new()
}

try {
    $allEntries=@($zip.Entries | Where-Object { -not $_.FullName.EndsWith('/') })
    $rootMap=@{}
    $candidates=[Collections.Generic.List[object]]::new()
    $scanIndex=0
    foreach($entry in $allEntries){
        foreach($candidate in (Get-RootCandidates $entry.FullName)){
            if($ModRootInZip){
                $desired=$ModRootInZip.Trim('/').Replace('\','/')
                $candidateRoot=$candidate.root.TrimEnd('/')
                if($candidateRoot -ine $desired){continue}
            }
            if(-not $rootMap.ContainsKey($candidate.root)){$rootMap[$candidate.root]=0}
            $rootMap[$candidate.root]++
            $candidates.Add(@{entry=$entry;root=$candidate.root;relative=$candidate.relative})
        }
        $scanIndex++
        if($scanIndex % 2000 -eq 0 -or $scanIndex -eq $allEntries.Count){Write-Progress -Activity 'Scanning ZIP for Psych charts' -Status "$scanIndex / $($allEntries.Count) entries" -PercentComplete ([int](100*$scanIndex/[math]::Max(1,$allEntries.Count)))}
    }
    Write-Progress -Activity 'Scanning ZIP for Psych charts' -Completed
    if($candidates.Count -eq 0){throw 'No Psych chart-like JSON paths were found. Set -ModRootInZip if the mod is nested in the archive.'}
    if(-not $ModRootInZip){
        $best=@($rootMap.GetEnumerator() | Sort-Object @{Expression={if($_.Key -match '(^|/)mods/'){1}else{0}};Descending=$true},@{Expression={$_.Value};Descending=$true})
        $script:rootPrefix=[string]$best[0].Key
        if($best.Count -gt 1 -and $best[0].Value -eq $best[1].Value -and $best[0].Key -ne $best[1].Key){$script:report.warnings.Add("Several roots have equal chart counts; selected '$($best[0].Key)'. Use -ModRootInZip to choose explicitly.")}
    }else{$script:rootPrefix=$ModRootInZip.Trim('/').Replace('\','/')+ '/' }
    $script:report.sourceRoot=$script:rootPrefix
    $charts=@($candidates | Where-Object { $_.root -eq $script:rootPrefix } | Group-Object { $_.entry.FullName } | ForEach-Object { $_.Group[0] })
    [void](New-Item -ItemType Directory -Path $script:outputPath)

    $eventMap=@{}
    $chartIndex=0
    foreach($candidate in $charts){
        if([IO.Path]::GetFileName($candidate.relative) -ine 'events.json'){continue}
        try{
            $eventDoc=ConvertFrom-Json -InputObject (Read-EntryText $candidate.entry) -AsHashtable
            $eventList=@()
            if($eventDoc.song -is [System.Collections.IDictionary] -and $eventDoc.song.Contains('events')){$eventList=@($eventDoc.song.events)}
            elseif($eventDoc.events -is [array]){$eventList=@($eventDoc.events)}
            $folder=([IO.Path]::GetDirectoryName($candidate.relative) -replace '\\','/').ToLowerInvariant()
            $convertedEvents=@(Convert-EventList $eventList)
            $eventMap[$folder]=$convertedEvents
        }catch{$script:report.warnings.Add("Could not parse standalone event file $($candidate.relative): $($_.Exception.Message)")}
        $chartIndex++
        if($chartIndex % 100 -eq 0 -or $chartIndex -eq $charts.Count){Write-Progress -Activity 'Reading chart and event JSON' -Status "$chartIndex / $($charts.Count) candidates" -PercentComplete ([int](100*$chartIndex/[math]::Max(1,$charts.Count)))}
    }
    $script:report.counts.standaloneEventFiles=$eventMap.Count

    $songGroups=@{}
    $chartIndex=0
    foreach($candidate in $charts){
        if([IO.Path]::GetFileName($candidate.relative) -ieq 'events.json'){continue}
        try{
            $document=ConvertFrom-Json -InputObject (Read-EntryText $candidate.entry) -AsHashtable
            $shape=Get-ChartShape $document
            if($null -eq $shape){if($document.chartVersion){$script:report.unsupported.Add(@{file=$candidate.relative;reason="chartVersion $($document.chartVersion) looks like Codename Engine data; use the separate Codename converter."})};continue}
            $song=$shape.song
            $songId=Get-ChartSongId $song $candidate.relative
            $difficulty=Get-Difficulty $candidate.relative $song
            $folder=([IO.Path]::GetDirectoryName($candidate.relative) -replace '\\','/').ToLowerInvariant()
            $separate=if($eventMap.ContainsKey($folder)){$eventMap[$folder]}else{@()}
            if(@($separate).Count -gt 0){$script:report.counts.standaloneEventsApplied+=@($separate).Count}
            $converted=Convert-Chart $song $shape.format $difficulty $candidate.relative $separate
            $key=$songId
            if(-not $songGroups.ContainsKey($key)){$songGroups[$key]=@{id=$songId;song=$song;charts=[ordered]@{};events=@();eventSignature=$null;changes=$converted.changes;speed=$converted.speed;sources=[Collections.Generic.List[string]]::new();dirs=[Collections.Generic.List[string]]::new()}}
            $group=$songGroups[$key]
            if($group.charts.Contains($difficulty)){$script:report.warnings.Add("$songId has duplicate '$difficulty' chart files; the last one is used.")}
            if($group.charts.Count -gt 0 -and (ConvertTo-Json -InputObject $group.changes -Compress -Depth 20) -ne (ConvertTo-Json -InputObject $converted.changes -Compress -Depth 20)){$script:report.warnings.Add("$songId has different BPM/time signatures between difficulties; V-Slice stores these in shared metadata.")}
            $eventSignature=ConvertTo-Json -InputObject $converted.events -Compress -Depth 30
            if($null -ne $group.eventSignature -and $group.eventSignature -ne $eventSignature){$script:report.warnings.Add("$songId has different events between difficulties; the event lists were merged.")}
            if($null -eq $group.eventSignature){$group.eventSignature=$eventSignature}
            $group.charts[$difficulty]=@($converted.notes)
            $mergedEvents=@($group.events)+@($converted.events)
            $group.events=@($mergedEvents | Group-Object { "$($_.t)|$($_.e)|$(ConvertTo-Json -InputObject $_.v -Compress -Depth 20)" } | ForEach-Object {$_.Group[0]} | Sort-Object { $_.t })
            $group.sources.Add($candidate.relative)
            $group.dirs.Add(([IO.Path]::GetDirectoryName($candidate.relative) -replace '\\','/'))
            $script:report.counts.charts++
            $script:report.counts.notes+=@($converted.notes).Count
            $script:report.counts.events+=@($converted.events).Count
            foreach($warning in $converted.warnings){$script:report.warnings.Add("$songId ($difficulty): $warning")}
            $script:report.songs.Add(@{song=$songId;difficulty=$difficulty;format=$shape.format;notes=@($converted.notes).Count;events=@($converted.events).Count;source=$candidate.relative})
        }catch{$script:report.warnings.Add("Could not convert $($candidate.relative): $($_.Exception.Message)")}
        $chartIndex++
        if($chartIndex % 100 -eq 0 -or $chartIndex -eq $charts.Count){Write-Progress -Activity 'Converting Psych charts' -Status "$chartIndex / $($charts.Count) candidates" -PercentComplete ([int](100*$chartIndex/[math]::Max(1,$charts.Count)))}
    }
    Write-Progress -Activity 'Reading chart and event JSON' -Completed
    Write-Progress -Activity 'Converting Psych charts' -Completed
    if($songGroups.Count -eq 0){throw 'Chart-like JSON paths were found, but no valid Psych charts could be read.'}

    foreach($group in $songGroups.Values){
        $id=$group.id; $stem="data/songs/$id/$id"
        Write-Json "$stem-chart.json" @{version='2.0.0';scrollSpeed=@{default=if($group.speed -gt 0){$group.speed}else{1}};notes=$group.charts;events=@($group.events);generatedBy='Psych-to-V-Slice large archive converter'}
        $player=if($group.song.player1){[string]$group.song.player1}else{'bf'}
        $opponent=if($group.song.player2){[string]$group.song.player2}else{'dad'}
        $gf=if($group.song.gfVersion){[string]$group.song.gfVersion}else{'gf'}
        $meta=@{version='2.2.4';songName=[string]$(if($group.song.songName){$group.song.songName}elseif($group.song.song -is [string]){$group.song.song}else{$id});artist=[string]$(if($group.song.artist){$group.song.artist}else{'Unknown'});charter=[string]$(if($group.song.charter){$group.song.charter}else{'Unknown'});timeFormat='ms';timeChanges=@($group.changes);generatedBy='Psych-to-V-Slice large archive converter';offsets=@{instrumental=0;altInstrumentals=@{};vocals=@{};altVocals=@{}};looped=$false;playData=@{songVariations=@();difficulties=@($group.charts.Keys);characters=@{player=$player;opponent=$opponent;girlfriend=$gf;instrumental='';altInstrumentals=@()};stage=[string]$(if($group.song.stage){$group.song.stage}else{'mainStage'});noteStyle='funkin';ratings=@{};album=$null;previewStart=0;previewEnd=15000}}
        if($group.song.strumlines -is [array]){
            foreach($line in $group.song.strumlines){$char=if($line.characters -is [array] -and $line.characters.Count){[string]$line.characters[0]}else{''};if($line.type -eq 1 -and $char){$meta.playData.characters.player=$char;break}}
            foreach($line in $group.song.strumlines){$char=if($line.characters -is [array] -and $line.characters.Count){[string]$line.characters[0]}else{''};if($line.type -eq 0 -and $char){$meta.playData.characters.opponent=$char;break}}
        }
        Write-Json "$stem-metadata.json" $meta
        $audio=@($allEntries | Where-Object { $_.FullName.Replace('\','/') -match "(?i)(?:^|/)songs/$([regex]::Escape($id))/[^/]+\.(ogg|mp3|wav|mp4|webm)$" })
        $hasOggInst=$false; $hasOtherInst=$false
        foreach($entry in $audio){$filename=[IO.Path]::GetFileName($entry.FullName);[void](Copy-EntryToFile $entry "songs/$id/$filename");$script:report.counts.audioFiles++;if($filename -match '(?i)^Inst\.ogg$'){$hasOggInst=$true}elseif($filename -match '(?i)^Inst(?:-[\w-]+)?\.(mp3|wav)$'){$hasOtherInst=$true}}
        if(-not $hasOggInst -and $hasOtherInst){$script:report.warnings.Add("${id}: instrumental was found only as MP3/WAV or a variation track; V-Slice needs a default Inst.ogg Vorbis file.")}
        elseif(-not $hasOggInst){$script:report.warnings.Add("${id}: no default Inst.ogg instrumental was found; V-Slice requires one for song playback.")}
    }

    $assetIndex=0
    foreach($entry in $allEntries){
        $name=$entry.FullName.Replace('\','/')
        if($name.StartsWith($script:rootPrefix,[StringComparison]::OrdinalIgnoreCase)){
            $relative=Get-SafeRelativePath $name.Substring($script:rootPrefix.Length)
            if($relative -and $relative -match '^(images|sounds|music|fonts|videos|shaders)/'){
                if(Copy-EntryToFile $entry $relative){$script:report.counts.assetFiles++}
            }
        }
        $assetIndex++
        if($assetIndex % 1000 -eq 0 -or $assetIndex -eq $allEntries.Count){Write-Progress -Activity 'Copying compatible assets' -Status "$assetIndex / $($allEntries.Count) entries scanned" -PercentComplete ([int](100*$assetIndex/[math]::Max(1,$allEntries.Count)))}
    }
    Write-Progress -Activity 'Copying compatible assets' -Completed

    if(-not $SkipLegacyAssets){
        $copyIndex=0
        foreach($entry in $allEntries){
            $name=$entry.FullName.Replace('\','/')
            if($name.StartsWith($script:rootPrefix,[StringComparison]::OrdinalIgnoreCase)){
                $relative=$name.Substring($script:rootPrefix.Length)
                $safe=Get-SafeRelativePath $relative
                if(-not $safe){$script:report.warnings.Add("Skipped unsafe source path: $relative")}
                else{
                    if(Copy-EntryToFile $entry "legacy-assets/$safe"){$script:report.counts.sourceFiles++}
                }
            }
            $copyIndex++
            if($copyIndex % 200 -eq 0 -or $copyIndex -eq $allEntries.Count){Write-Progress -Activity 'Copying source files to legacy-assets' -Status "$copyIndex / $($allEntries.Count) entries scanned" -PercentComplete ([int](100*$copyIndex/[math]::Max(1,$allEntries.Count)))}
        }
        Write-Progress -Activity 'Copying source files to legacy-assets' -Completed
    }else{$script:report.warnings.Add('Legacy source archive copy was disabled with -SkipLegacyAssets.')}

    # Hidden levels make converted songs discoverable in Freeplay; LevelData requires a non-empty titleAsset.
    $pixel=[Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/9ioAAAAASUVORK5CYII=')
    $titlePath=Join-Path $script:outputPath 'images\storymenu\titles\converted-songs.png'
    [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $titlePath)); [IO.File]::WriteAllBytes($titlePath,$pixel)
    Write-Json 'data/levels/converted-songs.json' @{version='1.0.0';name='Converted Songs';titleAsset='storymenu/titles/converted-songs';background='#5145A5';songs=@($songGroups.Keys);visible=$false;props=@()}
    Write-Json '_polymod_meta.json' @{title='Psych to V-Slice converted mod';description='Generated from a Psych Engine mod. Review conversion-report.json for unsupported behavior.';contributors=@(@{name='Psych-to-V-Slice Converter';role='Conversion'});api_version='0.8.0';mod_version='1.0.0';license='See original mod files'}
    $migration=Get-ScriptMigrationReport $allEntries $script:rootPrefix
    $script:report.scripts=$migration
    $script:report.counts.codeFiles=@($migration | Where-Object {$_.language -notin @('Fragment shader','Vertex shader')}).Count
    $script:report.counts.shaderFiles=@($migration | Where-Object {$_.language -in @('Fragment shader','Vertex shader')}).Count
    foreach($item in $migration){
        if($item.language -in @('Fragment shader','Vertex shader')){$reason='Shader source copied; confirm uniforms, filter attachment, and runtime shader API in V-Slice.'}
        else{$apiText=if($item.psychApiCalls.Count){$item.psychApiCalls -join ', '}else{'no common Psych API calls detected'};$reason="$($item.portRisk); source preserved in legacy-assets. APIs: $apiText."}
        $script:report.unsupported.Add(@{file=$item.file;language=$item.language;reason=$reason;callbacks=$item.callbacks;psychApiCalls=$item.psychApiCalls;shaderUniforms=$item.shaderUniforms;target=$item.target})
    }
    $script:report.warnings.Add('Psych custom events, Lua/Haxe scripts, character/stage/week JSON definitions, note mechanics, and per-difficulty timing/event differences need review or a manual V-Slice port. The script-migration-report files list callbacks, Psych API calls, imports, and shader uniforms per source file.')
    $script:report.warnings.Add('V-Slice asset and JSON schemas change. Validate this scaffold in the target game version.')
    Write-Json 'script-migration-report.json' @{version='1.0.0';count=$migration.Count;scripts=$migration;references=@('https://funkincrew.github.io/funkin-modding-docs/20-using-hscript/20-01-what-is-hscript.html','https://funkincrew.github.io/funkin-modding-docs/21-scripted-classes/21-00-scripted-classes.html','https://github.com/ShadowMario/FNF-PsychEngine/wiki/Lua-Script-API')}
    $migrationMarkdown=[Text.StringBuilder]::new()
    [void]$migrationMarkdown.AppendLine('# Script and shader migration report')
    [void]$migrationMarkdown.AppendLine('The converter inventories source code and shader requirements; it does not execute or blindly rename Psych scripts. V-Slice uses HScript `.hxc` scripted classes and a different object model and callback API.')
    [void]$migrationMarkdown.AppendLine('')
    [void]$migrationMarkdown.AppendLine("Files: $($migration.Count); script files: $($script:report.counts.codeFiles); shader files: $($script:report.counts.shaderFiles). Source copies are under `legacy-assets/` unless source preservation was disabled.")
    foreach($item in $migration){
        [void]$migrationMarkdown.AppendLine('')
        [void]$migrationMarkdown.AppendLine("## ``$($item.file)``")
        [void]$migrationMarkdown.AppendLine("- Type: $($item.language); lines: $($item.lines); port risk: $($item.portRisk)")
        if($item.callbacks.Count){[void]$migrationMarkdown.AppendLine("- Callbacks: $($item.callbacks -join ', ')")}
        if($item.psychApiCalls.Count){[void]$migrationMarkdown.AppendLine("- Psych APIs: $($item.psychApiCalls -join ', ')")}
        if($item.imports.Count){[void]$migrationMarkdown.AppendLine("- Imports: $($item.imports -join ', ')")}
        if($item.shaderUniforms.Count){[void]$migrationMarkdown.AppendLine("- Shader uniforms: $($item.shaderUniforms -join ', ')")}
        [void]$migrationMarkdown.AppendLine("- Next step: $($item.target)")
    }
    [IO.File]::WriteAllText((Join-Path $script:outputPath 'script-migration-report.md'),$migrationMarkdown.ToString(),[Text.UTF8Encoding]::new($false))
    Write-Json 'conversion-report.json' $script:report
    $readme=@"
# Psych Engine → V-Slice large archive conversion

This folder was created by the streaming PowerShell converter. Source ZIP files were read entry-by-entry; large assets were copied without loading the whole mod into memory.

The generated `data/levels/converted-songs.json` is hidden from Story Mode and lists every converted song for Freeplay. Read `conversion-report.json` before play. Psych scripts, custom events, stage/character behavior, multi-key lines, and differences between per-difficulty timing/events can need manual work.

The source mod is preserved under `legacy-assets/` unless `-SkipLegacyAssets` was set.
"@
    [IO.File]::WriteAllText((Join-Path $script:outputPath 'README-conversion.md'),$readme,[Text.UTF8Encoding]::new($false))
    if($PackageZip){Compress-Output ([IO.Path]::GetFullPath($PackageZip));Write-Progress -Activity 'Building output ZIP' -Completed}
    $script:timer.Stop()
    Write-Progress -Activity 'Converting Psych mod' -Completed
    Write-Output (ConvertTo-Json -InputObject $script:report.counts -Compress)
} finally { $zip.Dispose() }

