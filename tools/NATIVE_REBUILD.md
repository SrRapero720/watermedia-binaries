# Native rebuilds

The upstream recipe links libxml2 2.9.12 and OpenSSL 3.5.7 statically. `RebuildFFmpeg.ps1` builds the
preset as `9.0.3-1.5.14` and prepares the suffix-free LGPL recipe with
libxml2 2.15.4 and OpenSSL 3.5.8. The preset sources come from the `ffmpeg_source_repository` fork
(`SrRapero720/javacpp-presets`, branch `ffmpeg-watermedia-custom`), which upgrades the JavaCPP Presets master to
FFmpeg 9.0.3 with `libavutil/hwcontext_vulkan.h` mapped into the `avutil` preset (`AVVulkanDeviceContext`,
`AVVulkanFramesContext`, `AVVkFrame` and the `av_vk_*` functions of `org.bytedeco.ffmpeg.global.avutil`) so WaterMedia
can decode on its own Vulkan device, and carries the upstream export fix for decoded Vulkan frames.
The fork's recipe also builds shaderc and libplacebo statically, so FFmpeg compiles its Vulkan shaders with that
`glslc` and links the `libplacebo` filter, adds the AMF headers (Windows and Linux x64) and the D3D12 video processor
header (Windows) for the AMF and D3D12 filters, and links the Kvazaar HEVC encoder statically on every platform.
On the five desktop platforms it decodes AV1 with dav1d instead of libaom (`dav1d_version` and `dav1d_sha256` pin the
release archive) and leaves out speex, OpenCORE AMR, VisualOn AMR-WB, libwebp, FreeType, HarfBuzz and zimg. It also
disables the PNG, APNG, GIF, JPEG, WebP and Netpbm components that WaterMedia replaces, apart from the `png` and `mjpeg`
decoders of video streams and cover art, drops the libvpx, OpenH264 and Opus decoders that the native ones shadow, and
keeps the OpenSSL fallback of `av_random_bytes()` from linking a second libcrypto into libavutil.
The commit, source archive hash and native dependency versions are pinned in `gradle.properties`.
The master preset declares `1.5.15-SNAPSHOT`, whose JavaCPP only bumps the version of the `1.5.14` release, so the
script sets the presets parent to the JavaCPP version of `ffmpeg_version`: Maven resolves the JavaCPP `1.5.14` release
from Maven Central and `javacpp_sha256` pins that jar. The script also removes master's desktop OpenCL override, its
Windows D3D11 sharing check and the OpenCL Maven artifacts, so libavutil never requires an OpenCL loader.
The Maven build also produces the Java wrappers
(`ffmpeg/target/ffmpeg.jar`) that match those JNI libraries: each candidate carries its copy as
`ffmpeg-<version>.jar`, the repacker installs the first verified one as `libs/ffmpeg-<version>.jar`, and the
core merges that file into its jar instead of the Maven Central artifact.
All five archives and `libs/ffmpeg-<version>.jar` come from the `FFmpeg Rebuild` workflow run over that commit.
The default LGPL recipe removes x264 and x265 variables, downloads, extraction and all 13 platform build
blocks. It never passes `--enable-gpl`; `--enable-version3` remains required by the enabled dependencies.
To select GPL, set `ffmpeg_variant=gpl` and the corresponding `ffmpeg_license` in `gradle.properties`.
That profile retains x264/x265 and the upstream GPL Maven profile, and produces the `-gpl` classifier.
Both profiles keep the native integrity and behavior checks. Other build versions require matching
JavaCPP sources, bindings and checksums; runtime loading does not impose a fixed version or license.
FFmpeg 9.0.3 verifies certificates by default and pins numeric hosts to the certificate's IP identity.
The fork's recipe applies `ffmpeg-tls.patch`, which carries the trust options (`tls_verify`, `ca_file`) through
HTTP, HLS and DASH, including manifests read from local files, and `ffmpeg-tls-winstore.patch`, which loads the
Windows ROOT store when no `ca_file` is given; on Linux and macOS its OpenSSL reads the system certificates from `/etc/ssl`.
`RebuildFFmpeg.ps1` applies the checksum-pinned `ffmpeg-headers.patch` right after them; it binds sensitive HTTP
headers to their original request origin across redirects and nested streams. Its checksum is required for
candidates using this recipe.
After it comes the checksum-pinned `ffmpeg-http-keepalive.patch` (13 changes of `libavformat/http.c`, `http.h` and
`doc/protocols.texi`, listed in its header). FFmpeg 9.0.3 already reuses a connection only for the host it is
connected to (e7e9e6399c, the backport of b66d2aca0f), and ends a chunked reply of unknown length cleanly instead of
reconnecting (ac1c6e003f, the backport of 6865eb18f8), which live HLS segments need. The patch
keeps a second connection for the other host of a redirect, so an HLS segment that its CDN redirects every time costs
one handshake instead of two, and it resends a request once on a new connection when a kept one dies before any reply.
A proxy connection is reused only for the same origin, a new request reuses a context only for the hosts of the
previous one, every reply resets its leftover gzip input, ICY interval and Retry-After, and a reply without a status
line or with an overflowing chunk size is refused. Kept connections are checked before reuse and closed once requests
stop using them. Its checksum is required for candidates using this recipe too.
The fork's recipe then applies `ffmpeg-mjpeg-hwaccel.patch`, which offers the NVDEC and VA-API hwaccels only to
sequential JPEG frames: both decode baseline JPEG only, and a progressive frame handed to them failed with no picture.
Custom candidates may supply equivalent capabilities through different sources; the packer checks
the declared provenance and artifact hashes, while native behavior must be verified on its target platform.
`Authorization`, `Proxy-Authorization`, `Cookie`, `Cookie2` and `X-WaterMedia-Token` are retained only
for the original origin. Foreign requests regenerate `Host` and cannot send or collect its cookies;
same-origin requests retain the caller's headers.

```powershell
./tools/SetupJava.ps1 -Platform windows-x86_64
./tools/SetupNativeTools.ps1 -Platform windows-x86_64
./tools/RebuildFFmpeg.ps1 -Platform windows-x86_64
```

The other platforms are `linux-x86_64`, `linux-arm64`, `macosx-x86_64` and `macosx-arm64`.
Use each platform's own OS and CPU. Windows requires an initialized MSYS2 MINGW64 environment with
its `mingw64/bin` and `usr/bin` directories on PATH, plus `MSYSTEM=MINGW64` and
`MSYS2_PATH_TYPE=inherit`. Linux and macOS prerequisites are listed in the `FFmpeg Rebuild` workflow.
MinGW's `ar` reads shaderc objects 206 characters below the source directory, so on Windows the script refuses a
`build/nr/<commit>` prefix longer than 53 characters before compiling, and the workflow builds from a copy of the
checkout in `D:\w`. A `subst` drive or a junction does not work: Python resolves it back to the workspace, so Meson
mixes both roots (harfbuzz fails with "path is on mount 'W:', start on mount 'D:'").
The exact Microsoft JDK is downloaded using a pinned SHA-256 and its installed version is checked.
Maven and CMake are downloaded as verified archives into this project's `build/native-tools`; Linux also gets the
pinned Meson there, because libplacebo needs Meson 1.3 or newer and Ubuntu 22.04 ships 0.61.
The build uses Meson and its runtime as upstream build dependencies; no system-wide tool installation
is performed by these scripts.
Operating-system compilers and some support libraries still come from the runner's package manager.
Candidate builds on different machines can therefore have different native bytes even with the same
source and recipe hashes. Compare their dependency inventories and run the native probes; do not treat
matching recipe hashes as proof of byte-for-byte reproducibility.

`-PrepareOnly` downloads and verifies source archives and patches the pristine recipe without
running a native compiler. Every download is retried a few times, and the FFmpeg release tarball, pinned by
`ffmpeg_sha256`, is placed in the recipe's download cache, so the recipe's own single `curl` to ffmpeg.org never runs. `-VerifyOnly` validates an already built classifier without recompiling.
The build preserves the upstream codec and hardware configuration, and adds no DASH format restriction.
VDPAU remains disabled as in the original Linux classifiers, keeping their existing system-library contract.

Maven runs the complete JavaCPP preset in three phases: compile and install the selected FFmpeg profile
with its static codec dependencies, parse its headers, then compile all seven JNI libraries with `copyLibs` and
`copyResources`. A standalone FFmpeg CLI build cannot replace these classifier JARs. The script downloads the
pinned Vulkan-Headers release (`vulkan_headers_version`, the Vulkan SDK release of the upstream preset builds) and puts
its `include` directory first on `CPATH`, so FFmpeg's configure and the JNI build of `jniavutil`
(`hwcontext_vulkan.h`) use the same headers on every host without Vulkan packages; FFmpeg loads the Vulkan
loader at runtime, so nothing links against it. The candidate then loses libavdevice, its JNI bridge and ALSA,
which only libavdevice imports: WaterMedia never loads them.
On macOS, the GCC library directory is passed directly to Maven so JavaCPP packages `libatomic`.
The macOS Maven profile reserves Mach-O header space with `-headerpad_max_install_names` before
portable install names and signatures are written. Linux x64 passes the verified compiler multiarch
library directories to JavaCPP so VA, VA-DRM and DRM are included in the archive.

Before a candidate is exported, the script generates a local H.264 DASH fixture and launches a fresh
Java process using the Java wrappers of the same Maven build. It must load all six JNI
components, link the Vulkan bindings of libavutil, find the `scale_vulkan` and `libplacebo` filters (plus `scale_d3d12`
and `vpp_amf` on Windows and `vpp_amf` on Linux x64, which configure drops silently when their tools or headers are
missing), the `libkvazaar` encoder, the `libdav1d`, `png` and `mjpeg` decoders and the encoders WaterMedia picks by name,
find none of the dropped codecs, filters and formats, find no OpenSSL inside libavutil, confirm the selected recipe's actual licenses, flags and encoders, identify
the expected embedded libxml2 and OpenSSL versions, encode the fixture with OpenH264 for LGPL or x264 for GPL, parse the DASH
fixture and reject a recursive-entity manifest. This process receives only the packaged native
directory, JDK and operating-system paths; compiler directories and inherited Java options are removed.
PE, ELF or Mach-O imports must resolve to packaged libraries or the explicit operating-system allowlist.
macOS library references are rewritten to `@loader_path`, signed again and saved into the candidate JAR.
These checks are regression probes, not proof of exhaustive vulnerability coverage.
A second fresh Java process runs `VerifyTLS.java` against local HTTPS fixtures. Trusted DNS/IP peers
and nested HLS/DASH reads must work; untrusted certificates and incorrect endpoint identities must
be rejected before any HTTP request reaches the rejected peer. Candidates are exported only after
both probes pass, and their records include the source archive, HTTP headers and HTTP keep-alive patch hashes.
The same suite verifies header and cookie isolation across redirects, ports and nested HLS/DASH reads,
including same-origin positive cases and a return to the original origin after a foreign request.
The build verifies the round-trip patch set in an isolated copy of only the touched source files.
It reverses the JPEG hwaccel, keep-alive, headers and TLS patches in that order, reapplies them forward, then compares
every file's SHA-256 with the compiled source. This validates overlapping patches without changing
the build tree. Source checks complement the runtime probes; they do not claim that every vulnerability
has a dedicated exploit regression test.
Local manifest fixtures explicitly allow network protocols for these checks; production protocol
restrictions remain unchanged. Proxy settings are removed from the loopback verification processes.

The Linux runtime contract matches the original classifiers: glibc and C/C++ runtimes, udev,
VA-API and DRM may come from the operating system. Some are already packaged by
the preset, depending on architecture. These device and display libraries are distinct from the
statically linked codec, XML and TLS libraries. A minimal Linux container still needs those system
packages; dependencies outside the declared set are rejected.
WaterMedia loads the VA, VA-DRM and DRM of the system first, because its GPU drivers only load in its own libva. The
three copies of the Linux x64 archive only serve a system that lacks any of them, and they go together: libavutil
links the three, so FFmpeg does not load there if one is missing.

Each classifier must also preserve the packaged inventory: six FFmpeg libraries and six JNI bridges
(libavdevice never ships), plus VA/VA-DRM/DRM on Linux x64, `libatomic` on macOS or `libwinpthread` on Windows. A system installation cannot hide a missing packaged dependency.

Candidate JARs and their provenance are placed under `build/rebuilt/<platform>`. The workflow uploads
only successfully verified candidates and never creates branches, commits, releases or publications.
Its platform selector can retry one failed target while the other builds continue. Failed jobs may
upload separate `unverified-ffmpeg-*` diagnostics containing intermediate JARs, the CLI and build logs.
These lack the successful verification record and must never replace the distributed libraries.
An `all` run repacks only after every matrix target succeeds. It downloads each verified artifact into
its own platform directory, validates the five records as one set and uploads the completed `ffmpeg-native`
resource bundle. Single-platform retries stop after uploading their candidate.
All five candidates must pass before replacing the distributed native set. Updating a recipe does
not change the currently bundled archives by itself; the source manifest must match any replaced archives.

Collect all five artifact directories under `build/rebuilt/<platform>` and run it with the XZ for Java jar of
`xz_version` (`xz_sha256` pins it, the repack job downloads it from Maven Central):

```powershell
java -cp <xz-1.12.jar> tools/RepackFFmpeg.java . build/rebuilt
```

The repacker requires matching source/version/verification records and candidate SHA-256 hashes, then writes
`ffmpeg-<platform>.zip.xz`: a ZIP of stored natives in one XZ stream, through the BCJ filter of the platform's CPU and
LZMA2 at preset 9 with a 32 MiB dictionary, about a third smaller than the former DEFLATE ZIPs. It reads every native
back as the installer does, removes the former `ffmpeg-<platform>.zip` files and verifies every native file. It records rebuilt provenance in
the shared runtime manifest, with the SHA-256 of each platform's Java wrappers, and installs the first
platform's wrappers as `libs/ffmpeg-<version>.jar`. Once rebuilt natives are installed, running the
repacker without a candidate directory fails instead of silently replacing them with the original Maven binaries.

Sources: [JavaCPP Presets fork with the Vulkan bindings](https://github.com/SrRapero720/javacpp-presets/tree/ffmpeg-watermedia-custom)
on [JavaCPP Presets master](https://github.com/bytedeco/javacpp-presets) and [JavaCPP 1.5.14](https://github.com/bytedeco/javacpp/tree/1.5.14),
[libxml2 2.15.4 release notes](https://download.gnome.org/sources/libxml2/2.15/libxml2-2.15.4.news),
[OpenSSL August 2026 advisory](https://mirror.openssl-library.org/news/secadv/20260825.txt).

## ISPC natives

The ISPC Texture Compressor encodes pictures into BC1 to BC7, ETC1 and ASTC blocks. Its sources are the
`ISPCTextureCompressor` submodule, a fork of the library Intel discontinued, and no archive of it is committed: the
`ISPC Natives` workflow compiles the five platforms before every `Build Test` and `Build for Release`, which run
Gradle with `-Prequire_ispc=true` and fail when a platform is missing. It takes minutes, unlike FFmpeg.

```powershell
./tools/SetupJava.ps1 -Platform windows-x86_64
./tools/BuildISPC.ps1 -Platform windows-x86_64
```

Use each platform's own OS and CPU. Windows needs Visual Studio 2022 with its C++ tools, Linux needs GCC and make, and
macOS needs Xcode. `BuildISPC.ps1` does the rest:

1. It downloads the ISPC compiler of `ispc_version` and the JavaCPP and XZ for Java jars into `build/native-tools`, all
   checked against the SHA-256 of `gradle.properties`. The submodule stays out of the default checkout (`update = none`),
   so the first build brings it.
2. It compiles `ispc_texcomp` in `build/nr/ispc-<platform>` with the project file the fork keeps for each system: Visual
   Studio with the static C++ runtime, `Makefile.linux` or Xcode, whose universal library is cut to one CPU.
3. JavaCPP generates and compiles the JNI glue `jniISPC` from the bindings of the core,
   `src/main/java/org/watermedia/natives/ispc/ISPC.java` in the folder above this one.
4. Each library may only import the other one and the operating system.
5. `VerifyISPC.java` runs every encoder: none writes past its output, and BC1 to BC5 decode back to their picture.
6. `PackISPC.java` writes `ispc-<platform>.zip.xz` (the format of the FFmpeg archives) and its manifest
   `ispc-<platform>.properties` with the SHA-256 of both natives into `build/ispc/ispc-<platform>`.

Gradle puts whatever `build/ispc` holds into the jar, so a local build carries the platforms you compiled, and none at
all is fine. To get the five of them without compiling, take the artifacts of any run of the workflow:

```powershell
gh run download <run> -p "ispc-*" -D build/ispc
```

To update the compressor, move the submodule to a commit that is already on GitHub. A change of `ISPC.java` in the core
needs new natives, because the glue is generated from it.

## Reviewed FFmpeg security fixes

The FFmpeg 9.0.3 release contains every reviewed fix below, so the recipe applies no security backport.
CVE-2026-66036 includes its required prerequisite.

| CVE | Upstream fixes |
| --- | --- |
| CVE-2026-6385 | [1bde76da8901](https://github.com/FFmpeg/FFmpeg/commit/1bde76da890127608744c3b17669a99d2adce54a) |
| CVE-2026-13858 | [256d93413f26](https://github.com/FFmpeg/FFmpeg/commit/256d93413f260e1524c2ab994dc72c4edaa0d04c) |
| CVE-2026-38348 | [fc6dcb4aaf2a](https://github.com/FFmpeg/FFmpeg/commit/fc6dcb4aaf2aa2b832b0bc92297cc91b07f2ea4d) |
| CVE-2026-58049 | [11ff18a6c801](https://github.com/FFmpeg/FFmpeg/commit/11ff18a6c80187405fc492f9bb07ba9f2f663f76) |
| CVE-2026-64830 | [dbd495f066a8](https://github.com/FFmpeg/FFmpeg/commit/dbd495f066a85ba96b17433f4306582aa37c3951) |
| CVE-2026-64831 | [92737390dc13](https://github.com/FFmpeg/FFmpeg/commit/92737390dc133daadce47dd7d2ec8ef3d9ebcbed) |
| CVE-2026-64832 | [4c6217477fc6](https://github.com/FFmpeg/FFmpeg/commit/4c6217477fc64305055b37d9d1d0d76d30e37f97) |
| CVE-2026-64833 | [6f80e2765492](https://github.com/FFmpeg/FFmpeg/commit/6f80e2765492700622596af720534cef33dd31b4) |
| CVE-2026-64834 | [11d5f475be95](https://github.com/FFmpeg/FFmpeg/commit/11d5f475be95d22d5f0692220cc772b116abc632) |
| CVE-2026-64835 | [1836ef968469](https://github.com/FFmpeg/FFmpeg/commit/1836ef96846937a6cc2443698a693104f5c0b21e) |
| CVE-2026-65703 | [fd3ee52fab34](https://github.com/FFmpeg/FFmpeg/commit/fd3ee52fab34d98a95b787d0b5ff45685766200c) |
| CVE-2026-65704 | [de771bd52774](https://github.com/FFmpeg/FFmpeg/commit/de771bd52774a52d45b0e2c82e56995a1ef40df7) |
| CVE-2026-65705 | [24c322fdb232](https://github.com/FFmpeg/FFmpeg/commit/24c322fdb232d0a3f3790d544dcb64e5c2138e79) |
| CVE-2026-65706 | [a7e38b617b32](https://github.com/FFmpeg/FFmpeg/commit/a7e38b617b32f996beaa371bbf04b39907d7a527) |
| CVE-2026-66036 | [f0f634b6585f](https://github.com/FFmpeg/FFmpeg/commit/f0f634b6585fdc7bbb43ab3ae461499bfca9ad2e), [5d7112c60e6f](https://github.com/FFmpeg/FFmpeg/commit/5d7112c60e6f0f0742ce47d448e6da0718a70f4c) |
| CVE-2026-66037 | [86708357d126](https://github.com/FFmpeg/FFmpeg/commit/86708357d126af84c16f80d9c57335d1e8c845c5) |
| CVE-2026-66038 | [e7cbfd1c507b](https://github.com/FFmpeg/FFmpeg/commit/e7cbfd1c507b57a806a5825b87d609963e862c8c) |
| CVE-2026-66039 | [aafb5c655edc](https://github.com/FFmpeg/FFmpeg/commit/aafb5c655edc76a753275c383ebb139feb032718) |
| CVE-2026-66040 | [b506fafec9a1](https://github.com/FFmpeg/FFmpeg/commit/b506fafec9a19fcbc2be5271875fd4a63d6615bc) |
| CVE-2026-66041 | [4da9812e2589](https://github.com/FFmpeg/FFmpeg/commit/4da9812e25894fb51d62a8875cfa8eb39b5e20f5) |
| CVE-2026-70628 | [93f2a525ec6c](https://github.com/FFmpeg/FFmpeg/commit/93f2a525ec6c7b467bae68322720d10188fc6e30) |
| CVE-2026-70629 | [cd1f545cf27b](https://github.com/FFmpeg/FFmpeg/commit/cd1f545cf27ba08f6f5b31b1e92665d7874d4fd7) |
| CVE-2026-70630 | [705890061467](https://github.com/FFmpeg/FFmpeg/commit/705890061467ad550ecc1dad5eea07f28ccfb43e) |
| CVE-2026-70631 | [2f234ea34c81](https://github.com/FFmpeg/FFmpeg/commit/2f234ea34c81288e3840fca632dd16481d8de39f) |
| CVE-2026-70632 | [db05df9d135f](https://github.com/FFmpeg/FFmpeg/commit/db05df9d135fb56a4babb836d5e9f5c1d984e087) |
| CVE-2026-75141 | [acf5d7cdc1f9](https://github.com/FFmpeg/FFmpeg/commit/acf5d7cdc1f9ae8752c23e1ea8d7f355ed780781) |
| CVE-2026-75142 | [9d786e4b5e9b](https://github.com/FFmpeg/FFmpeg/commit/9d786e4b5e9b8482651928574de33772aeee7be1) |
| CVE-2026-75143 | [1c10bcc2e172](https://github.com/FFmpeg/FFmpeg/commit/1c10bcc2e17255dacb717a25ab3db142ce390602) |
| CVE-2026-75144 | [1cdeb3c4e7f1](https://github.com/FFmpeg/FFmpeg/commit/1cdeb3c4e7f1f8566d846b9b451e01c376398818) |
| CVE-2026-75145 | [b4c199c5906f](https://github.com/FFmpeg/FFmpeg/commit/b4c199c5906ff53368926c2a5839881f41957e7f) |
| CVE-2026-75146 | [65b0dab903e5](https://github.com/FFmpeg/FFmpeg/commit/65b0dab903e5975e036b30ecc58f5935d4f151e0) |
| CVE-2026-75147 | [983dae9c19f4](https://github.com/FFmpeg/FFmpeg/commit/983dae9c19f46c87d597598c0fd2f2fcee0ad2f8) |
