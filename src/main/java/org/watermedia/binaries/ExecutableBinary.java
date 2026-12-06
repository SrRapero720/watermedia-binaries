package org.watermedia.binaries;

import org.apache.logging.log4j.Marker;
import org.apache.logging.log4j.MarkerManager;
import org.watermedia.api.util.NetRequest;
import org.watermedia.tools.DataTool;
import org.watermedia.tools.IOTool;

import java.io.IOException;
import java.net.URI;
import java.nio.channels.FileChannel;
import java.nio.file.DirectoryIteratorException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.Properties;

// PROVISIONS ONE DOWNLOADED EXECUTABLE PER PLATFORM INTO A VERIFIED, GENERATION-PUBLISHED INSTALL DIRECTORY
abstract sealed class ExecutableBinary permits YtDlpBinary, BotGuardBinary {
    private static final Marker IT = MarkerManager.getMarker(ExecutableBinary.class.getSimpleName());

    final String id;
    final String name;
    private final String override;
    // THE LAST VERIFIED EXECUTABLE OF THIS RESOLVER WITH ITS INSTALL ROOT AND DIGEST; IT IS RE-HASHED ON EVERY REUSE
    private Path ready;
    private Path readyRoot;
    private String readyHash;

    ExecutableBinary(final String id, final String name, final String override) {
        this.id = id;
        this.name = name;
        this.override = override;
    }

    /** Resolves a verified executable, installing a release only after its checksum matches. */
    public final synchronized Path executable() throws IOException {
        final Path directory = WaterMediaBinaries.binaryDir(this.id);

        // A SYSTEM-PROPERTY OVERRIDE WINS OVER ANY INSTALL
        final String configured = System.getProperty(this.override);
        if (configured != null && !configured.isBlank()) {
            final Path file = Path.of(configured).toAbsolutePath().normalize();
            IOTool.makeExecutable(file);
            return file;
        }
        if (this.name == null) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_EXECUTABLE_PLATFORM) + "Failed to find the " + this.id + " executable due to no build for " + IOTool.platform());

        // THE EXECUTABLE THIS RESOLVER ALREADY RETURNED ONLY GETS ITS DIGEST CHECKED AGAIN
        if (this.ready != null && directory.equals(this.readyRoot)) {
            IOTool.verifySha256(this.ready, this.readyHash);
            return this.ready;
        }

        // JAVA FILE LOCKS REJECT OVERLAPPING LOCKS IN ONE JVM; THE MONITOR COVERS SEPARATE RESOLVERS
        synchronized (ExecutableBinary.class) {
            Files.createDirectories(directory);
            try (final var channel = FileChannel.open(directory.resolve(".install.lock"), StandardOpenOption.CREATE, StandardOpenOption.WRITE);
                 final var lock = channel.lock()) {
                // THE INSTALLED RELEASE, WHEN ITS RECORD AND ITS EXECUTABLE ARE INTACT
                Path generation = IOTool.currentGeneration(directory);
                final Properties cached = generation == null ? null : this.record(generation);

                // THE RELEASE TO RUN: WITHOUT AN ANSWER THE INSTALLED ONE STAYS
                Release release = null;
                try {
                    release = this.latest();
                } catch (final IOException e) {
                    // A LOCAL TRUST-PIN ERROR MUST FAIL CLOSED; ONLY REMOTE UPDATE LOOKUPS MAY USE THE CACHE
                    if (cached == null || this instanceof BotGuardBinary) throw e;
                    WaterMediaBinaries.LOGGER.warn(IT, "Failed to check {} updates, keeping the verified release {}", this.id, cached.getProperty("version"), e);
                }
                final boolean latest = cached != null && (release == null || (release.sha256().equals(cached.getProperty("archive.sha256"))
                        && release.version().equals(cached.getProperty("version")) && release.url().toString().equals(cached.getProperty("origin"))));
                String hash = latest ? cached.getProperty("executable.sha256") : null;
                if (latest) WaterMediaBinaries.LOGGER.debug(IT, "Using the installed {} {}", this.id, cached.getProperty("version"));

                // ANOTHER RELEASE IS DOWNLOADED, VERIFIED AND EXTRACTED INTO A STAGE THAT BECOMES THE CURRENT GENERATION
                if (!latest) {
                    WaterMediaBinaries.LOGGER.info(IT, "Installing {} {} from {}", this.id, release.version(), release.url());
                    final Path stage = Files.createTempDirectory(directory, "install-");
                    try {
                        final Path archive = stage.resolve("download");
                        // FIXED LIMITS, INDEPENDENT OF THE USER'S NETWORK SETTINGS: A ZERO REDIRECT CAP WOULD BREAK EVERY GITHUB ASSET
                        try (final NetRequest request = new NetRequest(release.url()).httpsOnly().maxBytes(512L << 20).deadline(180_000L)
                                .maxRedirects(8).connectTimeout(15_000).readTimeout(15_000).send()) {
                            request.download(archive, release.sha256());
                        }
                        final Path binary = stage.resolve(this.name);
                        this.extract(archive, binary);
                        Files.deleteIfExists(archive);
                        IOTool.makeExecutable(binary);
                        hash = IOTool.sha256(binary);

                        final var record = new Properties();
                        record.setProperty("version", release.version());
                        record.setProperty("origin", release.url().toString());
                        record.setProperty("platform", IOTool.platform());
                        record.setProperty("archive.sha256", release.sha256());
                        record.setProperty("executable.sha256", hash);
                        try (final var output = Files.newOutputStream(stage.resolve("installed.properties"))) {
                            record.store(output, "VERIFIED NATIVE INSTALLATION");
                        }
                        IOTool.publishGeneration(directory, stage);
                        generation = stage;
                    } finally {
                        // A STAGE THAT NEVER GOT PUBLISHED LEAVES NOTHING BEHIND
                        if (!stage.equals(generation)) IOTool.deleteTree(stage);
                    }
                }

                // THE GENERATIONS BEHIND THE CURRENT ONE ARE DELETED, UNLESS THEIR EXECUTABLE STILL RUNS
                try (final var entries = Files.newDirectoryStream(directory, "install-*")) {
                    for (final Path entry: entries)
                        if (!entry.getFileName().equals(generation.getFileName())) WaterMediaBinaries.sweep(entry);
                } catch (final IOException | DirectoryIteratorException e) {
                    WaterMediaBinaries.LOGGER.warn(IT, "Failed to look for old {} installs in {}", this.id, directory, e);
                }

                final Path binary = generation.resolve(this.name);
                IOTool.makeExecutable(binary);
                this.readyHash = hash;
                this.readyRoot = directory;
                return this.ready = binary;
            }
        }
    }

    // INTERNAL API
    /** Returns the release this platform should run. */
    protected abstract Release latest() throws IOException;

    /** Turns the verified download into the executable; by default the download is the executable itself. */
    protected void extract(final Path archive, final Path executable) throws IOException {
        Files.move(archive, executable);
    }

    // HELPERS
    // THE RECORD OF AN INSTALLED GENERATION, OR NULL UNLESS IT IS INTACT, MATCHES ITS EXECUTABLE AND WAS MADE FOR THIS PLATFORM
    private Properties record(final Path generation) {
        final Path file = generation.resolve("installed.properties");
        if (!Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS)) return null;
        final var record = new Properties();
        try (final var input = Files.newInputStream(file)) {
            record.load(input);
            IOTool.verifySha256(generation.resolve(this.name), record.getProperty("executable.sha256"));
            IOTool.requireSha256(record.getProperty("archive.sha256"));
        } catch (final IOException | IllegalArgumentException e) {
            return null;
        }
        return IOTool.platform().equals(record.getProperty("platform")) ? record : null;
    }

    // NESTED TYPES
    // A RELEASE TO INSTALL: ITS VERSION, ITS HTTPS ORIGIN WITHOUT CREDENTIALS AND THE ARCHIVE'S SHA-256
    protected record Release(String version, URI url, String sha256) {
        protected Release {
            if (version == null || version.isBlank())
                throw new IllegalArgumentException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_EXECUTABLE_RELEASE_VERSION) + "Failed to read the release due to empty version");
            try {
                sha256 = IOTool.requireSha256(sha256);
            } catch (final IOException e) {
                throw new IllegalArgumentException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_EXECUTABLE_RELEASE_DIGEST) + "Failed to read the release due to invalid SHA-256", e);
            }
            if (!"https".equalsIgnoreCase(url.getScheme()) || url.getHost() == null || url.getUserInfo() != null)
                throw new IllegalArgumentException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_EXECUTABLE_RELEASE_URL) + "Failed to read the release due to URL without HTTPS or with credentials");
        }
    }
}
