<#
.SYNOPSIS
Verifies generated HLS streams (playlist.m3u8 and MPEG-TS segments) using ffmpeg.

.DESCRIPTION
Fetches and validates the HLS playlist and its TS segments. Validates:
1. Valid HLS manifest tags (#EXTM3U, #EXT-X-TARGETDURATION).
2. MPEG-TS segment validity (188-byte packet multiples, sync byte 0x47).
3. ffmpeg decoding of individual segments and full playlist without error or warning.
Runs locally if ffmpeg is found on PATH, otherwise executes inside a Podman alpine container.

.PARAMETER StreamURL
URL of the HLS playlist to verify (default: http://localhost:8080/playlist.m3u8).

.PARAMETER PlaylistPath
Optional path to a local playlist file instead of fetching over HTTP.

.PARAMETER MinSegments
Minimum number of segments required for validation (default: 1).

.PARAMETER PollSeconds
Time in seconds to wait/poll for segments to become available (default: 5).
#>
param(
    [string]$StreamURL = "http://localhost:8080/playlist.m3u8",
    [string]$PlaylistPath = "",
    [int]$MinSegments = 1,
    [int]$PollSeconds = 5,
    [switch]$SelfTest = $false,
    [switch]$TestSynthetic = $false
)

$ErrorActionPreference = "Stop"
$repoRoot = (Resolve-Path "$PSScriptRoot\..").Path
$workDir = Join-Path ([IO.Path]::GetTempPath()) "castlite-verify-stream-$([System.Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force $workDir | Out-Null

$hasLocalFFmpeg = $false
try {
    $ffmpegCmd = Get-Command ffmpeg -ErrorAction Stop
    $ffprobeCmd = Get-Command ffprobe -ErrorAction Stop
    $hasLocalFFmpeg = $true
} catch {
    $hasLocalFFmpeg = $false
}

Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "  Cast-Lite HLS Stream Verifier" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "Target: $(if ($PlaylistPath) { $PlaylistPath } else { $StreamURL })"
Write-Host "Engine: $(if ($hasLocalFFmpeg) { "Local ffmpeg ($($ffmpegCmd.Source))" } else { "Podman (docker.io/library/alpine:3.20)" })"

try {
    $playlistFile = Join-Path $workDir "playlist.m3u8"

    if ($SelfTest -or $TestSynthetic) {
        Write-Host "Running in synthetic self-test mode..." -ForegroundColor Cyan
        $segFile = Join-Path $workDir "segment0.ts"
        if ($hasLocalFFmpeg) {
            & ffmpeg -y -v error -f lavfi -i "testsrc=duration=1:size=1280x720:rate=30" -c:v libx264 -pix_fmt yuv420p -profile:v main -level 3.1 -g 30 -bf 0 $segFile
        } else {
            podman run --rm -v "${workDir}:/work:z" docker.io/library/alpine:3.20 sh -c "apk add --no-cache ffmpeg >/dev/null 2>&1 && ffmpeg -y -v error -f lavfi -i 'testsrc=duration=1:size=1280x720:rate=30' -c:v libx264 -pix_fmt yuv420p -profile:v main -level 3.1 -g 30 -bf 0 /work/segment0.ts"
        }
        $manifest = "#EXTM3U`n#EXT-X-VERSION:3`n#EXT-X-TARGETDURATION:1`n#EXT-X-MEDIA-SEQUENCE:0`n#EXTINF:1.000,`nsegment0.ts`n#EXT-X-ENDLIST`n"
        [System.IO.File]::WriteAllText($playlistFile, $manifest)
        $PlaylistPath = $playlistFile
    } elseif ($PlaylistPath -and (Test-Path $PlaylistPath)) {
        Copy-Item $PlaylistPath $playlistFile
    } else {
        Write-Host "Fetching playlist from $StreamURL..." -ForegroundColor Cyan
        $deadline = (Get-Date).AddSeconds($PollSeconds)
        $fetched = $false

        while ((Get-Date) -lt $deadline) {
            try {
                Invoke-WebRequest -Uri $StreamURL -OutFile $playlistFile -UseBasicParsing -TimeoutSec 2
                if (Test-Path $playlistFile) {
                    $content = Get-Content $playlistFile -Raw
                    if ($content -match "#EXTM3U") {
                        $fetched = $true
                        break
                    }
                }
            } catch {
                Start-Sleep -Milliseconds 500
            }
        }

        if (-not $fetched) {
            # Try stream.m3u8 fallback URL
            $fallbackURL = $StreamURL.Replace("playlist.m3u8", "stream.m3u8")
            if ($fallbackURL -ne $StreamURL) {
                try {
                    Invoke-WebRequest -Uri $fallbackURL -OutFile $playlistFile -UseBasicParsing -TimeoutSec 2
                    $content = Get-Content $playlistFile -Raw
                    if ($content -match "#EXTM3U") {
                        $fetched = $true
                        $StreamURL = $fallbackURL
                    }
                } catch {}
            }
        }

        if (-not $fetched) {
            throw "Failed to fetch valid HLS manifest from $StreamURL within $PollSeconds seconds."
        }
    }

    # 1. Validate HLS Manifest Structure
    Write-Host "Validating HLS playlist manifest tags..." -ForegroundColor Cyan
    $playlistContent = Get-Content $playlistFile -Raw
    if ($playlistContent -notmatch "#EXTM3U") {
        throw "Manifest is missing #EXTM3U header."
    }
    if ($playlistContent -notmatch "#EXT-X-TARGETDURATION") {
        throw "Manifest is missing #EXT-X-TARGETDURATION tag."
    }

    # Extract segment file names
    $lines = Get-Content $playlistFile
    $segmentNames = @()
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed -and -not $trimmed.StartsWith("#")) {
            $segmentNames += $trimmed
        }
    }

    Write-Host "Found $($segmentNames.Count) segments in playlist."
    if ($segmentNames.Count -lt $MinSegments) {
        throw "Playlist contains $($segmentNames.Count) segments, but minimum of $MinSegments required."
    }

    # 2. Fetch segments and validate TS structure
    $baseURL = $StreamURL.Substring(0, $StreamURL.LastIndexOf("/"))
    $localSegments = @()

    foreach ($seg in $segmentNames) {
        $localSegPath = Join-Path $workDir $seg
        if (-not (Test-Path $localSegPath)) {
            if ($PlaylistPath) {
                $sourceSeg = Join-Path (Split-Path $PlaylistPath -Parent) $seg
                if (Test-Path $sourceSeg) {
                    Copy-Item $sourceSeg $localSegPath
                } else {
                    throw "Segment $seg not found at $sourceSeg."
                }
            } else {
                $segURL = "$baseURL/$seg"
                Write-Host "Fetching segment: $segURL"
                Invoke-WebRequest -Uri $segURL -OutFile $localSegPath -UseBasicParsing
            }
        }

        # Check TS packet framing: must be non-empty multiple of 188 bytes, sync byte 0x47
        $bytes = [System.IO.File]::ReadAllBytes($localSegPath)
        if ($bytes.Length -eq 0) {
            throw "Segment $seg is empty."
        }
        if (($bytes.Length % 188) -ne 0) {
            throw "Segment $seg length ($($bytes.Length)) is not a multiple of 188 bytes."
        }
        if ($bytes[0] -ne 0x47) {
            throw "Segment $seg does not start with MPEG-TS sync byte 0x47 (got 0x$($bytes[0].ToString('X2')))."
        }

        $localSegments += $localSegPath
    }

    # Close the local playlist copy for ffmpeg decoding
    $vodPlaylist = Join-Path $workDir "vod.m3u8"
    $vodLines = @()
    foreach ($line in $lines) {
        if (-not $line.StartsWith("#EXT-X-ENDLIST")) {
            $vodLines += $line
        }
    }
    $vodContent = ($vodLines -join "`n") + "`n"
    [System.IO.File]::WriteAllText($vodPlaylist, $vodContent)

    # 3. Decode segments and playlist with ffmpeg
    Write-Host "Running ffmpeg decode validation..." -ForegroundColor Cyan

    if ($hasLocalFFmpeg) {
        foreach ($segFile in $localSegments) {
            Write-Host "Decoding segment: $(Split-Path $segFile -Leaf)"
            $errFile = Join-Path $workDir "err.txt"
            & ffmpeg -v error -xerror -i $segFile -f null - 2> $errFile
            if ($LASTEXITCODE -ne 0 -or (Test-Path $errFile -and (Get-Item $errFile).Length -gt 0)) {
                $errText = if (Test-Path $errFile) { Get-Content $errFile -Raw } else { "Unknown ffmpeg error" }
                throw "ffmpeg decoder error on $(Split-Path $segFile -Leaf): $errText"
            }
        }

        Write-Host "Decoding complete VOD playlist..."
        $errFile = Join-Path $workDir "err_vod.txt"
        & ffmpeg -v error -xerror -allowed_extensions ALL -i $vodPlaylist -f null - 2> $errFile
        if ($LASTEXITCODE -ne 0 -or (Test-Path $errFile -and (Get-Item $errFile).Length -gt 0)) {
            $errText = if (Test-Path $errFile) { Get-Content $errFile -Raw } else { "Unknown ffmpeg error" }
            throw "ffmpeg decoder error on playlist: $errText"
        }
    } else {
        # Use Podman with alpine:3.20
        Write-Host "Running ffmpeg inside Podman container..." -ForegroundColor Cyan
        $alpine = "docker.io/library/alpine:3.20"
        $containerScript = @"
apk add --no-cache ffmpeg >/dev/null 2>&1
for f in /work/*.ts; do
    ffmpeg -v error -xerror -i "`$f" -f null - 2> /work/err.txt
    if [ `$? -ne 0 ] || [ -s /work/err.txt ]; then
        echo "Decoder error in `$f:"
        cat /work/err.txt
        exit 1
    fi
done
ffmpeg -v error -xerror -allowed_extensions ALL -i /work/vod.m3u8 -f null - 2> /work/err.txt
if [ `$? -ne 0 ] || [ -s /work/err.txt ]; then
    echo "Decoder error in playlist:"
    cat /work/err.txt
    exit 1
fi
echo "ALL_DECODED_OK"
"@
        $scriptPath = Join-Path $workDir "decode.sh"
        [System.IO.File]::WriteAllText($scriptPath, ($containerScript -replace "`r`n", "`n"))

        podman run --rm -v "${workDir}:/work:z" $alpine sh /work/decode.sh
        if ($LASTEXITCODE -ne 0) {
            throw "ffmpeg container decoding failed with exit code $LASTEXITCODE."
        }
    }

    Write-Host "=============================================" -ForegroundColor Green
    Write-Host "  HLS Stream Verification PASSED!           " -ForegroundColor Green
    Write-Host "  - Manifest: Valid (#EXTM3U, target duration)" -ForegroundColor Green
    Write-Host "  - Segments: $($localSegments.Count) verified (188-byte framing, sync 0x47)" -ForegroundColor Green
    Write-Host "  - ffmpeg: Decoded cleanly with 0 errors" -ForegroundColor Green
    Write-Host "=============================================" -ForegroundColor Green
    exit 0
} catch {
    Write-Host "=============================================" -ForegroundColor Red
    Write-Host "  HLS Stream Verification FAILED!           " -ForegroundColor Red
    Write-Host "  Error: $_" -ForegroundColor Red
    Write-Host "=============================================" -ForegroundColor Red
    exit 1
} finally {
    Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue
}
