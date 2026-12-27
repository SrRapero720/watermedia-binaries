param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('windows-x86_64', 'windows-arm64', 'linux-x86_64', 'linux-arm64', 'macosx-x86_64', 'macosx-arm64')]
    [string] $Platform,
    [switch] $PrepareOnly,
    [switch] $VerifyOnly
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true # A NATIVE COMMAND THAT FAILS STOPS THE SCRIPT
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$properties = @{}
foreach ($line in Get-Content -LiteralPath (Join-Path $root 'gradle.properties')) {
    if ($line -match '^([^#!\s][^=]*)=(.*)$') { $properties[$Matches[1]] = $Matches[2] }
}
$ffmpegVersion, $javacppVersion = $properties.ffmpeg_version.Split('-', 2)
$xmlVersion = $properties.libxml2_version
$sslVersion = $properties.openssl_version
$vulkanVersion = $properties.vulkan_headers_version
$dav1dVersion = $properties.dav1d_version
$variant = $properties.ffmpeg_variant
if ([string]::IsNullOrWhiteSpace($variant) -or [string]::IsNullOrWhiteSpace($properties.ffmpeg_license)) { throw 'The build variant and its license must be declared in gradle.properties' }

# THE RECIPE COMPILES IN $install. THE JAVA BINDINGS ITS JNI GLUE COMES FROM LIVE IN THE CORE, THE FOLDER ABOVE THIS ONE
$recipe = Join-Path $root 'ffmpeg'
$core = [IO.Path]::GetFullPath((Join-Path $root '..'))
$package = 'org/watermedia/natives/ffmpeg'
$bindings = Join-Path $core "src/main/java/$package"
$work = Join-Path $root 'build/nr'
$install = Join-Path $work $Platform
$glue = Join-Path $work "glue-$Platform"
$classes = Join-Path $glue 'classes'
$natives = Join-Path $glue 'natives'
$ffmpegSource = Join-Path $install "ffmpeg-$ffmpegVersion"
$javacpp = Join-Path $root "build/native-tools/javacpp-$javacppVersion.jar"

# THE RECIPE UNPACKS THE ARCHIVES ALREADY IN ITS FOLDER, SO THE PINNED ONES NEED THE VERSIONS IT NAMES
$script = Join-Path $recipe 'cppbuild.sh'
foreach ($pin in @("FFMPEG_VERSION=$ffmpegVersion", "XML2=libxml2-$xmlVersion", "OPENSSL=openssl-$sslVersion", "DAV1D_VERSION=$dav1dVersion")) {
    if (@(Get-Content -LiteralPath $script) -cnotcontains $pin) { throw "gradle.properties and ffmpeg/cppbuild.sh disagree on $pin" }
}
$xmlSeries = ($xmlVersion -split '\.')[0..1] -join '.'
$vulkanArchive = Join-Path $work "Vulkan-Headers-$vulkanVersion.zip"
foreach ($directory in @($work, (Split-Path $javacpp))) { [IO.Directory]::CreateDirectory($directory) | Out-Null }
foreach ($download in @(
    @{ Url = "https://ffmpeg.org/releases/ffmpeg-$ffmpegVersion.tar.bz2"; Path = (Join-Path $work "ffmpeg-$ffmpegVersion.tar.bz2"); Hash = $properties.ffmpeg_sha256 },
    @{ Url = "https://download.gnome.org/sources/libxml2/$xmlSeries/libxml2-$xmlVersion.tar.xz"; Path = (Join-Path $work "libxml2-$xmlVersion.tar.xz"); Hash = $properties.libxml2_sha256 },
    @{ Url = "https://github.com/openssl/openssl/releases/download/openssl-$sslVersion/openssl-$sslVersion.tar.gz"; Path = (Join-Path $work "openssl-$sslVersion.tar.gz"); Hash = $properties.openssl_sha256 },
    @{ Url = "https://downloads.videolan.org/pub/videolan/dav1d/$dav1dVersion/dav1d-$dav1dVersion.tar.xz"; Path = (Join-Path $work "dav1d-$dav1dVersion.tar.xz"); Hash = $properties.dav1d_sha256 },
    @{ Url = "https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v$vulkanVersion.zip"; Path = $vulkanArchive; Hash = $properties.vulkan_headers_sha256 },
    @{ Url = "https://repo1.maven.org/maven2/org/bytedeco/javacpp/$javacppVersion/javacpp-$javacppVersion.jar"; Path = $javacpp; Hash = $properties.javacpp_sha256 }
)) {
    # SERVERS RESET CONNECTIONS NOW AND THEN (ffmpeg.org ABOVE ALL); SPACED RETRIES KEEP ONE HICCUP FROM FAILING A MULTI-HOUR BUILD
    for ($attempt = 1; !(Test-Path -LiteralPath $download.Path); $attempt++) {
        try { Invoke-WebRequest -Uri $download.Url -OutFile $download.Path }
        catch {
            if (Test-Path -LiteralPath $download.Path) { Remove-Item -LiteralPath $download.Path }
            if ($attempt -ge 5) { throw }
            Start-Sleep -Seconds (20 * $attempt)
        }
    }
    if ((Get-FileHash -LiteralPath $download.Path -Algorithm SHA256).Hash -ine $download.Hash) { throw "Source archive SHA-256 mismatch: $($download.Url)" }
}

if (!$VerifyOnly) {
    # MINGW'S ar CANNOT OPEN A FILE PAST MAX_PATH, AND THE DEEPEST OBJECT OF SHADERC SITS 175 CHARACTERS BELOW $install. CI BUILDS FROM A COPY IN \w
    if ($IsWindows -and $install.Length + 1 + 175 -gt 259) { throw "Native source path is too long for MinGW below MAX_PATH: $install" }
    # THE bash OF System32 IS THE ONE OF WSL, AND WINDOWS LOOKS THERE BEFORE THE PATH, SO THE MSYS ONE GOES BY ITS ABSOLUTE PATH
    $shell = @(Get-Command bash -All -CommandType Application | Where-Object { !$IsWindows -or (Test-Path -LiteralPath (Join-Path (Split-Path $_.Source) 'msys-2.0.dll')) })
    if ($shell.Count -eq 0) { throw 'Native Windows builds require the usr/bin folder of MSYS2 on PATH' }
    $shell = $shell[0].Source
    Write-Output "Native build shell: $shell"
    Push-Location $work
    try { & $shell $script.Replace('\', '/') $Platform prepare } finally { Pop-Location }

    # THE BINDINGS OF THE CORE MUST BE WHAT THE JAVACPP PARSER WRITES FROM THESE HEADERS WITH THE PRESETS OF THE CORE.
    # IT TAKES SECONDS, SO IT GOES BEFORE THE HOURS OF COMPILATION
    if (Test-Path -LiteralPath $glue) { Remove-Item -LiteralPath $glue -Recurse -Force }
    $parsed = Join-Path $glue 'parsed'
    foreach ($directory in @($classes, $natives, $parsed)) { [IO.Directory]::CreateDirectory($directory) | Out-Null }
    & javac --release 17 -d $classes -cp $javacpp @(Get-ChildItem -LiteralPath (Join-Path $bindings 'presets') -Filter '*.java').FullName
    & java -jar $javacpp -classpath $classes -d $parsed -nogenerate "-Dplatform.includepath=$ffmpegSource$([IO.Path]::PathSeparator)$recipe" 'org.watermedia.natives.ffmpeg.presets.*' | Out-Null
    $parsed = Join-Path $parsed $package
    $names = @(foreach ($folder in @($parsed, $bindings)) { Get-ChildItem -LiteralPath $folder -Recurse -File | ForEach-Object { [IO.Path]::GetRelativePath($folder, $_.FullName).Replace('\', '/') } }) | Where-Object { !$_.StartsWith('presets/') } | Sort-Object -Unique
    $stale = @(foreach ($name in $names) {
        $file = Join-Path $parsed $name
        if (Test-Path -LiteralPath $file) {
            # ON WINDOWS THE PARSER NAMES ITS TARGETS WITH BACKSLASHES, AND WRITES THE ONE BEFORE A u AS \u005C
            $text = [IO.File]::ReadAllText($file) -replace '(?m)^(// Targeting .*)$', { $_.Groups[1].Value.Replace('\u005Cu', '/u').Replace('\', '/') }
            [IO.File]::WriteAllText($file, $text)
            $current = Join-Path $bindings $name
            if ((Test-Path -LiteralPath $current) -and [IO.File]::ReadAllText($current).Replace("`r`n", "`n") -ceq $text) { continue }
        }
        $name
    })
    if ($stale.Count -gt 0) { throw "The bindings of the core do not match the headers of FFmpeg $ffmpegVersion. Replace $bindings, except its presets, with $parsed ($($stale -join ', '))" }
    Write-Output "Verified $($names.Count) Java bindings against the headers of FFmpeg $ffmpegVersion"
    if ($PrepareOnly) { return }

    foreach ($tool in @('cmake', 'make', 'meson', 'ninja', 'pkg-config', 'git')) {
        if (!(Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Missing native build prerequisite: $tool" }
    }
    $env:MAKEJ = [Math]::Max(1, [Environment]::ProcessorCount - 2)
    # FFMPEG'S CONFIGURE AND THE JNI BUILD OF jniavutil (hwcontext_vulkan.h) SHARE THE PINNED HEADERS:
    # GCC AND CLANG SEARCH CPATH BEFORE THE HOST'S OWN INCLUDE DIRECTORIES, AND FFMPEG LOADS THE LOADER AT RUNTIME
    Expand-Archive -LiteralPath $vulkanArchive -DestinationPath $work -Force
    $vulkanHeaders = Join-Path $work "Vulkan-Headers-$vulkanVersion/include"
    $env:CPATH = if ($env:CPATH) { $vulkanHeaders + [IO.Path]::PathSeparator + $env:CPATH } else { $vulkanHeaders }
    # WHERE JAVACPP FINDS THE LIBRARIES OF THE SYSTEM THAT SHIP TOO
    $jvm = @()
    if ($Platform -eq 'linux-x86_64') {
        $multiarch = (& gcc -print-multiarch).Trim()
        if ($multiarch -cne 'x86_64-linux-gnu') { throw 'Unexpected Linux x64 compiler multiarch target' }
        $libraryDirectories = @(@("/usr/$multiarch/lib", "/usr/lib/$multiarch") | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
        foreach ($dependency in @('libva.so.2', 'libva-drm.so.2', 'libdrm.so.2')) {
            if (!($libraryDirectories | Where-Object { Test-Path -LiteralPath (Join-Path $_ $dependency) })) { throw "Missing Linux x64 native packaging prerequisite: $dependency" }
        }
        $jvm = @("-Djava.library.path=$($libraryDirectories -join ':')")
    } elseif ($Platform.StartsWith('macosx-')) {
        if (!$env:GCC_LIBRARY_PATH -or !(Test-Path -LiteralPath (Join-Path $env:GCC_LIBRARY_PATH 'libatomic.1.dylib'))) { throw 'Prepared GCC libatomic is required on macOS' }
        $jvm = @("-Djava.library.path=$env:GCC_LIBRARY_PATH")
    }
    Push-Location $work
    try { & $shell $script.Replace('\', '/') $Platform build } finally { Pop-Location }

    # THE JNI GLUE OF THE SIX LIBRARIES, COMPILED WITH THE TOOLCHAIN OF THE RECIPE. -copylibs PUTS THE LIBRARIES THE PRESETS NAME NEXT TO IT
    & javac --release 17 -nowarn -encoding UTF-8 -d $classes -cp $javacpp @(Get-ChildItem -LiteralPath $bindings -Filter '*.java' -Recurse).FullName
    $toolchain, $flags = switch -Wildcard ($Platform) {
        'windows-x86_64' { @('-properties', 'windows-x86_64-mingw'), @('-static-libgcc', '-static-libstdc++', '-Wl,-Bstatic', '-lstdc++', '-lgcc', '-lgcc_eh', '-lpthread', '-Wl,-Bdynamic') }
        'windows-arm64' { @('-propertyfile', (Join-Path $recipe 'windows-arm64-mingw.properties')), @('-static-libgcc', '-static-libstdc++') }
        'macosx-*' { @(), @('-Wl,-headerpad_max_install_names') }
        default { @(), @() }
    }
    & java @jvm -jar $javacpp -classpath $classes -d $natives -copylibs @toolchain `
        "-Dplatform.includepath=$(Join-Path $install 'include')$([IO.Path]::PathSeparator)$recipe" "-Dplatform.linkpath=$(Join-Path $install 'lib')" "-Dplatform.preloadpath=$(Join-Path $install 'bin')" `
        @($flags | ForEach-Object { '-Xcompiler'; $_ }) 'org.watermedia.natives.ffmpeg.**'
}

# THE COMPILED SOURCES CARRY THE PATCHES WATERMEDIA RELIES ON: REVERSED AND APPLIED AGAIN IN A COPY, THEY GIVE THE SAME FILES
$patches = @('ffmpeg-tls.patch', 'ffmpeg-headers.patch', 'ffmpeg-http-keepalive.patch', 'ffmpeg-http-resume.patch', 'ffmpeg-mjpeg-hwaccel.patch' | ForEach-Object { Join-Path $recipe $_ })
$paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($patch in $patches) {
    foreach ($line in [IO.File]::ReadLines($patch)) {
        if ($line.StartsWith('+++ b/', [StringComparison]::Ordinal)) { [void]$paths.Add($line.Substring(6)) }
    }
}
$check = Join-Path $work ('patch-check-' + [Guid]::NewGuid().ToString('N'))
$checkDirectory = [IO.Path]::GetRelativePath($root, $check).Replace('\', '/')
try {
    foreach ($path in $paths) {
        $copy = Join-Path $check $path
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy)) | Out-Null
        Copy-Item -LiteralPath (Join-Path $ffmpegSource $path) -Destination $copy
    }
    for ($index = $patches.Count - 1; $index -ge 0; $index--) { & git -c core.autocrlf=false -C $root apply --reverse "--directory=$checkDirectory" $patches[$index] }
    foreach ($patch in $patches) { & git -c core.autocrlf=false -C $root apply "--directory=$checkDirectory" $patch }
    foreach ($path in $paths) {
        if ((Get-FileHash -LiteralPath (Join-Path $check $path) -Algorithm SHA256).Hash -cne (Get-FileHash -LiteralPath (Join-Path $ffmpegSource $path) -Algorithm SHA256).Hash) { throw "The patches do not give back the compiled source: $path" }
    }
    Write-Output "Verified round-trip patch set across $($paths.Count) source files"
} finally {
    if (Test-Path -LiteralPath $check) { Remove-Item -LiteralPath $check -Recurse -Force }
}

# SIX LIBRARIES WITH THEIR GLUE, AND WHAT EACH ONE IMPORTS COMES WITH THEM OR FROM THE OPERATING SYSTEM
$nativeFiles = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($file in Get-ChildItem -LiteralPath $natives -File) {
    if ($file.Name -notmatch '^[a-zA-Z0-9_+.-]+\.(dll|dylib|so(?:\.\d+)*)$') { throw "Unexpected file among the natives: $($file.Name)" }
    $nativeFiles.Add($file.Name, $file.FullName)
}
foreach ($componentName in @('avcodec', 'avfilter', 'avformat', 'avutil', 'swscale', 'swresample')) {
    $shared = @($nativeFiles.Keys | Where-Object { $_ -match "^(lib)?$componentName[.-]" })
    $jni = @($nativeFiles.Keys | Where-Object { $_ -match "^(lib)?jniwm$componentName\." })
    if ($shared.Count -ne 1 -or $jni.Count -ne 1) { throw "The natives need exactly one shared library and JNI bridge for $componentName" }
}
$imports = [Collections.Generic.List[string]]::new()
foreach ($file in $nativeFiles.GetEnumerator()) {
    if ($Platform.StartsWith('windows-')) {
        $dependencies = @(& objdump -p $file.Value | Select-String '^\s*DLL Name:\s*(\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        $system = '^(api-ms-win-.*|ext-ms-win-.*|kernel32|kernelbase|ntdll|msvcrt|ucrtbase|advapi32|user32|gdi32|ole32|oleaut32|shell32|shlwapi|ws2_32|crypt32|bcrypt|bcryptprimitives|secur32|version|winmm|setupapi|d3d11|dxgi|dxva2|mf|mfplat|mfreadwrite|imm32|psapi|dwmapi|comdlg32|comctl32|winspool|wtsapi32|iphlpapi|normaliz|dbghelp|msimg32|avicap32)\.dll$'
    } elseif ($Platform.StartsWith('linux-')) {
        $dependencies = @(& readelf -d $file.Value | Select-String '\(NEEDED\).*\[(.+)\]' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        $system = '^(ld-linux[^/]*\.so(?:\.\d+)*|lib(c|m|mvec|dl|pthread|rt|resolv|util|gcc_s|stdc\+\+)\.so(?:\.\d+)*|libudev\.so\.1|libva\.so\.2|libva-drm\.so\.2|libdrm\.so\.2)$'
    } else {
        $ownName = (& otool -D $file.Value | Select-Object -Skip 1 | Select-Object -First 1).Trim()
        $dependencies = @(& otool -L $file.Value | Select-Object -Skip 1 | ForEach-Object { ($_.Trim() -split '\s+', 2)[0] } | Where-Object { $_ -ne $ownName })
        $system = '^(/usr/lib/|/System/Library/)'
    }
    foreach ($dependency in $dependencies) {
        $name = [IO.Path]::GetFileName($dependency)
        if (!$nativeFiles.ContainsKey($name) -and $dependency -match $system) {
            $imports.Add("$($file.Key) -> $dependency [system]")
            continue
        }
        if (!$nativeFiles.ContainsKey($name)) { throw "Native dependency is not packaged: $($file.Key) -> $dependency" }
        $imports.Add("$($file.Key) -> $name [packaged]")
        if ($Platform.StartsWith('macosx-')) { & install_name_tool -change $dependency "@loader_path/$name" $file.Value }
    }
    if ($Platform.StartsWith('macosx-')) {
        & install_name_tool -id "@loader_path/$($file.Key)" $file.Value
        & codesign --force --sign - $file.Value # THE CHANGED NAMES BREAK THE SIGNATURE, AND ARM64 REFUSES A LIBRARY WHOSE SIGNATURE DOES NOT MATCH
    }
}

# A DASH FIXTURE WRITTEN BY THE ffmpeg PROGRAM OF THE BUILD, WHICH ALSO LINKS THE libavdevice THAT NEVER SHIPS
$suffix = if ($Platform.StartsWith('windows-')) { '.exe' } else { '' }
$smoke = Join-Path $work "smoke-$Platform"
[IO.Directory]::CreateDirectory($smoke) | Out-Null
$env:PATH = (Join-Path $install 'bin') + [IO.Path]::PathSeparator + $env:PATH
$env:LD_LIBRARY_PATH = (Join-Path $install 'lib') + ':' + $env:LD_LIBRARY_PATH
$env:DYLD_LIBRARY_PATH = (Join-Path $install 'lib') + ':' + $env:DYLD_LIBRARY_PATH
Push-Location $smoke
try { & (Join-Path $install "bin/ffmpeg$suffix") -nostdin -v error -f lavfi -i 'color=c=black:s=32x32:r=1' -t 1 -c:v libopenh264 -an -f dash -y 'stream.mpd' } finally { Pop-Location }

# BOTH PROBES RUN IN A CLEAN JVM THAT ONLY SEES THE NATIVES, THE JDK AND THE OPERATING SYSTEM
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = Join-Path $env:JAVA_HOME "bin/java$suffix"
$start.WorkingDirectory = $smoke
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$arguments = @('--enable-native-access=ALL-UNNAMED', "-Dorg.bytedeco.javacpp.platform.preloadpath=$natives", '-Dorg.bytedeco.javacpp.pathsFirst=true', "-Dorg.bytedeco.javacpp.cachedir=$smoke/cache", "-Djava.library.path=$natives", '-cp', ($classes + [IO.Path]::PathSeparator + $javacpp))
$start.Environment['PATH'] = if ($Platform.StartsWith('windows-')) { "$env:JAVA_HOME/bin;$env:SystemRoot/System32;$env:SystemRoot" } else { "$env:JAVA_HOME/bin:/usr/bin:/bin" }
$start.Environment['LD_LIBRARY_PATH'] = $natives
$start.Environment['DYLD_LIBRARY_PATH'] = $natives
$start.Environment['DYLD_FALLBACK_LIBRARY_PATH'] = $natives
foreach ($name in @('JAVA_TOOL_OPTIONS', '_JAVA_OPTIONS', 'JDK_JAVA_OPTIONS', 'CLASSPATH')) { [void]$start.Environment.Remove($name) }
foreach ($name in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy')) { [void]$start.Environment.Remove($name) }
$start.Environment['NO_PROXY'] = '*'
$start.Environment['no_proxy'] = '*'
foreach ($probe in @(
    @{ File = 'VerifyFFmpeg.java'; Arguments = @($ffmpegVersion, $xmlVersion, $sslVersion, $natives, (Join-Path $smoke 'stream.mpd'), $variant) },
    @{ File = 'VerifyTLS.java'; Arguments = @((Join-Path $smoke 'stream.mpd')) }
)) {
    $start.ArgumentList.Clear()
    foreach ($argument in $arguments + (Join-Path $PSScriptRoot $probe.File) + $probe.Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(180000)) {
            $process.Kill($true)
            throw "Native verification deadline exceeded: $($probe.File)"
        }
        Write-Output $stdout.GetAwaiter().GetResult()
        Write-Output $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw "Native verification failed in the clean environment: $($probe.File)" }
    } finally {
        $process.Dispose()
    }
}

# ONE DIGEST PER FOLDER OF TEXT FILES, THE SAME WITH THE LINE ENDINGS OF ANY CHECKOUT
function Get-FolderHash([string] $folder) {
    [string[]] $files = Get-ChildItem -LiteralPath $folder -Recurse -File | ForEach-Object {
        $text = [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($_.FullName).Replace("`r`n", "`n"))
        [IO.Path]::GetRelativePath($folder, $_.FullName).Replace('\', '/') + ' ' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($text))
    }
    [Array]::Sort($files, [StringComparer]::Ordinal)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($files -join "`n"))).ToLowerInvariant()
}

# THE CANDIDATE RepackFFmpeg.java TAKES: THE NATIVES AND THE RECORD OF THEIR SOURCES, THEIR CHECKS AND THEIR SHA-256
$output = Join-Path $root "build/rebuilt/$Platform"
if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output -Recurse -Force }
[IO.Directory]::CreateDirectory((Join-Path $output 'natives')) | Out-Null
foreach ($file in $nativeFiles.Values) { Copy-Item -LiteralPath $file -Destination (Join-Path $output 'natives') }
$lines = @(
    "version=$($properties.ffmpeg_version)",
    "platform=$Platform",
    "variant=$variant",
    "license=$($properties.ffmpeg_license)",
    "ffmpeg.sha256=$($properties.ffmpeg_sha256)",
    "libxml2.version=$xmlVersion",
    "libxml2.sha256=$($properties.libxml2_sha256)",
    "openssl.version=$sslVersion",
    "openssl.sha256=$($properties.openssl_sha256)",
    "vulkan.headers.version=$vulkanVersion",
    "vulkan.headers.sha256=$($properties.vulkan_headers_sha256)",
    "dav1d.version=$dav1dVersion",
    "dav1d.sha256=$($properties.dav1d_sha256)",
    "recipe.sha256=$(Get-FolderHash $recipe)",
    "bindings.sha256=$(Get-FolderHash $bindings)",
    'verification=JNI-wrappers,vulkan-bindings,vulkan-filters,libkvazaar,libdav1d,trimmed-codecs,single-libcrypto,DASH,recursive-entities,libxml2-version,openssl-version,imports-closure,clean-environment,TLS,HTTP-headers,LGPL,no-x264,no-x265'
) + @($nativeFiles.GetEnumerator() | Sort-Object Key | ForEach-Object { "native.$($_.Key).sha256=$((Get-FileHash -LiteralPath $_.Value -Algorithm SHA256).Hash.ToLowerInvariant())" })
[IO.File]::WriteAllLines((Join-Path $output 'build.properties'), $lines, [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllLines((Join-Path $output 'dependencies.txt'), $imports, [Text.UTF8Encoding]::new($false))
Write-Output "Candidate natives: $output"
Write-Output 'Native load, license, DASH and TLS checks passed; review the results of every platform before publishing.'
