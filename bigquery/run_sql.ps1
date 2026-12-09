# Run BigQuery SQL files (or an inline query) against the Scenario 1 project.
# Usage:
#   .\bigquery\run_sql.ps1 .\bigquery\silver\*.sql          # run files in name order
#   .\bigquery\run_sql.ps1 -Query "SELECT 1"                 # run one inline query
param(
  [Parameter(Position = 0)] [string[]] $Path,
  [string] $Query,
  [string] $Project  = "agentic-sales-515705",
  [string] $Location = "asia-south1"
)
$ErrorActionPreference = "Stop"

# Use the Cloud SDK's .cmd wrappers (PowerShell's script policy blocks the .ps1 ones)
$sdk = Join-Path $env:LOCALAPPDATA "Google\Cloud SDK\google-cloud-sdk\bin"
if (Test-Path $sdk) { $env:PATH = "$sdk;$env:PATH" }
$env:PYTHONWARNINGS = "ignore"
$tmp = Join-Path $env:TEMP "bq_query.sql"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Invoke-Bq([string] $sql, [string] $label) {
  Write-Host "== $label" -ForegroundColor Cyan
  # Hand the SQL to bq through a file without a byte-order mark (BigQuery rejects the BOM
  # that PowerShell 5.1 adds when piping text to a program)
  [System.IO.File]::WriteAllText($tmp, $sql, $utf8NoBom)
  cmd /c "bq.cmd --project_id=$Project --location=$Location query --use_legacy_sql=false --format=pretty --max_rows=200 < `"$tmp`""
  if ($LASTEXITCODE -ne 0) { throw "Query failed: $label" }
}

if ($Query) { Invoke-Bq $Query "inline query" }
foreach ($p in $Path) {
  foreach ($f in (Get-ChildItem $p | Sort-Object Name)) {
    Invoke-Bq (Get-Content $f.FullName -Raw) $f.Name
  }
}
