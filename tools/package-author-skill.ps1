[CmdletBinding()]
param(
    [switch] $Check,
    [string] $Python = 'python'
)

$ErrorActionPreference = 'Stop'
$arguments = @('-B', (Join-Path $PSScriptRoot 'package_author_skill.py'))
if ($Check) { $arguments += '--check' }
& $Python @arguments
exit $LASTEXITCODE
