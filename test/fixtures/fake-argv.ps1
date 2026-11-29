# A stand-in CLI that only records how it was started: writes {args, stdin} as JSON to $env:TRUEHIRE_FAKE_ARGV_OUT
# and exits 0 with no output (test\ai.ps1 uses it to pin the exact arguments and prompt each CLI Engine gets).
$stdin = if ($args[0] -in 'auth', 'login') { '' } else { [Console]::In.ReadToEnd() }
if ($env:TRUEHIRE_FAKE_ARGV_OUT) {
    [IO.File]::WriteAllText($env:TRUEHIRE_FAKE_ARGV_OUT, (ConvertTo-Json -InputObject @{ args = @($args); stdin = $stdin } -Compress -Depth 5))
}
exit 0
