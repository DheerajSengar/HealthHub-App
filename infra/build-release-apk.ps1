# Builds healthhub.apk pointed at the hosted backend. Run from anywhere:
#   powershell -ExecutionPolicy Bypass -File infra\build-release-apk.ps1
# Change -Suffix if the Render service names change.
param([string]$Suffix = '7k2q-jgr6')

$defines = @{
  IDENTITY_URL = 'identity'; SCHEDULING_URL = 'scheduling'; BILLING_URL = 'billing'; ASSISTANT_URL = 'assistant'
  LABS_URL = 'diagnostics'; CONTENT_URL = 'content'; PRESCRIPTIONS_URL = 'prescriptions'
}.GetEnumerator() | ForEach-Object { "--dart-define=$($_.Key)=https://healthhub-$($_.Value)-$Suffix.onrender.com" }

Push-Location (Join-Path $PSScriptRoot '..\apps\patient_app')
try { flutter build apk --release @defines } finally { Pop-Location }
