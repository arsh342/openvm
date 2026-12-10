# display-fix.ps1 - install the fixed (PR #1717) viogpudo display driver.
#
# Runs once from SetupComplete.cmd (SYSTEM, before first logon) when the media
# was built with OPENVM_VIOGPU_FIXED=1. The stock driver scrambles at every
# size but the boot size on Apple's Virtualization.framework (virtio-win
# issue #1720); this test-signed build moves the scanout before releasing the
# old framebuffer. It needs Test Mode, like the optional sound driver: the
# certificate is trusted, testsigning is turned on, and the stock binary is
# replaced — the fixed driver takes over at the next boot. Nothing here
# restarts the display device live (that crashes Windows; see gui-notes.md).
$ErrorActionPreference = 'Continue'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
Write-Output "display-fix: installing fixed viogpudo from $dir"
certutil -addstore -f Root "$dir\VirtIOTestCert.cer"
certutil -addstore -f TrustedPublisher "$dir\VirtIOTestCert.cer"
bcdedit /set testsigning on
$target = "$env:SystemRoot\System32\drivers\viogpudo.sys"
Copy-Item "$dir\viogpudo.sys" $target -Force
Write-Output "display-fix: viogpudo.sys replaced; restart Windows once to load it"
