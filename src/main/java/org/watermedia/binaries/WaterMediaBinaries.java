package org.watermedia.binaries;

import org.apache.logging.log4j.Logger;
import org.apache.logging.log4j.Marker;
import org.apache.logging.log4j.MarkerManager;
import org.watermedia.WaterMedia;
import org.watermedia.WaterMediaConfig;
import org.watermedia.tools.DataTool;
import org.watermedia.tools.IOTool;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

/** Provisions native files when WaterMedia loads and keeps their locations for the life of the process. */
public final class WaterMediaBinaries extends WaterMedia.Module {
    private static final Marker IT = MarkerManager.getMarker(WaterMediaBinaries.class.getSimpleName());
    public static final String ID = "watermedia_binaries";
    public static final String NAME = "WaterMedia: Binaries";
    public static final String FFMPEG_ID = "ffmpeg";
    public static final String YTDLP_ID = "yt-dlp";
    public static final String BOTGUARD_ID = "botguard";
    public static final Logger LOGGER = WaterMedia.logger(ID);

    // ERROR CODES: THE 9000 TO 9999 OF THE wm_err REGISTRY, ONE PER SITE AND ONE BLOCK PER CLASS AS IN WaterMedia
    // WaterMediaBinaries 9000-9009
    public static final int ERR_BIN_LOADED = 9000;
    public static final int ERR_BIN_NOT_STARTED = 9001;
    // FFmpegBinaries 9010-9049
    public static final int ERR_BIN_FFMPEG_PLATFORM = 9010;
    public static final int ERR_BIN_FFMPEG_MANIFEST_MISSING = 9011;
    public static final int ERR_BIN_FFMPEG_MANIFEST_NAME = 9012;
    public static final int ERR_BIN_FFMPEG_MANIFEST_EMPTY = 9013;
    public static final int ERR_BIN_FFMPEG_MANIFEST_BUILD = 9014;
    public static final int ERR_BIN_FFMPEG_ARCHIVE_MISSING = 9015;
    public static final int ERR_BIN_FFMPEG_VERSION = 9016;
    public static final int ERR_BIN_FFMPEG_FOLDER = 9017;
    public static final int ERR_BIN_FFMPEG_REPLACE = 9018;
    public static final int ERR_BIN_FFMPEG_ARCHIVE_INCOMPLETE = 9019;
    // ExecutableBinary 9050-9069
    public static final int ERR_BIN_EXECUTABLE_PLATFORM = 9050;
    public static final int ERR_BIN_EXECUTABLE_RELEASE_VERSION = 9051;
    public static final int ERR_BIN_EXECUTABLE_RELEASE_DIGEST = 9052;
    public static final int ERR_BIN_EXECUTABLE_RELEASE_URL = 9053;
    // YtDlpBinary 9070-9089
    public static final int ERR_BIN_YTDLP_ASSETS = 9070;
    public static final int ERR_BIN_YTDLP_DIGEST = 9071;
    public static final int ERR_BIN_YTDLP_METADATA = 9072;
    public static final int ERR_BIN_YTDLP_STATUS = 9073;
    public static final int ERR_BIN_YTDLP_CHECKSUM_DUPLICATE = 9074;
    public static final int ERR_BIN_YTDLP_CHECKSUM_MISSING = 9075;
    // BotGuardBinary 9090-9129
    public static final int ERR_BIN_BOTGUARD_PINS_MISSING = 9090;
    public static final int ERR_BIN_BOTGUARD_PINS_INVALID = 9091;
    public static final int ERR_BIN_BOTGUARD_ZIP_ENTRY = 9092;
    public static final int ERR_BIN_BOTGUARD_ZIP_OVERSIZE = 9093;
    public static final int ERR_BIN_BOTGUARD_ZIP_CORRUPT = 9094;
    public static final int ERR_BIN_BOTGUARD_TAR_HEADER = 9095;
    public static final int ERR_BIN_BOTGUARD_TAR_PADDING_OVERSIZE = 9096;
    public static final int ERR_BIN_BOTGUARD_TAR_PADDING = 9097;
    public static final int ERR_BIN_BOTGUARD_TAR_CHECKSUM = 9098;
    public static final int ERR_BIN_BOTGUARD_TAR_OVERSIZE = 9099;
    public static final int ERR_BIN_BOTGUARD_TAR_EXECUTABLE = 9100;
    public static final int ERR_BIN_BOTGUARD_TAR_TRUNCATED = 9101;
    public static final int ERR_BIN_BOTGUARD_TAR_MISSING = 9102;
    public static final int ERR_BIN_BOTGUARD_TAR_NUMBER = 9103;

    private static final AtomicBoolean LOADED = new AtomicBoolean(); // FLIPS ON THE FIRST CONSTRUCTION, WHEN WATERMEDIA STARTS
    private static volatile Map<String, Path> paths = Map.of();

    /** Creates the Binaries module; {@link WaterMedia#start} calls it once per process and a second call throws. */
    public WaterMediaBinaries() {
        if (!LOADED.compareAndSet(false, true)) throw new IllegalStateException(DataTool.errCode(ERR_BIN_LOADED) + "Failed to load " + NAME + ", it is already loaded");
    }

    /** Returns a registered cache or provisioned native directory. */
    public static Path pathOf(final String id) {
        return paths.get(id);
    }

    // INTERNAL API
    @Override
    protected void start(final String name, final Path tmp, final Path cwd, final boolean clientSide) throws IOException {
        // A DEDICATED SERVER PLAYS NOTHING, SO IT NEVER PROVISIONS THE NATIVES
        if (!clientSide) return;
        paths = Map.of(YTDLP_ID, tmp.resolve(YTDLP_ID), BOTGUARD_ID, tmp.resolve(BOTGUARD_ID));
        if (WaterMediaConfig.codecs.ffmpeg.disable) return;
        final Path installed = FFmpegBinaries.start(tmp.resolve(FFMPEG_ID));
        paths = Map.of(FFMPEG_ID, installed, YTDLP_ID, tmp.resolve(YTDLP_ID), BOTGUARD_ID, tmp.resolve(BOTGUARD_ID));
    }

    static Path binaryDir(final String id) throws IOException {
        final Path result = paths.get(id);
        if (result == null) throw new IOException(DataTool.errCode(ERR_BIN_NOT_STARTED) + "Failed to find the " + id + " folder due to WaterMedia not being started");
        return result;
    }

    // DELETES AN OLD INSTALL, UNLESS A PROCESS STILL USES ONE OF ITS FILES OR IT CANNOT BE DELETED
    static void sweep(final Path install) {
        try {
            // WINDOWS REFUSES TO OPEN A LOADED LIBRARY OR A RUNNING EXECUTABLE FOR WRITING, SO AN INSTALL IN USE STAYS WHOLE
            try (final var files = Files.walk(install)) {
                for (final Path file: files.filter(path -> Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)).toList())
                    FileChannel.open(file, StandardOpenOption.WRITE).close();
            }
            IOTool.deleteTree(install);
            LOGGER.info(IT, "Deleted the unused {}", install);
        } catch (final IOException | UncheckedIOException e) {
            LOGGER.debug(IT, "Kept {}, it is in use or cannot be deleted", install, e);
        }
    }
}
