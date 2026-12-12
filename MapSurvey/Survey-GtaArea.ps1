#requires -Version 7.0
<#
.SYNOPSIS
Reads a sector of a local GTA V Legacy installation with CodeWalker and exports a Sollumz reference pack.
.DESCRIPTION
Search by world coordinates, or omit X and Y and pass an archetype name or hexadecimal hash.
In name mode, the survey locates the active YMAP instance before collecting the surrounding area.
The output directory must be new or empty. The GTA installation is read-only.
Attribution: asset decoding and XML serialization are provided by the user's CodeWalker installation.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Gta,
    [Parameter(Mandatory)][string]$CodeWalker,
    [double]$X,
    [double]$Y,
    [ValidateRange(1, 1000)][double]$Radius = 60,
    [Parameter(Mandatory)][string]$Output,
    [string]$Dlc = '',
    [ValidateNotNullOrEmpty()][string]$Archetype,
    [Alias('Map')][string]$MapName,
    [ValidateRange(0, 1000000)][int]$EntityIndex,
    [switch]$InventoryOnly
)

$ErrorActionPreference = 'Stop'
$hasX = $PSBoundParameters.ContainsKey('X')
$hasY = $PSBoundParameters.ContainsKey('Y')
$byName = !$hasX -and !$hasY
$hasEntityIndex = $PSBoundParameters.ContainsKey('EntityIndex')
if ($hasX -ne $hasY -or ($byName -and !$Archetype) -or (!$byName -and ($MapName -or $hasEntityIndex))) {
    throw 'Pass both -X and -Y, or use -Archetype alone with optional -Map and -EntityIndex.'
}
if (![double]::IsFinite($X) -or ![double]::IsFinite($Y) -or ![double]::IsFinite($Radius)) {
    throw 'The coordinates and radius must be finite.'
}
$Gta = (Get-Item -LiteralPath $Gta).FullName
$CodeWalker = (Get-Item -LiteralPath $CodeWalker).FullName
if (!(Test-Path -LiteralPath (Join-Path $Gta 'GTA5.exe') -PathType Leaf)) {
    throw 'Select a GTA V Legacy installation containing GTA5.exe.'
}

$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
if ($outputPath.Equals($Gta, [StringComparison]::OrdinalIgnoreCase) -or
    $outputPath.StartsWith($Gta.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Use an output folder outside the game directory.'
}
if ((Test-Path -LiteralPath $outputPath) -and
    (!(Test-Path -LiteralPath $outputPath -PathType Container) -or
    (Get-ChildItem -LiteralPath $outputPath -Force | Select-Object -First 1))) {
    throw 'Use a new or empty output folder.'
}

foreach ($file in 'SharpDX.dll', 'SharpDX.Mathematics.dll', 'CodeWalker.Core.dll') {
    Add-Type -LiteralPath (Join-Path $CodeWalker $file)
}

function Test-NearBounds($min, $max) {
    $dx = [Math]::Max(0, [Math]::Max($min.X - $X, $X - $max.X))
    $dy = [Math]::Max(0, [Math]::Max($min.Y - $Y, $Y - $max.Y))
    return ($dx * $dx + $dy * $dy) -le $radiusSquared
}

function Add-Asset($entry) {
    if ($entry) { $assets[$entry.Path] = $entry }
}

function Add-Dependency($entry, [uint32]$hash, [string]$type) {
    if ($hash -eq 0) { return }
    if ($entry) { Add-Asset $entry }
    else { $missing.Add(('{0}:0x{1:X8}' -f $type, $hash)) | Out-Null }
}

[Console]::Error.WriteLine('Indexing GTA V base game and active DLC with CodeWalker...')
$excluded = @(
    Get-ChildItem -LiteralPath $Gta -Directory |
        Where-Object Name -NotIn 'update', 'x64' |
        ForEach-Object { $_.Name + '\' }
) -join ';'
[CodeWalker.GameFiles.GTA5Keys]::LoadFromPath($Gta, $false, $null)
$cache = [CodeWalker.GameFiles.GameFileCache]::new(536870912, 30, $Gta, $false, $Dlc, $false, $excluded)
$cache.EnableDlc = $true
$cache.LoadArchetypes = $true
$cache.LoadVehicles = $false
$cache.LoadPeds = $false
$cache.LoadAudio = $false
$warnings = [Collections.Generic.List[string]]::new()
$cache.Init([Action[string]]{}, [Action[string]]{ param($message) $warnings.Add($message) })
if ($Dlc -and ($Dlc -notin $cache.DlcNameList -or $Dlc -like '*_g9ec')) {
    throw "DLC is not available for Legacy: $Dlc"
}
if (!$Dlc -and $cache.SelectedDlc -like '*_g9ec') {
    $latestLegacy = $cache.DlcNameList | Where-Object { $_ -notlike '*_g9ec' } | Select-Object -Last 1
    if (!$latestLegacy) { throw 'CodeWalker did not find a Legacy DLC build.' }
    $cache.SetDlcLevel($latestLegacy, $true) | Out-Null
}
if (!$cache.YmapDict.Count -or !$cache.YmapHierarchyDict.Count) {
    throw 'CodeWalker did not load a usable map index. Check the game path and DLC build.'
}

$assets = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
$missing = [Collections.Generic.HashSet[string]]::new()
$textureHashes = [Collections.Generic.HashSet[uint32]]::new()
$placements = [Collections.Generic.List[object]]::new()
$collisions = [Collections.Generic.List[object]]::new()
$occlusionMaps = [Collections.Generic.List[string]]::new()
$selectedHash = if ($Archetype -match '^0x[0-9a-f]{1,8}$') {
    [Convert]::ToUInt32($Archetype.Substring(2), 16)
} elseif ($Archetype) {
    [CodeWalker.GameFiles.JenkHash]::GenHash($Archetype.ToLowerInvariant())
}

$target = $null
$mapBounds = [Collections.Generic.List[object]]::new()
$targetCollisions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
if ($byName) {
    $targetArchetype = $cache.GetArchetype($selectedHash)
    if (!$targetArchetype) { throw "No active GTA V archetype found for $Archetype on $($cache.SelectedDlc)." }
    [Console]::Error.WriteLine("Finding active high-detail placements for $Archetype...")
    $matches = [Collections.Generic.List[object]]::new()
    foreach ($entry in $cache.YmapDict.Values) {
        try { $tile = $cache.RpfMan.GetFile[CodeWalker.GameFiles.YmapFile]($entry) }
        catch { continue }
        if (!$tile) { continue }
        $mapBounds.Add([pscustomobject]@{
            entry = $entry; min = $tile.CMapData.entitiesExtentsMin; max = $tile.CMapData.entitiesExtentsMax
        })
        if ($MapName -and $entry.NameLower -ne ($MapName.ToLowerInvariant() -replace '\.ymap$', '') + '.ymap') {
            continue
        }
        foreach ($candidate in $tile.AllEntities) {
            if ($candidate.CEntityDef.archetypeName.Hash -ne $selectedHash -or
                ($hasEntityIndex -and $candidate.Index -ne $EntityIndex)) { continue }
            $level = [string]$candidate.CEntityDef.lodLevel
            if ($level -notin 'LODTYPES_DEPTH_HD', 'LODTYPES_DEPTH_ORPHANHD' -and !$MapName) { continue }
            $matches.Add([pscustomobject]@{ entry = $entry; entity = $candidate; parent = $tile.CMapData.parent })
        }
    }
    if (!$matches.Count) { throw "No active high-detail YMAP placement found for $Archetype." }
    if ($matches.Count -gt 1) {
        $ids = ($matches | Sort-Object { $_.entry.Name }, { $_.entity.Index } | ForEach-Object {
            '{0}#{1} [{2:F2}, {3:F2}, {4:F2}]' -f $_.entry.Name, $_.entity.Index,
                $_.entity.Position.X, $_.entity.Position.Y, $_.entity.Position.Z
        }) -join '; '
        throw "Multiple placements for $Archetype. Select one using -Map and, if needed, -EntityIndex: $ids"
    }
    $match = $matches[0]
    $e = $match.entity
    $X = $e.Position.X
    $Y = $e.Position.Y
    $vertices = foreach ($vx in $targetArchetype.BBMin.X, $targetArchetype.BBMax.X) {
        foreach ($vy in $targetArchetype.BBMin.Y, $targetArchetype.BBMax.Y) {
            foreach ($vz in $targetArchetype.BBMin.Z, $targetArchetype.BBMax.Z) {
                $corner = [SharpDX.Vector3]::new($vx * $e.Scale.X, $vy * $e.Scale.Y, $vz * $e.Scale.Z)
                $e.Position + [SharpDX.Vector3]::Transform($corner, $e.Orientation)
            }
        }
    }
    $min = @('X','Y','Z' | ForEach-Object { ($vertices | Measure-Object -Property $_ -Minimum).Minimum })
    $max = @('X','Y','Z' | ForEach-Object { ($vertices | Measure-Object -Property $_ -Maximum).Maximum })
    if (!$PSBoundParameters.ContainsKey('Radius')) {
        $reachX = [Math]::Max([Math]::Abs($X-$min[0]), [Math]::Abs($X-$max[0]))
        $reachY = [Math]::Max([Math]::Abs($Y-$min[1]), [Math]::Abs($Y-$max[1]))
        $Radius = [Math]::Min(1000, [Math]::Max(60, [Math]::Ceiling([Math]::Sqrt($reachX*$reachX + $reachY*$reachY) + 15)))
    }
    $chain = [Collections.Generic.List[string]]::new()
    Add-Asset $match.entry
    $chain.Add($match.entry.Path)
    $parentHash = $match.parent.Hash
    $visited = [Collections.Generic.HashSet[uint32]]::new()
    while ($parentHash -and $visited.Add($parentHash)) {
        $parentEntry = $cache.GetYmapEntry($parentHash)
        if (!$parentEntry) { break }
        Add-Asset $parentEntry
        $chain.Add($parentEntry.Path)
        $parentMap = $cache.RpfMan.GetFile[CodeWalker.GameFiles.YmapFile]($parentEntry)
        if (!$parentMap) { break }
        $parentHash = $parentMap.CMapData.parent.Hash
    }
    $definition = $targetArchetype.BaseArchetypeDef
    $assetHash = if ($definition.assetName.Hash) { $definition.assetName.Hash } else { $selectedHash }
    $drawable = switch ([string]$definition.assetType) {
        'ASSET_TYPE_DRAWABLE' { $cache.GetYdrEntry($assetHash) }
        'ASSET_TYPE_DRAWABLEDICTIONARY' { $cache.GetYddEntry($targetArchetype.DrawableDict.Hash) }
        'ASSET_TYPE_FRAGMENT' { $cache.GetYftEntry($assetHash) }
    }
    Add-Asset $drawable
    Add-Asset $targetArchetype.Ytyp.RpfFileEntry
    $target = [ordered]@{
        archetype = $targetArchetype.Name
        hash = '0x{0:X8}' -f $selectedHash
        ymap = $match.entry.Path
        ymapChain = $chain.ToArray()
        entityIndex = $e.Index
        position = @($X, $Y, $e.Position.Z)
        rotationQuaternionXYZW = @($e.Orientation.X, $e.Orientation.Y, $e.Orientation.Z, $e.Orientation.W)
        scale = @($e.Scale.X, $e.Scale.Y, $e.Scale.Z)
        worldBounds = @{ min = $min; max = $max }
        ydr = $drawable.Path
        ytyp = $targetArchetype.Ytyp.RpfFileEntry.Path
    }
}
$radiusSquared = $Radius * $Radius

[Console]::Error.WriteLine('Reading map tiles and collecting dependencies...')
if ($byName) {
    $surveyEntries = foreach ($tile in $mapBounds) {
        if ($tile.entry.Path -in $target.ymapChain -or (Test-NearBounds $tile.min $tile.max)) { $tile.entry }
    }
} else {
    $surveyEntries = foreach ($node in $cache.YmapHierarchyDict.Values) {
        if (Test-NearBounds $node.entitiesExtentsMin $node.entitiesExtentsMax) { $cache.GetYmapEntry($node.Name.Hash) }
    }
}
foreach ($entry in $surveyEntries) {
    if (!$entry) { continue }
    try { $map = $cache.RpfMan.GetFile[CodeWalker.GameFiles.YmapFile]($entry) }
    catch {
        $warnings.Add("Could not read $($entry.Path): $($_.Exception.Message)")
        continue
    }
    if (!$map) { continue }
    if ($map.BoxOccluders.Count -or $map.OccludeModels.Count) {
        $occlusionMaps.Add($entry.Path)
        Add-Asset $entry
    }
    foreach ($entity in $map.AllEntities) {
        $hash = $entity.CEntityDef.archetypeName.Hash
        $archetypeInfo = $cache.GetArchetype($hash)
        $position = $entity.Position
        $distance = [Math]::Sqrt([Math]::Pow($position.X - $X, 2) + [Math]::Pow($position.Y - $Y, 2))
        $boundRadius = 0.0
        if ($archetypeInfo) {
            # Conservative reach from the origin. A large asset can intersect the area with its pivot outside.
            $scale = [Math]::Max([Math]::Abs($entity.Scale.X), [Math]::Abs($entity.Scale.Z))
            $boundRadius = ($archetypeInfo.BSCenter.Length() + $archetypeInfo.BSRadius) * $scale
        }
        if ($distance -gt ($Radius + $boundRadius)) { continue }
        $placements.Add([ordered]@{
            target = ($null -ne $selectedHash -and $hash -eq $selectedHash -and
                      (!$byName -or ($entry.Path -eq $target.ymap -and $entity.Index -eq $target.entityIndex)))
            name = if ($archetypeInfo) { $archetypeInfo.Name } else { $entity.Name }
            hash = '0x{0:X8}' -f $hash
            distanceXY = [Math]::Round($distance, 3)
            position = @($position.X, $position.Y, $position.Z)
            rotationQuaternionXYZW = @($entity.Orientation.X, $entity.Orientation.Y, $entity.Orientation.Z, $entity.Orientation.W)
            scale = @($entity.Scale.X, $entity.Scale.Y, $entity.Scale.Z)
            lod = [string]$entity.CEntityDef.lodLevel
            map = $entry.Path
            entityIndex = $entity.Index
        })
        Add-Asset $entry
        if (!$archetypeInfo) {
            $missing.Add(('archetype:0x{0:X8}' -f $hash)) | Out-Null
            continue
        }
        Add-Asset $archetypeInfo.Ytyp.RpfFileEntry
        $type = $archetypeInfo.BaseArchetypeDef
        $assetHash = if ($type.assetName.Hash) { $type.assetName.Hash } else { $hash }
        if ($archetypeInfo.DrawableDict.Hash -or [string]$type.assetType -eq 'ASSET_TYPE_DRAWABLEDICTIONARY') {
            $dictHash = if ($archetypeInfo.DrawableDict.Hash) { $archetypeInfo.DrawableDict.Hash } else { $assetHash }
            Add-Dependency ($cache.GetYddEntry($dictHash)) $dictHash 'drawableDictionary'
        } elseif ([string]$type.assetType -eq 'ASSET_TYPE_FRAGMENT') {
            Add-Dependency ($cache.GetYftEntry($assetHash)) $assetHash 'fragment'
        } elseif ([string]$type.assetType -eq 'ASSET_TYPE_DRAWABLE') {
            Add-Dependency ($cache.GetYdrEntry($assetHash)) $assetHash 'drawable'
        }
        $textureHash = $archetypeInfo.TextureDict.Hash
        while ($textureHash -and $textureHashes.Add($textureHash)) {
            $textureEntry = $cache.GetYtdEntry($textureHash)
            Add-Dependency $textureEntry $textureHash 'textureDictionary'
            $hdHash = $cache.TryGetHDTextureHash($textureHash)
            Add-Asset ($cache.GetYtdEntry($hdHash))
            if ($textureEntry) {
                $textureName = [IO.Path]::GetFileNameWithoutExtension($textureEntry.NameLower)
                $hiHash = [CodeWalker.GameFiles.JenkHash]::GenHash($textureName + '+hi')
                Add-Asset ($cache.GetYtdEntry($hiHash))
            }
            $textureHash = $cache.TryGetParentYtdHash($textureHash)
        }
        $physicsHash = $type.physicsDictionary.Hash
        Add-Dependency ($cache.GetYbnEntry($physicsHash)) $physicsHash 'physicsDictionary'
        if ($byName -and $hash -eq $selectedHash -and $physicsHash) {
            $physicsEntry = $cache.GetYbnEntry($physicsHash)
            if ($physicsEntry) { $targetCollisions.Add($physicsEntry.Path) | Out-Null }
        }
    }
}

$collisionNames = [Collections.Generic.HashSet[uint32]]::new()
foreach ($cacheFile in $cache.AllCacheFiles) {
    foreach ($bound in $cacheFile.AllBoundsStoreItems) {
        if (!(Test-NearBounds $bound.Min $bound.Max) -or !$collisionNames.Add($bound.Name.Hash)) { continue }
        $entry = $cache.GetYbnEntry($bound.Name.Hash)
        Add-Dependency $entry ($bound.Name.Hash) 'sectorCollision'
        if (!$entry) { continue }
        $collisions.Add([ordered]@{ path = $entry.Path; layer = $bound.Layer })
        $sharesBuildingArchive = $byName -and $target.ydr -and
            [IO.Path]::GetDirectoryName($entry.Path) -eq [IO.Path]::GetDirectoryName($target.ydr)
        if ($byName -and ($sharesBuildingArchive -or (
            $bound.Min.X -le ($max[0]+1) -and $bound.Max.X -ge ($min[0]-1) -and
            $bound.Min.Y -le ($max[1]+1) -and $bound.Max.Y -ge ($min[1]-1) -and
            $bound.Min.Z -le ($max[2]+2) -and $bound.Max.Z -ge ($min[2]-3)))) {
            $targetCollisions.Add($entry.Path) | Out-Null
        }
        $name = [IO.Path]::GetFileNameWithoutExtension($entry.NameLower)
        if (!$name.StartsWith('hi@')) {
            $hiHash = [CodeWalker.GameFiles.JenkHash]::GenHash('hi@' + $name)
            Add-Asset ($cache.GetYbnEntry($hiHash))
        }
    }
}

if (!$placements.Count -and !$collisions.Count -and !$occlusionMaps.Count) {
    throw 'No map content was found for this area. Check your XY coordinates.'
}

[Console]::Error.WriteLine("Survey found $($placements.Count) placements and $($assets.Count) source assets.")
[IO.Directory]::CreateDirectory($outputPath) | Out-Null
$exported = [Collections.Generic.List[object]]::new()
foreach ($entry in ($assets.Values | Sort-Object Path)) {
    $relative = $null
    if (!$InventoryOnly) {
        try {
            # Keep each archive path distinct so equal filenames cannot overwrite one another.
            $segments = $entry.Path -split '[\\/]'
            if ($segments -match '^\.{1,2}$' -or $segments -match '[:<>|?*"]') {
                throw 'Invalid archive-relative path'
            }
            $archiveFolder = if ($segments.Count -gt 1) {
                [IO.Path]::Combine([string[]]$segments[0..($segments.Count - 2)])
            } else { '' }
            $directory = [IO.Path]::Combine($outputPath, 'assets', $archiveFolder)
            [IO.Directory]::CreateDirectory($directory) | Out-Null
            $bytes = $entry.File.ExtractFile($entry)
            if (!$bytes -or !$bytes.Length) { throw 'Empty archive entry' }
            if ($entry.NameLower -match '\.(ydr|ydd|ytd|ytyp|ymap|ybn|yft)$') {
                $filename = ''
                $xml = [CodeWalker.GameFiles.MetaXml]::GetXml($entry, $bytes, [ref]$filename, $directory)
                if (!$xml -or !$filename -or $filename -ne [IO.Path]::GetFileName($filename)) {
                    throw 'CodeWalker did not produce an XML file'
                }
                $destination = Join-Path $directory $filename
                [IO.File]::WriteAllText($destination, $xml, [Text.UTF8Encoding]::new($false))
                $relative = [IO.Path]::GetRelativePath($outputPath, $destination)
            }
        } catch { $warnings.Add("Could not export $($entry.Path): $($_.Exception.Message)") }
    }
    $exported.Add([ordered]@{ source = $entry.Path; xml = $relative })
}
$report = [ordered]@{
    schemaVersion = 2
    edition = 'legacy'
    dlc = $cache.SelectedDlc
    centerXY = @($X, $Y)
    radius = $Radius
    requestedArchetype = $Archetype
    targetMatches = @($placements | Where-Object { $_.target }).Count
    target = $target
    targetCollisionCandidates = @($targetCollisions | Sort-Object)
    inventoryOnly = [bool]$InventoryOnly
    placements = @($placements | Sort-Object { $_.distanceXY }, { $_.map }, { $_.entityIndex })
    sectorCollisions = $collisions.ToArray()
    occlusionMapCandidates = @($occlusionMaps | Sort-Object -Unique)
    assets = $exported.ToArray()
    unresolved = @($missing | Sort-Object)
    warnings = $warnings.ToArray()
}
$report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $outputPath 'survey.json') -Encoding utf8NoBOM
[Console]::Out.WriteLine((Join-Path $outputPath 'survey.json'))
