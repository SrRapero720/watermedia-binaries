#!/bin/bash
# Compiles FFmpeg and the libraries it links statically, for one platform of WaterMedia: Binaries, into <current folder>/<platform>.
# ../tools/RebuildFFmpeg.ps1 runs it twice: prepare downloads, unpacks and patches the sources, build compiles them.
# Derived from the JavaCPP Presets for FFmpeg (https://github.com/bytedeco/javacpp-presets/tree/master/ffmpeg), see LICENSE.txt
set -eu

if [[ $# != 2 || ( "$2" != prepare && "$2" != build ) ]]; then
    echo "Usage: bash cppbuild.sh <linux-x86_64 | linux-arm64 | macosx-x86_64 | macosx-arm64 | windows-x86_64 | windows-arm64> <prepare | build>"
    exit 1
fi
PLATFORM=$1
RECIPE="$(cd "$(dirname "$0")" && pwd)"
INSTALL_PATH="$(pwd)/$PLATFORM"
CMAKE=${CMAKE:-cmake}
MAKEJ=${MAKEJ:-4}

DISABLE="--disable-gpl --disable-nonfree --disable-iconv --disable-sdl2 --disable-bzlib --disable-lzma --disable-linux-perf --disable-xlib --disable-vdpau"
# AV1 decodes with dav1d and encodes with SVT-AV1. The speech, picture and text libraries of the upstream recipe are left out
ENABLE="--enable-shared --enable-version3 --enable-runtime-cpudetect --enable-zlib --enable-libmp3lame --enable-openssl --enable-libopenh264 --enable-libvpx --enable-libopus --enable-libxml2 --enable-libsrt --enable-libsvtav1 --enable-libkvazaar --enable-libdav1d"
ENABLE_VULKAN="--enable-vulkan --enable-hwaccel=h264_vulkan --enable-hwaccel=hevc_vulkan --enable-hwaccel=av1_vulkan --enable-libplacebo --glslc=$INSTALL_PATH/bin/glslc"
# linking OpenCL would make libavutil require a loader that not every host has
EXTRA_CONFIG="--disable-opencl"
EXTRA_CFLAGS=""
EXTRA_LIBS=""
# WaterMedia decodes PNG, APNG, GIF, JPEG, WebP and Netpbm pictures itself, so only the png and mjpeg decoders stay, for video streams and cover art,
# and the libvpx, OpenH264 and Opus decoders go too, since the native decoders listed before them always win
DISABLE="$DISABLE --disable-decoder=apng,gif,webp,webp_anim,pam,pbm,pgm,pgmyuv,ppm,libvpx_vp8,libvpx_vp9,libopenh264,libopus --disable-encoder=apng,gif,png,mjpeg,mjpeg_qsv,mjpeg_vaapi,pam,pbm,pgm,pgmyuv,ppm --disable-parser=gif,webp,pnm --disable-demuxer=apng,gif,webp_anim,image_gif_pipe,image_jpeg_pipe,image_pam_pipe,image_pbm_pipe,image_pgm_pipe,image_pgmyuv_pipe,image_png_pipe,image_ppm_pipe,image_svg_pipe,image_webp_pipe --disable-muxer=apng,gif,webp"

DAV1D_CONFIG="--default-library=static --buildtype=release --libdir=lib -Denable_tools=false -Denable_examples=false -Denable_tests=false -Denable_docs=false"
LIBXML_CONFIG="--enable-static --disable-shared --without-iconv --with-pic"
SRT_CONFIG="-DENABLE_APPS:BOOL=OFF -DENABLE_ENCRYPTION:BOOL=ON -DENABLE_SHARED:BOOL=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_INCLUDEDIR=include -DCMAKE_INSTALL_BINDIR=bin"
LIBSVTAV1_CONFIG="-DBUILD_APPS:BOOL=OFF -DBUILD_TESTING:BOOL=OFF -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_INCLUDEDIR=include -DCMAKE_INSTALL_BINDIR=bin"
SHADERC_CONFIG="-DSHADERC_SKIP_TESTS=ON -DSHADERC_SKIP_EXAMPLES=ON -DSHADERC_SKIP_COPYRIGHT_CHECK=ON -DSHADERC_ENABLE_WERROR_COMPILE=OFF -DENABLE_GLSLANG_BINARIES=OFF -DGLSLANG_TESTS=OFF -DSPIRV_SKIP_EXECUTABLES=ON -DSPIRV_SKIP_TESTS=ON -DSPIRV_WERROR=OFF -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_INCLUDEDIR=include -DCMAKE_INSTALL_BINDIR=bin"
LIBPLACEBO_CONFIG="--default-library=static --buildtype=release --libdir=lib -Dvulkan=enabled -Dvk-proc-addr=disabled -Dshaderc=enabled -Dglslang=disabled -Dopengl=disabled -Dd3d11=disabled -Dlcms=disabled -Dlibdovi=disabled -Dxxhash=disabled -Dunwind=disabled -Ddemos=false -Dtests=false"

# shaderc (glslc for the Vulkan filters, libshaderc for libplacebo) with the glslang, SPIRV-Tools, and SPIRV-Headers revisions pinned by its DEPS file
SHADERC_VERSION=2026.4
GLSLANG_COMMIT=e1b562a8bed273a02f30b59b66a5d499793cede5
SPIRV_TOOLS_COMMIT=ef96ed763b43b59b33b31b362f09a02b729fa1c9
SPIRV_HEADERS_COMMIT=04fd3caa1e8267e4d95c806cad901181728e1006
# libplacebo with the revisions of the submodules it needs from its 3rdparty directory
LIBPLACEBO_VERSION=7.387.0
VULKAN_HEADERS_COMMIT=74d8a6cb930c68ef617b202c3ff3c59d919e086b
FAST_FLOAT_COMMIT=97b54ca9e75f5303507699d27c6b4f4efe4641a1
JINJA_COMMIT=15206881c006c79667fe5154fe80c01c65410679
MARKUPSAFE_COMMIT=297fc8e356e6836a62087949245d09a28e9f1b13
# AMF headers (only amf/public/include gets checked out) and mingw-w64 release with d3d12video.h for ID3D12VideoProcessor
AMF_VERSION=1.5.3
MINGW_VERSION=14.0.0

NASM_VERSION=3.02
ZLIB=zlib-1.3.2
LAME=lame-3.100
OPUS=opus-1.3.1
OPENSSL=openssl-3.5.8
OPENH264_VERSION=2.6.0
VPX_VERSION=1.16.0
MFX_VERSION=1.35.1
NVCODEC_VERSION=13.1.15.0
XML2=libxml2-2.15.4
LIBSRT_VERSION=1.5.6
SVTAV1_VERSION=4.2.0
MPP_VERSION=1.1.0
FFMPEG_VERSION=9.0.3
KVAZAAR_VERSION=2.3.2
DAV1D_VERSION=1.5.5

function download {
    if [[ ! -e "$2" ]]; then
        echo "Downloading $1"
        # curl retries the transient failures itself, and only a complete file gets its name
        curl -L "$1" -o "$2.part" --fail --connect-timeout 30 --retry 5 --retry-delay 15 --retry-all-errors
        mv "$2.part" "$2"
    fi
}

function sedinplace {
    if ! sed --version 2>&1 | grep -i gnu > /dev/null; then
        sed -i '' "$@"
    else
        sed -i "$@"
    fi
}

if [[ "$2" == prepare ]]; then
    download https://www.nasm.us/pub/nasm/releasebuilds/$NASM_VERSION/nasm-$NASM_VERSION.tar.gz nasm-$NASM_VERSION.tar.gz
    download https://github.com/madler/zlib/releases/download/v${ZLIB#zlib-}/$ZLIB.tar.gz $ZLIB.tar.gz
    download https://downloads.sourceforge.net/project/lame/lame/3.100/$LAME.tar.gz $LAME.tar.gz
    download https://archive.mozilla.org/pub/opus/$OPUS.tar.gz $OPUS.tar.gz
    download https://www.openssl.org/source/$OPENSSL.tar.gz $OPENSSL.tar.gz
    download https://github.com/cisco/openh264/archive/v$OPENH264_VERSION.tar.gz openh264-$OPENH264_VERSION.tar.gz
    download https://github.com/webmproject/libvpx/archive/v$VPX_VERSION.tar.gz libvpx-$VPX_VERSION.tar.gz
    download https://github.com/lu-zero/mfx_dispatch/archive/$MFX_VERSION.tar.gz mfx_dispatch-$MFX_VERSION.tar.gz
    download https://github.com/FFmpeg/nv-codec-headers/archive/n$NVCODEC_VERSION.tar.gz nv-codec-headers-$NVCODEC_VERSION.tar.gz
    download https://download.gnome.org/sources/libxml2/2.15/$XML2.tar.xz $XML2.tar.xz
    download https://github.com/Haivision/srt/archive/refs/tags/v$LIBSRT_VERSION.tar.gz srt-$LIBSRT_VERSION.tar.gz
    download https://gitlab.com/AOMediaCodec/SVT-AV1/-/archive/v$SVTAV1_VERSION/SVT-AV1-v$SVTAV1_VERSION.tar.gz SVT-AV1-$SVTAV1_VERSION.tar.gz
    download https://github.com/rockchip-linux/mpp/archive/refs/tags/$MPP_VERSION.tar.gz mpp-$MPP_VERSION.tar.gz
    download https://github.com/ultravideo/kvazaar/archive/refs/tags/v$KVAZAAR_VERSION.tar.gz kvazaar-$KVAZAAR_VERSION.tar.gz
    download https://downloads.videolan.org/pub/videolan/dav1d/$DAV1D_VERSION/dav1d-$DAV1D_VERSION.tar.xz dav1d-$DAV1D_VERSION.tar.xz
    download https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.bz2 ffmpeg-$FFMPEG_VERSION.tar.bz2
    download https://github.com/google/shaderc/archive/refs/tags/v$SHADERC_VERSION.tar.gz shaderc-$SHADERC_VERSION.tar.gz
    download https://github.com/KhronosGroup/glslang/archive/$GLSLANG_COMMIT.tar.gz glslang-$GLSLANG_COMMIT.tar.gz
    download https://github.com/KhronosGroup/SPIRV-Tools/archive/$SPIRV_TOOLS_COMMIT.tar.gz SPIRV-Tools-$SPIRV_TOOLS_COMMIT.tar.gz
    download https://github.com/KhronosGroup/SPIRV-Headers/archive/$SPIRV_HEADERS_COMMIT.tar.gz SPIRV-Headers-$SPIRV_HEADERS_COMMIT.tar.gz
    download https://github.com/haasn/libplacebo/archive/refs/tags/v$LIBPLACEBO_VERSION.tar.gz libplacebo-$LIBPLACEBO_VERSION.tar.gz
    download https://github.com/KhronosGroup/Vulkan-Headers/archive/$VULKAN_HEADERS_COMMIT.tar.gz Vulkan-Headers-$VULKAN_HEADERS_COMMIT.tar.gz
    download https://github.com/fastfloat/fast_float/archive/$FAST_FLOAT_COMMIT.tar.gz fast_float-$FAST_FLOAT_COMMIT.tar.gz
    download https://github.com/pallets/jinja/archive/$JINJA_COMMIT.tar.gz jinja-$JINJA_COMMIT.tar.gz
    download https://github.com/pallets/markupsafe/archive/$MARKUPSAFE_COMMIT.tar.gz markupsafe-$MARKUPSAFE_COMMIT.tar.gz
    if [[ $PLATFORM == windows-* ]]; then
        download https://sourceforge.net/projects/mingw-w64/files/mingw-w64/mingw-w64-release/mingw-w64-v$MINGW_VERSION.tar.bz2/download mingw-w64-v$MINGW_VERSION.tar.bz2
    fi

    # nothing of an earlier build gets in
    rm -rf "$INSTALL_PATH"
    mkdir -p "$INSTALL_PATH"
    cd "$INSTALL_PATH"
    echo "Decompressing archives..."
    tar --totals -xzf ../nasm-$NASM_VERSION.tar.gz
    tar --totals -xzf ../$ZLIB.tar.gz
    tar --totals -xzf ../$LAME.tar.gz
    tar --totals -xzf ../$OPUS.tar.gz
    tar --totals -xzf ../$OPENSSL.tar.gz
    tar --totals -xzf ../srt-$LIBSRT_VERSION.tar.gz
    tar --totals -xzf ../openh264-$OPENH264_VERSION.tar.gz
    tar --totals -xzf ../libvpx-$VPX_VERSION.tar.gz
    tar --totals -xzf ../mfx_dispatch-$MFX_VERSION.tar.gz
    tar --totals -xzf ../nv-codec-headers-$NVCODEC_VERSION.tar.gz
    tar --totals -xJf ../$XML2.tar.xz
    tar --totals -xzf ../SVT-AV1-$SVTAV1_VERSION.tar.gz
    tar --totals -xzf ../mpp-$MPP_VERSION.tar.gz
    tar --totals -xzf ../kvazaar-$KVAZAAR_VERSION.tar.gz
    tar --totals -xJf ../dav1d-$DAV1D_VERSION.tar.xz
    tar --totals -xjf ../ffmpeg-$FFMPEG_VERSION.tar.bz2
    tar --totals -xzf ../shaderc-$SHADERC_VERSION.tar.gz
    tar --totals -xzf ../glslang-$GLSLANG_COMMIT.tar.gz
    tar --totals -xzf ../SPIRV-Tools-$SPIRV_TOOLS_COMMIT.tar.gz
    tar --totals -xzf ../SPIRV-Headers-$SPIRV_HEADERS_COMMIT.tar.gz
    tar --totals -xzf ../libplacebo-$LIBPLACEBO_VERSION.tar.gz
    tar --totals -xzf ../Vulkan-Headers-$VULKAN_HEADERS_COMMIT.tar.gz
    tar --totals -xzf ../fast_float-$FAST_FLOAT_COMMIT.tar.gz
    tar --totals -xzf ../jinja-$JINJA_COMMIT.tar.gz
    tar --totals -xzf ../markupsafe-$MARKUPSAFE_COMMIT.tar.gz
    # move the dependencies where the build systems of shaderc and libplacebo expect their submodules
    rm -rf shaderc-$SHADERC_VERSION/third_party/{glslang,spirv-tools,spirv-headers} libplacebo-$LIBPLACEBO_VERSION/3rdparty/{Vulkan-Headers,fast_float,jinja,markupsafe}
    mv glslang-$GLSLANG_COMMIT shaderc-$SHADERC_VERSION/third_party/glslang
    mv SPIRV-Tools-$SPIRV_TOOLS_COMMIT shaderc-$SHADERC_VERSION/third_party/spirv-tools
    mv SPIRV-Headers-$SPIRV_HEADERS_COMMIT shaderc-$SHADERC_VERSION/third_party/spirv-headers
    mv Vulkan-Headers-$VULKAN_HEADERS_COMMIT libplacebo-$LIBPLACEBO_VERSION/3rdparty/Vulkan-Headers
    mv fast_float-$FAST_FLOAT_COMMIT libplacebo-$LIBPLACEBO_VERSION/3rdparty/fast_float
    mv jinja-$JINJA_COMMIT libplacebo-$LIBPLACEBO_VERSION/3rdparty/jinja
    mv markupsafe-$MARKUPSAFE_COMMIT libplacebo-$LIBPLACEBO_VERSION/3rdparty/markupsafe
    # the SPIR-V backend of libswscale (FFmpeg 9.0) only needs these two headers
    mkdir -p include/spirv/unified1/
    cp shaderc-$SHADERC_VERSION/third_party/spirv-headers/include/spirv/unified1/{spirv.h,GLSL.std.450.h} include/spirv/unified1/
    if [[ $PLATFORM == windows-* ]]; then
        # the mingw-w64 headers of the toolchain may predate ID3D12VideoProcessor, which the scale_d3d12 and deinterlace_d3d12 filters need,
        # so take only d3d12video.h from a newer release
        tar --totals -xjf ../mingw-w64-v$MINGW_VERSION.tar.bz2 mingw-w64-v$MINGW_VERSION/mingw-w64-headers/include/d3d12video.h
        cp mingw-w64-v$MINGW_VERSION/mingw-w64-headers/include/d3d12video.h include/
    fi

    # fix for build with GCC 8.x
    sedinplace '/^\s*#\s*typedef _Bool bool/d' nasm-$NASM_VERSION/include/compiler.h
    sedinplace 's/void pure_func/void/g' nasm-$NASM_VERSION/include/nasmlib.h
    patch -Np1 -d $LAME < "$RECIPE/lame.patch"
    sedinplace 's/CMAKE_C_COMPILER_ID MATCHES "Clang"/FALSE/g' SVT-AV1-*/CMakeLists.txt

    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg.patch"
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-vulkan.patch"
    # vendored snapshot of https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/20847.patch rebased onto FFmpeg 9.0, without its Changelog hunk
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-v4l2-request-20847-ffmpeg-9.0.patch"
    # backport of https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/25472
    # TODO: remove when the packaged FFmpeg passes tls_verify and ca_file to nested HTTP, HLS and DASH requests
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-tls.patch"
    # merged into the master of FFmpeg by https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/25482
    # TODO: remove when the packaged FFmpeg loads the Windows ROOT store with OpenSSL when no ca_file is given
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-tls-winstore.patch"
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-headers.patch"
    # backport of https://code.ffmpeg.org/FFmpeg/FFmpeg/pulls/26456
    # TODO: remove when the packaged FFmpeg keeps the connections of redirected HLS segments
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-http-keepalive.patch"
    # TODO: remove when the packaged FFmpeg resumes an HLS or DASH segment cut short by a server without ranges
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-http-resume.patch"
    # TODO: remove when the packaged FFmpeg stops offering the NVDEC and VA-API hwaccels to progressive and lossless JPEG frames
    patch -Np1 -d ffmpeg-$FFMPEG_VERSION < "$RECIPE/ffmpeg-mjpeg-hwaccel.patch"
    sedinplace 's/#define MAX_SLICES 32/#define MAX_SLICES 256/g' ffmpeg-$FFMPEG_VERSION/libavcodec/h264dec.h
    # av_random_bytes() reads BCrypt, arc4random or /dev/urandom first, so its OpenSSL fallback would only link a second libcrypto into libavutil
    sedinplace 's/^#elif CONFIG_OPENSSL$/#elif 0/' ffmpeg-$FFMPEG_VERSION/libavutil/random_seed.c
    # ffmpeg.patch disables the glslc probe, but the glslc built below compiles the Vulkan shaders of the filters
    sedinplace '/^if enabled vulkan; then$/{n;s/^    disable spirv_compiler$/    for program in $glslc glslc glslang glslangValidator; do probe_glslc $program \&\& break; done/;}' ffmpeg-$FFMPEG_VERSION/configure
    # FFmpeg writes this header while it compiles, but the parser of the Java bindings reads it before
    (cd ffmpeg-$FFMPEG_VERSION && sh ffbuild/version.sh . libavutil/ffversion.h)
    exit
fi

if [[ "${ACLOCAL_PATH:-}" == [A-Z]:\\* ]]; then
    # an MSYS2 login shell hands its paths over in Windows form
    export ACLOCAL_PATH=$MSYSTEM_PREFIX/share/aclocal:/usr/share/aclocal
fi
cd "$INSTALL_PATH/nasm-$NASM_VERSION"
./configure --prefix=$INSTALL_PATH
make -j $MAKEJ V=0
make install
cd ..

export PATH=$INSTALL_PATH/bin:$PATH
export PKG_CONFIG_PATH=$INSTALL_PATH/lib/pkgconfig/

case $PLATFORM in
    linux-x86_64)
        export AS="nasm"
        echo ""
        echo "--------------------"
        echo "Building zlib"
        echo "--------------------"
        echo ""
        cd $ZLIB
        CC="gcc -m64 -fPIC" ./configure --prefix=$INSTALL_PATH --static
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building LAME"
        echo "--------------------"
        echo ""
        cd ../$LAME
        ./configure --prefix=$INSTALL_PATH --disable-frontend --disable-shared --with-pic --host=x86_64-linux CFLAGS="-m64"
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building XML2"
        echo "--------------------"
        echo ""
        cd ../$XML2
        ./configure --prefix=$INSTALL_PATH $LIBXML_CONFIG --host=x86_64-linux CFLAGS="-m64"
        make -j $MAKEJ V=0
        make install
        cd ../$OPUS
        ./configure --prefix=$INSTALL_PATH --disable-shared --with-pic --host=x86_64-linux CFLAGS="-m64"
        make -j $MAKEJ V=0
        make install
        cd ../$OPENSSL
        ./Configure linux-x86_64 -fPIC no-shared --prefix=$INSTALL_PATH --libdir=lib --openssldir=/etc/ssl
        make -s -j $MAKEJ
        make install_sw
        cd ../srt-$LIBSRT_VERSION
        CC="gcc -m64" CXX="g++ -m64" CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SRT_CONFIG .
        make -j $MAKEJ V=0
        make install
        cd ../openh264-$OPENH264_VERSION
        make -j $MAKEJ DESTDIR=./ PREFIX=.. AR=ar ARCH=x86_64 USE_ASM=No install-static
        cd ../libvpx-$VPX_VERSION
        ./configure --prefix=$INSTALL_PATH --enable-static --enable-pic --disable-examples --disable-unit-tests --target=x86_64-linux-gcc --as=nasm
        make -j $MAKEJ
        make install
        LIBS=
        if [[ ! -z $(ldconfig -p | grep libva-drm) ]]; then
            cd ../mfx_dispatch-$MFX_VERSION
            autoreconf -fiv
            PKG_CONFIG_PATH="../lib/pkgconfig" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --enable-fast-install --with-pic --host=x86_64-linux CFLAGS="-m64" CXXFLAGS="-m64"
            make -j $MAKEJ
            make install
            ENABLE="$ENABLE --enable-libmfx"
            LIBS="-lva-drm -lva-x11 -lva"
        fi
        cd ../nv-codec-headers-n$NVCODEC_VERSION
        make install PREFIX=$INSTALL_PATH
        cd ../SVT-AV1-v$SVTAV1_VERSION
        mkdir -p build_release
        cd build_release
        CC="gcc -m64" CXX="g++ -m64" CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $LIBSVTAV1_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cd ../dav1d-$DAV1D_VERSION
        meson setup build --prefix=$INSTALL_PATH $DAV1D_CONFIG
        cd build
        meson compile
        meson install
        cd ..
        cd ../shaderc-$SHADERC_VERSION
        mkdir -p build_release
        cd build_release
        CC="gcc -m64" CXX="g++ -m64" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SHADERC_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cp $INSTALL_PATH/lib/pkgconfig/shaderc_combined.pc $INSTALL_PATH/lib/pkgconfig/shaderc.pc
        cd ../libplacebo-$LIBPLACEBO_VERSION
        meson setup build --prefix=$INSTALL_PATH $LIBPLACEBO_CONFIG
        cd build
        meson compile
        meson install
        sedinplace 's/^Libs: .*/& -lshaderc_combined/' $INSTALL_PATH/lib/pkgconfig/libplacebo.pc
        cd ..
        if [[ ! -d ../AMF-$AMF_VERSION ]]; then
            git clone --depth 1 --branch v$AMF_VERSION --filter=blob:none --sparse https://github.com/GPUOpen-LibrariesAndSDKs/AMF.git ../AMF-$AMF_VERSION
            git -C ../AMF-$AMF_VERSION sparse-checkout set amf/public/include
        fi
        mkdir -p $INSTALL_PATH/include/AMF
        cp -a ../AMF-$AMF_VERSION/amf/public/include/. $INSTALL_PATH/include/AMF/
        cd ../kvazaar-$KVAZAAR_VERSION
        ./autogen.sh
        CC="gcc -m64" CFLAGS="-m64 -fPIC -O2" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --with-pic --host=x86_64-linux
        make -j $MAKEJ V=0
        make install
        cd ../ffmpeg-$FFMPEG_VERSION
        LDEXEFLAGS='-Wl,-rpath,\$$ORIGIN/' PKG_CONFIG_PATH=../lib/pkgconfig/ ./configure --prefix=.. $DISABLE $ENABLE $EXTRA_CONFIG $ENABLE_VULKAN --enable-libdrm --enable-cuda --enable-cuvid --enable-nvenc --enable-pthreads --enable-libxcb --enable-libpulse --cc="gcc -m64" --cxx="g++ -m64" --extra-cflags="-I../include/ -I../include/libxml2 -I../include/mfx -I../include/svt-av1 $EXTRA_CFLAGS" --extra-ldflags="-L../lib/" --extra-libs="-lstdc++ -lpthread -ldl -lz -lm $LIBS $EXTRA_LIBS" || cat ffbuild/config.log
        make -j $MAKEJ
        make install
        ;;

    linux-arm64)
        # cross file of the Meson builds (dav1d, libplacebo)
        echo "[binaries]" > linux-arm.ini
        echo "c = 'aarch64-linux-gnu-gcc'" >> linux-arm.ini
        echo "cpp = 'aarch64-linux-gnu-g++'" >> linux-arm.ini
        echo "ar = 'aarch64-linux-gnu-ar'" >> linux-arm.ini
        echo "windres = 'aarch64-linux-gnu-windres'" >> linux-arm.ini
        echo "strip = 'aarch64-linux-gnu-strip'" >> linux-arm.ini
        echo "pkg-config='/usr/bin/pkg-config'" >> linux-arm.ini
        echo "[properties]" >> linux-arm.ini
        echo "needs_exe_wrapper = true" >> linux-arm.ini
        echo "[host_machine]" >> linux-arm.ini
        echo "system = 'linux'" >> linux-arm.ini
        echo "cpu_family = 'aarch64'" >> linux-arm.ini
        echo "cpu = 'aarch64'" >> linux-arm.ini
        echo "endian = 'little'" >> linux-arm.ini

        export CFLAGS="-march=armv8-a+crypto -mcpu=cortex-a57+crypto -I$INSTALL_PATH/include -L$INSTALL_PATH/lib"
        export CXXFLAGS="$CFLAGS"
        export CPPFLAGS="$CFLAGS"
        echo ""
        echo "--------------------"
        echo "Building zlib"
        echo "--------------------"
        echo ""
        cd $ZLIB
        CC="aarch64-linux-gnu-gcc -fPIC" ./configure --prefix=$INSTALL_PATH --static
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building LAME"
        echo "--------------------"
        echo ""
        cd ../$LAME
        ./configure --prefix=$INSTALL_PATH --disable-frontend --disable-shared --with-pic --host=aarch64-linux-gnu
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building XML2"
        echo "--------------------"
        echo ""
        cd ../$XML2
        ./configure --prefix=$INSTALL_PATH $LIBXML_CONFIG --host=aarch64-linux-gnu
        make -j $MAKEJ V=0
        make install
        cd ../$OPUS
        ./configure --prefix=$INSTALL_PATH --disable-shared --with-pic --host=aarch64-linux-gnu
        make -j $MAKEJ V=0
        make install
        cd ../$OPENSSL
        ./Configure linux-aarch64 -fPIC --prefix=$INSTALL_PATH --libdir=lib --openssldir=/etc/ssl --cross-compile-prefix=aarch64-linux-gnu- "$CFLAGS" no-shared
        make -s -j $MAKEJ
        make install_sw
        cd ../srt-$LIBSRT_VERSION
        CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SRT_CONFIG -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_VERSION=1 -DCMAKE_SYSTEM_PROCESSOR=armv8 -DCMAKE_CXX_FLAGS="$CXXFLAGS" -DCMAKE_C_FLAGS="$CFLAGS" -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ .
        make -j $MAKEJ V=0
        make install
        cd ../openh264-$OPENH264_VERSION
        make -j $MAKEJ DESTDIR=./ PREFIX=.. OS=linux ARCH=arm64 USE_ASM=No install-static CC=aarch64-linux-gnu-gcc CXX=aarch64-linux-gnu-g++
        cd ../libvpx-$VPX_VERSION
        patch -Np1 < "$RECIPE/libvpx-linux-arm.patch"
        sedinplace '/neon_i8mm/d' ./configure
        CROSS=aarch64-linux-gnu- ./configure --prefix=$INSTALL_PATH --enable-static --enable-pic --disable-examples --disable-unit-tests --target=armv8-linux-gcc
        sedinplace 's/HAS_NEON_I8MM (1 << 2)/HAS_NEON_I8MM 0/g' vpx_ports/*.h
        sedinplace 's/#if HAVE_NEON_I8MM/#if 0/g' test/*.c* vpx_ports/*.c*
        sedinplace 's/flags & HAS_NEON_I8MM/0/g' *.h
        make -j $MAKEJ
        make install
        cd ../nv-codec-headers-n$NVCODEC_VERSION
        make install PREFIX=$INSTALL_PATH
        cd ../SVT-AV1-v$SVTAV1_VERSION
        mkdir -p build_release
        cd build_release
        CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_VERSION=1 -DCMAKE_SYSTEM_PROCESSOR=armv8 -DCMAKE_CXX_FLAGS="$CXXFLAGS -fPIC" -DCMAKE_C_FLAGS="$CFLAGS -fPIC" -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ $LIBSVTAV1_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cd ../dav1d-$DAV1D_VERSION
        meson setup build --prefix=$INSTALL_PATH $DAV1D_CONFIG --cross-file=../linux-arm.ini
        cd build
        meson compile
        meson install
        cd ..
        cd ../shaderc-$SHADERC_VERSION
        mkdir -p build_release
        cd build_release
        $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ $SHADERC_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cp $INSTALL_PATH/lib/pkgconfig/shaderc_combined.pc $INSTALL_PATH/lib/pkgconfig/shaderc.pc
        cd ../libplacebo-$LIBPLACEBO_VERSION
        meson setup build --prefix=$INSTALL_PATH --cross-file=../linux-arm.ini $LIBPLACEBO_CONFIG
        cd build
        meson compile
        meson install
        sedinplace 's/^Libs: .*/& -lshaderc_combined/' $INSTALL_PATH/lib/pkgconfig/libplacebo.pc
        cd ..
        cd ../mpp-$MPP_VERSION
        mkdir -p build_release
        cd build_release
        $CMAKE .. -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TEST=OFF -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++
        $CMAKE --build . --target rockchip_mpp_static --parallel $MAKEJ
        mkdir -p $INSTALL_PATH/lib/pkgconfig $INSTALL_PATH/include/rockchip
        cp mpp/librockchip_mpp.a $INSTALL_PATH/lib/
        cp rockchip_mpp.pc $INSTALL_PATH/lib/pkgconfig/
        cp ../inc/*.h $INSTALL_PATH/include/rockchip/
        # MPP and libvpx export the same VP9 probability tables. MPP combines all of its objects into
        # one relocatable object, so keep its private copies local to avoid duplicate definitions.
        aarch64-linux-gnu-objcopy \
            --localize-symbol=vp9_default_coef_probs \
            --localize-symbol=vp9_kf_partition_probs \
            --localize-symbol=vp9_kf_uv_mode_prob \
            --localize-symbol=vp9_kf_y_mode_prob \
            $INSTALL_PATH/lib/librockchip_mpp.a
        cd ../../kvazaar-$KVAZAAR_VERSION
        ./autogen.sh
        CFLAGS="$CFLAGS -fPIC -O2" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --with-pic --host=aarch64-linux-gnu
        make -j $MAKEJ V=0
        make install
        cd ../ffmpeg-$FFMPEG_VERSION
        LDEXEFLAGS='-Wl,-rpath,\$$ORIGIN/' PKG_CONFIG_PATH=../lib/pkgconfig/ ./configure --prefix=.. $DISABLE $ENABLE $EXTRA_CONFIG $ENABLE_VULKAN --enable-rkmpp --enable-libdrm --enable-libudev --enable-v4l2-request --enable-cuda --enable-cuvid --enable-nvenc --enable-pthreads --enable-libxcb --enable-libpulse --cc="aarch64-linux-gnu-gcc" --cxx="aarch64-linux-gnu-g++" --extra-cflags="$CFLAGS -I../include/ -I../include/libxml2 -I../include/mfx/ -I../include/svt-av1 $EXTRA_CFLAGS -fno-aggressive-loop-optimizations" --extra-ldflags="-Wl,-z,relro -L../lib/" --extra-libs="-lstdc++ -lpthread -ldl -lz -lm $EXTRA_LIBS" --enable-cross-compile --arch=arm64 --target-os=linux --cross-prefix="aarch64-linux-gnu-" || cat ffbuild/config.log
        make -j $MAKEJ
        make install
        ;;

    macosx-arm64)
        # cross file of the Meson builds (dav1d, libplacebo)
        echo "[binaries]" > macos-arm.ini
        echo "c = 'clang'" >> macos-arm.ini
        echo "cpp = 'clang++'" >> macos-arm.ini
        echo "objc = 'clang'" >> macos-arm.ini
        echo "objcpp = 'clang++'" >> macos-arm.ini
        echo "ar = 'ar'" >> macos-arm.ini
        echo "windres = 'windres'" >> macos-arm.ini
        echo "strip = 'strip'" >> macos-arm.ini
        echo "pkg-config='pkg-config'" >> macos-arm.ini
        echo "" >> macos-arm.ini
        echo "[properties]" >> macos-arm.ini
        echo "c_args = ['-arch', 'arm64']" >> macos-arm.ini
        echo "cpp_args = ['-arch', 'arm64']" >> macos-arm.ini
        echo "objc_args = ['-arch', 'arm64']" >> macos-arm.ini
        echo "objcpp_args = ['-arch', 'arm64']" >> macos-arm.ini
        echo "needs_exe_wrapper = true" >> macos-arm.ini
        echo "[host_machine]" >> macos-arm.ini
        echo "system = 'darwin'" >> macos-arm.ini
        echo "cpu_family = 'aarch64'" >> macos-arm.ini
        echo "cpu = 'arm64'" >> macos-arm.ini
        echo "endian = 'little'" >> macos-arm.ini
        export CFLAGS="-arch arm64 -I$INSTALL_PATH/include/"
        export CXXFLAGS="$CFLAGS"
        export CPPFLAGS="$CFLAGS"
        echo ""
        echo "--------------------"
        echo "Building zlib"
        echo "--------------------"
        echo ""
        cd $ZLIB
        CC="clang -arch arm64 -fPIC" ./configure --prefix=$INSTALL_PATH --static
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building LAME"
        echo "--------------------"
        echo ""
        cd ../$LAME
        ./configure --prefix=$INSTALL_PATH --disable-frontend --disable-shared --with-pic --host=aarch64-apple-darwin
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building XML2"
        echo "--------------------"
        echo ""
        cd ../$XML2
        ./configure --prefix=$INSTALL_PATH $LIBXML_CONFIG --host=aarch64-apple-darwin
        make -j $MAKEJ V=0
        make install
        cd ../$OPUS
        ./configure --prefix=$INSTALL_PATH --disable-shared --with-pic --host=aarch64-apple-darwin
        make -j $MAKEJ V=0
        make install
        cd ../$OPENSSL
        ./Configure darwin64-arm64-cc -fPIC no-shared --prefix=$INSTALL_PATH --libdir=lib --openssldir=/etc/ssl
        make -s -j $MAKEJ
        make install_sw
        cd ../srt-$LIBSRT_VERSION
        CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SRT_CONFIG -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_VERSION=1 -DCMAKE_SYSTEM_PROCESSOR=armv8 -DCMAKE_CXX_FLAGS="$CXXFLAGS" -DCMAKE_C_FLAGS="$CFLAGS" -DCMAKE_C_COMPILER="clang" -DCMAKE_CXX_COMPILER="clang++" .

        make -j $MAKEJ V=0
        make install
        cd ../openh264-$OPENH264_VERSION
        make -j $MAKEJ DESTDIR=./ PREFIX=.. OS=darwin ARCH=arm64 USE_ASM=No install-static CC="clang -arch arm64" CXX="clang++ -arch arm64"
        cd ../libvpx-$VPX_VERSION
        sedinplace '/avx512/d' configure
        CC="clang -arch arm64" CXX="clang++ -arch arm64" ./configure --prefix=$INSTALL_PATH --enable-static --enable-pic --disable-examples --disable-unit-tests --target=generic-gnu
        make -j $MAKEJ
        sedinplace '/HAS_AVX512/d' vpx_dsp_rtcd.h
        make install
        cd ../SVT-AV1-v$SVTAV1_VERSION
        mkdir -p build_release
        cd build_release
        $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $LIBSVTAV1_CONFIG -DCOMPILE_C_ONLY=ON ..
        make -j $MAKEJ
        make install
        cd ..
        cd ../dav1d-$DAV1D_VERSION
        meson setup build --prefix=$INSTALL_PATH $DAV1D_CONFIG --cross-file=../macos-arm.ini
        cd build
        meson compile
        meson install
        cd ..
        cd ../shaderc-$SHADERC_VERSION
        mkdir -p build_release
        cd build_release
        $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH -DCMAKE_OSX_ARCHITECTURES=arm64 $SHADERC_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cp $INSTALL_PATH/lib/pkgconfig/shaderc_combined.pc $INSTALL_PATH/lib/pkgconfig/shaderc.pc
        cd ../libplacebo-$LIBPLACEBO_VERSION
        meson setup build --prefix=$INSTALL_PATH --cross-file=../macos-arm.ini $LIBPLACEBO_CONFIG
        cd build
        meson compile
        meson install
        sedinplace 's/^Libs: .*/& -lshaderc_combined/' $INSTALL_PATH/lib/pkgconfig/libplacebo.pc
        cd ..
        cd ../kvazaar-$KVAZAAR_VERSION
        ./autogen.sh
        CC="clang -arch arm64" CFLAGS="-arch arm64 -fPIC -O2" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --with-pic --host=aarch64-apple-darwin
        make -j $MAKEJ V=0
        make install
        cd ../ffmpeg-$FFMPEG_VERSION
        patch -Np1 < "$RECIPE/ffmpeg-macosx.patch"
        LDEXEFLAGS='-Wl,-rpath,@loader_path/' PKG_CONFIG_PATH=../lib/pkgconfig/ ./configure --prefix=.. $DISABLE $ENABLE $EXTRA_CONFIG $ENABLE_VULKAN --enable-pthreads --enable-indev=avfoundation --disable-libxcb --cc="clang -arch arm64" --cxx="clang++ -arch arm64" --extra-cflags="-I../include/ -I../include/libxml2 -I../include/mfx -I../include/svt-av1 $EXTRA_CFLAGS" --extra-ldflags="-L../lib/" --extra-libs="-lstdc++ -ldl -lz -lm $EXTRA_LIBS" --enable-cross-compile --arch=arm64 --target-os=darwin || cat ffbuild/config.log
        make -j $MAKEJ
        make install
        ;;

    macosx-x86_64)
        export AS="nasm"
        echo ""
        echo "--------------------"
        echo "Building zlib"
        echo "--------------------"
        echo ""
        cd $ZLIB
        CC="clang -fPIC" ./configure --prefix=$INSTALL_PATH --static
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building LAME"
        echo "--------------------"
        echo ""
        cd ../$LAME
        ./configure --prefix=$INSTALL_PATH --disable-frontend --disable-shared --with-pic
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building XML2"
        echo "--------------------"
        echo ""
        cd ../$XML2
        ./configure --prefix=$INSTALL_PATH $LIBXML_CONFIG
        make -j $MAKEJ V=0
        make install
        cd ../$OPUS
        ./configure --prefix=$INSTALL_PATH --disable-shared --with-pic
        make -j $MAKEJ V=0
        make install
        cd ../$OPENSSL
        ./Configure darwin64-x86_64-cc -fPIC no-shared --prefix=$INSTALL_PATH --libdir=lib --openssldir=/etc/ssl
        make -s -j $MAKEJ
        make install_sw
        cd ../srt-$LIBSRT_VERSION
        CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SRT_CONFIG .
        make -j $MAKEJ V=0
        make install
        cd ../openh264-$OPENH264_VERSION
        make -j $MAKEJ DESTDIR=./ PREFIX=.. AR=ar USE_ASM=No install-static
        cd ../libvpx-$VPX_VERSION
        sedinplace '/avx512/d' configure
        ./configure --prefix=$INSTALL_PATH --enable-static --enable-pic --disable-examples --disable-unit-tests
        make -j $MAKEJ
        sedinplace '/HAS_AVX512/d' vpx_dsp_rtcd.h
        make install
        cd ../SVT-AV1-v$SVTAV1_VERSION
        mkdir -p build_release
        cd build_release
        $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $LIBSVTAV1_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cd ../dav1d-$DAV1D_VERSION
        meson setup build --prefix=$INSTALL_PATH $DAV1D_CONFIG
        cd build
        meson compile
        meson install
        cd ..
        cd ../shaderc-$SHADERC_VERSION
        mkdir -p build_release
        cd build_release
        $CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SHADERC_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cp $INSTALL_PATH/lib/pkgconfig/shaderc_combined.pc $INSTALL_PATH/lib/pkgconfig/shaderc.pc
        cd ../libplacebo-$LIBPLACEBO_VERSION
        meson setup build --prefix=$INSTALL_PATH $LIBPLACEBO_CONFIG
        cd build
        meson compile
        meson install
        sedinplace 's/^Libs: .*/& -lshaderc_combined/' $INSTALL_PATH/lib/pkgconfig/libplacebo.pc
        cd ..
        cd ../kvazaar-$KVAZAAR_VERSION
        ./autogen.sh
        CC="clang" CFLAGS="-fPIC -O2" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --with-pic
        make -j $MAKEJ V=0
        make install
        cd ../ffmpeg-$FFMPEG_VERSION
        patch -Np1 < "$RECIPE/ffmpeg-macosx.patch"
        LDEXEFLAGS='-Wl,-rpath,@loader_path/' PKG_CONFIG_PATH=../lib/pkgconfig/ ./configure --prefix=.. $DISABLE $ENABLE $EXTRA_CONFIG $ENABLE_VULKAN --enable-pthreads --enable-indev=avfoundation --disable-libxcb --extra-cflags="-I../include/ -I../include/libxml2 -I../include/mfx -I../include/svt-av1 $EXTRA_CFLAGS" --extra-ldflags="-L../lib/" --extra-libs="-lstdc++ -ldl -lz -lm $EXTRA_LIBS" || cat ffbuild/config.log
        make -j $MAKEJ
        make install
        ;;

    windows-x86_64)
        # native file of the Meson builds (dav1d, libplacebo)
        echo "[binaries]" > windows-native.ini
        echo "c = 'gcc'" >> windows-native.ini
        echo "cpp = 'g++'" >> windows-native.ini
        echo "ar = 'ar'" >> windows-native.ini
        echo "windres = 'windres'" >> windows-native.ini
        echo "strip = 'strip'" >> windows-native.ini
        echo ""
        echo "--------------------"
        echo "Building zlib"
        echo "--------------------"
        echo ""
        cd $ZLIB
        make -j $MAKEJ install -fwin32/Makefile.gcc BINARY_PATH=$INSTALL_PATH/bin/ INCLUDE_PATH=$INSTALL_PATH/include/ LIBRARY_PATH=$INSTALL_PATH/lib/
        echo ""
        echo "--------------------"
        echo "Building LAME"
        echo "--------------------"
        echo ""
        cd ../$LAME
        ./configure --prefix=$INSTALL_PATH --disable-frontend --disable-shared --with-pic --build=x86_64-w64-mingw32 CFLAGS="-m64"
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building XML2"
        echo "--------------------"
        echo ""
        cd ../$XML2
        ./configure --prefix=$INSTALL_PATH $LIBXML_CONFIG --build=x86_64-w64-mingw32 CFLAGS="-m64"
        make -j $MAKEJ V=0
        make install
        cd ../$OPUS
        ./configure --prefix=$INSTALL_PATH --disable-shared --with-pic --build=x86_64-w64-mingw32 CFLAGS="-m64"
        make -j $MAKEJ V=0
        make install
        cd ../$OPENSSL
        ./Configure mingw64 -fPIC no-shared --prefix=$INSTALL_PATH --libdir=lib
        make -s -j $MAKEJ
        make install_sw
        cd ../srt-$LIBSRT_VERSION
        CC="gcc -m64" CXX="g++ -m64" CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -G "MSYS Makefiles" -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SRT_CONFIG -DENABLE_STDCXX_SYNC=ON .
        make -j $MAKEJ V=0
        make install
        cd ../openh264-$OPENH264_VERSION
        make -j $MAKEJ DESTDIR=./ PREFIX=.. AR=ar ARCH=x86_64 USE_ASM=No install-static
        cd ../libvpx-$VPX_VERSION
        ./configure --prefix=$INSTALL_PATH --enable-static --enable-pic --disable-examples --disable-unit-tests --target=x86_64-win64-gcc --disable-avx512
        make -j $MAKEJ
        make install
        cd ../mfx_dispatch-$MFX_VERSION
        sedinplace 's:${SOURCES}:${SOURCES} src/mfx_driver_store_loader.cpp:g' CMakeLists.txt
        CC="gcc -m64" CXX="g++ -m64" $CMAKE -G "MSYS Makefiles" -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release .
        make -j $MAKEJ
        make install
        cd ../nv-codec-headers-n$NVCODEC_VERSION
        make install PREFIX=$INSTALL_PATH
        cd ../SVT-AV1-v$SVTAV1_VERSION
        mkdir -p build_release
        cd build_release
        CC="gcc -m64" CXX="g++ -m64" $CMAKE -G "MSYS Makefiles" -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $LIBSVTAV1_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cd ../dav1d-$DAV1D_VERSION
        meson setup build --prefix=$INSTALL_PATH $DAV1D_CONFIG --native-file ../windows-native.ini -Dc_args="-m64"
        cd build
        meson compile
        meson install
        cd ..
        cd ../shaderc-$SHADERC_VERSION
        mkdir -p build_release
        cd build_release
        # MinGW ar cannot open object files whose path exceeds MAX_PATH (the deepest one of SPIRV-Tools is 206 characters below the source root), so let CMake hash the long object names
        CC="gcc -m64" CXX="g++ -m64" $CMAKE -G "MSYS Makefiles" -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SHADERC_CONFIG -DCMAKE_OBJECT_PATH_MAX=200 ..
        make -j $MAKEJ
        make install
        cd ..
        cp $INSTALL_PATH/lib/pkgconfig/shaderc_combined.pc $INSTALL_PATH/lib/pkgconfig/shaderc.pc
        cd ../libplacebo-$LIBPLACEBO_VERSION
        meson setup build --prefix=$INSTALL_PATH $LIBPLACEBO_CONFIG --native-file ../windows-native.ini -Dcpp_args="-m64" -Dc_args="-m64"
        cd build
        meson compile
        meson install
        sedinplace 's/^Libs: .*/& -lshaderc_combined/' $INSTALL_PATH/lib/pkgconfig/libplacebo.pc
        cd ..
        # libplacebo is linked statically, so its headers must not declare dllimport functions
        EXTRA_CFLAGS="$EXTRA_CFLAGS -DPL_STATIC"
        EXTRA_LIBS="$EXTRA_LIBS -lshlwapi -ldbghelp"
        if [[ ! -d ../AMF-$AMF_VERSION ]]; then
            git clone --depth 1 --branch v$AMF_VERSION --filter=blob:none --sparse https://github.com/GPUOpen-LibrariesAndSDKs/AMF.git ../AMF-$AMF_VERSION
            git -C ../AMF-$AMF_VERSION sparse-checkout set amf/public/include
        fi
        mkdir -p $INSTALL_PATH/include/AMF
        cp -a ../AMF-$AMF_VERSION/amf/public/include/. $INSTALL_PATH/include/AMF/
        cd ../kvazaar-$KVAZAAR_VERSION
        ./autogen.sh
        # GCC on MinGW cannot keep the stack 32-byte aligned for AVX2 code, so let the assembler emit unaligned vector moves (what Kvazaar's configure.ac does itself when $CC matches *gcc)
        CC="gcc -m64" CFLAGS="-m64 -DKVZ_STATIC_LIB -O2 -Wa,-muse-unaligned-vector-move" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --host=x86_64-w64-mingw32
        make -j $MAKEJ V=0
        make install
        cd ../ffmpeg-$FFMPEG_VERSION
        PKG_CONFIG_PATH=../lib/pkgconfig/ ./configure --prefix=.. $DISABLE $ENABLE $EXTRA_CONFIG $ENABLE_VULKAN --enable-cuda --enable-cuvid --enable-nvenc --enable-libmfx --enable-w32threads --enable-indev=dshow --target-os=mingw32 --cc="gcc -m64" --cxx="g++ -m64" --extra-cflags="-DLIBXML_STATIC -DKVZ_STATIC_LIB -I../include/ -I../include/libxml2 -I../include/mfx/ -I../include/svt-av1 $EXTRA_CFLAGS" --extra-ldflags="-L../lib/" --extra-libs="-static-libgcc -static-libstdc++ -Wl,-Bstatic -lstdc++ -lgcc_eh -lWs2_32 -lcrypt32 -lbcrypt -lpthread -lz -lm -Wl,-Bdynamic -lole32 -luuid $EXTRA_LIBS" || cat ffbuild/config.log
        make -j $MAKEJ
        make install
        ;;

    windows-arm64)
        # native build with the CLANGARM64 toolchain of MSYS2, whose gcc and g++ are clang (mingw-w64-clang-aarch64-gcc-compat)
        # CMake reads the CPU from its environment, which the x64 shell of MSYS2 can pass on as its own
        ARM64_CMAKE="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=ARM64"
        # native file of the Meson builds (dav1d, libplacebo)
        echo "[binaries]" > windows-native.ini
        echo "c = 'gcc'" >> windows-native.ini
        echo "cpp = 'g++'" >> windows-native.ini
        echo "ar = 'ar'" >> windows-native.ini
        echo "windres = 'windres'" >> windows-native.ini
        echo "strip = 'strip'" >> windows-native.ini
        echo ""
        echo "--------------------"
        echo "Building zlib"
        echo "--------------------"
        echo ""
        cd $ZLIB
        make -j $MAKEJ install -fwin32/Makefile.gcc BINARY_PATH=$INSTALL_PATH/bin/ INCLUDE_PATH=$INSTALL_PATH/include/ LIBRARY_PATH=$INSTALL_PATH/lib/
        echo ""
        echo "--------------------"
        echo "Building LAME"
        echo "--------------------"
        echo ""
        cd ../$LAME
        ./configure --prefix=$INSTALL_PATH --disable-frontend --disable-shared --with-pic --build=aarch64-w64-mingw32
        make -j $MAKEJ V=0
        make install
        echo ""
        echo "--------------------"
        echo "Building XML2"
        echo "--------------------"
        echo ""
        cd ../$XML2
        ./configure --prefix=$INSTALL_PATH $LIBXML_CONFIG --build=aarch64-w64-mingw32
        make -j $MAKEJ V=0
        make install
        cd ../$OPUS
        ./configure --prefix=$INSTALL_PATH --disable-shared --with-pic --build=aarch64-w64-mingw32
        make -j $MAKEJ V=0
        make install
        cd ../$OPENSSL
        patch -Np1 < "$RECIPE/openssl-mingwarm64.patch"
        ./Configure mingwarm64 -fPIC no-shared --prefix=$INSTALL_PATH --libdir=lib
        make -s -j $MAKEJ
        make install_sw
        cd ../srt-$LIBSRT_VERSION
        CC="gcc" CXX="g++" CFLAGS="-I$INSTALL_PATH/include/" CXXFLAGS="-I$INSTALL_PATH/include/" LDFLAGS="-L$INSTALL_PATH/lib/" $CMAKE -G "MSYS Makefiles" $ARM64_CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SRT_CONFIG -DENABLE_STDCXX_SYNC=ON .
        make -j $MAKEJ V=0
        make install
        cd ../openh264-$OPENH264_VERSION
        make -j $MAKEJ DESTDIR=./ PREFIX=.. AR=ar OS=mingw_nt ARCH=arm64 USE_ASM=No install-static
        cd ../libvpx-$VPX_VERSION
        ./configure --prefix=$INSTALL_PATH --enable-static --enable-pic --disable-examples --disable-unit-tests --target=arm64-win64-gcc
        make -j $MAKEJ
        make install
        cd ../SVT-AV1-v$SVTAV1_VERSION
        mkdir -p build_release
        cd build_release
        CC="gcc" CXX="g++" $CMAKE -G "MSYS Makefiles" $ARM64_CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $LIBSVTAV1_CONFIG ..
        make -j $MAKEJ
        make install
        cd ..
        cd ../dav1d-$DAV1D_VERSION
        meson setup build --prefix=$INSTALL_PATH $DAV1D_CONFIG --native-file ../windows-native.ini
        cd build
        meson compile
        meson install
        cd ..
        cd ../shaderc-$SHADERC_VERSION
        mkdir -p build_release
        cd build_release
        CC="gcc" CXX="g++" $CMAKE -G "MSYS Makefiles" $ARM64_CMAKE -DCMAKE_INSTALL_PREFIX=$INSTALL_PATH $SHADERC_CONFIG -DCMAKE_OBJECT_PATH_MAX=200 ..
        make -j $MAKEJ
        make install
        cd ..
        cp $INSTALL_PATH/lib/pkgconfig/shaderc_combined.pc $INSTALL_PATH/lib/pkgconfig/shaderc.pc
        cd ../libplacebo-$LIBPLACEBO_VERSION
        meson setup build --prefix=$INSTALL_PATH $LIBPLACEBO_CONFIG --native-file ../windows-native.ini
        cd build
        meson compile
        meson install
        sedinplace 's/^Libs: .*/& -lshaderc_combined/' $INSTALL_PATH/lib/pkgconfig/libplacebo.pc
        cd ..
        # libplacebo is linked statically, so its headers must not declare dllimport functions
        EXTRA_CFLAGS="$EXTRA_CFLAGS -DPL_STATIC"
        EXTRA_LIBS="$EXTRA_LIBS -lshlwapi -ldbghelp"
        cd ../kvazaar-$KVAZAAR_VERSION
        ./autogen.sh
        CC="gcc" CFLAGS="-DKVZ_STATIC_LIB -O2" ./configure --prefix=$INSTALL_PATH --disable-shared --enable-static --build=aarch64-w64-mingw32
        make -j $MAKEJ V=0
        make install
        cd ../ffmpeg-$FFMPEG_VERSION
        # libc++ has a <version> header, and on a file system without case the VERSION of FFmpeg takes its place
        mv VERSION RELEASE_VERSION
        sedinplace 's/cat VERSION /cat RELEASE_VERSION /' ffbuild/version.sh
        sedinplace 's/"VERSION"/"RELEASE_VERSION"/g' doc/doxy-wrapper.sh
        PKG_CONFIG_PATH=../lib/pkgconfig/ ./configure --prefix=.. $DISABLE $ENABLE $EXTRA_CONFIG $ENABLE_VULKAN --enable-w32threads --enable-indev=dshow --target-os=mingw32 --arch=aarch64 --cc="gcc" --cxx="g++" --ld="g++" --ar="llvm-ar" --ranlib="llvm-ranlib" --extra-cflags="-DLIBXML_STATIC -DKVZ_STATIC_LIB -I../include/ -I../include/libxml2 -I../include/svt-av1 $EXTRA_CFLAGS" --extra-ldflags="-L../lib/" --extra-libs="-static-libgcc -static -lWs2_32 -lcrypt32 -lbcrypt -lpthread -lz -lm -lole32 -luuid $EXTRA_LIBS" || cat ffbuild/config.log
        make -j $MAKEJ
        make install
        ;;

    *)
        echo "Error: Platform \"$PLATFORM\" is not supported"
        exit 1
        ;;
esac
