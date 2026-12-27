import org.watermedia.natives.ffmpeg.avformat.AVFormatContext;
import org.watermedia.natives.ffmpeg.avformat.AVIOContext;
import org.watermedia.natives.ffmpeg.avutil.AVDictionary;
import org.watermedia.natives.ffmpeg.global.*;
import org.bytedeco.javacpp.BytePointer;
import org.bytedeco.javacpp.IntPointer;
import org.bytedeco.javacpp.Pointer;
import org.bytedeco.javacpp.PointerPointer;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;

/** Verifies rebuilt natives in their own operating system before they become a release candidate. */
public final class VerifyFFmpeg {
    public static void main(final String[] args) throws Exception {
        if (args.length != 5 && args.length != 6)
            throw new IllegalArgumentException("Usage: VerifyFFmpeg <version> <libxml2> <openssl> <natives> <dash> [lgpl|gpl]");
        final String expectedVariant = args.length == 6 ? args[5] : null;
        if (expectedVariant != null && !expectedVariant.equals("lgpl") && !expectedVariant.equals("gpl"))
            throw new IllegalArgumentException("Unknown FFmpeg recipe variant: " + expectedVariant);
        final String version = avutil.av_version_info().getString();
        if (!version.equals(args[0])) throw new IllegalStateException("Unexpected FFmpeg version: " + version);
        avcodec.avcodec_version();
        avformat.avformat_version();
        avfilter.avfilter_version();
        swscale.swscale_version();
        swresample.swresample_version();
        // THE hwcontext_vulkan BINDINGS MUST LINK: WATERMEDIA DECODES ON ITS VULKAN DEVICE THROUGH THEM
        final var extensionCount = new IntPointer(1);
        final var extensions = avutil.av_vk_get_optional_device_extensions(extensionCount);
        if (extensions == null || extensions.isNull() || extensionCount.get() <= 0) throw new IllegalStateException("FFmpeg lists no optional Vulkan device extensions");
        avutil.av_free(extensions);
        // CONFIGURE DROPS THESE FILTERS SILENTLY WHEN THE RECIPE'S glslc, libplacebo, D3D12 VIDEO PROCESSOR OR AMF HEADERS ARE MISSING
        final String os = System.getProperty("os.name").toLowerCase(Locale.ROOT);
        final var filters = new ArrayList<>(List.of("scale_vulkan", "libplacebo"));
        if (os.startsWith("windows")) filters.add("scale_d3d12");
        // THE RECIPE TAKES THE AMF HEADERS ONLY ON WINDOWS AND LINUX X64
        if (!os.startsWith("mac") && System.getProperty("os.arch").equals("amd64")) filters.add("vpp_amf");
        for (final String name: filters) {
            final var filter = avfilter.avfilter_get_by_name(name);
            if (filter == null || filter.isNull()) throw new IllegalStateException("FFmpeg lacks the " + name + " filter");
        }
        // THE RECIPE LINKS THE KVAZAAR HEVC ENCODER STATICALLY ON EVERY PLATFORM
        final var kvazaar = avcodec.avcodec_find_encoder_by_name("libkvazaar");
        if (kvazaar == null || kvazaar.isNull()) throw new IllegalStateException("FFmpeg lacks the libkvazaar encoder");

        // THE SOFTWARE CODECS WATERMEDIA PICKS BY NAME (FFDecoder AND FFEncoder) AND THE png AND mjpeg DECODERS OF VIDEO STREAMS AND COVER ART
        for (final String name: new String[] { "libdav1d", "png", "mjpeg" }) {
            final var decoder = avcodec.avcodec_find_decoder_by_name(name);
            if (decoder == null || decoder.isNull()) throw new IllegalStateException("FFmpeg lacks the " + name + " decoder");
        }
        for (final String name: new String[] { "libopenh264", "libsvtav1", "libvpx", "libvpx-vp9", "prores_ks", "pcm_s16le", "libopus", "aac", "libmp3lame", "flac" }) {
            final var encoder = avcodec.avcodec_find_encoder_by_name(name);
            if (encoder == null || encoder.isNull()) throw new IllegalStateException("FFmpeg lacks the " + name + " encoder");
        }
        // WHAT THE RECIPE DROPS: libaom, THE SPEECH, PICTURE AND TEXT LIBRARIES, THE PICTURE FORMATS WATERMEDIA HANDLES ITSELF AND THE
        // LIBRARY DECODERS THE NATIVE ONES SHADOW
        for (final String name: new String[] { "libaom-av1", "libvpx", "libvpx-vp9", "libopenh264", "libopus", "libspeex", "libopencore_amrnb",
                "libopencore_amrwb", "apng", "gif", "webp", "webp_anim", "pam", "pbm", "pgm", "pgmyuv", "ppm" }) {
            final var decoder = avcodec.avcodec_find_decoder_by_name(name);
            if (decoder != null && !decoder.isNull()) throw new IllegalStateException("FFmpeg still has the " + name + " decoder");
        }
        for (final String name: new String[] { "libaom-av1", "libspeex", "libopencore_amrnb", "libvo_amrwbenc", "libwebp", "libwebp_anim",
                "apng", "gif", "png", "mjpeg", "pam", "pbm", "pgm", "pgmyuv", "ppm" }) {
            final var encoder = avcodec.avcodec_find_encoder_by_name(name);
            if (encoder != null && !encoder.isNull()) throw new IllegalStateException("FFmpeg still has the " + name + " encoder");
        }
        for (final String name: new String[] { "drawtext", "zscale" }) {
            final var filter = avfilter.avfilter_get_by_name(name);
            if (filter != null && !filter.isNull()) throw new IllegalStateException("FFmpeg still has the " + name + " filter");
        }
        for (final String name: new String[] { "apng", "gif", "webp_anim", "png_pipe", "jpeg_pipe", "gif_pipe", "webp_pipe", "svg_pipe", "pam_pipe",
                "pbm_pipe", "pgm_pipe", "pgmyuv_pipe", "ppm_pipe" }) {
            final var demuxer = avformat.av_find_input_format(name);
            if (demuxer != null && !demuxer.isNull()) throw new IllegalStateException("FFmpeg still has the " + name + " demuxer");
        }
        for (final String name: new String[] { "apng", "gif", "webp" }) {
            final var muxer = avformat.av_guess_format(name, null, null);
            if (muxer != null && !muxer.isNull()) throw new IllegalStateException("FFmpeg still has the " + name + " muxer");
        }

        // EVERY COMPONENT DECLARES THE SAME LICENSE AND A BUILD CONFIGURATION; A NAMED RECIPE ALSO PINS ITS LICENSE FLAGS
        final String[] licenses = {avutil.avutil_license().getString(), avcodec.avcodec_license().getString(),
                avformat.avformat_license().getString(), avfilter.avfilter_license().getString(), swscale.swscale_license().getString(),
                swresample.swresample_license().getString()};
        final String[] configurations = {avutil.avutil_configuration().getString(), avcodec.avcodec_configuration().getString(),
                avformat.avformat_configuration().getString(), avfilter.avfilter_configuration().getString(), swscale.swscale_configuration().getString(),
                swresample.swresample_configuration().getString()};
        for (int i = 0; i < licenses.length; i++) {
            if (licenses[i] == null || licenses[i].isBlank() || !licenses[0].equals(licenses[i]))
                throw new IllegalStateException("FFmpeg components disagree on their declared license");
            if (configurations[i] == null || configurations[i].isBlank())
                throw new IllegalStateException("FFmpeg component " + i + " has no build configuration");
            if (expectedVariant != null) {
                final var flags = Arrays.asList(configurations[i].trim().split("\\s+"));
                final boolean gpl = expectedVariant.equals("gpl");
                if (!flags.contains("--enable-version3") || !flags.contains("--disable-nonfree")
                        || flags.contains("--enable-nonfree")
                        || flags.contains("--enable-gpl") != gpl
                        || flags.contains("--disable-gpl") == gpl
                        || flags.contains("--enable-libx264") != gpl
                        || flags.contains("--enable-libx265") != gpl)
                    throw new IllegalStateException("FFmpeg component " + i + " does not match the " + expectedVariant
                            + " recipe: " + configurations[i]);
            }
        }
        if (expectedVariant != null) {
            final String declared = licenses[0].toLowerCase(Locale.ROOT);
            final boolean lesser = declared.contains("lgpl") || declared.contains("lesser general public license");
            final boolean general = declared.contains("gpl") || declared.contains("general public license");
            final boolean gpl = expectedVariant.equals("gpl");
            final var x264 = avcodec.avcodec_find_encoder_by_name("libx264");
            final var x265 = avcodec.avcodec_find_encoder_by_name("libx265");
            if (lesser == gpl || !general
                    || (x264 != null && !x264.isNull()) != gpl
                    || (x265 != null && !x265.isNull()) != gpl)
                throw new IllegalStateException("FFmpeg license or x264/x265 encoders do not match the " + expectedVariant + " recipe");
        }

        // libavformat MUST EMBED THE PINNED libxml2 (ENCODED AS MAJOR*10000+MINOR*100+PATCH, NEVER 2.9.12) AND OpenSSL VERSIONS,
        // AND libavutil NO libcrypto OF ITS OWN (THE OpenSSL NAME OF ITS PROVIDERS)
        // THE LINKER OF WINDOWS ARM64 PUTS THE TEXT RIGHT AFTER OTHER DATA, SO ONLY ITS END IS A NUL
        final String[] xml = args[1].split("\\.");
        final String expected = Integer.toString(Integer.parseInt(xml[0]) * 10000 + Integer.parseInt(xml[1]) * 100 + Integer.parseInt(xml[2]));
        for (final String component: new String[] { "avformat", "avutil" }) {
            final List<Path> files;
            try (final var natives = Files.list(Path.of(args[3]))) {
                files = natives.filter(file -> file.getFileName().toString().matches("(?:lib)?" + component + "[.-].*(?:dll|dylib|so\\.\\d+)")).toList();
            }
            if (files.size() != 1) throw new IllegalStateException("Expected exactly one lib" + component + " shared library");
            final String bytes = Files.readString(files.get(0), StandardCharsets.ISO_8859_1);
            if (component.equals("avutil")) {
                if (bytes.contains("OpenSSL")) throw new IllegalStateException("libavutil links a libcrypto of its own");
                continue;
            }
            if (!Pattern.compile("(?<!\\d)" + expected + "\0").matcher(bytes).find() || Pattern.compile("(?<!\\d)20912\0").matcher(bytes).find())
                throw new IllegalStateException("libavformat does not identify the patched libxml2 version");
            if (!bytes.contains("OpenSSL " + args[2] + " ")) throw new IllegalStateException("libavformat does not identify the patched OpenSSL version");
        }

        // THE LOCAL DASH FIXTURE PLAYS, WHILE A RECURSIVE-ENTITY MANIFEST IS REFUSED
        final var format = new AVFormatContext(null);
        try {
            if (avformat.avformat_open_input(format, Path.of(args[4]).toAbsolutePath().toString().replace('\\', '/'), null, null) < 0
                    || avformat.avformat_find_stream_info(format, (PointerPointer<?>) null) < 0 || format.nb_streams() < 1)
                throw new IllegalStateException("Rebuilt FFmpeg failed the local DASH playback probe");
        } finally {
            avformat.avformat_close_input(format);
        }
        final Path entities = Path.of(args[4]).toAbsolutePath().getParent().resolve("recursive-entities.mpd");
        Files.writeString(entities, "<!DOCTYPE MPD [<!ENTITY a '&b;'><!ENTITY b '&a;'>]><MPD xmlns='urn:mpeg:dash:schema:mpd:2011' profiles='urn:mpeg:dash:profile:isoff-on-demand:2011'>&a;</MPD>");
        final var invalid = new AVFormatContext(null);
        try {
            // SELECT DASH EXPLICITLY SO MALFORMED XML REACHES ITS PARSER EVEN WHEN PROBING RULES CHANGE
            if (avformat.avformat_open_input(invalid, entities.toString().replace('\\', '/'), avformat.av_find_input_format("dash"), null) >= 0)
                throw new IllegalStateException("Invalid recursive-entity manifest was accepted");
        } finally {
            avformat.avformat_close_input(invalid);
        }

        // THE MPEG PROGRAM STREAM MUXER ACCEPTS UP TO 34 STREAMS AND REFUSES 35
        for (final int streams: new int[] { 1, 34, 35 }) {
            final var output = new AVFormatContext(null);
            final var buffer = new AVIOContext(null);
            try {
                if (avformat.avformat_alloc_output_context2(output, null, "mpeg", (String) null) < 0)
                    throw new IllegalStateException("MPEG program stream muxer is unavailable");
                if (avformat.avio_open_dyn_buf(buffer) < 0)
                    throw new IllegalStateException("Cannot allocate the MPEG fixture output");
                output.pb(buffer);
                for (int index = 0; index < streams; index++) {
                    final var stream = avformat.avformat_new_stream(output, null);
                    if (stream == null || stream.isNull()) throw new IllegalStateException("Cannot allocate the MPEG fixture stream");
                    stream.time_base().num(1).den(25);
                    if (index < 16) {
                        stream.codecpar().codec_type(avutil.AVMEDIA_TYPE_VIDEO).codec_id(avcodec.AV_CODEC_ID_MPEG2VIDEO)
                                .width(16).height(16).bit_rate(64_000);
                    } else {
                        stream.codecpar().codec_type(avutil.AVMEDIA_TYPE_AUDIO).codec_id(avcodec.AV_CODEC_ID_MP2)
                                .sample_rate(44_100).bit_rate(64_000);
                        avutil.av_channel_layout_default(stream.codecpar().ch_layout(), 2);
                    }
                }
                // MPEG INITIALIZES IN WRITE_HEADER; ITS SYSTEM HEADER FITS 34 STREAMS BEFORE WRITING PACKETS.
                // MIX AUDIO AND VIDEO TO KEEP EACH STREAM ID WITHIN ITS MPEG RANGE
                final int result = avformat.avformat_write_header(output, (AVDictionary) null);
                if ((result >= 0) != (streams <= 34))
                    throw new IllegalStateException("MPEG system-header bounds failed for " + streams + " streams: " + result);
            } finally {
                if (!buffer.isNull()) {
                    final var data = new BytePointer((Pointer) null);
                    avformat.avio_close_dyn_buf(buffer, data);
                    avutil.av_free(data);
                    output.pb(null);
                }
                avformat.avformat_free_context(output);
            }
        }
        System.out.println("Verified FFmpeg " + version + " (" + licenses[0] + "), libxml2 " + args[1]
                + ", OpenSSL " + args[2] + " (once), six JNI components, the Vulkan bindings, " + String.join(", ", filters) + ", libkvazaar, libdav1d, the trimmed codecs, DASH, malformed XML and MPEG stream-count boundaries");
    }
}
