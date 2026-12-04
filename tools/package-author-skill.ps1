[CmdletBinding()]
param([switch] $Check)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$skill = Join-Path $project 'skills/author-oxibook'
$release = Join-Path $project 'releases/author-oxibook.skill'
$excludedSegments = @('build', 'coverage', '__pycache__')
$files = [string[]] @(
    Get-ChildItem -LiteralPath $skill -File -Recurse | ForEach-Object {
        $relative = [IO.Path]::GetRelativePath($skill, $_.FullName).Replace('\', '/')
        if (($relative.Split('/') | Where-Object { $_.StartsWith('.') -or $_ -in $excludedSegments }).Count -eq 0) {
            $relative
        }
    }
)
if ($files -notcontains 'SKILL.md') { throw 'SKILL.md is missing' }
[Array]::Sort($files, [StringComparer]::Ordinal)

$buffer = [IO.MemoryStream]::new()
try {
    $zip = [IO.Compression.ZipArchive]::new($buffer, [IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        foreach ($relative in $files) {
            $entry = $zip.CreateEntry("author-oxibook/$relative", [IO.Compression.CompressionLevel]::NoCompression)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
            $entry.ExternalAttributes = 0
            $source = [IO.File]::OpenRead((Join-Path $skill $relative))
            try {
                $output = $entry.Open()
                try { $source.CopyTo($output) } finally { $output.Dispose() }
            } finally {
                $source.Dispose()
            }
        }
    } finally {
        $zip.Dispose()
    }
    $bytes = $buffer.ToArray()
} finally {
    $buffer.Dispose()
}

$hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
if ($Check) {
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $release).Hash.ToLowerInvariant() -ne $hash) {
        throw 'author-oxibook.skill differs from the current skill source'
    }
} else {
    [void] [IO.Directory]::CreateDirectory((Split-Path -Parent $release))
    [IO.File]::WriteAllBytes($release, $bytes)
}
Write-Output "$hash  author-oxibook.skill"
