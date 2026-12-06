package org.watermedia.binaries;

import com.google.gson.JsonObject;
import org.watermedia.api.util.NetRequest;
import org.watermedia.tools.DataTool;
import org.watermedia.tools.IOTool;
import org.watermedia.tools.JSONTool;

import java.io.IOException;
import java.net.URI;

/** Lazily installs the latest yt-dlp frozen executable using its publisher-provided SHA-256. */
public final class YtDlpBinary extends ExecutableBinary {
    private static final URI API = URI.create("https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest");

    public YtDlpBinary() {
        super(WaterMediaBinaries.YTDLP_ID, switch (IOTool.platform()) {
            case "windows-x86_64" -> "yt-dlp.exe";
            case "windows-aarch64" -> "yt-dlp_arm64.exe";
            case "linux-x86_64" -> "yt-dlp_linux";
            case "linux-aarch64" -> "yt-dlp_linux_aarch64";
            case "macos-x86_64", "macos-aarch64" -> "yt-dlp_macos";
            default -> null;
        }, "watermedia.ytdlp.binary");
    }

    // INTERNAL API
    @Override
    protected Release latest() throws IOException {
        try {
            final JsonObject release = JSONTool.parse(fetch(API), JsonObject.class);
            final String version = release.get("tag_name").getAsString();
            JsonObject binary = null;
            URI checksums = null;
            for (final var value: release.getAsJsonArray("assets")) {
                final var asset = value.getAsJsonObject();
                final String name = asset.get("name").getAsString();
                if (this.name.equals(name)) binary = asset;
                else if ("SHA2-256SUMS".equals(name)) checksums = URI.create(asset.get("browser_download_url").getAsString());
            }
            if (binary == null || checksums == null)
                throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_YTDLP_ASSETS) + "Failed to read the yt-dlp release " + version + " due to missing " + this.name + " or SHA2-256SUMS");
            final String expected = checksum(fetch(checksums), this.name);
            // GITHUB'S OWN ASSET DIGEST, WHEN PRESENT, MUST AGREE WITH THE PUBLISHED SHA2-256SUMS
            if (binary.has("digest") && !binary.get("digest").isJsonNull()
                    && !binary.get("digest").getAsString().equalsIgnoreCase("sha256:" + expected))
                throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_YTDLP_DIGEST) + "Failed to read the yt-dlp release " + version + " due to an asset digest that disagrees with SHA2-256SUMS");
            return new Release(version, URI.create(binary.get("browser_download_url").getAsString()), expected);
        } catch (final RuntimeException e) {
            throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_YTDLP_METADATA) + "Failed to read the yt-dlp release due to invalid metadata", e);
        }
    }

    // UTILITY
    // BOUNDED HTTPS TEXT WITH FIXED LIMITS, INDEPENDENT OF THE USER'S NETWORK SETTINGS: EVERY HOP MUST BE HTTPS
    private static String fetch(final URI uri) throws IOException {
        try (final NetRequest request = new NetRequest(uri).httpsOnly().maxBytes(2L << 20).deadline(180_000L)
                .maxRedirects(8).connectTimeout(15_000).readTimeout(15_000).send()) {
            if (request.statusCode() != 200) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_YTDLP_STATUS) + "Failed to read the yt-dlp release due to HTTP " + request.statusCode() + ": " + uri);
            return request.text();
        }
    }

    // THE SHA-256 OF target IN A sha256sum LISTING; A MISSING OR DUPLICATE ENTRY FAILS
    static String checksum(final String sums, final String target) throws IOException {
        String result = null;
        for (final String line: sums.split("\\R")) {
            final String[] parts = line.strip().split("\\s+", 2);
            if (parts.length != 2) continue;
            final String name = parts[1].startsWith("*") ? parts[1].substring(1) : parts[1];
            if (!target.equals(name)) continue;
            if (result != null) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_YTDLP_CHECKSUM_DUPLICATE) + "Failed to read the yt-dlp checksums due to duplicate entry: " + target);
            result = IOTool.requireSha256(parts[0]);
        }
        if (result == null) throw new IOException(DataTool.errCode(WaterMediaBinaries.ERR_BIN_YTDLP_CHECKSUM_MISSING) + "Failed to read the yt-dlp checksums due to missing entry: " + target);
        return result;
    }
}
