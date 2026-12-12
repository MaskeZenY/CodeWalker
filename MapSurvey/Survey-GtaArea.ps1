#requires -Version 7.0
<#
.SYNOPSIS
Reads a sector of a local GTA V Legacy installation with CodeWalker and exports a Sollumz reference pack.
.DESCRIPTION
X and Y are GTA world coordinates in metres. The search uses XY, including all elevations.
The output directory must be new or empty. The GTA installation is read-only.
Attribution: asset decoding and XML serialization are provided by the user's CodeWalker installation.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Gta,
    [Parameter(Mandatory)][string]$CodeWalker,
    [Parameter(Mandatory)][double]$X,
    [Parameter(Mandatory)][double]$Y,
    [ValidateRange(1, 1000)][double]$Radius = 60,
    [Parameter(Mandatory)][string]$Output,
    [string]$Dlc = '',
    [string]$Archetype,
    [switch]$InventoryOnly
)

$ErrorActionPreference = 'Stop'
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

$radiusSquared = $Radius * $Radius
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

[Console]::Error.WriteLine('Reading map tiles and collecting dependencies...')
foreach ($node in $cache.YmapHierarchyDict.Values) {
    if (!(Test-NearBounds $node.entitiesExtentsMin $node.entitiesExtentsMax)) { continue }
    $entry = $cache.GetYmapEntry($node.Name.Hash)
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
            target = ($null -ne $selectedHash -and $hash -eq $selectedHash)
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
    schemaVersion = 1
    edition = 'legacy'
    dlc = $cache.SelectedDlc
    centerXY = @($X, $Y)
    radius = $Radius
    requestedArchetype = $Archetype
    targetMatches = @($placements | Where-Object { $_.target }).Count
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
