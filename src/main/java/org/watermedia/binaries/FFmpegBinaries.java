package org.watermedia.binaries;

import org.watermedia.tools.DataTool;
import org.watermedia.tools.IOTool;

import java.io.IOException;
import java.nio.file.Path;
import java.util.Properties;

// INSTALLS THE BUNDLED FFMPEG NATIVES
final class FFmpegBinaries {
    private FFmpegBinaries() {}

    // INTERNAL API
    // CHECKS THE BUILD ITS MANIFEST DECLARES AND INSTALLS THE ARCHIVE OF THIS PLATFORM
    static Path start(final Path directory) throws IOException {
        // THE ARCHIVES FOLLOW THE SHARED CLASSIFIER; WINDOWS ON ARM SHIPS NO BUILD
        final String platform = IOTool.platformClassifier();
        if (platform.equals("unsupported") || platform.equals("windows-arm64"))
            throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_PLATFORM) + "Failed to install FFmpeg due to no build for " + IOTool.platform());

        final var manifest = new Properties();
        try (final var input = FFmpegBinaries.class.getResourceAsStream("/META-INF/ffmpeg-manifest.properties")) {
            if (input == null) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_MANIFEST_MISSING) + "Failed to read the FFmpeg manifest due to missing resource");
            manifest.load(input);
        }
        if (manifest.getProperty("variant", "").isBlank() || manifest.getProperty("license", "").isBlank())
            throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_MANIFEST_BUILD) + "Failed to read the FFmpeg manifest due to missing build variant or license");
        return NativeArchive.install("FFmpeg", directory, manifest, platform, "/libs/ffmpeg-" + platform + ".zip.xz");
    }
}
