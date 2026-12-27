package org.watermedia.binaries;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;
import org.tukaani.xz.LZMA2Options;
import org.tukaani.xz.XZFormatException;
import org.tukaani.xz.XZInputStream;
import org.tukaani.xz.XZOutputStream;
import org.watermedia.tools.IOTool;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.reflect.Field;
import java.net.Proxy;
import java.net.ProxySelector;
import java.net.SocketAddress;
import java.net.URI;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.OpenOption;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Properties;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Collectors;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

/**
 * Verifies the native provisioning of Binaries: yt-dlp checksums and the BotGuard trust pins, native installs that keep
 * their files, repair themselves, fail closed and delete the unused ones, the ISPC natives this jar carries, BotGuard
 * archive extraction, and the executables' override check, extraction dispatch, offline cache and old generations.
 */
@DisplayName("Native provisioning")
public class NativeProvisionTest {
    // UTILITY
    // PUBLISHES A VERIFIED INSTALLATION RECORD FOR release AS THE CURRENT GENERATION OF directory
    private static Path cachedExecutable(final Path directory, final String name, final ExecutableBinary.Release release) throws Exception {
        final Path installed = Files.createDirectory(directory.resolve("installed"));
        final Path executable = Files.writeString(installed.resolve(name), "verified executable");
        final Properties record = new Properties();
        record.setProperty("version", release.version());
        record.setProperty("origin", release.url().toString());
        record.setProperty("platform", IOTool.platform());
        record.setProperty("archive.sha256", release.sha256());
        record.setProperty("executable.sha256", IOTool.sha256(executable));
        try (final var output = Files.newOutputStream(installed.resolve("installed.properties"))) {
            record.store(output, null);
        }
        IOTool.publishGeneration(directory, installed);
        return executable;
    }

    // A ONE-ENTRY rustypipe-botguard TAR.XZ; corrupt FLIPS A NAME BIT AFTER THE HEADER CHECKSUM WAS COMPUTED
    private static byte[] tar(final boolean corrupt) throws Exception {
        final byte[] header = new byte[512];
        final byte[] name = "rustypipe-botguard".getBytes(StandardCharsets.US_ASCII);
        System.arraycopy(name, 0, header, 0, name.length);
        final byte[] size = "00000000010".getBytes(StandardCharsets.US_ASCII);
        System.arraycopy(size, 0, header, 124, size.length);
        Arrays.fill(header, 148, 156, (byte) ' ');
        header[156] = '0';
        int checksum = 0;
        for (final byte value: header) checksum += value & 255;
        final byte[] field = String.format(Locale.ROOT, "%06o\0 ", checksum).getBytes(StandardCharsets.US_ASCII);
        System.arraycopy(field, 0, header, 148, field.length);
        if (corrupt) header[0] ^= 1;
        final var bytes = new ByteArrayOutputStream();
        try (final var xz = new XZOutputStream(bytes, new LZMA2Options(1))) {
            xz.write(header);
            xz.write("verified".getBytes(StandardCharsets.UTF_8));
            xz.write(new byte[504 + 1024]);
        }
        return bytes.toByteArray();
    }

    private static Path install(final Path directory, final Fixture fixture) throws IOException {
        return NativeArchive.install("FFmpeg", directory, fixture.version(), fixture.libraries(), new ByteArrayInputStream(fixture.archive()));
    }

    // AN ARCHIVE THAT FAILS ON ITS FIRST READ: AN INSTALL THAT RETURNS WITH IT EXTRACTED NOTHING
    private static InputStream unreadable() {
        return new InputStream() {
            @Override public int read() throws IOException { throw new IOException("Interrupted"); }
        };
    }

    // AN FFmpeg ARCHIVE (A ZIP IN ONE XZ STREAM) WITH files PLUS THE version.cfg THE REAL ONES CARRY, AND ONE DIGEST PER LIBRARY
    private static Fixture fixture(final String version, final Map<String, String> files) throws Exception {
        final var output = new ByteArrayOutputStream();
        final var hashes = new LinkedHashMap<String, String>();
        try (final var zip = new ZipOutputStream(new XZOutputStream(output, new LZMA2Options()))) {
            for (final var file: files.entrySet()) {
                final byte[] data = file.getValue().getBytes(StandardCharsets.UTF_8);
                hashes.put(file.getKey(), HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(data)));
                zip.putNextEntry(new ZipEntry(file.getKey()));
                zip.write(data);
                zip.closeEntry();
            }
            zip.putNextEntry(new ZipEntry("version.cfg"));
            zip.write(version.getBytes(StandardCharsets.UTF_8));
            zip.closeEntry();
        }
        return new Fixture(version, output.toByteArray(), hashes);
    }

    // NESTED TYPES
    @Nested
    @DisplayName("Checksums and trust pins")
    class Integrity {
        @Test
        @DisplayName("A yt-dlp checksum must exist, be valid and be unique; a release needs a digest and HTTPS")
        void checksumMustExistBeValidAndUnique() throws Exception {
            final String hash = "a".repeat(64);
            assertEquals(hash, YtDlpBinary.checksum(hash.toUpperCase() + " *yt-dlp.exe\n", "yt-dlp.exe"));
            assertThrows(IOException.class, () -> YtDlpBinary.checksum(hash + " other", "yt-dlp.exe"));
            assertThrows(IOException.class, () -> YtDlpBinary.checksum("garbage yt-dlp.exe", "yt-dlp.exe"));
            assertThrows(IOException.class, () -> YtDlpBinary.checksum(hash + " yt-dlp.exe\n" + hash + " yt-dlp.exe", "yt-dlp.exe"));
            assertThrows(IllegalArgumentException.class, () -> new ExecutableBinary.Release("v1", URI.create("https://example.com/a"), null));
            assertThrows(IllegalArgumentException.class, () -> new ExecutableBinary.Release("v1", URI.create("http://example.com/a"), hash));
        }

        @Test
        @DisplayName("The BotGuard trust pins cover only the reviewed release")
        void trustPinsCoverOnlyReviewedRelease() throws Exception {
            final var pins = new Properties();
            try (final var input = this.getClass().getResourceAsStream("/META-INF/botguard-pins.properties")) {
                assertNotNull(input, "the BotGuard trust pins are bundled");
                pins.load(input);
            }
            assertEquals("v0.1.2", pins.getProperty("version"));
            for (final String platform: new String[] { "windows-x86_64", "linux-x86_64", "linux-aarch64", "macos-x86_64", "macos-aarch64" }) {
                assertEquals(64, IOTool.requireSha256(pins.getProperty(platform + ".sha256")).length());
                assertTrue(pins.getProperty(platform + ".url").startsWith("https://codeberg.org/ThetaDev/rustypipe-botguard/releases/download/v0.1.2/"));
            }
        }
    }

    @Nested
    @DisplayName("FFmpeg installs")
    class Installs {
        @TempDir Path directory;

        @Test
        @DisplayName("An install lands in the folder of its version, and the next start keeps it without reading the archive")
        void nextStartKeepsTheInstall() throws Exception {
            final var fixture = fixture("9.0.3-1.5.14", Map.of("native.dll", "native", "glue.dll", "glue"));
            final Path installed = install(this.directory, fixture);
            assertEquals(this.directory.resolve("9.0.3-1.5.14"), installed);
            assertEquals("native", Files.readString(installed.resolve("native.dll")));
            assertEquals("glue", Files.readString(installed.resolve("glue.dll")));
            try (final var files = Files.list(installed)) {
                assertEquals(Set.of("native.dll", "glue.dll", "usage.date"), files.map(file -> file.getFileName().toString()).collect(Collectors.toSet()));
            }
            assertEquals(installed, NativeArchive.install("FFmpeg", this.directory, fixture.version(), fixture.libraries(), unreadable()));
        }

        @Test
        @DisplayName("A platform without an archive in the manifest is refused by its name and creates no folder")
        void platformWithoutAnArchiveIsRefused() {
            final Path folder = this.directory.resolve("ffmpeg");
            final String arch = System.setProperty("os.arch", "riscv64");
            try {
                final IOException failure = assertThrows(IOException.class, () -> FFmpegBinaries.start(folder));
                assertEquals("(wm_err:9010) Failed to install FFmpeg due to no build for " + IOTool.platform(), failure.getMessage());
                assertFalse(Files.exists(folder), "a refused platform left a folder");
            } finally {
                System.setProperty("os.arch", arch);
            }
        }

        @Test
        @DisplayName("A broken or missing native is extracted again and a file the manifest does not name is deleted")
        void brokenInstallIsRepaired() throws Exception {
            final var fixture = fixture("9.0.3-1.5.14", Map.of("native.dll", "native", "glue.dll", "glue"));
            final Path installed = install(this.directory, fixture);
            Files.writeString(installed.resolve("native.dll"), "broken");
            Files.delete(installed.resolve("glue.dll"));
            Files.writeString(installed.resolve("planted.dll"), "stranger");
            Files.writeString(Files.createDirectory(installed.resolve("folder")).resolve("nested.dll"), "stranger");
            assertEquals(installed, install(this.directory, fixture));
            assertEquals("native", Files.readString(installed.resolve("native.dll")));
            assertEquals("glue", Files.readString(installed.resolve("glue.dll")));
            assertFalse(Files.exists(installed.resolve("planted.dll")), "the stranger file stayed");
            assertFalse(Files.exists(installed.resolve("folder")), "the stranger folder stayed");
        }

        @Test
        @DisplayName("Another version installs next to the one that was there")
        void versionsLiveSideBySide() throws Exception {
            final Path first = install(this.directory, fixture("9.0.3-1.5.14", Map.of("native.dll", "one")));
            final Path second = install(this.directory, fixture("9.1.0-1.5.14", Map.of("native.dll", "two")));
            assertNotEquals(first, second);
            assertEquals("one", Files.readString(first.resolve("native.dll")));
            assertEquals("two", Files.readString(second.resolve("native.dll")));
        }

        @Test
        @DisplayName("An interrupted or forged archive leaves no native behind, keeps the other installs and the next start completes it")
        void failedInstallLeavesNoNative() throws Exception {
            final Path previous = install(this.directory, fixture("9.0.2-1.5.14", Map.of("native.dll", "previous")));
            final var fixture = fixture("9.0.3-1.5.14", Map.of("native.dll", "native"));
            assertThrows(IOException.class, () -> NativeArchive.install("FFmpeg", this.directory, fixture.version(), fixture.libraries(), unreadable()));
            // SAME NAME, OTHER BYTES: THE DIGEST OF THE MANIFEST REFUSES THE NATIVE
            final var forged = fixture("9.0.3-1.5.14", Map.of("native.dll", "forged"));
            final IOException refused = assertThrows(IOException.class, () -> NativeArchive.install("FFmpeg", this.directory, fixture.version(), fixture.libraries(), new ByteArrayInputStream(forged.archive())));
            assertTrue(refused.getMessage().startsWith("(wm_err:0149)"), refused.getMessage());
            try (final var files = Files.list(this.directory.resolve("9.0.3-1.5.14"))) {
                assertEquals(List.of(), files.toList(), "a failed install left files");
            }
            assertEquals("previous", Files.readString(previous.resolve("native.dll")));
            assertEquals("native", Files.readString(install(this.directory, fixture).resolve("native.dll")));
        }

        @Test
        @DisplayName("An archive without a native of the manifest, an entry that climbs out or a version that names no folder installs nothing")
        void archiveAndVersionFailClosed() throws Exception {
            final var good = fixture("v1", Map.of("native.dll", "native"));
            // THE ENTRY WOULD LAND IN directory ITSELF, OUT OF THE FOLDER OF ITS VERSION
            final var unsafe = fixture("v1", Map.of("../escape", "bad"));
            final IOException incomplete = assertThrows(IOException.class, () -> NativeArchive.install("FFmpeg", this.directory, "v1", good.libraries(), new ByteArrayInputStream(unsafe.archive())));
            assertTrue(incomplete.getMessage().startsWith("(wm_err:9026)"), incomplete.getMessage());
            assertFalse(Files.exists(this.directory.resolve("escape")), "the entry escaped its folder");
            assertFalse(Files.exists(this.directory.resolve("v1").resolve("native.dll")));
            for (final String version: new String[] { "../up", "a/b", "", ".hidden" }) {
                final IOException invalid = assertThrows(IOException.class, () -> NativeArchive.install("FFmpeg", this.directory, version, good.libraries(), new ByteArrayInputStream(good.archive())));
                assertTrue(invalid.getMessage().startsWith("(wm_err:9023)"), invalid.getMessage());
            }
        }

        @Test
        @DisplayName("An archive that is no XZ stream, as the plain ZIP of 3.0.4, installs nothing")
        void plainZipInstallsNothing() throws Exception {
            final var fixture = fixture("9.0.3-1.5.14", Map.of("native.dll", "native"));
            final byte[] zip;
            try (final var input = new XZInputStream(new ByteArrayInputStream(fixture.archive()))) { zip = input.readAllBytes(); }
            assertThrows(XZFormatException.class, () -> NativeArchive.install("FFmpeg", this.directory, fixture.version(), fixture.libraries(), new ByteArrayInputStream(zip)));
            try (final var files = Files.list(this.directory.resolve("9.0.3-1.5.14"))) {
                assertEquals(List.of(), files.toList(), "a plain ZIP installed files");
            }
        }

        @Test
        @DisplayName("Every start dates its install, and the installs without a start in 30 days or without a date are deleted")
        void unusedInstallsAreDeleted() throws Exception {
            final var recent = fixture("9.0.2-1.5.14", Map.of("native.dll", "recent"));
            final Path old = install(this.directory, fixture("9.0.1-1.5.14", Map.of("native.dll", "old")));
            final Instant before = Instant.now();
            final Path kept = install(this.directory, recent);
            final Instant dated = Instant.parse(Files.readString(kept.resolve("usage.date")));
            assertFalse(dated.isBefore(before) || dated.isAfter(Instant.now()), "the start did not date its install");

            Files.writeString(old.resolve("usage.date"), Instant.now().minus(31, ChronoUnit.DAYS).toString());
            Files.writeString(kept.resolve("usage.date"), Instant.now().minus(29, ChronoUnit.DAYS).toString());
            // WHAT 3.0.4 AND OLDER LEFT BEHIND: UNDATED install-* GENERATIONS AND THEIR current POINTER
            final Path legacy = Files.createDirectory(this.directory.resolve("install-4985273749580377714"));
            Files.writeString(legacy.resolve("native.dll"), "legacy");
            Files.writeString(this.directory.resolve("current"), legacy.getFileName().toString());
            final Path undated = Files.createDirectory(this.directory.resolve("8.1.2-1.5.14"));
            Files.writeString(undated.resolve("usage.date"), "not a date");

            final Path current = install(this.directory, fixture("9.0.3-1.5.14", Map.of("native.dll", "current")));
            assertFalse(Files.exists(old), "an install without a start in 31 days stayed");
            assertTrue(Files.exists(kept), "an install started 29 days ago was deleted");
            assertFalse(Files.exists(legacy), "an undated generation stayed");
            assertFalse(Files.exists(this.directory.resolve("current")), "the pointer of the old layout stayed");
            assertFalse(Files.exists(undated), "an install with an unreadable date stayed");

            // THE START OF THE OLDER VERSION DATES IT AGAIN AND SPARES THE ONE STARTED A MOMENT AGO
            final Instant restart = Instant.now();
            install(this.directory, recent);
            assertFalse(Instant.parse(Files.readString(kept.resolve("usage.date"))).isBefore(restart), "the start did not date its install again");
            assertTrue(Files.exists(current), "an install started a moment ago was deleted");
        }

        @Test
        @EnabledOnOs(OS.WINDOWS)
        @DisplayName("An install whose library a process holds stays whole and its natives are never replaced")
        void installInUseStaysWhole() throws Exception {
            final var fixture = fixture("9.0.2-1.5.14", Map.of("native.dll", "native", "glue.dll", "glue"));
            final var other = fixture("9.0.3-1.5.14", Map.of("native.dll", "other"));
            final Path held = install(this.directory, fixture);
            Files.writeString(held.resolve("usage.date"), Instant.EPOCH.toString());
            // THE SHARING OF A LOADED LIBRARY: ANYONE MAY READ IT, NOBODY MAY WRITE OR DELETE IT. ITS OPTIONS LIVE IN A JDK ENUM
            // OUTSIDE THE PUBLIC API, READ BY NAME BECAUSE JAVAC WARNS ABOUT ITS IMPORT
            final OpenOption[] loaded = Arrays.stream(Class.forName("com.sun.nio.file.ExtendedOpenOption").getEnumConstants())
                    .filter(option -> option.toString().equals("NOSHARE_WRITE") || option.toString().equals("NOSHARE_DELETE"))
                    .map(OpenOption.class::cast).toArray(OpenOption[]::new);
            assertEquals(2, loaded.length, "the JDK lost its sharing options");
            try (final var library = FileChannel.open(held.resolve("native.dll"), loaded)) {
                install(this.directory, other);
                try (final var files = Files.list(held)) {
                    assertEquals(3, files.count(), "the install in use lost files");
                }
                // A BUILD WITH OTHER BYTES UNDER THE SAME VERSION CANNOT TAKE THE PLACE OF THE LOADED NATIVE
                final var rebuilt = fixture("9.0.2-1.5.14", Map.of("native.dll", "rebuilt", "glue.dll", "glue"));
                final IOException refused = assertThrows(IOException.class, () -> install(this.directory, rebuilt));
                assertTrue(refused.getMessage().startsWith("(wm_err:9025)"), refused.getMessage());
                assertEquals("native", Files.readString(held.resolve("native.dll")));
            }
            // ONCE RELEASED, THE NEXT START OF ANOTHER VERSION DELETES IT
            install(this.directory, other);
            assertFalse(Files.exists(held), "the released install stayed");
        }
    }

    @Nested
    @DisplayName("ISPC natives")
    class ISPCNatives {
        @TempDir Path directory;

        @Test
        @DisplayName("Every ISPC archive of the jar installs its library and its JNI glue")
        void bundledArchivesInstall() throws Exception {
            int bundled = 0;
            for (final String platform: new String[] { "linux", "linux-arm64", "macos", "macos-arm64", "windows" }) {
                final var manifest = new Properties();
                try (final var input = ISPCBinaries.class.getResourceAsStream("/META-INF/ispc-" + platform + ".properties")) {
                    if (input == null) continue;
                    manifest.load(input);
                }
                bundled++;
                final Path installed = NativeArchive.install("ISPC", this.directory, manifest, platform, "/libs/ispc-" + platform + ".zip.xz");
                assertEquals(this.directory.resolve(manifest.getProperty("version") + "-" + platform), installed);
                final Set<String> expected = switch (platform) {
                    case "windows" -> Set.of("ispc_texcomp.dll", "jniISPC.dll", "usage.date");
                    case "macos", "macos-arm64" -> Set.of("libispc_texcomp.dylib", "libjniISPC.dylib", "usage.date");
                    default -> Set.of("libispc_texcomp.so", "libjniISPC.so", "usage.date");
                };
                try (final var files = Files.list(installed)) {
                    assertEquals(expected, files.map(file -> file.getFileName().toString()).collect(Collectors.toSet()));
                }
            }
            assumeTrue(bundled > 0, "This build has no ISPC natives, tools/BuildISPC.ps1 compiles them");
        }

        @Test
        @DisplayName("A jar without natives for this platform answers null and creates no folder, any other installs them")
        void startFollowsTheJar() throws Exception {
            final boolean bundled = ISPCBinaries.class.getResource("/META-INF/ispc-" + IOTool.platformClassifier() + ".properties") != null;
            final Path folder = this.directory.resolve("ispc");
            final Path installed = ISPCBinaries.start(folder);
            assertEquals(bundled, installed != null);
            assertEquals(bundled, Files.exists(folder));
            if (bundled) assertTrue(Files.isRegularFile(installed.resolve(System.mapLibraryName("jniISPC"))), "the JNI glue is missing");
        }

        @Test
        @DisplayName("A manifest without natives of the platform, with a native that climbs out or without its archive installs nothing")
        void brokenManifestInstallsNothing() {
            final var manifest = new Properties();
            manifest.setProperty("version", "1.0.0");
            manifest.setProperty("linux.native.libjniISPC.so.sha256", "a".repeat(64));
            final IOException empty = assertThrows(IOException.class, () -> NativeArchive.install("ISPC", this.directory, manifest, "windows", "/libs/missing.zip.xz"));
            assertTrue(empty.getMessage().startsWith("(wm_err:9021)"), empty.getMessage());
            final IOException missing = assertThrows(IOException.class, () -> NativeArchive.install("ISPC", this.directory, manifest, "linux", "/libs/missing.zip.xz"));
            assertTrue(missing.getMessage().startsWith("(wm_err:9022)"), missing.getMessage());
            manifest.setProperty("linux.native.../escape.so.sha256", "a".repeat(64));
            final IOException unsafe = assertThrows(IOException.class, () -> NativeArchive.install("ISPC", this.directory, manifest, "linux", "/libs/missing.zip.xz"));
            assertTrue(unsafe.getMessage().startsWith("(wm_err:9020)"), unsafe.getMessage());
            assertFalse(Files.exists(this.directory.resolve("1.0.0-linux")), "a broken manifest created its folder");
        }
    }

    @Nested
    @DisplayName("BotGuard archives")
    class BotGuardArchives {
        @TempDir Path directory;

        @Test
        @DisplayName("A BotGuard ZIP must contain the expected executable")
        void botguardZipMustContainExpectedExecutable() throws Exception {
            // THE ZIP INSIDE THE XZ STREAM OF AN FFmpeg FIXTURE, WHOSE ONLY ENTRY CLIMBS OUT
            final var wrong = fixture("unused", Map.of("../rustypipe-botguard.exe", "bad"));
            final byte[] zip;
            try (final var input = new XZInputStream(new ByteArrayInputStream(wrong.archive()))) { zip = input.readAllBytes(); }
            final Path archive = Files.write(this.directory.resolve("archive.zip"), zip);
            assertThrows(IOException.class, () -> BotGuardBinary.extract(archive, this.directory.resolve("binary"), "rustypipe-botguard.exe"));
            assertFalse(Files.exists(this.directory.resolve("binary")));
        }

        @Test
        @DisplayName("A BotGuard TAR header is checked before the executable is written")
        void botguardTarChecksHeaderBeforeWritingExecutable() throws Exception {
            final Path archive = Files.write(this.directory.resolve("botguard.tar.xz"), tar(false));
            final Path binary = this.directory.resolve("binary");
            BotGuardBinary.extract(archive, binary, "rustypipe-botguard");
            assertEquals("verified", Files.readString(binary));
            Files.write(archive, tar(true));
            assertThrows(IOException.class, () -> BotGuardBinary.extract(archive, this.directory.resolve("bad"), "rustypipe-botguard"));
            assertFalse(Files.exists(this.directory.resolve("bad")));
        }

        @Test
        @DisplayName("A BotGuard TAR is drained so its XZ footer gets validated")
        void botguardTarDrainsAndValidatesXzFooter() throws Exception {
            final byte[] bytes = tar(false);
            final Path archive = Files.write(this.directory.resolve("truncated.tar.xz"), Arrays.copyOf(bytes, bytes.length - 8));
            assertThrows(IOException.class, () -> BotGuardBinary.extract(archive, this.directory.resolve("partial"), "rustypipe-botguard"));
        }
    }

    @Nested
    @DisplayName("Executables")
    class Executables {
        @TempDir Path directory;

        @Test
        @DisplayName("An executable override still requires a WaterMedia session")
        void executableOverrideRequiresWaterMediaSession() throws Exception {
            final String property = "watermedia.ytdlp.binary";
            final String previous = System.getProperty(property);
            try {
                System.setProperty(property, Files.writeString(this.directory.resolve("override"), "host").toString());
                // NO WaterMedia LOAD IN THIS JVM, SO BINARIES PUBLISHED NO CACHE DIRECTORY
                final IOException failure = assertThrows(IOException.class, () -> new YtDlpBinary().executable());
                assertEquals("(wm_err:9001) Failed to find the " + WaterMediaBinaries.YTDLP_ID + " folder due to WaterMedia not being started", failure.getMessage());
            } finally {
                if (previous == null) System.clearProperty(property);
                else System.setProperty(property, previous);
            }
        }

        @Test
        @DisplayName("Extraction dispatches by binary type")
        void executableExtractionDispatchesByBinaryType() throws Exception {
            final ExecutableBinary ytdlp = new YtDlpBinary();
            final ExecutableBinary botguard = new BotGuardBinary();
            assertNotNull(ytdlp.name, "yt-dlp ships for " + IOTool.platform());
            assumeTrue(botguard.name != null, "BotGuard has no build for " + IOTool.platform());

            final Path ytdlpArchive = Files.writeString(this.directory.resolve("yt-dlp-download"), "direct executable");
            final Path ytdlpExecutable = this.directory.resolve(ytdlp.name);
            ytdlp.extract(ytdlpArchive, ytdlpExecutable);
            assertFalse(Files.exists(ytdlpArchive));
            assertEquals("direct executable", Files.readString(ytdlpExecutable));

            final Path botguardArchive = this.directory.resolve("botguard-download");
            if (botguard.name.endsWith(".exe")) {
                try (final var output = new ZipOutputStream(Files.newOutputStream(botguardArchive))) {
                    output.putNextEntry(new ZipEntry(botguard.name));
                    output.write("verified".getBytes(StandardCharsets.UTF_8));
                    output.closeEntry();
                }
            } else {
                Files.write(botguardArchive, tar(false));
            }
            final Path botguardExecutable = this.directory.resolve(botguard.name);
            botguard.extract(botguardArchive, botguardExecutable);
            assertEquals("verified", Files.readString(botguardExecutable));
            // THE DEFAULT extract MOVES THE DOWNLOAD; BOTGUARD UNPACKS IT AND LEAVES THE ARCHIVE TO ITS STAGE
            assertTrue(Files.isRegularFile(botguardArchive), "the BotGuard archive stays");
        }

        @Test
        @DisplayName("The executable cache uses the pinned release, survives an offline lookup and drops the generations behind it")
        void executableCacheUsesPinnedReleaseAndSurvivesOfflineLookup() throws Exception {
            final YtDlpBinary ytdlp = new YtDlpBinary();
            final BotGuardBinary botguard = new BotGuardBinary();
            assertNotNull(ytdlp.name, "yt-dlp ships for " + IOTool.platform());
            assumeTrue(botguard.name != null, "BotGuard has no build for " + IOTool.platform());
            final Path ytdlpDir = Files.createDirectory(this.directory.resolve("yt-dlp"));
            final Path botguardDir = Files.createDirectory(this.directory.resolve("botguard"));
            final Path ytdlpFile = cachedExecutable(ytdlpDir, ytdlp.name,
                    new ExecutableBinary.Release("offline", URI.create("https://offline.invalid/yt-dlp"), "a".repeat(64)));
            final Path botguardFile = cachedExecutable(botguardDir, botguard.name, botguard.latest());
            // WHAT EARLIER RELEASES LEFT NEXT TO THE CURRENT GENERATION, AND THE SNAPSHOTS THAT ARE NO GENERATION
            final Path stale = Files.writeString(Files.createDirectory(ytdlpDir.resolve("install-1234")).resolve(ytdlp.name), "older release");
            final Path snapshot = Files.writeString(Files.createDirectory(botguardDir.resolve("snapshots")).resolve("kept.bin"), "snapshot");
            Files.createDirectory(botguardDir.resolve("install-5678"));
            final Field paths = WaterMediaBinaries.class.getDeclaredField("paths");
            paths.setAccessible(true);
            final Object previousPaths = paths.get(null);
            final String previousYtdlp = System.getProperty("watermedia.ytdlp.binary");
            final String previousBotguard = System.getProperty("watermedia.botguard.binary");
            final ProxySelector previousProxy = ProxySelector.getDefault();
            final AtomicInteger lookups = new AtomicInteger();
            try {
                paths.set(null, Map.of(WaterMediaBinaries.YTDLP_ID, ytdlpDir, WaterMediaBinaries.BOTGUARD_ID, botguardDir));
                System.clearProperty("watermedia.ytdlp.binary");
                System.clearProperty("watermedia.botguard.binary");
                // EVERY CONNECTION FAILS, AS ON A HOST WITHOUT NETWORK, AND IS COUNTED
                ProxySelector.setDefault(new ProxySelector() {
                    @Override public List<Proxy> select(final URI uri) {
                        lookups.incrementAndGet();
                        throw new IllegalStateException("Network disabled for executable cache test");
                    }
                    @Override public void connectFailed(final URI uri, final SocketAddress address, final IOException failure) {}
                });
                // BOTGUARD'S RELEASE IS PINNED IN ITS OWN JAR, SO ITS CACHE MATCHES WITHOUT ANY LOOKUP
                assertEquals(botguardFile, botguard.executable());
                assertEquals(botguardFile, botguard.executable());
                assertEquals(0, lookups.get(), "BotGuard looked its release up");
                // YT-DLP ASKS GITHUB FOR ITS LATEST RELEASE; THE FAILED LOOKUP KEEPS THE VERIFIED CACHE
                assertEquals(ytdlpFile, ytdlp.executable());
                assertTrue(lookups.get() > 0, "the yt-dlp release lookup was attempted");
                assertEquals(ytdlpFile, ytdlp.executable());
                assertEquals(ytdlpFile.getParent(), IOTool.currentGeneration(ytdlpDir));
                assertEquals(botguardFile.getParent(), IOTool.currentGeneration(botguardDir));
                assertFalse(Files.exists(stale.getParent()), "a yt-dlp generation behind the current one stayed");
                assertFalse(Files.exists(botguardDir.resolve("install-5678")), "a BotGuard generation behind the current one stayed");
                assertTrue(Files.isRegularFile(snapshot), "the BotGuard snapshots were deleted");
            } finally {
                ProxySelector.setDefault(previousProxy);
                paths.set(null, previousPaths);
                if (previousYtdlp == null) System.clearProperty("watermedia.ytdlp.binary");
                else System.setProperty("watermedia.ytdlp.binary", previousYtdlp);
                if (previousBotguard == null) System.clearProperty("watermedia.botguard.binary");
                else System.setProperty("watermedia.botguard.binary", previousBotguard);
            }
        }
    }

    private record Fixture(String version, byte[] archive, Map<String, String> libraries) {}
}
