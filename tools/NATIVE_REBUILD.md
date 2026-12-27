# Native rebuilds

FFmpeg 9.0.3 is compiled here for Windows, Linux and macOS, each on x64 and ARM64. Nothing is taken from Maven Central
but JavaCPP itself, and FFmpeg's sources are never committed: the scripts download its release and check its SHA-256.

| Where | What |
| --- | --- |
| `ffmpeg/cppbuild.sh` | The recipe: downloads, patches and compiles FFmpeg and the libraries it links statically |
| `ffmpeg/*.patch` | The patches of the recipe |
| `ffmpeg/log_callback.h`, `ffmpeg/windows-arm64-mingw.properties` | What JavaCPP needs besides FFmpeg to compile the JNI glue |
| `src/main/java/org/watermedia/natives/ffmpeg` in the core | The Java bindings, the only source of the glue: a change there needs new natives |
| `gradle.properties` | The versions and SHA-256 of FFmpeg, libxml2, OpenSSL, dav1d, the Vulkan headers and JavaCPP |
| `tools/RebuildFFmpeg.ps1` | Runs the recipe, compiles the glue and verifies the result |
| `tools/RepackFFmpeg.java` | Packs the six platforms into the jar's resources |

The recipe and the presets of the bindings come from the
[JavaCPP Presets](https://github.com/bytedeco/javacpp-presets/tree/master/ffmpeg) of bytedeco (`ffmpeg/LICENSE.txt`),
cut down to what WaterMedia ships. To bring a change of theirs, read the diff of their `ffmpeg/` folder and apply by hand
what concerns our platforms.

## What the recipe builds

It is an LGPL build: x264, x265 and `--enable-gpl` are not in it. A user who wants a GPL FFmpeg brings his own through
`codecs.ffmpeg.customPath`. `--enable-version3` stays, since the dependencies require it.

- libxml2 2.15.4 and OpenSSL 3.5.8 are linked statically into libavformat. libavutil never links a libcrypto of its own:
  the recipe removes the OpenSSL fallback of `av_random_bytes()`.
- AV1 decodes with dav1d and encodes with SVT-AV1, HEVC encodes with Kvazaar and H.264 with OpenH264.
- shaderc and libplacebo are static too: FFmpeg compiles its Vulkan shaders with that `glslc` and links the `libplacebo`
  filter. Windows takes the D3D12 video processor header of mingw-w64 14, and Windows and Linux x64 the AMF ones.
- The PNG, APNG, GIF, JPEG, WebP and Netpbm components that WaterMedia replaces are off, apart from the `png` and `mjpeg`
  decoders of video streams and cover art. The libvpx, OpenH264 and Opus decoders that the native ones shadow are off too.
- OpenCL is off, so libavutil never requires an OpenCL loader. VDPAU is off as well.
- Windows ARM64 follows the block bytedeco added in their pull request 1827, compiled with the clang of MSYS2 CLANGARM64,
  plus the Vulkan, libplacebo and Kvazaar that theirs leaves out. It has no NVENC, NVDEC, AMF or Intel Media SDK: their
  libraries do not exist there, or FFmpeg turns them off.

The Vulkan-Headers release of `vulkan_headers_version` goes first on `CPATH`, so FFmpeg's configure and the glue of
`hwcontext_vulkan.h` use the same headers on every host. FFmpeg loads the Vulkan loader at runtime, nothing links it.

### Patches

- `ffmpeg.patch` and `ffmpeg-vulkan.patch`: the changes of bytedeco and the export fix for decoded Vulkan frames.
- `ffmpeg-v4l2-request-20847-ffmpeg-9.0.patch`: hardware decoding through the V4L2 request API (Linux ARM64). It adds a
  constant to `hwcontext.h`, so the bindings of every platform come from the patched headers.
- `ffmpeg-tls.patch`: the backport of FFmpeg PR [25472](https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/25472) as of
  b2f1c9d9b2. It carries the trust options (`tls_verify`, `ca_file`) through HTTP, HLS and DASH, including manifests read
  from local files, and through both connections of an RTSP tunnel. FFmpeg 9.0.3 verifies certificates by default and pins
  numeric hosts to the IP of the certificate.
- `ffmpeg-tls-winstore.patch`: loads the Windows ROOT store when no `ca_file` is given. It is FFmpeg PR
  [25482](https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/25482), merged into a master newer than 9.0.3. On Linux and macOS its
  OpenSSL reads the system certificates from `/etc/ssl`.
- `ffmpeg-headers.patch`: binds sensitive HTTP headers to their original request origin across redirects and nested streams.
  `Authorization`, `Proxy-Authorization`, `Cookie`, `Cookie2` and `X-WaterMedia-Token` are retained only for that origin.
  Foreign requests regenerate `Host` and cannot send or collect its cookies; same-origin requests retain the caller's headers.
- `ffmpeg-http-keepalive.patch`: the backport of FFmpeg PR
  [26456](https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/26456) as of 1ce1ac9cad, 19 changes of the PR and 10 commits of
  FFmpeg master it builds on, all listed in its header. FFmpeg 9.0.3 already reuses a connection only for the host it is
  connected to (e7e9e6399c, the backport of b66d2aca0f), and ends a chunked reply of unknown length cleanly instead of
  reconnecting (ac1c6e003f, the backport of 6865eb18f8), which live HLS segments need. The patch:
  - Keeps a second connection for the other host of a redirect, so an HLS segment that its CDN redirects every time costs
    one handshake instead of two.
  - Resends a request once on a new connection when a kept one dies before any reply. Kept connections are checked before
    reuse and closed once requests stop using them. A proxy connection is reused only for the same origin.
  - Resets with every request what an earlier reply left: the end offset (a whole HLS segment after a byte range one was cut
    at the end of that range), the compressed input, the ICY interval, Retry-After and the rest of a playlist that failed.
  - Refuses a reply without a status line or with an overflowing chunk size.
  - Reports a cancelled TLS read, write or handshake as cancelled, so the request never goes out again (OpenSSL only, the one
    TLS library of this build).
  - Keeps cookies by host and shares them between the playlists and the segments. What crosses to another origin is still
    decided by `ffmpeg-headers.patch`.
- `ffmpeg-http-resume.patch`: adds the HTTP option `reconnect_discard`. A segment cut short by a server without ranges, or that
  ignores them, is requested again and what was already read is discarded. HLS and DASH took the cut as the end of the
  segment and lost its rest. It has no PR yet.
- `ffmpeg-mjpeg-hwaccel.patch`: offers the NVDEC and VA-API hwaccels only to sequential JPEG frames: both decode baseline
  JPEG only, and a progressive frame handed to them failed with no picture. It has no PR yet.
- `ffmpeg-macosx.patch`, `lame.patch`, `libvpx-linux-arm.patch` and `openssl-mingwarm64.patch`: build fixes.

## Rebuilding

```powershell
./tools/SetupJava.ps1 -Platform windows-x86_64
./tools/SetupNativeTools.ps1 -Platform windows-x86_64
./tools/RebuildFFmpeg.ps1 -Platform windows-x86_64
```

The other platforms are `windows-arm64`, `linux-x86_64`, `linux-arm64`, `macosx-x86_64` and `macosx-arm64`. This folder
has to sit inside the core, as its submodule does, because the glue is generated from the bindings of the folder above.
Use each platform's own OS and CPU. Windows requires MSYS2 with its `usr/bin` and toolchain directories on PATH: MINGW64
(`mingw64/bin`) on x64, CLANGARM64 (`clangarm64/bin`) on ARM64. The packages of every system are listed in the
`FFmpeg Rebuild` workflow, which compiles the six at once.
The exact Microsoft JDK is downloaded using a pinned SHA-256 and its installed version is checked.
CMake is downloaded as a verified archive into this project's `build/native-tools`; Linux also gets the pinned Meson
there, because libplacebo needs Meson 1.3 or newer and Ubuntu 22.04 ships 0.61. These scripts install nothing system-wide.
Operating-system compilers and some support libraries still come from the runner's package manager.
Candidate builds on different machines can therefore have different native bytes even with the same
source and recipe hashes. Compare their dependency inventories and run the native probes; do not treat
matching recipe hashes as proof of byte-for-byte reproducibility.

`RebuildFFmpeg.ps1` goes through these steps. The first three take minutes, the compilation from fifteen minutes to two hours:

1. It downloads the archives pinned in `gradle.properties` into `build/nr`, with a few spaced retries, and checks that the
   recipe names the same versions.
2. `cppbuild.sh <platform> prepare` downloads the other sources, unpacks them into `build/nr/<platform>` and patches them.
3. The JavaCPP parser reads the patched headers and writes the bindings again into `build/nr/glue-<platform>/parsed`. They
   must match the ones of the core, or the script stops there. `-PrepareOnly` ends here and needs no compiler.
4. `cppbuild.sh <platform> build` compiles everything into `build/nr/<platform>`.
5. JavaCPP compiles the six JNI libraries and copies next to them the libraries they load. libavdevice has no bindings, so
   neither it nor ALSA, which only it imports, is there. Linux x64 also gets the VA, VA-DRM and DRM of the host, macOS the
   `libatomic` of GCC.
6. It verifies the result, which `-VerifyOnly` does again without recompiling, and leaves the candidate in
   `build/rebuilt/<platform>`: the natives, `build.properties` with their sources, checks and SHA-256, and `dependencies.txt`.

MinGW's `ar` cannot open a file past MAX_PATH, and the deepest object of shaderc sits 175 characters below
`build/nr/<platform>`, so on Windows the script refuses a path that does not leave them, and the workflow builds from a copy
of the checkout in `D:\w`. A `subst` drive or a junction does not work: Python resolves it back to the workspace, so Meson
mixes both roots (harfbuzz failed with "path is on mount 'W:', start on mount 'D:'").

### To move to another FFmpeg

1. Change `ffmpeg_version` and `ffmpeg_sha256` in `gradle.properties` and `FFMPEG_VERSION` in the recipe, and rebase the patches
   that no longer apply.
2. In the core, change the library versions of `natives/ffmpeg/presets` when their major moved (`avutil@.61` and `avutil-61`).
3. Run `RebuildFFmpeg.ps1 -PrepareOnly` and copy `build/nr/glue-<platform>/parsed/org/watermedia/natives/ffmpeg` over the
   bindings of the core. Git Bash on PATH is enough for this step on Windows.
4. Name the new prerelease in `ffmpeg_natives` of `gradle.properties` (`ffmpeg-<version>-r1`), push both repositories and run
   the `FFmpeg Rebuild` workflow for all.
5. Commit the `ffmpeg-manifest.properties` of that prerelease as `tools/ffmpeg-manifest.properties`. Builds download the new
   natives from then on.

A new build of the same FFmpeg, after a change of the recipe or of the bindings, takes the next `r` and steps 4 and 5.

### What a candidate proves

Before a candidate is exported, the script generates a local H.264 DASH fixture and launches a fresh
Java process using the bindings of the core. It must load all six JNI
components, link the Vulkan bindings of libavutil, find the `scale_vulkan` and `libplacebo` filters (plus `scale_d3d12`
on Windows and `vpp_amf` on Windows and Linux x64, which configure drops silently when their tools or headers are
missing), the `libkvazaar` encoder, the `libdav1d`, `png` and `mjpeg` decoders and the encoders WaterMedia picks by name,
find none of the dropped codecs, filters and formats, find no OpenSSL inside libavutil, confirm the license, flags and
encoders of an LGPL build, identify the expected embedded libxml2 and OpenSSL versions, encode the fixture with OpenH264,
parse the DASH fixture and reject a recursive-entity manifest. This process receives only the packaged native
directory, JDK and operating-system paths; compiler directories and inherited Java options are removed.
PE, ELF or Mach-O imports must resolve to packaged libraries or the explicit operating-system allowlist.
macOS library references are rewritten to `@loader_path` and signed again; the glue reserves the Mach-O header space for
them with `-headerpad_max_install_names`.
These checks are regression probes, not proof of exhaustive vulnerability coverage.
A second fresh Java process runs `VerifyTLS.java` against local HTTPS fixtures. Trusted DNS/IP peers
and nested HLS/DASH reads must work; untrusted certificates and incorrect endpoint identities must
be rejected before any HTTP request reaches the rejected peer. Candidates are exported only after both probes pass.
The same suite verifies header and cookie isolation across redirects, ports and nested HLS/DASH reads,
including same-origin positive cases and a return to the original origin after a foreign request.
The build verifies the round-trip patch set in an isolated copy of only the touched source files.
It reverses the JPEG hwaccel, keep-alive, headers and TLS patches in that order, reapplies them forward, then compares
every file's SHA-256 with the compiled source. This validates overlapping patches without changing
the build tree. Source checks complement the runtime probes; they do not claim that every vulnerability
has a dedicated exploit regression test.
Local manifest fixtures explicitly allow network protocols for these checks; production protocol
restrictions remain unchanged. Proxy settings are removed from the loopback verification processes.

The Linux runtime contract: glibc and C/C++ runtimes, udev, VA-API and DRM may come from the operating system. Some are
already packaged, depending on the architecture. These device and display libraries are distinct from the
statically linked codec, XML and TLS libraries. A minimal Linux container still needs those system
packages; dependencies outside the declared set are rejected.
WaterMedia loads the VA, VA-DRM and DRM of the system first, because its GPU drivers only load in its own libva. The
three copies of the Linux x64 archive only serve a system that lacks any of them, and they go together: libavutil
links the three, so FFmpeg does not load there if one is missing.

Each candidate holds six FFmpeg libraries and six JNI bridges, plus VA/VA-DRM/DRM on Linux x64 or `libatomic` on macOS.
A system installation cannot hide a missing packaged dependency.

### Packing the six platforms

Git keeps no natives. A run of all publishes the six archives and their manifest as the prerelease `ffmpeg_natives` names, and
fails at once when that name is taken. The `downloadFFmpeg` task brings to `build/ffmpeg` the archives it lacks and checks
their SHA-256 against `tools/ffmpeg-manifest.properties`. The release, both CIs, JitPack and a local build all take them there.
Never delete a prerelease: the commits that name it could not be built again.

The workflow uploads only successfully verified candidates and never creates branches or commits.
Its platform selector can retry one failed target while the other builds continue. Failed jobs may
upload separate `unverified-ffmpeg-*` diagnostics with the natives, the CLI and the build logs.
These lack the successful verification record and must never replace the distributed libraries.
An `all` run repacks only after every matrix target succeeds. It downloads each verified artifact into
its own platform directory, validates the six records as one set, uploads the completed `ffmpeg-native`
bundle and publishes the prerelease. Single-platform retries stop after uploading their candidate.
All six candidates must pass before replacing the distributed native set. Updating a recipe does
not change the natives of a build by itself, the committed manifest does.

To pack candidates of several runs, collect the six artifact directories under `build/rebuilt/<platform>` and run it with the XZ for Java jar of
`xz_version` (`xz_sha256` pins it, the repack job downloads it from Maven Central):

```powershell
java -cp <xz-1.12.jar> tools/RepackFFmpeg.java . build/rebuilt
```

The repacker requires matching source, version and verification records, the same Java bindings on every platform and the
SHA-256 of every native, then writes `build/ffmpeg/ffmpeg-<platform>.zip.xz`: a ZIP of stored natives in one XZ stream, through the BCJ
filter of the platform's CPU and LZMA2 at preset 9 with a 32 MiB dictionary. It reads every native
back as the installer does and records their sources and SHA-256 in `tools/ffmpeg-manifest.properties`, the manifest the
installer trusts. A client on a platform without an archive there gets an error that names it.

Sources: [JavaCPP Presets](https://github.com/bytedeco/javacpp-presets) and [JavaCPP 1.5.14](https://github.com/bytedeco/javacpp/tree/1.5.14),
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
