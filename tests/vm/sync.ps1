# Copies the results to the host share every 20 seconds.
$ErrorActionPreference = 'SilentlyContinue'
while ($true) {
    & robocopy.exe C:\zlagvm\results \\host.lan\Data /E /R:1 /W:1 | Out-Null
    Start-Sleep -Seconds 20
}
