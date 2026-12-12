$ErrorActionPreference = "Stop"
npx supabase gen types typescript --linked --schema public | Out-File -FilePath .\src\types\database.types.ts -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw "Type generation failed" }
npx next typegen
if ($LASTEXITCODE -ne 0) { throw "Next type generation failed" }
npx tsc --noEmit
if ($LASTEXITCODE -ne 0) { throw "TypeScript checks failed" }
Write-Host "Checks passed. Run npm run dev and follow FINAL-README.md" -ForegroundColor Green
