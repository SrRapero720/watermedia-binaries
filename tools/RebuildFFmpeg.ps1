param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('windows-x86_64', 'linux-x86_64', 'linux-arm64', 'macosx-x86_64', 'macosx-arm64')]
    [string] $Platform,
    [switch] $PrepareOnly,
    [switch] $VerifyOnly
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$properties = @{}
foreach ($line in Get-Content -LiteralPath (Join-Path $root 'gradle.properties')) {
    if ($line -match '^([^#!\s][^=]*)=(.*)$') { $properties[$Matches[1]] = $Matches[2] }
}
$revision = $properties.ffmpeg_source_ref
$sourceCommit = $properties.ffmpeg_source_commit
$xmlVersion = $properties.libxml2_version
$sslVersion = $properties.openssl_version
$vulkanVersion = $properties.vulkan_headers_version
$dav1dVersion = $properties.dav1d_version
$variant = $properties.ffmpeg_variant
$extension = if ($variant -ceq 'gpl') { '-gpl' } else { '' }
$buildPlatform = "$Platform$extension"
$headersPatch = Join-Path $PSScriptRoot 'ffmpeg-headers.patch'
if ($properties.ffmpeg_headers_patch_sha256 -notmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath $headersPatch -Algorithm SHA256).Hash -ine $properties.ffmpeg_headers_patch_sha256) { throw 'Native HTTP headers patch SHA-256 mismatch' }
$keepalivePatch = Join-Path $PSScriptRoot 'ffmpeg-http-keepalive.patch'
if ($properties.ffmpeg_keepalive_patch_sha256 -notmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath $keepalivePatch -Algorithm SHA256).Hash -ine $properties.ffmpeg_keepalive_patch_sha256) { throw 'Native HTTP keep-alive patch SHA-256 mismatch' }
$repository = $properties.ffmpeg_source_repository
if ($repository -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -or $revision -notmatch '^[a-f0-9]{40}$' -or $sourceCommit -notmatch '^[a-f0-9]{40}$' -or $xmlVersion -notmatch '^\d+\.\d+\.\d+$' -or $sslVersion -notmatch '^\d+\.\d+\.\d+$' -or $vulkanVersion -notmatch '^\d+\.\d+\.\d+$' -or $dav1dVersion -notmatch '^\d+\.\d+\.\d+$' -or $variant -cnotin @('lgpl', 'gpl') -or [string]::IsNullOrWhiteSpace($properties.ffmpeg_license)) {
    throw 'Native source repository and revisions, build variant and license metadata must be declared in gradle.properties'
}
$work = Join-Path $root 'build/nr'
[IO.Directory]::CreateDirectory($work) | Out-Null
$sourceArchive = Join-Path $work "javacpp-presets-$revision.zip"
$sourceUrl = "https://github.com/$repository/archive/$revision.zip"
$xmlArchive = Join-Path $work "libxml2-$xmlVersion.tar.xz"
$xmlSeries = ($xmlVersion -split '\.')[0..1] -join '.'
$xmlUrl = "https://download.gnome.org/sources/libxml2/$xmlSeries/libxml2-$xmlVersion.tar.xz"
$sslArchive = Join-Path $work "openssl-$sslVersion.tar.gz"
$sslUrl = "https://github.com/openssl/openssl/releases/download/openssl-$sslVersion/openssl-$sslVersion.tar.gz"
$vulkanArchive = Join-Path $work "Vulkan-Headers-$vulkanVersion.zip"
$vulkanUrl = "https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/v$vulkanVersion.zip"
$ffmpegVersion = $properties.ffmpeg_version.Split('-')[0]
$ffmpegArchive = Join-Path $work "ffmpeg-$ffmpegVersion.tar.bz2"
$dav1dArchive = Join-Path $work "dav1d-$dav1dVersion.tar.xz"
foreach ($download in @(
    @{ Url = $sourceUrl; Path = $sourceArchive; Hash = $properties.ffmpeg_source_sha256 },
    @{ Url = $xmlUrl; Path = $xmlArchive; Hash = $properties.libxml2_sha256 },
    @{ Url = $sslUrl; Path = $sslArchive; Hash = $properties.openssl_sha256 },
    @{ Url = $vulkanUrl; Path = $vulkanArchive; Hash = $properties.vulkan_headers_sha256 },
    @{ Url = "https://ffmpeg.org/releases/ffmpeg-$ffmpegVersion.tar.bz2"; Path = $ffmpegArchive; Hash = $properties.ffmpeg_sha256 },
    @{ Url = "https://downloads.videolan.org/pub/videolan/dav1d/$dav1dVersion/dav1d-$dav1dVersion.tar.xz"; Path = $dav1dArchive; Hash = $properties.dav1d_sha256 }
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
    if ((Get-FileHash -LiteralPath $download.Path -Algorithm SHA256).Hash -ine $download.Hash) {
        throw "Source archive SHA-256 mismatch: $($download.Url)"
    }
}
# SHORT SOURCE PATHS KEEP LEGACY C/C++ TOOLS BELOW WINDOWS MAX_PATH: MINGW'S ar READS SHADERC OBJECTS 206 CHARACTERS BELOW THE SOURCE,
# SO THE PREFIX MUST STAY WITHIN 53 CHARACTERS. CI BUILDS FROM A COPY IN D:\w (D:\w\build\nr\1234567\ IS 22, THE WORKSPACE PATH IS 62)
$source = Join-Path $work $revision.Substring(0, 7)
if ($Platform.StartsWith('windows-') -and !$VerifyOnly -and [IO.Path]::GetFullPath($source).Length + 1 + 206 -gt 259) { throw "Native source path is too long for MinGW below MAX_PATH: $source" }
$sourceMarker = Join-Path $source '.source-sha256'
if (!(Test-Path -LiteralPath $source)) {
    $unpack = Join-Path $work ([Guid]::NewGuid().ToString('N'))
    Expand-Archive -LiteralPath $sourceArchive -DestinationPath $unpack
    $extracted = [IO.Path]::GetFullPath((Join-Path $unpack "javacpp-presets-$revision"))
    $destination = [IO.Path]::GetFullPath($source)
    $workPrefix = [IO.Path]::GetFullPath($work) + [IO.Path]::DirectorySeparatorChar
    if (!$extracted.StartsWith($workPrefix, [StringComparison]::OrdinalIgnoreCase) -or !$destination.StartsWith($workPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Native source extraction escaped its build directory' }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
    Move-Item -LiteralPath $extracted -Destination $destination
    Remove-Item -LiteralPath $unpack
    [IO.File]::WriteAllText($sourceMarker, $properties.ffmpeg_source_sha256, [Text.UTF8Encoding]::new($false))
}
if (!(Test-Path -LiteralPath $sourceMarker) -or (Get-Content -LiteralPath $sourceMarker -Raw) -cne $properties.ffmpeg_source_sha256) { throw 'Native source directory does not match the pinned source archive' }
# THE RECIPE APPLIES ITS OWN TLS PATCH (tls_verify AND ca_file THROUGH HTTP, HLS AND DASH); THE PINNED ARCHIVE COVERS ITS BYTES
$tlsPatch = Join-Path $source 'ffmpeg/ffmpeg-tls.patch'
# AND ITS JPEG ONE, WHICH OFFERS THE NVDEC AND VA-API HWACCELS ONLY TO SEQUENTIAL FRAMES
$mjpegPatch = Join-Path $source 'ffmpeg/ffmpeg-mjpeg-hwaccel.patch'

# PATCH THE VERIFIED PRISTINE RECIPE ON EVERY RUN, PRESERVING ITS OTHER CODECS AND PLATFORM FLAGS.
$zip = [IO.Compression.ZipFile]::OpenRead($sourceArchive)
try {
    $entry = $zip.GetEntry("javacpp-presets-$revision/ffmpeg/cppbuild.sh")
    if ($null -eq $entry) { throw 'Verified source archive lacks the FFmpeg recipe' }
    $reader = [IO.StreamReader]::new($entry.Open())
    try { $recipe = $reader.ReadToEnd() } finally { $reader.Dispose() }
    $reader = [IO.StreamReader]::new($zip.GetEntry("javacpp-presets-$revision/ffmpeg/pom.xml").Open())
    try { $pom = $reader.ReadToEnd() } finally { $reader.Dispose() }
    $reader = [IO.StreamReader]::new($zip.GetEntry("javacpp-presets-$revision/pom.xml").Open())
    try { $parentPom = $reader.ReadToEnd() } finally { $reader.Dispose() }
} finally { $zip.Dispose() }
$disable = if ($variant -ceq 'gpl') { 'DISABLE="--disable-nonfree --disable-iconv' } else { 'DISABLE="--disable-gpl --disable-nonfree --disable-iconv' }
$changes = @(
    @('DISABLE="--disable-iconv', $disable),
    @('XML2=libxml2-2.9.12', "XML2=libxml2-$xmlVersion"),
    @('OPENSSL=openssl-3.5.7', "OPENSSL=openssl-$sslVersion"),
    @('download http://xmlsoft.org/sources/$XML2.tar.gz $XML2.tar.gz', "download https://download.gnome.org/sources/libxml2/$xmlSeries/`$XML2.tar.xz `$XML2.tar.xz"),
    @('tar --totals -xzf ../$XML2.tar.gz', 'tar --totals -xJf ../$XML2.tar.xz'),
    @('--without-iconv --without-python --without-lzma --with-pic', '--without-iconv --with-pic'),
    @('--pkg-config-path=/usr/bin/pkg-config', '--pkg-config-path=$INSTALL_PATH/lib/pkgconfig'),
    @('echo "[binaries]" >>', 'echo "[binaries]" >'),
    @('--disable-xlib"', '--disable-xlib --disable-vdpau"'),
    @('-lWs2_32 -lcrypt32 -lpthread', '-lWs2_32 -lcrypt32 -lbcrypt -lpthread'),
    @('patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-tls-winstore.patch', ('patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-tls-winstore.patch' + "`n" + 'patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-headers.patch' + "`n" + 'patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-http-keepalive.patch'))
)
foreach ($change in $changes) {
    if ($change.Count -ne 2) { throw 'Each native recipe replacement must contain exactly two strings' }
    if (!$recipe.Contains($change[0])) { throw "Expected upstream recipe fragment is missing: $($change[0])" }
    $recipe = $recipe.Replace($change[0], $change[1])
}
$mfxConfig = '-DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release .'
if ([regex]::Matches($recipe, [regex]::Escape($mfxConfig)).Count -ne 2) { throw 'Expected two Windows mfx_dispatch CMake configurations' }
$recipe = $recipe.Replace($mfxConfig, '-DCMAKE_POLICY_VERSION_MINIMUM=3.5 ' + $mfxConfig)
# OPENCL STAYS DISABLED: LINKING IT WOULD MAKE libavutil REQUIRE AN OPENCL LOADER THAT NOT EVERY HOST HAS,
# SO THE RECIPE KEEPS ITS DEFAULT EXTRA_CONFIG WITHOUT THE DESKTOP OVERRIDE AND ITS D3D11 SHARING CHECK
foreach ($pattern in @(
    '(?ms)^case \$PLATFORM in\r?\n    linux-arm64 \| linux-x86_64 \| macosx-arm64 \| macosx-x86_64 \| windows-x86_64\)\r?\n        OPENCL_PATH=.*?^esac\r?\n',
    '(?m)^[ \t]*if ! grep -q "\^#define HAVE_OPENCL_D3D11 1" config\.h; then\r?\n(?:.*\r?\n){3}[ \t]*fi\r?\n'
)) {
    if ([regex]::Matches($recipe, $pattern).Count -ne 1) { throw "Expected upstream OpenCL recipe block is missing or duplicated: $pattern" }
    $recipe = [regex]::Replace($recipe, $pattern, '')
}
if ($recipe -match 'enable-opencl|OPENCL_PATH|-lOpenCL|HAVE_OPENCL' -or !$recipe.Contains('EXTRA_CONFIG="--disable-opencl"')) { throw 'Native recipe must keep OpenCL disabled' }
$gplBlock = @'
if [[ "$EXTENSION" == *gpl ]]; then
    # Enable GPLv3 modules
    ENABLE="$ENABLE --enable-gpl --enable-version3 --enable-libx264 --enable-libx265"
fi
'@
$gplBlock = $gplBlock.Replace("`r`n", "`n")
if (!$recipe.Contains($gplBlock)) { throw 'Expected upstream GPL configuration is missing' }
if ($variant -ceq 'lgpl') {
    $recipe = $recipe.Replace($gplBlock, '')
    foreach ($line in @(
    'X264=x264-stable',
    'X265=3.4',
    'download https://github.com/mirror/x264/archive/refs/heads/stable.tar.gz $X264.tar.gz',
    'download https://github.com/videolan/x265/archive/$X265.tar.gz x265-$X265.tar.gz',
    'tar --totals -xzf ../$X264.tar.gz',
    'tar --totals -xzf ../x265-$X265.tar.gz',
    "sedinplace 's/bool bEnableavx512/bool bEnableavx512 = false/g' x265-*/source/common/param.h",
    "sedinplace 's/detect512()/false/g' x265-*/source/common/quant.cpp"
    )) {
        if ([regex]::Matches($recipe, [regex]::Escape($line)).Count -ne 1) { throw "Expected upstream GPL dependency line is missing or duplicated: $line" }
        $recipe = $recipe.Replace($line, '')
    }
    $codecPattern = '(?ms)^([ \t]*)cd \.\./\$X264\r?\n.*?^\1cd \.\./libvpx-\$VPX_VERSION(?=\r?$)'
    $codecBlocks = [regex]::Matches($recipe, $codecPattern)
    if ($codecBlocks.Count -ne 13) { throw "Expected 13 upstream x264/x265 build blocks, found $($codecBlocks.Count)" }
    $recipe = [regex]::Replace($recipe, $codecPattern, { param($match) $match.Groups[1].Value + 'cd ../libvpx-$VPX_VERSION' })
    if ($recipe -match '(?i)x264|x265|--enable-gpl' -or !$recipe.Contains('--enable-version3') -or !$recipe.Contains('--disable-gpl') -or !$recipe.Contains('--disable-nonfree')) {
        throw 'LGPL recipe still contains a GPL codec dependency or lost its LGPLv3 configuration'
    }
} elseif (!$recipe.Contains('--enable-gpl --enable-version3 --enable-libx264 --enable-libx265') -or !$recipe.Contains('--disable-nonfree')) {
    throw 'GPL recipe lost its codec configuration or nonfree exclusion'
}
if (!$recipe.Contains("FFMPEG_VERSION=$ffmpegVersion")) { throw 'Source FFmpeg version disagrees with the Java wrappers' }
if (!$recipe.Contains("DAV1D_VERSION=$dav1dVersion")) { throw 'Source dav1d version disagrees with the pinned archive' }
if ([regex]::Matches($recipe, [regex]::Escape('patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-tls.patch')).Count -ne 1) { throw 'The native recipe must apply the TLS patch exactly once' }
if ([regex]::Matches($recipe, [regex]::Escape('patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-headers.patch')).Count -ne 1) { throw 'The native recipe must apply the HTTP headers patch exactly once' }
if ([regex]::Matches($recipe, [regex]::Escape('patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-http-keepalive.patch')).Count -ne 1) { throw 'The native recipe must apply the HTTP keep-alive patch exactly once' }
if ([regex]::Matches($recipe, [regex]::Escape('patch -Np1 -d ffmpeg-$FFMPEG_VERSION < ../../ffmpeg-mjpeg-hwaccel.patch')).Count -ne 1) { throw 'The native recipe must apply the JPEG hwaccel patch exactly once' }
Copy-Item -LiteralPath $headersPatch -Destination (Join-Path $source 'ffmpeg/ffmpeg-headers.patch') -Force
Copy-Item -LiteralPath $keepalivePatch -Destination (Join-Path $source 'ffmpeg/ffmpeg-http-keepalive.patch') -Force
[IO.File]::WriteAllText((Join-Path $source 'ffmpeg/cppbuild.sh'), $recipe, [Text.UTF8Encoding]::new($false))
$upstreamVersion = '<version>' + $ffmpegVersion + '-${project.parent.version}</version>'
if (!$pom.Contains($upstreamVersion)) { throw 'Unexpected FFmpeg Maven version expression' }
$pom = $pom.Replace($upstreamVersion, "<version>$($properties.ffmpeg_version)</version>")
# JAVACPP MASTER (1.5.15-SNAPSHOT) ONLY BUMPS THE VERSION OF ITS 1.5.14 RELEASE: THE PRESETS PARENT TAKES THE RELEASE ffmpeg_version NAMES,
# SO MAVEN RESOLVES JAVACPP FROM MAVEN CENTRAL INSTEAD OF A SNAPSHOT REPOSITORY
$javaVersion = $properties.ffmpeg_version.Substring($properties.ffmpeg_version.IndexOf('-') + 1)
$presetsVersion = '(?<=<artifactId>javacpp-presets</artifactId>\s*<version>)[^<]+(?=</version>)'
if ([regex]::Matches($pom, $presetsVersion).Count -ne 1 -or [regex]::Matches($parentPom, $presetsVersion).Count -ne 1) { throw 'Unexpected JavaCPP presets parent version' }
$pom = [regex]::Replace($pom, $presetsVersion, $javaVersion)
$parentPom = [regex]::Replace($parentPom, $presetsVersion, $javaVersion)
[IO.File]::WriteAllText((Join-Path $source 'pom.xml'), $parentPom, [Text.UTF8Encoding]::new($false))
# WITHOUT OPENCL THE PRESET NEEDS NEITHER THE OPENCL ARTIFACTS NOR THE PLUGIN PATHS THAT POINT AT THEM
foreach ($pattern in @(
    '(?s)\s*<dependency>\s*<groupId>org\.bytedeco</groupId>\s*<artifactId>opencl</artifactId>.*?</dependency>',
    '(?s)(?<=<artifactId>javacpp</artifactId>)\s*<dependencies>\s*<dependency>\s*<groupId>org\.bytedeco</groupId>\s*<artifactId>opencl-platform</artifactId>.*?</configuration>'
)) {
    if ([regex]::Matches($pom, $pattern).Count -ne 1) { throw "Expected upstream OpenCL Maven block is missing or duplicated: $pattern" }
    $pom = [regex]::Replace($pom, $pattern, '')
}
if ($pom.Contains('opencl')) { throw 'Generated Maven project still depends on OpenCL' }
$gplProfile = @'
    <profile>
      <id>ffmpeg-gpl</id>
      <activation>
        <property>
          <name>javacpp.platform.extension</name>
          <value>-gpl</value>
        </property>
      </activation>
      <properties>
        <javacpp.platform.extension>-gpl</javacpp.platform.extension>
      </properties>
    </profile>
'@
$gplProfile = $gplProfile.Replace("`r`n", "`n")
if (!$pom.Contains($gplProfile)) { throw 'Expected upstream GPL Maven profile is missing' }
if ($variant -ceq 'lgpl') {
    $pom = $pom.Replace($gplProfile, '')
    if ($pom.Contains('ffmpeg-gpl') -or $pom.Contains('<javacpp.platform.extension>-gpl</javacpp.platform.extension>')) {
        throw 'Generated LGPL Maven project still exposes its GPL profile'
    }
}
$macProfile = @'
    <profile>
      <id>macos-native</id>
      <activation><os><family>mac</family></os></activation>
      <build>
        <plugins>
          <plugin>
            <groupId>org.bytedeco</groupId>
            <artifactId>javacpp</artifactId>
            <configuration>
              <compilerOptions combine.children="append">
                <compilerOption>-Wl,-headerpad_max_install_names</compilerOption>
              </compilerOptions>
            </configuration>
          </plugin>
        </plugins>
      </build>
    </profile>
'@
if (!$pom.Contains('  <profiles>')) { throw 'Unexpected FFmpeg Maven profile structure' }
$pom = $pom.Replace('  <profiles>', "  <profiles>`n$macProfile")
[IO.File]::WriteAllText((Join-Path $source 'ffmpeg/pom.xml'), $pom, [Text.UTF8Encoding]::new($false))
$cache = Join-Path $source 'downloads'
[IO.Directory]::CreateDirectory($cache) | Out-Null
Copy-Item -LiteralPath $xmlArchive -Destination (Join-Path $cache "libxml2-$xmlVersion.tar.xz") -Force
Copy-Item -LiteralPath $sslArchive -Destination (Join-Path $cache "openssl-$sslVersion.tar.gz") -Force
# THE RECIPE'S OWN curl HAS NO RETRY; A CACHED TARBALL SKIPS IT
Copy-Item -LiteralPath $ffmpegArchive -Destination (Join-Path $cache "ffmpeg-$ffmpegVersion.tar.bz2") -Force
Copy-Item -LiteralPath $dav1dArchive -Destination (Join-Path $cache "dav1d-$dav1dVersion.tar.xz") -Force
Write-Output "Prepared $Platform sources: $source"
Write-Output "Verified libxml2 $xmlVersion SHA-256: $($properties.libxml2_sha256)"
Write-Output "Verified OpenSSL $sslVersion SHA-256: $($properties.openssl_sha256)"
Write-Output "Verified FFmpeg $ffmpegVersion SHA-256: $($properties.ffmpeg_sha256)"
Write-Output "Verified Vulkan headers $vulkanVersion SHA-256: $($properties.vulkan_headers_sha256)"
Write-Output "Verified dav1d $dav1dVersion SHA-256: $($properties.dav1d_sha256)"
Write-Output "Verified $variant recipe and JavaCPP $javaVersion Maven profile"
Write-Output "Verified HTTP headers patch SHA-256: $($properties.ffmpeg_headers_patch_sha256)"
Write-Output "Verified HTTP keep-alive patch SHA-256: $($properties.ffmpeg_keepalive_patch_sha256)"
if ($PrepareOnly) { return }

if (!$VerifyOnly) {
    $nativeBuild = [IO.Path]::GetFullPath((Join-Path $source "ffmpeg/cppbuild/$buildPlatform"))
    $ffmpegSource = [IO.Path]::GetFullPath((Join-Path $nativeBuild "ffmpeg-$ffmpegVersion"))
    $nativePrefix = $nativeBuild + [IO.Path]::DirectorySeparatorChar
    if (!$ffmpegSource.StartsWith($nativePrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'FFmpeg source cleanup escaped its build directory' }
    # TAR OVERLAYS DO NOT REMOVE FILES ADDED BY PATCHES; RESET ONLY THE GENERATED FFMPEG SOURCE TREE.
    if (Test-Path -LiteralPath $ffmpegSource) { Remove-Item -LiteralPath $ffmpegSource -Recurse -Force }
    foreach ($tool in @('bash', 'mvn', 'cmake', 'make', 'meson', 'ninja', 'pkg-config', 'git')) {
        if (!(Get-Command $tool -ErrorAction SilentlyContinue)) { throw "Missing native build prerequisite: $tool" }
    }
    # WINDOWS CREATEPROCESS SEARCHES SYSTEM32 BEFORE PATH; USE THE CONFIGURED SHELL'S ABSOLUTE PATH.
    $shells = @(Get-Command bash -All -CommandType Application -ErrorAction Stop)
    if ($Platform.StartsWith('windows-')) {
        $shells = @($shells | Where-Object {
            $directory = [IO.Path]::GetDirectoryName($_.Source)
            (Test-Path -LiteralPath (Join-Path $directory 'msys-2.0.dll')) -and (Test-Path -LiteralPath (Join-Path $directory 'pacman.exe'))
        })
    }
    if ($shells.Count -eq 0) { throw 'Native Windows builds require the MSYS2 usr/bin directory, including bash, pacman and its runtime, on PATH' }
    $nativeBash = $shells[0].Source
    Write-Output "Native build shell: $nativeBash"
    if (!$parentPom.Contains('<program>bash</program>')) { throw 'Unexpected JavaCPP shell configuration' }
    $parentPom = $parentPom.Replace('<program>bash</program>', '<program>' + [Security.SecurityElement]::Escape($nativeBash.Replace('\', '/')) + '</program>')
    [IO.File]::WriteAllText((Join-Path $source 'pom.xml'), $parentPom, [Text.UTF8Encoding]::new($false))
    $env:MAKEJ = [Math]::Max(1, [Environment]::ProcessorCount - 2)
    $env:MAVEN_OPTS = '-Xss2m -Xmx4g'
    # FFMPEG'S CONFIGURE AND THE JNI BUILD OF jniavutil (hwcontext_vulkan.h) SHARE THE PINNED HEADERS:
    # GCC AND CLANG SEARCH CPATH BEFORE THE HOST'S OWN INCLUDE DIRECTORIES, AND FFMPEG LOADS THE LOADER AT RUNTIME
    Expand-Archive -LiteralPath $vulkanArchive -DestinationPath $work -Force
    $vulkanHeaders = [IO.Path]::GetFullPath((Join-Path $work "Vulkan-Headers-$vulkanVersion/include"))
    $env:CPATH = if ($env:CPATH) { $vulkanHeaders + [IO.Path]::PathSeparator + $env:CPATH } else { $vulkanHeaders }
    $nativeOptions = @()
    if ($Platform -eq 'linux-x86_64') {
        $multiarch = (& gcc -print-multiarch).Trim()
        if ($LASTEXITCODE -ne 0 -or $multiarch -cne 'x86_64-linux-gnu') { throw 'Unexpected Linux x64 compiler multiarch target' }
        $libraryDirectories = @(@("/usr/$multiarch/lib", "/usr/lib/$multiarch") | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
        foreach ($dependency in @('libva.so.2', 'libva-drm.so.2', 'libdrm.so.2')) {
            if (!($libraryDirectories | Where-Object { Test-Path -LiteralPath (Join-Path $_ $dependency) })) { throw "Missing Linux x64 native packaging prerequisite: $dependency" }
        }
        $nativeOptions += "-Djava.library.path=$($libraryDirectories -join [IO.Path]::PathSeparator)"
    } elseif ($Platform.StartsWith('macosx-')) {
        if (!$env:GCC_LIBRARY_PATH -or !(Test-Path -LiteralPath (Join-Path $env:GCC_LIBRARY_PATH 'libatomic.1.dylib'))) { throw 'Prepared GCC libatomic is required for the macOS preset' }
        $nativeOptions += "-Djava.library.path=$env:GCC_LIBRARY_PATH"
    }
    Push-Location $source
    try {
        & mvn -B -f ffmpeg/pom.xml package "-Djavacpp.platform=$Platform" "-Djavacpp.platform.extension=$extension" '-DskipTests' @nativeOptions
        if ($LASTEXITCODE -ne 0) { throw "FFmpeg native compilation failed for $Platform" }
    } finally { Pop-Location }
}
$ffmpegSource = [IO.Path]::GetFullPath((Join-Path $source "ffmpeg/cppbuild/$buildPlatform/ffmpeg-$ffmpegVersion"))
$patches = @($tlsPatch, $headersPatch, $keepalivePatch, $mjpegPatch)
$paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($patch in $patches) {
    foreach ($line in [IO.File]::ReadLines($patch)) {
        if (!$line.StartsWith('+++ ', [StringComparison]::Ordinal)) { continue }
        if (!$line.StartsWith('+++ b/', [StringComparison]::Ordinal)) { throw 'Native patches must modify existing source files' }
        $path = $line.Substring(6)
        if ($path -cnotmatch '^[A-Za-z0-9_.+-]+(?:/[A-Za-z0-9_.+-]+)*$' -or ($path.Split('/') | Where-Object { $_ -eq '.' -or $_ -eq '..' })) {
            throw "Unsafe source path in native patch: $path"
        }
        [void]$paths.Add($path)
    }
}
if ($paths.Count -eq 0) { throw 'Native patch set has no source files to verify' }
$workPrefix = [IO.Path]::GetFullPath($work) + [IO.Path]::DirectorySeparatorChar
$check = [IO.Path]::GetFullPath((Join-Path $work ('patch-check-' + [Guid]::NewGuid().ToString('N'))))
if (!$check.StartsWith($workPrefix, [StringComparison]::Ordinal)) { throw 'Native patch verification escaped its build directory' }
$checkDirectory = [IO.Path]::GetRelativePath($root, $check).Replace('\', '/')
if ($checkDirectory.StartsWith('../', [StringComparison]::Ordinal)) { throw 'Native patch verification escaped its repository' }
$sourceHashes = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
try {
    [IO.Directory]::CreateDirectory($check) | Out-Null
    foreach ($path in $paths) {
        $original = Join-Path $ffmpegSource $path
        $copy = Join-Path $check $path
        $sourceHashes[$path] = (Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy)) | Out-Null
        Copy-Item -LiteralPath $original -Destination $copy
    }
    # VERIFY OVERLAPPING PATCHES AS A ROUND TRIP WITHOUT MUTATING COMPILED SOURCES.
    for ($index = $patches.Count - 1; $index -ge 0; $index--) {
        & git -c core.autocrlf=false -C $root apply --reverse "--directory=$checkDirectory" $patches[$index]
        if ($LASTEXITCODE -ne 0) { throw "Compiled FFmpeg sources do not contain the complete reviewed patch: $($patches[$index])" }
    }
    foreach ($patch in $patches) {
        & git -c core.autocrlf=false -C $root apply "--directory=$checkDirectory" $patch
        if ($LASTEXITCODE -ne 0) { throw "Reviewed native patch cannot be reapplied: $patch" }
    }
    foreach ($path in $paths) {
        if ((Get-FileHash -LiteralPath (Join-Path $check $path) -Algorithm SHA256).Hash -cne $sourceHashes[$path] -or
                (Get-FileHash -LiteralPath (Join-Path $ffmpegSource $path) -Algorithm SHA256).Hash -cne $sourceHashes[$path]) {
            throw "Native patch round trip disagrees with the compiled source: $path"
        }
    }
    Write-Output "Verified round-trip patch set across $($paths.Count) source files"
} finally {
    if (Test-Path -LiteralPath $check) {
        $cleanup = [IO.Path]::GetFullPath($check)
        if (!$cleanup.StartsWith($workPrefix, [StringComparison]::Ordinal)) { throw 'Native patch cleanup escaped its build directory' }
        Remove-Item -LiteralPath $cleanup -Recurse -Force
    }
}
$classifier = "ffmpeg-$($properties.ffmpeg_version)-$buildPlatform.jar"
$jar = Join-Path $source "ffmpeg/target/ffmpeg-$buildPlatform.jar"
if (!(Test-Path -LiteralPath $jar)) { throw "Native build did not produce its classifier archive: $jar" }
$native = Join-Path $source "ffmpeg/cppbuild/$buildPlatform"
$suffix = if ($Platform.StartsWith('windows-')) { '.exe' } else { '' }
$program = Join-Path $native "bin/ffmpeg$suffix"
$smoke = Join-Path $work "smoke-$Platform"
[IO.Directory]::CreateDirectory($smoke) | Out-Null
$packaged = Join-Path $smoke ([Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($packaged) | Out-Null
$nativeFiles = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
$prefix = "org/bytedeco/ffmpeg/$buildPlatform/"
# WATERMEDIA NEVER LOADS libavdevice, SO IT LEAVES THE CANDIDATE WITH ALSA, WHICH ONLY libavdevice IMPORTS
$unshipped = [Collections.Generic.List[string]]::new()
$archive = [IO.Compression.ZipFile]::OpenRead($jar)
try {
    foreach ($entry in $archive.Entries) {
        if (!$entry.FullName.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $name = $entry.FullName.Substring($prefix.Length)
        if ($name -notmatch '\.(dll|dylib|so(?:\.\d+)*)$') { continue }
        if ($name -notmatch '^[a-zA-Z0-9_+.-]+\.(dll|dylib|so(?:\.\d+)*)$' -or $nativeFiles.ContainsKey($name)) { throw "Invalid native archive entry: $name" }
        if ($name -match '^(lib)?(jni)?avdevice[.-]|^libasound\.so') {
            $unshipped.Add($entry.FullName)
            continue
        }
        $destination = Join-Path $packaged $name
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination, $false)
        $nativeFiles.Add($name, $destination)
    }
} finally { $archive.Dispose() }
if ($unshipped.Count -gt 0) {
    $archive = [IO.Compression.ZipFile]::Open($jar, [IO.Compression.ZipArchiveMode]::Update)
    try { foreach ($name in $unshipped) { $archive.GetEntry($name).Delete() } } finally { $archive.Dispose() }
}
foreach ($componentName in @('avcodec', 'avfilter', 'avformat', 'avutil', 'swscale', 'swresample')) {
    $shared = @($nativeFiles.Keys | Where-Object { $_ -match "^(lib)?$componentName[.-]" })
    $jni = @($nativeFiles.Keys | Where-Object { $_ -match "^(lib)?jni$componentName\." })
    if ($shared.Count -ne 1 -or $jni.Count -ne 1) { throw "Native archive needs exactly one shared library and JNI bridge for $componentName" }
}
$imports = [Collections.Generic.List[string]]::new()
foreach ($file in $nativeFiles.GetEnumerator()) {
    if ($Platform.StartsWith('windows-')) {
        $details = & objdump -p $file.Value
        if ($LASTEXITCODE -ne 0) { throw "Cannot inspect native PE imports: $($file.Key)" }
        $dependencies = @($details | Select-String '^\s*DLL Name:\s*(\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        $system = '^(api-ms-win-.*|ext-ms-win-.*|kernel32|kernelbase|ntdll|msvcrt|ucrtbase|advapi32|user32|gdi32|ole32|oleaut32|shell32|shlwapi|ws2_32|crypt32|bcrypt|bcryptprimitives|secur32|version|winmm|setupapi|d3d11|dxgi|dxva2|mf|mfplat|mfreadwrite|imm32|psapi|dwmapi|comdlg32|comctl32|winspool|wtsapi32|iphlpapi|normaliz|dbghelp|msimg32|avicap32)\.dll$'
    } elseif ($Platform.StartsWith('linux-')) {
        $details = & readelf -d $file.Value
        if ($LASTEXITCODE -ne 0) { throw "Cannot inspect native ELF imports: $($file.Key)" }
        $dependencies = @($details | Select-String '\(NEEDED\).*\[(.+)\]' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        $system = '^(ld-linux[^/]*\.so(?:\.\d+)*|lib(c|m|mvec|dl|pthread|rt|resolv|util|gcc_s|stdc\+\+)\.so(?:\.\d+)*|libudev\.so\.1|libva\.so\.2|libva-drm\.so\.2|libdrm\.so\.2)$'
    } else {
        $details = & otool -L $file.Value
        if ($LASTEXITCODE -ne 0) { throw "Cannot inspect native Mach-O imports: $($file.Key)" }
        $identity = & otool -D $file.Value
        if ($LASTEXITCODE -ne 0) { throw "Cannot inspect native Mach-O identity: $($file.Key)" }
        $ownName = ($identity | Select-Object -Skip 1 | Select-Object -First 1).Trim()
        $dependencies = @($details | Select-Object -Skip 1 | ForEach-Object { ($_.Trim() -split '\s+', 2)[0] } | Where-Object { $_ -ne $ownName })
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
        if ($Platform.StartsWith('macosx-')) {
            & install_name_tool -change $dependency "@loader_path/$name" $file.Value
            if ($LASTEXITCODE -ne 0) { throw "Cannot make native dependency portable: $dependency" }
        }
    }
    if ($Platform.StartsWith('macosx-')) {
        & install_name_tool -id "@loader_path/$($file.Key)" $file.Value
        if ($LASTEXITCODE -ne 0) { throw 'Cannot set portable native install name' }
        & codesign --force --sign - $file.Value
        if ($LASTEXITCODE -ne 0) { throw 'Cannot sign the portable native library' }
    }
}
if ($Platform.StartsWith('macosx-')) {
    # PORTABLE INSTALL NAMES AND THEIR AD-HOC SIGNATURES MUST ALSO BE WRITTEN INTO THE CANDIDATE JAR.
    $archive = [IO.Compression.ZipFile]::Open($jar, [IO.Compression.ZipArchiveMode]::Update)
    try {
        foreach ($file in $nativeFiles.GetEnumerator()) {
            $archive.GetEntry($prefix + $file.Key).Delete()
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.Value, $prefix + $file.Key, [IO.Compression.CompressionLevel]::SmallestSize) | Out-Null
        }
    } finally { $archive.Dispose() }
}
# THE FIXTURE CLI STILL LINKS libavdevice, WHICH THE CANDIDATE DROPS, SO IT ALSO READS THE BUILD'S OWN LIBRARIES
$env:PATH = $packaged + [IO.Path]::PathSeparator + (Join-Path $native 'bin') + [IO.Path]::PathSeparator + $env:PATH
$env:LD_LIBRARY_PATH = $packaged + ':' + (Join-Path $native 'lib') + ':' + $env:LD_LIBRARY_PATH
$env:DYLD_LIBRARY_PATH = $packaged + ':' + (Join-Path $native 'lib') + ':' + $env:DYLD_LIBRARY_PATH
Push-Location $smoke
try {
    $fixtureEncoder = if ($variant -ceq 'gpl') { 'libx264' } else { 'libopenh264' }
    & $program -nostdin -v error -f lavfi -i 'color=c=black:s=32x32:r=1' -t 1 -c:v $fixtureEncoder -an -f dash -y 'stream.mpd'
    if ($LASTEXITCODE -ne 0) { throw 'Rebuilt FFmpeg cannot produce the DASH regression fixture' }
} finally { Pop-Location }
# THE JAVA WRAPPERS COME OUT OF THE SAME MAVEN BUILD AS THE JNI LIBRARIES, SO BOTH CARRY THE PRESET'S BINDINGS (hwcontext_vulkan INCLUDED)
$wrapper = Join-Path $source 'ffmpeg/target/ffmpeg.jar'
$javaCpp = Join-Path ([Environment]::GetFolderPath('UserProfile')) ".m2/repository/org/bytedeco/javacpp/$javaVersion/javacpp-$javaVersion.jar"
if (!(Test-Path -LiteralPath $wrapper) -or !(Test-Path -LiteralPath $javaCpp)) { throw 'Native smoke-test Java dependencies are missing' }
if ((Get-FileHash -LiteralPath $javaCpp -Algorithm SHA256).Hash -ine $properties.javacpp_sha256) { throw 'JavaCPP runtime SHA-256 mismatch' }
$classpath = @($wrapper, $javaCpp) -join [IO.Path]::PathSeparator
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = Join-Path $env:JAVA_HOME "bin/java$suffix"
$start.WorkingDirectory = $smoke
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$arguments = @('--enable-native-access=ALL-UNNAMED', "-Dorg.bytedeco.javacpp.platform.preloadpath=$packaged", '-Dorg.bytedeco.javacpp.pathsFirst=true', "-Dorg.bytedeco.javacpp.cachedir=$packaged/cache", "-Djava.library.path=$packaged", '-cp', $classpath)
$start.Environment['PATH'] = if ($Platform.StartsWith('windows-')) { "$env:JAVA_HOME/bin;$env:SystemRoot/System32;$env:SystemRoot" } else { "$env:JAVA_HOME/bin:/usr/bin:/bin" }
$start.Environment['LD_LIBRARY_PATH'] = $packaged
$start.Environment['DYLD_LIBRARY_PATH'] = $packaged
$start.Environment['DYLD_FALLBACK_LIBRARY_PATH'] = $packaged
foreach ($name in @('JAVA_TOOL_OPTIONS', '_JAVA_OPTIONS', 'JDK_JAVA_OPTIONS', 'CLASSPATH')) { [void]$start.Environment.Remove($name) }
foreach ($name in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy')) { [void]$start.Environment.Remove($name) }
$start.Environment['NO_PROXY'] = '*'
$start.Environment['no_proxy'] = '*'
foreach ($probe in @(
    @{ File = 'VerifyFFmpeg.java'; Arguments = @($ffmpegVersion, $xmlVersion, $sslVersion, $jar, (Join-Path $smoke 'stream.mpd'), $variant) },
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
$output = Join-Path $root "build/rebuilt/$Platform"
[IO.Directory]::CreateDirectory($output) | Out-Null
$wrapperName = "ffmpeg-$($properties.ffmpeg_version).jar"
foreach ($stale in Get-ChildItem -LiteralPath $output -Filter 'ffmpeg-*.jar' -File) {
    if ($stale.Name -cne $classifier -and $stale.Name -cne $wrapperName) { [IO.File]::Delete($stale.FullName) }
}
Copy-Item -LiteralPath $jar -Destination (Join-Path $output $classifier) -Force
Copy-Item -LiteralPath $wrapper -Destination (Join-Path $output $wrapperName) -Force
$lines = @(
    "version=$($properties.ffmpeg_version)",
    "platform=$Platform",
    "variant=$($properties.ffmpeg_variant)",
    "license=$($properties.ffmpeg_license)",
    "source.repository=$repository",
    "source.ref=$revision",
    "source.commit=$sourceCommit",
    "source.sha256=$($properties.ffmpeg_source_sha256)",
    "libxml2.version=$xmlVersion",
    "libxml2.sha256=$($properties.libxml2_sha256)",
    "openssl.version=$sslVersion",
    "openssl.sha256=$($properties.openssl_sha256)",
    "vulkan.headers.version=$vulkanVersion",
    "vulkan.headers.sha256=$($properties.vulkan_headers_sha256)",
    "dav1d.version=$dav1dVersion",
    "dav1d.sha256=$($properties.dav1d_sha256)",
    "headers.patch.sha256=$($properties.ffmpeg_headers_patch_sha256)",
    "keepalive.patch.sha256=$($properties.ffmpeg_keepalive_patch_sha256)",
    "recipe.sha256=$((Get-FileHash -LiteralPath (Join-Path $source 'ffmpeg/cppbuild.sh') -Algorithm SHA256).Hash.ToLowerInvariant())",
    "verification=JNI-wrappers,vulkan-bindings,vulkan-filters,libkvazaar,libdav1d,trimmed-codecs,single-libcrypto,DASH,recursive-entities,libxml2-version,openssl-version,imports-closure,clean-environment,TLS,HTTP-headers,$(if ($variant -ceq 'gpl') { 'GPL,libx264,libx265' } else { 'LGPL,no-x264,no-x265' })",
    "archive=$classifier",
    "archive.sha256=$((Get-FileHash -LiteralPath $jar -Algorithm SHA256).Hash.ToLowerInvariant())",
    "wrapper=$wrapperName",
    "wrapper.sha256=$((Get-FileHash -LiteralPath $wrapper -Algorithm SHA256).Hash.ToLowerInvariant())"
)
[IO.File]::WriteAllLines((Join-Path $output 'build.properties'), $lines, [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllLines((Join-Path $output 'dependencies.txt'), $imports, [Text.UTF8Encoding]::new($false))
Write-Output "Candidate native archive: $output"
Write-Output "Native load, $variant, DASH and TLS checks passed; review all five classifier results before publishing."
