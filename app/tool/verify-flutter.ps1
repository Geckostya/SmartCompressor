$ErrorActionPreference = 'Stop'

Push-Location -LiteralPath (Join-Path $PSScriptRoot '..')
try {
    flutter pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    dart format --output=none --set-exit-if-changed lib test integration_test
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    flutter analyze --fatal-infos
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    flutter test
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
