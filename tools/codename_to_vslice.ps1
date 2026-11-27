param(
    [Parameter(Mandatory=$true)][string]$InputZip,
    [Parameter(Mandatory=$true)][string]$OutputFolder,
    [string]$ModFolderInZip = 'mods/dustin',
    [string]$PackageZip = ''
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$inputPath = (Resolve-Path -LiteralPath $InputZip).Path
$outputPath = [IO.Path]::GetFullPath($OutputFolder)
$legacyPath = Join-Path $outputPath 'legacy-assets'
if (Test-Path -LiteralPath $outputPath) {
    throw "Output already exists. Choose a new folder or move it first: $outputPath"
}
[void](New-Item -ItemType Directory -Path $outputPath)

$zip = [IO.Compression.ZipFile]::OpenRead($inputPath)
$prefix = ($ModFolderInZip.Trim('/').Replace('\\','/')) + '/'
$modId = [IO.Path]::GetFileName($ModFolderInZip.Trim('/'))
$entries = @{}
foreach ($entry in $zip.Entries) {
    if ($entry.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        $entries[$entry.FullName.Substring($prefix.Length)] = $entry
    }
}
if ($entries.Count -eq 0) { $zip.Dispose(); throw 'Could not find mods/dustin/ in the archive.' }

$script:report = [ordered]@{
    source = [IO.Path]::GetFileName($inputPath)
    sourceMod = $modId
    sourceEngine = 'Codename Engine'
    sourceChartVersion = '1.6.0 (observed in 29 charts)'
    targetEngine = 'Friday Night Funkin V-Slice / Polymod'
    converted = [ordered]@{ charts = 0; notes = 0; events = 0; characters = 0; stages = 0; levels = 0; audioFiles = 0; imageFiles = 0 }
    songs = [Collections.Generic.List[object]]::new()
    warnings = [Collections.Generic.List[string]]::new()
    unsupportedEvents = [Collections.Generic.List[object]]::new()
    unsupportedScripts = [Collections.Generic.List[string]]::new()
    unsupportedStageElements = [Collections.Generic.List[string]]::new()
}

function Get-EntryText([string]$relative) {
    $entry = $entries[$relative]
    if ($null -eq $entry) { return $null }
    $stream = $entry.Open()
    try {
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

function Write-JsonFile([string]$relative, $value) {
    $target = Join-Path $outputPath ($relative.Replace('/', [IO.Path]::DirectorySeparatorChar))
    [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target))
    $json = ConvertTo-Json -InputObject $value -Depth 100
    [IO.File]::WriteAllText($target, $json + "`n", [Text.UTF8Encoding]::new($false))
}

function Copy-Entry([string]$sourceRelative, [string]$targetRelative) {
    $entry = $entries[$sourceRelative]
    if ($null -eq $entry -or $entry.FullName.EndsWith('/')) { return }
    $target = Join-Path $outputPath ($targetRelative.Replace('/', [IO.Path]::DirectorySeparatorChar))
    [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target))
    $sourceStream = $entry.Open()
    try {
        $targetStream = [IO.File]::Open($target, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $sourceStream.CopyTo($targetStream, 1048576) } finally { $targetStream.Dispose() }
    } finally { $sourceStream.Dispose() }
}

function Safe-Id([string]$value) {
    $id = ($value.ToLowerInvariant() -replace '[^a-z0-9_-]+','-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($id)) { return 'converted' }
    return $id
}

function Parse-Xml([string]$text) {
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Ignore
    $settings.XmlResolver = $null
    $stringReader = [IO.StringReader]::new($text)
    try {
        $reader = [Xml.XmlReader]::Create($stringReader, $settings)
        try { $document = [Xml.XmlDocument]::new(); $document.XmlResolver = $null; $document.Load($reader); return $document } finally { $reader.Dispose() }
    } finally { $stringReader.Dispose() }
}

function Get-Attr($node, [string]$name, $default=$null) {
    if ($node -and $node.HasAttribute($name)) { return $node.GetAttribute($name) }
    return $default
}

function Num($value, [double]$default=0) {
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) { return $default }
    $parsed = 0.0
    if ([double]::TryParse([string]$value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) { return $parsed }
    return $default
}

function Bool-Attr($value, [bool]$default=$false) {
    if ($null -eq $value) { return $default }
    return ([string]$value).ToLowerInvariant() -in @('true','1','yes')
}

function Copy-RootAssetFolders {
    foreach ($folder in @('images','fonts','music','sounds','videos','shaders')) {
        $prefixPath = "$folder/"
        foreach ($path in @($entries.Keys | Where-Object { $_.StartsWith($prefixPath, [StringComparison]::OrdinalIgnoreCase) })) {
            Copy-Entry $path $path
            if ($folder -eq 'images') { $script:report.converted.imageFiles++ }
        }
    }
}

function Convert-Character([string]$path) {
    try {
        $xml = Parse-Xml (Get-EntryText $path)
        $root = $xml.DocumentElement
        if ($root.LocalName -ne 'character') { return $false }
        $id = [IO.Path]::GetFileNameWithoutExtension($path)
        $sprite = Get-Attr $root 'sprite' $id
        $animations = [Collections.Generic.List[object]]::new()
        foreach ($a in $root.ChildNodes) {
            if ($a.NodeType -ne [Xml.XmlNodeType]::Element -or $a.LocalName -ne 'anim') { continue }
            $animName = Get-Attr $a 'name' ''
            $prefixName = Get-Attr $a 'anim' $animName
            if ([string]::IsNullOrWhiteSpace($animName) -or [string]::IsNullOrWhiteSpace($prefixName)) { continue }
            $anim = [ordered]@{ name=$animName; prefix=$prefixName; offsets=@((Num (Get-Attr $a 'x' 0)), (Num (Get-Attr $a 'y' 0))) }
            if ($a.HasAttribute('loop')) { $anim.looped = Bool-Attr (Get-Attr $a 'loop') }
            if ($a.HasAttribute('fps')) { $anim.frameRate = Num (Get-Attr $a 'fps') 24 }
            $animations.Add($anim)
        }
        $starting = 'idle'
        if (-not ($animations | Where-Object { $_.name -eq 'idle' })) { $starting = [string]$animations[0].name }
        $renderType = 'sparrow'
        if ($entries.ContainsKey("images/$sprite.txt")) { $renderType='packer' }
        elseif ($entries.ContainsKey("images/$sprite/Animation.json")) { $renderType='animateatlas' }
        $assetPath = "characters/" + $sprite.Replace('\\','/')
        if ($renderType -eq 'animateatlas') { $assetPath = $assetPath.Substring(0, $assetPath.LastIndexOf('/')) }
        $char = [ordered]@{
            version='1.0.0'; name=$id; renderType=$renderType; assetPath=$assetPath
            startingAnimation=$starting; scale=(Num (Get-Attr $root 'scale' 1) 1)
            offsets=@((Num (Get-Attr $root 'x' 0)), (Num (Get-Attr $root 'y' 0)))
            cameraOffsets=@((Num (Get-Attr $root 'camx' 0)), (Num (Get-Attr $root 'camy' 0)))
            flipX=(Bool-Attr (Get-Attr $root 'flipX' $null)); animations=@($animations)
        }
        $char.name = (Get-Attr $root 'name' $id)
        $icon = Get-Attr $root 'icon' $null
        if ($icon) { $char.healthIcon = [ordered]@{ id=$icon } }
        if ((Get-Attr $root 'isPixel' 'false') -eq 'true' -or $sprite -match '(?i)pixel') { $char.isPixel = $true }
        if ($root.HasAttribute('singDuration')) { $char.singTime = Num (Get-Attr $root 'singDuration') 8 }
        $out = "data/characters/$id.json"
        Write-JsonFile $out $char
        $script:report.converted.characters++
        return $true
    } catch {
        $script:report.warnings.Add("Character XML $path was retained in legacy-assets but could not be converted: $($_.Exception.Message)")
        return $false
    }
}

function Convert-Stage([string]$path) {
    try {
        $xml = Parse-Xml (Get-EntryText $path)
        $root = $xml.DocumentElement
        if ($root.LocalName -ne 'stage') { return $false }
        $id = [IO.Path]::GetFileNameWithoutExtension($path)
        $props = [Collections.Generic.List[object]]::new()
        $characters = [ordered]@{}
        $z = 10
        foreach ($node in $root.ChildNodes) {
            if ($node.NodeType -ne [Xml.XmlNodeType]::Element) { continue }
            $tag = $node.LocalName
            if ($tag -in @('player','opponent','gf','boyfriend','dad','girlfriend')) {
                if ($tag -in @('player','boyfriend')) { $key='bf'; $charZ=300 }
                elseif ($tag -in @('opponent','dad')) { $key='dad'; $charZ=200 }
                else { $key='gf'; $charZ=100 }
                $characters[$key] = [ordered]@{ zIndex=$charZ; position=@((Num (Get-Attr $node 'x' 0)),(Num (Get-Attr $node 'y' 0))); cameraOffsets=@((Num (Get-Attr $node 'camxoffset' 0)),(Num (Get-Attr $node 'camyoffset' 0))) }
                continue
            }
            if ($tag -notin @('sprite','character')) {
                $script:report.unsupportedStageElements.Add("$path :: <$tag>")
                continue
            }
            $asset = Get-Attr $node 'sprite' $null
            if (-not $asset) { $script:report.unsupportedStageElements.Add("$path :: <$tag> without sprite"); continue }
            $prop = [ordered]@{
                zIndex=$z; name=(Get-Attr $node 'name' ("prop$z")); position=@((Num (Get-Attr $node 'x' 0)),(Num (Get-Attr $node 'y' 0)))
                scale=@((Num (Get-Attr $node 'scale' 1) 1),(Num (Get-Attr $node 'scale' 1) 1)); assetPath=$asset.Replace('\\','/')
                scroll=@((Num (Get-Attr $node 'scrollx' 1) 1),(Num (Get-Attr $node 'scrolly' 1) 1))
            }
            if ($node.HasAttribute('alpha')) { $prop.alpha = Num (Get-Attr $node 'alpha') 1 }
            $propAnims = [Collections.Generic.List[object]]::new()
            foreach ($a in $node.ChildNodes) {
                if ($a.NodeType -ne [Xml.XmlNodeType]::Element) { continue }
                if ($a.LocalName -eq 'anim') {
                    $propAnims.Add([ordered]@{ name=(Get-Attr $a 'name' 'idle'); prefix=(Get-Attr $a 'anim' (Get-Attr $a 'name' 'idle')); looped=(Bool-Attr (Get-Attr $a 'loop' 'true') $true); frameRate=(Num (Get-Attr $a 'fps' 24) 24) })
                } elseif ($a.LocalName -ne 'property') { $script:report.unsupportedStageElements.Add("$path :: child <$($a.LocalName)> on $($prop.name)") }
            }
            if ($propAnims.Count) { $prop.animations=@($propAnims) }
            $props.Add($prop); $z += 10
        }
        $stage = [ordered]@{ version='1.0.1'; name=(Get-Attr $root 'name' $id); cameraZoom=(Num (Get-Attr $root 'zoom' 1) 1); props=@($props); characters=$characters }
        Write-JsonFile "data/stages/$id.json" $stage
        $script:report.converted.stages++
        return $true
    } catch {
        $script:report.warnings.Add("Stage XML $path was retained in legacy-assets but could not be converted: $($_.Exception.Message)")
        return $false
    }
}

function Convert-Level([string]$path) {
    try {
        $xml = Parse-Xml (Get-EntryText $path)
        $root = $xml.DocumentElement
        if ($root.LocalName -ne 'week') { return $false }
        $id = [IO.Path]::GetFileNameWithoutExtension($path)
        $songs = [Collections.Generic.List[string]]::new()
        foreach ($node in $root.SelectNodes('.//*[local-name()="song"]')) {
            $song = Safe-Id $node.InnerText
            if ($song -and -not $songs.Contains($song)) { $songs.Add($song) }
        }
        $level = [ordered]@{ version='1.0.0'; name=(Get-Attr $root 'name' $id); songs=@($songs); visible=$true; props=@() }
        Write-JsonFile "data/levels/$id.json" $level
        $script:report.converted.levels++
        return $true
    } catch {
        $script:report.warnings.Add("Week XML $path was retained in legacy-assets but could not be converted: $($_.Exception.Message)")
        return $false
    }
}

function Get-VariantAndDifficulty([string]$path) {
    $parts = $path.Split('/')
    $chartIndex = [Array]::IndexOf($parts, 'charts')
    $variant = ''
    $diffFile = $parts[-1]
    if ($chartIndex -ge 0 -and $parts.Length -gt ($chartIndex + 2)) {
        $variant = Safe-Id $parts[$chartIndex + 1]
        if ($variant -eq 'converted') { $variant = '' }
    }
    return @{ variant=$variant; difficulty=[IO.Path]::GetFileNameWithoutExtension($diffFile).ToLowerInvariant() }
}

function Get-MetaFor([string]$songPath, [string]$variant) {
    $songDir = ($songPath -split '/charts/')[0]
    $metaPath = if ($variant) { "$songDir/meta-$variant.json" } else { "$songDir/meta.json" }
    if (-not $entries.ContainsKey($metaPath)) {
        $metaPath = if ($variant) { "$songDir/meta-$($variant.Replace('-',' ')).json" } else { "$songDir/meta.json" }
    }
    $raw = Get-EntryText $metaPath
    if ($raw) { try { return (ConvertFrom-Json -InputObject $raw) } catch {} }
    return $null
}

function Convert-Chart($chart, $meta, [string]$songId, [string]$variant, [string]$difficulty, [string]$sourcePath) {
    if (-not $chart.strumLines) { throw "Missing Codename strumLines in $sourcePath" }
    $noteRows = [Collections.Generic.List[object]]::new()
    $primary = @{ player=$null; opponent=$null; girlfriend=$null }
    $vocalCharacters = @{ player=[Collections.Generic.List[string]]::new(); opponent=[Collections.Generic.List[string]]::new() }
    $additionalNotes = 0
    $lineIndex = 0
    foreach ($line in $chart.strumLines) {
        $type = [int]$line.type
        $role = if ($type -eq 1) { 'player' } elseif ($type -eq 0) { 'opponent' } else { 'additional' }
        $char = if ($line.characters -and $line.characters.Count) { [string]$line.characters[0] } else { '' }
        if ($role -eq 'player' -and -not $primary.player) { $primary.player = $char }
        if ($role -eq 'opponent' -and -not $primary.opponent) { $primary.opponent = $char }
        if ($type -eq 2 -and -not $primary.girlfriend -and $line.position -eq 'girlfriend') { $primary.girlfriend = $char }
        $voiceRole = if ($role -eq 'player') { 'player' } else { 'opponent' }
        $voiceSuffix = [string]$line.vocalsSuffix
        if ($char -and $voiceSuffix) {
            if ($variant) {
                $variantDash = $voiceSuffix.LastIndexOf('-')
                if ($variantDash -ge 0 -and (Safe-Id $voiceSuffix.Substring($variantDash + 1)) -eq $variant) { $voiceSuffix = $voiceSuffix.Substring(0, $variantDash) }
            }
            $sourceVoicePrefix = "Voices$voiceSuffix"
            foreach ($voicePath in @($entries.Keys | Where-Object { $_.StartsWith("songs/$songId/song/$sourceVoicePrefix", [StringComparison]::OrdinalIgnoreCase) })) {
                $voiceStem = [IO.Path]::GetFileNameWithoutExtension($voicePath)
                $voiceVariant = ''
                if ($voiceStem.Length -gt $sourceVoicePrefix.Length) {
                    $remaining = $voiceStem.Substring($sourceVoicePrefix.Length)
                    if (-not $remaining.StartsWith('-')) { continue }
                    $voiceVariant = Safe-Id $remaining.Substring(1)
                }
                if ($voiceVariant -eq $variant -and -not $vocalCharacters[$voiceRole].Contains($char)) { $vocalCharacters[$voiceRole].Add($char) }
            }
        }
        foreach ($note in $line.notes) {
            $id = [int]$note.id
            $side = if ($role -eq 'player') { 0 } else { 4 }
            $typeIndex = [int]$note.type
            $kind = ''
            if ($chart.noteTypes -and $typeIndex -ge 0 -and $typeIndex -lt $chart.noteTypes.Count) { $kind = [string]$chart.noteTypes[$typeIndex] }
            $params = [Collections.Generic.List[object]]::new()
            if ($role -eq 'additional') {
                $additionalNotes++
                $params.Add(@{ n='sourceCharacter'; v=$char })
                $params.Add(@{ n='sourceStrumline'; v=$lineIndex })
                if (-not $kind) { $kind = 'CNE Additional' }
            }
            $noteObj = [ordered]@{ t=(Num $note.time); d=($side + (($id % 4 + 4) % 4)); l=(Num $note.sLen); k=$kind; p=@($params) }
            $noteRows.Add($noteObj)
        }
        $lineIndex++
    }
    $convertedEvents = [Collections.Generic.List[object]]::new()
    $timeChanges = [Collections.Generic.List[object]]::new()
    $bpm = if ($meta -and $meta.bpm) { Num $meta.bpm 100 } else { 100 }
    $measureBeats = if ($meta -and $meta.beatsPerMeasure) { [int]$meta.beatsPerMeasure } else { 4 }
    $timeChanges.Add(@{ t=0; bpm=$bpm; n=$measureBeats; d=4; bt=@(for($i=0;$i -lt $measureBeats;$i++){4}) })
    foreach ($event in $chart.events) {
        $eventName = [string]$event.name
        $eventTime = Num $event.time
        $params = @($event.params)
        if ($eventName -eq 'BPM Change' -and $params.Count -gt 0) {
            $bpmValue = Num $params[0]
            if ($bpmValue -gt 0) { $timeChanges.Add(@{ t=$eventTime; bpm=$bpmValue; n=$measureBeats; d=4; bt=@(for($i=0;$i -lt $measureBeats;$i++){4}) }); continue }
        }
        if ($eventName -eq 'Time Signature Change' -and $params.Count -ge 2) {
            $last = $timeChanges[$timeChanges.Count - 1]
            $numerator = [int](Num $params[0] 4)
            $timeChanges.Add(@{ t=$eventTime; bpm=$last.bpm; n=$numerator; d=[int](Num $params[1] 4); bt=@(for($i=0;$i -lt $numerator;$i++){4}) }); continue
        }
        $convertedEvents.Add([ordered]@{ t=$eventTime; e=$eventName; v=@{ params=$params } })
    }
    $sortedNotes = @($noteRows | Sort-Object { $_.t })
    $chartData = [ordered]@{
        version='2.0.0'; scrollSpeed=@{ default=(Num $chart.scrollSpeed 1) }
        notes=@{ $difficulty=$sortedNotes }; events=@($convertedEvents)
        generatedBy='Codename Engine 1.6 to V-Slice converter'
    }
    return @{ chart=$chartData; metadata=@{ timeChanges=@($timeChanges); characters=$primary; vocalCharacters=$vocalCharacters; additionalNotes=$additionalNotes; noteCount=$sortedNotes.Count; eventCount=@($convertedEvents).Count; bpmChanges=@($timeChanges).Count-1; stage=[string]$chart.stage } }
}

try {
    Copy-RootAssetFolders

    foreach ($path in @($entries.Keys | Where-Object { $_ -match '^data/characters/[^/]+\.xml$' })) {
        $sourceText = Get-EntryText $path
        if (-not (Convert-Character $path)) {
            $target = "legacy-assets/$path"
            $full = Join-Path $outputPath ($target.Replace('/', [IO.Path]::DirectorySeparatorChar))
            [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full)); [IO.File]::WriteAllText($full,$sourceText,[Text.UTF8Encoding]::new($false))
        }
    }
    foreach ($path in @($entries.Keys | Where-Object { $_ -match '^data/stages/[^/]+\.xml$' })) {
        $sourceText = Get-EntryText $path
        if (-not (Convert-Stage $path)) {
            $full = Join-Path $outputPath ("legacy-assets/$path" -replace '/', [IO.Path]::DirectorySeparatorChar)
            [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full)); [IO.File]::WriteAllText($full,$sourceText,[Text.UTF8Encoding]::new($false))
        }
    }
    foreach ($path in @($entries.Keys | Where-Object { $_ -match '^data/weeks/weeks/[^/]+\.xml$' })) {
        $sourceText = Get-EntryText $path
        if (-not (Convert-Level $path)) {
            $full = Join-Path $outputPath ("legacy-assets/$path" -replace '/', [IO.Path]::DirectorySeparatorChar)
            [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full)); [IO.File]::WriteAllText($full,$sourceText,[Text.UTF8Encoding]::new($false))
        }
    }

    $songGroups = @{}
    foreach ($path in @($entries.Keys | Where-Object { $_ -match '^songs/[^/]+/charts/.+\.json$' })) {
        try {
            $chart = ConvertFrom-Json -InputObject (Get-EntryText $path)
            $songId = ($path -split '/')[1]
            $variantInfo = Get-VariantAndDifficulty $path
            $variant = $variantInfo.variant
            $difficulty = Safe-Id $variantInfo.difficulty
            $meta = Get-MetaFor $path $variant
            if ($null -eq $meta) { $meta = [pscustomobject]@{ bpm=100; displayName=$songId; difficulties=@($difficulty); needsVoices=$true } }
            $converted = Convert-Chart $chart $meta $songId $variant $difficulty $path
            $key = "$songId|$variant"
            if (-not $songGroups.ContainsKey($key)) {
                $songGroups[$key] = [ordered]@{ id=$songId; variant=$variant; meta=$meta; charts=[Collections.Generic.List[object]]::new(); stage=$converted.metadata.stage; chars=$converted.metadata.characters; vocalCharacters=@{ player=[Collections.Generic.List[string]]::new(); opponent=[Collections.Generic.List[string]]::new() }; allEvents=[Collections.Generic.List[object]]::new() }
            }
            $group = $songGroups[$key]
            $group.charts.Add(@{ difficulty=$difficulty; chart=$converted.chart; metadata=$converted.metadata; source=$path })
            foreach ($role in @('player','opponent')) { foreach ($characterId in $converted.metadata.vocalCharacters[$role]) { if (-not $group.vocalCharacters[$role].Contains($characterId)) { $group.vocalCharacters[$role].Add($characterId) } } }
            foreach ($event in $converted.chart.events) { $group.allEvents.Add($event) }
            $script:report.converted.charts++
            $script:report.converted.notes += $converted.metadata.noteCount
            $script:report.converted.events += $converted.metadata.eventCount
            $script:report.songs.Add(@{ song=$songId; variant=$variant; difficulty=$difficulty; notes=$converted.metadata.noteCount; events=$converted.metadata.eventCount; extraCharacterNotes=$converted.metadata.additionalNotes; stage=$converted.metadata.stage; source=$path })
        } catch {
            $script:report.warnings.Add("Chart $path could not be converted: $($_.Exception.Message)")
        }
    }

    foreach ($key in $songGroups.Keys) {
        $group = $songGroups[$key]
        $songId = $group.id
        $variant = $group.variant
        $outId = Safe-Id $songId
        $difficulties = @($group.charts | ForEach-Object { $_.difficulty } | Sort-Object -Unique)
        $notes = [ordered]@{}
        foreach ($item in $group.charts) { $notes[$item.difficulty] = @($item.chart.notes[$item.difficulty]) }
        $first = $group.charts[0]
        $chartDoc = [ordered]@{ version='2.0.0'; scrollSpeed=@{ default=(Num $first.chart.scrollSpeed.default 1) }; notes=$notes; events=@($first.chart.events); generatedBy='Codename Engine 1.6 to V-Slice converter' }
        $suffix = if ($variant) { "-$variant" } else { '' }
        $dataDir = "data/songs/$outId"
        Write-JsonFile "$dataDir/$outId-chart$suffix.json" $chartDoc
        $songName = if ($group.meta.displayName) { [string]$group.meta.displayName } else { $songId }
        $credits = $group.meta.customValues.credits
        $characters = $group.chars
        $opponent = if ($characters.opponent) { $characters.opponent } else { 'dad' }
        $player = if ($characters.player) { $characters.player } else { 'bf' }
        $gf = if ($characters.girlfriend) { $characters.girlfriend } else { 'gf' }
        $metadata = [ordered]@{
            version='2.2.4'; songName=$songName; artist=([string]$credits.SONG -replace ',.*$',''); charter=([string]$credits.CHART -replace ',.*$','')
            playData=@{ songVariations=@(); difficulties=$difficulties; characters=@{ player=$player; opponent=$opponent; girlfriend=$gf; instrumental=''; altInstrumentals=@(); opponentVocals=@($group.vocalCharacters.opponent); playerVocals=@($group.vocalCharacters.player) }; stage=$group.stage; noteStyle='funkin'; ratings=@{}; album=$null; previewStart=0; previewEnd=15000 }
            offsets=@{ instrumental=0; altInstrumentals=@{}; vocals=@{}; altVocals=@{} }; looped=$false; generatedBy='Codename Engine 1.6 to V-Slice converter'; timeFormat='ms'; timeChanges=@($first.metadata.timeChanges)
        }
        if (-not $variant) {
            $variants = @($songGroups.Values | Where-Object { $_.id -eq $songId -and $_.variant } | ForEach-Object { $_.variant } | Sort-Object -Unique)
            $metadata.playData.songVariations = $variants
        }
        Write-JsonFile "$dataDir/$outId-metadata$suffix.json" $metadata
    }

    # Map CNE song audio to V-Slice names while preserving every original song script/chart in legacy-assets.
    foreach ($path in @($entries.Keys | Where-Object { $_ -match '^songs/[^/]+/song/[^/]+\.(ogg|mp3|wav|mp4|webm)$' })) {
        $parts = $path.Split('/')
        $songId = Safe-Id $parts[1]
        $fileName = [IO.Path]::GetFileName($path)
        $baseName = [IO.Path]::GetFileNameWithoutExtension($fileName)
        $extension = [IO.Path]::GetExtension($fileName).ToLowerInvariant()
        $targetName = $fileName
        if ($baseName -eq 'Inst') { $targetName = "Inst$extension" }
        elseif ($baseName.StartsWith('Inst-', [StringComparison]::OrdinalIgnoreCase)) {
            $instrumentalVariant = Safe-Id $baseName.Substring(5)
            $targetName = "Inst-$instrumentalVariant$extension"
        }
        elseif ($baseName -eq 'Voices') { $targetName = "Voices$extension" }
        elseif ($baseName.StartsWith('Voices-', [StringComparison]::OrdinalIgnoreCase) -or $baseName.StartsWith('Voices_', [StringComparison]::OrdinalIgnoreCase)) {
            $chartPrefix = "songs/$songId/charts/"
            $chartPaths = @($entries.Keys | Where-Object { $_.StartsWith($chartPrefix, [StringComparison]::OrdinalIgnoreCase) -and $_.EndsWith('.json', [StringComparison]::OrdinalIgnoreCase) })
            $mapped = $false
            foreach ($chartPath in $chartPaths) {
                try {
                    $chart = ConvertFrom-Json -InputObject (Get-EntryText $chartPath)
                    $line = $chart.strumLines | Where-Object { $lineVoice = 'Voices' + [string]$_.vocalsSuffix; $baseName -ieq $lineVoice } | Select-Object -First 1
                    if ($line -and $line.characters.Count -gt 0) {
                        $variantInfo = Get-VariantAndDifficulty $chartPath
                        $voiceVariant = if ($variantInfo.variant) { "-$($variantInfo.variant)" } else { '' }
                        $targetName = "Voices-$($line.characters[0])$voiceVariant$extension"
                        $mapped = $true
                        break
                    }
                } catch {}
            }
            if (-not $mapped -and $baseName.StartsWith('Voices-', [StringComparison]::OrdinalIgnoreCase)) {
                $genericVariant = Safe-Id $baseName.Substring(7)
                foreach ($chartPath in $chartPaths) {
                    $variantInfo = Get-VariantAndDifficulty $chartPath
                    if ($variantInfo.variant -and $variantInfo.variant -eq $genericVariant) {
                        $targetName = "Voices-$genericVariant$extension"
                        $mapped = $true
                        break
                    }
                }
            }
            if (-not $mapped) { $script:report.warnings.Add("Could not map vocal track $path to a CNE strumline; kept its filename.") }
        }
        Copy-Entry $path "songs/$songId/$targetName"
        $script:report.converted.audioFiles++
    }

    # Retain source definitions, game logic, and assets not safely expressible in V-Slice.
    foreach ($path in $entries.Keys) {
        if ($path -match '^(images|fonts|music|sounds|videos|shaders)/') { continue }
        if ($path -match '^songs/[^/]+/song/') { continue }
        $target = "legacy-assets/$path"
        $entry = $entries[$path]
        if ($entry.FullName.EndsWith('/')) { continue }
        if ($path -match '\.(hx|hscript|lua|frag|vert)$') { $script:report.unsupportedScripts.Add($path) }
        Copy-Entry $path $target
    }

    # Song data files and static chart originals are included above as source material; use explicit warnings for CNE-only behavior.
    $knownNative = @('BPM Change','Time Signature Change')
    $eventCounts = @{}
    foreach ($group in $songGroups.Values) {
        foreach ($evt in $group.allEvents) {
            if ($evt.e -notin $knownNative) {
                if (-not $eventCounts.ContainsKey($evt.e)) { $eventCounts[$evt.e] = 0 }
                $eventCounts[$evt.e]++
            }
        }
    }
    foreach ($name in $eventCounts.Keys) { $script:report.unsupportedEvents.Add(@{ name=$name; count=$eventCounts[$name] }) }
    $script:report.warnings.Add("Codename Engine Haxe runtime logic cannot be run by V-Slice. All $($script:report.unsupportedScripts.Count) source scripts were retained in legacy-assets; they need porting to V-Slice script APIs for full gameplay behavior.")
    $script:report.warnings.Add('CNE ADDITIONAL strumlines are folded onto the opponent side and tagged with sourceCharacter/sourceStrumline note parameters. Review those notes and recreate multi-character choreography in V-Slice.')
    $script:report.warnings.Add('Non-native song events are preserved by name and parameters in the chart, but their CNE implementations are not executable. Port the listed event scripts for visual effects, cutscenes, and mechanics.')
    $script:report.warnings.Add('Stage XML static props and character placements were converted. Stage Haxe logic, shaders, custom menu states, dialogue flows, and engine replacements remain source-only under legacy-assets.')
    $script:report.warnings.Add('The converted folder is a V-Slice mod scaffold and requires in-game validation with the target Funkin version.')

    $manifest = [ordered]@{ title="$modId — V-Slice Port"; description='Converted static content from a Codename Engine mod. See conversion-report.json for retained CNE logic and required manual ports.'; contributors=@(@{ name='Original mod team'; role='Original mod' },@{ name='Codename to V-Slice Converter'; role='Automated port' }); api_version='0.8.0'; mod_version='1.0.0'; license='See original mod files' }
    Write-JsonFile '_polymod_meta.json' $manifest
    Write-JsonFile 'conversion-report.json' $script:report
    $summary = @"
# $modId — V-Slice conversion

This folder is an automatically generated V-Slice mod scaffold from the Codename Engine Windows build.

## Converted

- Chart, song metadata, BPM/time signature changes, and CNE note lanes to V-Slice chart data.
- Static XML character definitions to V-Slice character JSON.
- Static XML stages to V-Slice stage JSON.
- CNE week XML files to V-Slice level JSON.
- Images, fonts, music, sounds, videos, shaders, and song audio were retained/mapped into V-Slice asset paths.
- Original source files and scripts are retained under `legacy-assets/`.

## Manual port still required

Codename Engine Haxe scripts, custom song events, stage logic, dialogue, custom states, and runtime mechanics do not run in V-Slice. Their original code is in `legacy-assets/`; `conversion-report.json` names custom events and source counts. This output does not claim full gameplay parity until those scripts are ported and each week is tested in the target game.

See the report for note counts, chart variants, additional strumline reductions, and warnings.
"@
    [IO.File]::WriteAllText((Join-Path $outputPath 'README-conversion.md'), $summary, [Text.UTF8Encoding]::new($false))
    if ($PackageZip) {
        $packagePath = [IO.Path]::GetFullPath($PackageZip)
        if (Test-Path -LiteralPath $packagePath) { throw "Package already exists: $packagePath" }
        $packageItems = @(Get-ChildItem -LiteralPath $outputPath -Force | ForEach-Object { $_.Name })
        & tar.exe -a -c -f $packagePath -C $outputPath @packageItems
        if ($LASTEXITCODE -ne 0) { throw "ZIP packaging failed with exit code $LASTEXITCODE" }
    }
    Write-Output (ConvertTo-Json -InputObject $script:report.converted -Compress)
} finally {
    $zip.Dispose()
}

