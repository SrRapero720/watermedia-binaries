param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('windows-x86_64', 'linux-x86_64', 'linux-arm64', 'macosx-x86_64', 'macosx-arm64')]
    [string] $Platform
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true # A NATIVE COMMAND THAT FAILS STOPS THE SCRIPT
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$properties = @{}
foreach ($line in Get-Content -LiteralPath (Join-Path $root 'gradle.properties')) {
    if ($line -match '^([^#!\s][^=]*)=(.*)$') { $properties[$Matches[1]] = $Matches[2] }
}

# EACH PLATFORM: ITS COMPILER RELEASE, THE NAME ISPCBinaries GIVES IT, ITS LIBRARY NAMES AND WHAT THE OPERATING SYSTEM MAY PROVIDE
$target = switch ($Platform) {
    'windows-x86_64' { @{ Compiler = 'windows.zip'; Name = 'windows'; Library = '{0}.dll'; System = '^(kernel32|psapi)\.dll$' } }
    'linux-x86_64' { @{ Compiler = 'linux.tar.gz'; Name = 'linux'; Library = 'lib{0}.so'; System = '^(ld-linux.*|lib(c|m|gcc_s|stdc\+\+|pthread)\.so\.\d+)$' } }
    'linux-arm64' { @{ Compiler = 'linux.aarch64.tar.gz'; Name = 'linux-arm64'; Library = 'lib{0}.so'; System = '^(ld-linux.*|lib(c|m|gcc_s|stdc\+\+|pthread)\.so\.\d+)$' } }
    'macosx-x86_64' { @{ Compiler = 'macOS.x86_64.tar.gz'; Name = 'macos'; Library = 'lib{0}.dylib'; System = '^/usr/lib/lib(c\+\+\.1|System\.B)\.dylib$' } }
    'macosx-arm64' { @{ Compiler = 'macOS.arm64.tar.gz'; Name = 'macos-arm64'; Library = 'lib{0}.dylib'; System = '^/usr/lib/lib(c\+\+\.1|System\.B)\.dylib$' } }
}
$library = $target.Library -f 'ispc_texcomp'
$glue = $target.Library -f 'jniISPC'

# THE PINNED ispc COMPILER, JAVACPP TO COMPILE THE JNI GLUE AND XZ FOR JAVA TO PACK THE RESULT
$tools = Join-Path $root 'build/native-tools'
[IO.Directory]::CreateDirectory($tools) | Out-Null
$ispc = "ispc-v$($properties.ispc_version)-$($target.Compiler)"
$javacppVersion = $properties.ffmpeg_version.Split('-', 2)[1]
$javacpp = Join-Path $tools "javacpp-$javacppVersion.jar"
$xz = Join-Path $tools "xz-$($properties.xz_version).jar"
foreach ($download in @(
    @{ Url = "https://github.com/ispc/ispc/releases/download/v$($properties.ispc_version)/$ispc"; Path = (Join-Path $tools $ispc); Hash = $properties["ispc_$($Platform.Replace('-', '_'))_sha256"] },
    @{ Url = "https://repo1.maven.org/maven2/org/bytedeco/javacpp/$javacppVersion/javacpp-$javacppVersion.jar"; Path = $javacpp; Hash = $properties.javacpp_sha256 },
    @{ Url = "https://repo1.maven.org/maven2/org/tukaani/xz/$($properties.xz_version)/xz-$($properties.xz_version).jar"; Path = $xz; Hash = $properties.xz_sha256 }
)) {
    if (!(Test-Path -LiteralPath $download.Path)) { Invoke-WebRequest -Uri $download.Url -OutFile $download.Path -MaximumRetryCount 4 -RetryIntervalSec 15 }
    if ((Get-FileHash -LiteralPath $download.Path -Algorithm SHA256).Hash -ine $download.Hash) { throw "SHA-256 mismatch: $($download.Path)" }
}
$compiler = Join-Path $tools ($ispc -replace '\.(zip|tar\.gz)$')
if (!(Test-Path -LiteralPath $compiler)) {
    if ($ispc.EndsWith('.zip')) { Expand-Archive -LiteralPath (Join-Path $tools $ispc) -DestinationPath $tools }
    else { & tar -xzf (Join-Path $tools $ispc) -C $tools }
}
$env:PATH = (Join-Path $compiler 'bin') + [IO.Path]::PathSeparator + $env:PATH

# THE SUBMODULE STAYS OUT OF THE DEFAULT CHECKOUT (update = none), SO THE FIRST BUILD BRINGS IT. IT COMPILES IN A COPY OF ITS SOURCES:
# THE SUBMODULE STAYS CLEAN AND NOTHING OF AN EARLIER BUILD GETS IN
$submodule = Join-Path $root 'ISPCTextureCompressor'
if (!(Test-Path -LiteralPath (Join-Path $submodule 'ispc_texcomp'))) { & git -C $root submodule update --init --checkout --depth 1 ISPCTextureCompressor }
$work = Join-Path $root "build/nr/ispc-$Platform"
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
$sources = Join-Path $work 'ispc_texcomp'
$classes = Join-Path $work 'classes'
$natives = Join-Path $work 'natives'
foreach ($directory in @($sources, $classes, $natives)) { [IO.Directory]::CreateDirectory($directory) | Out-Null }
Copy-Item -Path (Join-Path $submodule 'ispc_texcomp/*') -Include '*.cpp', '*.h', '*.ispc', '*.def', '*.vcxproj' -Destination $sources
Copy-Item -LiteralPath (Join-Path $submodule 'Makefile.linux') -Destination $work
Copy-Item -LiteralPath (Join-Path $submodule 'ispc_texcomp.xcodeproj') -Destination $work -Recurse

# THE LIBRARY, WITH THE PROJECT FILE ITS REPOSITORY KEEPS FOR EACH SYSTEM. link IS WHERE THE GLUE FINDS WHAT IT LINKS
$link = $natives
$options = @('-Dplatform.linkpath.prefix2=-L') # JAVACPP WOULD WRITE THIS BUILD FOLDER INTO THE RPATH OF THE GLUE
if ($Platform.StartsWith('windows-')) {
    $studio = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products '*' -version '[17.0,18.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$studio) { throw 'Visual Studio 2022 with its C++ tools is required' }
    & "$studio/Common7/Tools/Launch-VsDevShell.ps1" -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
    # THE STATIC C++ RUNTIME (/MT) TAKES THE PLACE OF THE /MD OF THE PROJECT AND OF JAVACPP: NO WINDOWS IS SURE TO HAVE MSVCP140.dll
    $env:_CL_ = '/MT'
    & msbuild (Join-Path $sources 'ispc_texcomp.vcxproj') /m /nologo /verbosity:minimal /p:Configuration=Release /p:Platform=x64 /p:PlatformToolset=v143 /p:WindowsTargetPlatformVersion=10.0
    Remove-Item Env:_CL_
    $options = @('-Dplatform.compiler.default=/Oi /O2 /EHsc /Gy /GL /MT /LD')
    $link = Join-Path $sources 'x64/Release'
    Copy-Item -LiteralPath (Join-Path $link $library) -Destination $natives
} elseif ($Platform.StartsWith('linux-')) {
    & make -C $work -f Makefile.linux
    & strip --strip-unneeded -o (Join-Path $natives $library) (Join-Path $work "build/$library")
} else {
    $env:MACOSX_DEPLOYMENT_TARGET = '11.0' # THE FIRST MACOS OF ARM64. WITHOUT IT THE GLUE ASKS FOR THE MACOS OF THE BUILD MACHINE
    & xcodebuild build -quiet -project (Join-Path $work 'ispc_texcomp.xcodeproj') -scheme ispc_texcomp -configuration Release -destination 'generic/platform=macOS' -derivedDataPath (Join-Path $work 'derived') "MACOSX_DEPLOYMENT_TARGET=$env:MACOSX_DEPLOYMENT_TARGET"
    # THE PROJECT LINKS ONE UNIVERSAL DYLIB NAMED INSIDE AN APP BUNDLE: THE GLUE COPIES THAT NAME, SO IT CHANGES BEFORE THE LINK
    & lipo (Join-Path $work "build/$library") -thin $Platform.Substring('macosx-'.Length) -output (Join-Path $natives $library)
    & install_name_tool -id "@loader_path/$library" (Join-Path $natives $library)
}

# THE JNI GLUE, GENERATED FROM THE BINDINGS OF THE CORE
& javac -d $classes -cp $javacpp (Join-Path $root '../src/main/java/org/watermedia/natives/ispc/ISPC.java')
& java -jar $javacpp -classpath $classes -d (Join-Path $work 'glue') "-Dplatform.includepath=$sources" "-Dplatform.linkpath=$link" @options org.watermedia.natives.ispc.ISPC
Copy-Item -LiteralPath (Join-Path $work "glue/$glue") -Destination $natives
if ($Platform.StartsWith('macosx-')) {
    & install_name_tool -id "@loader_path/$glue" (Join-Path $natives $glue)
    foreach ($file in @($library, $glue)) {
        & strip -x (Join-Path $natives $file)
        & codesign --force --sign - (Join-Path $natives $file) # ARM64 REFUSES A LIBRARY WHOSE SIGNATURE DOES NOT MATCH ITS BYTES
    }
}

# EACH NATIVE MAY ONLY NEED THE OTHER ONE AND THE OPERATING SYSTEM
foreach ($file in @($library, $glue)) {
    $path = Join-Path $natives $file
    $dependencies = if ($Platform.StartsWith('windows-')) {
        & dumpbin /nologo /dependents $path | Select-String '^\s+(\S+\.dll)$' | ForEach-Object { $_.Matches[0].Groups[1].Value }
    } elseif ($Platform.StartsWith('linux-')) {
        & readelf -d $path | Select-String '\(NEEDED\).*\[(.+)\]' | ForEach-Object { $_.Matches[0].Groups[1].Value }
    } else {
        & otool -L $path | Select-Object -Skip 1 | ForEach-Object { ($_.Trim() -split '\s+', 2)[0] }
    }
    if (!$dependencies) { throw "Cannot read what $file needs" }
    foreach ($dependency in $dependencies) {
        if ($dependency -notmatch $target.System -and [IO.Path]::GetFileName($dependency) -notin @($library, $glue)) { throw "Native dependency is not packaged: $file -> $dependency" }
    }
    Write-Output "$file needs $($dependencies -join ', ')"
}

# EVERY ENCODER RUNS ONCE ON THIS MACHINE BEFORE ITS NATIVES ARE PACKED FOR THE JAR
& java --enable-native-access=ALL-UNNAMED "-Dorg.bytedeco.javacpp.platform.preloadpath=$natives" '-Dorg.bytedeco.javacpp.pathsFirst=true' "-Dorg.bytedeco.javacpp.cachedir=$(Join-Path $work 'cache')" -cp ($classes + [IO.Path]::PathSeparator + $javacpp) (Join-Path $PSScriptRoot 'VerifyISPC.java')
& java -cp $xz (Join-Path $PSScriptRoot 'PackISPC.java') $natives $target.Name (Join-Path $root "build/ispc/ispc-$Platform") "version=$($properties.version)" "source.commit=$(& git -C $submodule rev-parse HEAD)" "ispc.version=$($properties.ispc_version)" "javacpp.version=$javacppVersion"
