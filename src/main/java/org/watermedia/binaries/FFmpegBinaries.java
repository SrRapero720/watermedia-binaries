package org.watermedia.binaries;

import org.apache.logging.log4j.Marker;
import org.apache.logging.log4j.MarkerManager;
import org.tukaani.xz.XZInputStream;
import org.watermedia.tools.DataTool;
import org.watermedia.tools.IOTool;

import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.channels.FileChannel;
import java.nio.file.DirectoryIteratorException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.Map;
import java.util.Properties;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

// INSTALLS THE BUNDLED FFMPEG NATIVES INTO A FOLDER NAMED AFTER THEIR VERSION AND PLATFORM, WHICH EVERY SESSION SHARES
final class FFmpegBinaries {
    private static final Marker IT = MarkerManager.getMarker(FFmpegBinaries.class.getSimpleName());
    private static final long UNUSED_MS = 30L * 24 * 60 * 60 * 1_000; // AN INSTALL NO SESSION STARTED FOR 30 DAYS IS DELETED
    private static final String USAGE = "usage.date"; // ISO-8601 INSTANT OF THE LAST START THAT USED THE INSTALL
    private static final String LOCK = ".install.lock";
    private static final int XZ_MEMORY_KIB = 65_536; // DECODER CEILING: THE ARCHIVES USE A 32 MiB DICTIONARY

    private FFmpegBinaries() {}

    // INTERNAL API
    // READS THE SHA-256 OF EVERY NATIVE OF THIS PLATFORM FROM THE MANIFEST AND INSTALLS THEM FROM THE PLATFORM'S ARCHIVE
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
        final var hashes = new TreeMap<String, String>();
        final String prefix = platform + ".native.";
        for (final String key: manifest.stringPropertyNames()) {
            if (!key.startsWith(prefix) || !key.endsWith(".sha256")) continue;
            final String file = key.substring(prefix.length(), key.length() - ".sha256".length());
            if (file.contains("/") || file.contains("\\") || file.equals(".") || file.equals(".."))
                throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_MANIFEST_NAME) + "Failed to read the FFmpeg manifest due to invalid native name: " + file);
            hashes.put(file, IOTool.requireSha256(manifest.getProperty(key)));
        }
        if (hashes.isEmpty()) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_MANIFEST_EMPTY) + "Failed to read the FFmpeg manifest due to no natives for " + platform);
        if (manifest.getProperty("variant", "").isBlank() || manifest.getProperty("license", "").isBlank())
            throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_MANIFEST_BUILD) + "Failed to read the FFmpeg manifest due to missing build variant or license");

        final String resource = "/libs/ffmpeg-" + platform + ".zip.xz";
        try (final var input = FFmpegBinaries.class.getResourceAsStream(resource)) {
            if (input == null) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_ARCHIVE_MISSING) + "Failed to install FFmpeg due to missing archive: " + resource);
            // THE PLATFORM GOES IN THE NAME BECAUSE MACOS GIVES ONE TEMPORARY FOLDER TO THE X64 JAVA OF ROSETTA AND TO THE ARM64 ONE
            return install(directory, manifest.getProperty("version", "") + "-" + platform, hashes, input);
        }
    }

    // KEEPS THE NATIVES OF directory/version THAT MATCH THEIR SHA-256 AND EXTRACTS THE REST FROM THE ARCHIVE, THEN DATES THE
    // INSTALL AND DELETES THE OTHER ONES THAT NO SESSION STARTED IN 30 DAYS
    static synchronized Path install(final Path directory, final String version, final Map<String, String> hashes, final InputStream source) throws IOException {
        if (version == null || !version.matches("[A-Za-z0-9][A-Za-z0-9._-]*"))
            throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_VERSION) + "Failed to install FFmpeg due to invalid version: " + version);
        final long started = System.nanoTime();
        final Path installed = directory.resolve(version);
        Files.createDirectories(directory);

        // THE SESSIONS OF OTHER PROCESSES WAIT ON THIS FILE LOCK, SO ONLY ONE WRITES THE INSTALLS AT A TIME
        try (final var channel = FileChannel.open(directory.resolve(LOCK), StandardOpenOption.CREATE, StandardOpenOption.WRITE); final var lock = channel.lock()) {
            Files.createDirectories(installed);
            if (!Files.isDirectory(directory, LinkOption.NOFOLLOW_LINKS) || !Files.isDirectory(installed, LinkOption.NOFOLLOW_LINKS))
                throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_FOLDER) + "Failed to install FFmpeg due to a symbolic link in place of its folder: " + installed);

            // WHAT THE FOLDER ALREADY HOLDS: A NATIVE THAT MATCHES ITS DIGEST STAYS, ANYTHING ELSE IS DELETED
            final var pending = new TreeSet<>(hashes.keySet());
            try (final var files = Files.newDirectoryStream(installed)) {
                for (final Path file: files) {
                    final String name = file.getFileName().toString();
                    final boolean regular = Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS);
                    if (regular && name.equals(USAGE)) continue;
                    if (regular && hashes.containsKey(name) && IOTool.sha256(file).equals(hashes.get(name))) {
                        pending.remove(name);
                        continue;
                    }
                    // WINDOWS REFUSES TO DELETE A LIBRARY A SESSION LOADED, SO NATIVES ARE NEVER REPLACED UNDER A RUNNING ONE
                    try { IOTool.deleteTree(file); }
                    catch (final IOException e) { throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_REPLACE) + "Failed to replace " + name + " of FFmpeg " + version + " due to another session using it, close every game and app with WaterMedia and try again", e); }
                }
            }

            // THE REST COMES OUT OF THE ARCHIVE, A ZIP IN ONE XZ STREAM THAT IS NOT OPENED WHEN NOTHING IS MISSING:
            // A NATIVE TAKES ITS NAME ONLY AFTER ITS SHA-256 MATCHES THE MANIFEST
            final int extracted = pending.size();
            if (extracted > 0) {
                WaterMediaBinaries.LOGGER.info(IT, "Extracting {} native(s) of FFmpeg {} into {}", extracted, version, installed);
                try (final var zip = new ZipInputStream(new XZInputStream(new BufferedInputStream(source), XZ_MEMORY_KIB))) {
                    ZipEntry entry;
                    while (!pending.isEmpty() && (entry = zip.getNextEntry()) != null) {
                        final String name = entry.getName();
                        if (!pending.remove(name)) continue;
                        final Path part = installed.resolve(name + ".part");
                        try {
                            Files.copy(zip, part, StandardCopyOption.REPLACE_EXISTING);
                            IOTool.verifySha256(part, hashes.get(name));
                            IOTool.move(part, installed.resolve(name));
                        } finally {
                            Files.deleteIfExists(part);
                        }
                    }
                }
            }
            if (!pending.isEmpty()) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_FFMPEG_ARCHIVE_INCOMPLETE) + "Failed to install FFmpeg " + version + " due to natives missing from its archive: " + pending);

            // THE DATE OF THIS START IS WHAT KEEPS THE INSTALL FROM THE CLEANUP OF ANOTHER VERSION
            Files.writeString(installed.resolve(USAGE), Instant.now().toString());

            // OTHER INSTALLS GO AFTER 30 DAYS WITHOUT A START, AND AT ONCE WITHOUT A DATE (THE install-* FOLDERS AND current POINTER OF 3.0.4)
            try (final var entries = Files.newDirectoryStream(directory)) {
                for (final Path entry: entries) {
                    if (entry.equals(installed) || entry.getFileName().toString().equals(LOCK)) continue;
                    Instant used = Instant.EPOCH;
                    try { used = Instant.parse(Files.readString(entry.resolve(USAGE)).strip()); }
                    catch (final IOException | DateTimeParseException ignored) {}
                    if (used.plusMillis(UNUSED_MS).isBefore(Instant.now())) WaterMediaBinaries.sweep(entry);
                }
            } catch (final IOException | DirectoryIteratorException e) {
                WaterMediaBinaries.LOGGER.warn(IT, "Failed to look for unused FFmpeg installs in {}", directory, e);
            }

            WaterMediaBinaries.LOGGER.info(IT, "FFmpeg {} ready in {} ms, {} of {} native(s) extracted", version, (System.nanoTime() - started) / 1_000_000L, extracted, hashes.size());
            return installed;
        }
    }
}
