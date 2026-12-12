$ErrorActionPreference = "Stop"
if (!(Test-Path "package.json") -or !(Test-Path ".env.local")) { throw "Run from your existing project root after copying the update." }
npx supabase gen types typescript --linked --schema public | Out-File -FilePath .\src\types\database.types.ts -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw "Type generation failed" }
npx tsc --noEmit
if ($LASTEXITCODE -ne 0) { throw "Type check failed" }
Write-Host "Type check passed. Run npm run dev to test."
