$ErrorActionPreference = 'Stop'
if (!(Test-Path 'package.json')) { throw 'Run this inside the project root.' }
if (!(Test-Path '.env.local')) { throw 'Missing existing .env.local.' }
if (!(Select-String -Path '.env.local' -Pattern '^BFF_RECOVERY_SECRET=' -Quiet)) {
  $bytes = New-Object byte[] 32
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
  $secret = [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
  Add-Content -Path '.env.local' -Value "`nBFF_RECOVERY_SECRET=$secret" -Encoding utf8
}
npx next typegen
if ($LASTEXITCODE -ne 0) { throw 'Next type generation failed.' }
npx tsc --noEmit
if ($LASTEXITCODE -ne 0) { throw 'TypeScript failed.' }
npm run build
if ($LASTEXITCODE -ne 0) { throw 'Production build failed.' }
Write-Host 'Build passed. Continue with the acceptance tests; do not launch yet.' -ForegroundColor Green
