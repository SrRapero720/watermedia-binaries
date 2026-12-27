import org.tukaani.xz.ARM64Options;
import org.tukaani.xz.FilterOptions;
import org.tukaani.xz.LZMA2Options;
import org.tukaani.xz.X86Options;
import org.tukaani.xz.XZInputStream;
import org.tukaani.xz.XZOutputStream;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.Set;
import java.util.TreeMap;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;
import java.util.zip.ZipOutputStream;

/** Repackages verified native distributions into flat resource archives. */
public final class RepackFFmpeg {
    private static final int DICTIONARY_BYTES = 32 * 1024 * 1024; // WITHIN 0.3% OF A 128 MiB ONE ON THE WINDOWS SET, WITH A QUARTER OF THE DECODER MEMORY

    public static void main(final String[] args) throws Exception {
        if (args.length != 2) throw new IllegalArgumentException("Usage: RepackFFmpeg <binaries-root> <verified-candidate-directory>");
        final Path root = Path.of(args[0]).toAbsolutePath().normalize();
        final Path rebuilt = Path.of(args[1]).toAbsolutePath().normalize();
        final Properties properties = new Properties();
        try (final var input = Files.newInputStream(root.resolve("gradle.properties"))) {
            properties.load(input);
        }
        final String version = properties.getProperty("ffmpeg_version");
        if (version == null || !version.matches("[A-Za-z0-9][A-Za-z0-9._+-]{0,127}"))
            throw new IllegalArgumentException("ffmpeg_version must be a safe, nonempty build identifier");
        final int level = Integer.parseInt(properties.getProperty("ffmpeg_compression"));
        if (level != 9) throw new IllegalArgumentException("ffmpeg_compression must be 9");
        final String variant = properties.getProperty("ffmpeg_variant");
        final String license = properties.getProperty("ffmpeg_license");
        if (variant == null || !variant.matches("[A-Za-z0-9_+.-]{1,64}") || license == null || license.isBlank()
                || license.chars().anyMatch(c -> c < 32 || c == 127))
            throw new IllegalArgumentException("FFmpeg variant and license metadata must be single-line values");
        final Path tools = Files.createDirectories(root.resolve("tools"));

        final Map<String, String> platforms = new LinkedHashMap<>();
        platforms.put("linux", "linux-x86_64");
        platforms.put("linux-arm64", "linux-arm64");
        platforms.put("macos", "macosx-x86_64");
        platforms.put("macos-arm64", "macosx-arm64");
        platforms.put("windows", "windows-x86_64");
        platforms.put("windows-arm64", "windows-arm64");
        final Path staging = Files.createDirectories(root.resolve("build/ffmpeg-packages"));
        final Path resources = Files.createDirectories(root.resolve("src/main/resources/libs"));
        final byte[] versionBytes = version.getBytes(StandardCharsets.UTF_8);
        // AVOID THE JDK'S 1980-01-01 SENTINEL, WHICH ADDS TIME ZONE DEPENDENT METADATA
        final var timestamp = LocalDateTime.of(1980, 1, 2, 0, 0);

        // THE DECLARED PROVENANCE GOES INTO THE MANIFEST, AND EVERY CANDIDATE RECORD MUST REPEAT IT
        final var manifest = new StringBuilder("version=" + version + "\nvariant=" + variant + "\nlicense=" + license + "\ncompression=XZ\nlevel=" + level + "\n");
        final Map<String, String> metadata = new LinkedHashMap<>();
        metadata.put("ffmpeg_sha256", "ffmpeg.sha256");
        metadata.put("libxml2_version", "libxml2.version");
        metadata.put("libxml2_sha256", "libxml2.sha256");
        metadata.put("openssl_version", "openssl.version");
        metadata.put("openssl_sha256", "openssl.sha256");
        metadata.put("vulkan_headers_version", "vulkan.headers.version");
        metadata.put("vulkan_headers_sha256", "vulkan.headers.sha256");
        metadata.put("dav1d_version", "dav1d.version");
        metadata.put("dav1d_sha256", "dav1d.sha256");
        for (final var entry: metadata.entrySet()) {
            final String value = properties.getProperty(entry.getKey());
            if (value == null || value.isBlank()) continue;
            if (value.chars().anyMatch(c -> c < 32 || c == 127)
                    || (entry.getKey().endsWith("_sha256") && !value.matches("[a-fA-F0-9]{64}")))
                throw new IllegalArgumentException("Invalid FFmpeg provenance property: " + entry.getKey());
            manifest.append(entry.getValue()).append('=').append(value).append('\n');
        }

        // EACH PLATFORM: CHECK ITS CANDIDATE RECORD, PACK ITS NATIVES INTO A FLAT STAGED ZIP AND READ THE ZIP BACK
        String bindings = null;
        for (final var platform: platforms.entrySet()) {
            final Path candidate = rebuilt.resolve(platform.getValue());
            final var record = new Properties();
            try (final var input = Files.newInputStream(candidate.resolve("build.properties"))) {
                record.load(input);
            }
            final Set<String> checks = new HashSet<>(List.of(record.getProperty("verification", "").split(",", -1)));
            final Set<String> requiredChecks = Set.of("JNI-wrappers", "vulkan-bindings", "vulkan-filters", "libkvazaar", "libdav1d", "trimmed-codecs",
                    "single-libcrypto", "DASH", "recursive-entities", "imports-closure", "clean-environment", "TLS", "HTTP-headers");
            if (!version.equals(record.getProperty("version")) || !platform.getValue().equals(record.getProperty("platform"))
                        || !variant.equals(record.getProperty("variant"))
                        || !license.equals(record.getProperty("license"))
                        || !checks.containsAll(requiredChecks))
                throw new IOException("Candidate version or native verification record does not match: " + candidate);
            for (final var entry: metadata.entrySet()) {
                final String declared = properties.getProperty(entry.getKey());
                if (declared != null && !declared.isBlank()) {
                    final String actual = record.getProperty(entry.getValue(), "");
                    if (!(entry.getKey().endsWith("_sha256") ? declared.equalsIgnoreCase(actual) : declared.equals(actual)))
                        throw new IOException("Candidate provenance mismatch for " + entry.getValue() + ": " + candidate);
                }
            }
            final String recipeHash = record.getProperty("recipe.sha256", "");
            final String bindingsHash = record.getProperty("bindings.sha256", "");
            if (!recipeHash.matches("[a-f0-9]{64}") || !bindingsHash.matches("[a-f0-9]{64}"))
                throw new IOException("Candidate recipe or bindings SHA-256 is missing or invalid: " + candidate);
            // THE CORE HAS ONE SET OF JAVA BINDINGS, SO THE GLUE OF EVERY PLATFORM COMES FROM THE SAME ONE
            if (bindings == null) {
                bindings = bindingsHash;
                manifest.append("bindings.sha256=").append(bindings).append('\n');
            }
            if (!bindings.equals(bindingsHash)) throw new IOException("Candidate built from other Java bindings: " + candidate);

            // THE FOLDER HOLDS EVERY NATIVE OF THE RECORD AND NOTHING ELSE
            final var libraries = new TreeMap<String, Path>();
            try (final var files = Files.list(candidate.resolve("natives"))) {
                for (final Path file: files.toList()) libraries.put(file.getFileName().toString(), file);
            }
            for (final String file: libraries.keySet()) {
                if (!file.matches("[a-zA-Z0-9_+.-]+(?:\\.dll|\\.dylib|\\.so(?:\\.\\d+)*)"))
                    throw new IOException("Native library name cannot be represented safely in the flat manifest: " + file);
                // WATERMEDIA NEVER LOADS libavdevice, NOR ALSA, WHICH ONLY libavdevice IMPORTS
                if (file.matches("(?:lib)?(?:jniwm)?avdevice[.-].*|libasound\\..*")) throw new IOException("Native that never ships: " + file);
            }
            for (final String component: new String[]{"avcodec", "avfilter", "avformat", "avutil", "swresample", "swscale"}) {
                final boolean nativePresent = libraries.keySet().stream().anyMatch(file -> file.matches("(?:lib)?" + component + "[.-].*"));
                final boolean jniPresent = libraries.keySet().stream().anyMatch(file -> file.matches("(?:lib)?jniwm" + component + "\\..*"));
                if (!nativePresent || !jniPresent) throw new IOException("Missing native or JNI component: " + component);
            }
            final Map<String, String> hashes = new TreeMap<>();
            for (final String key: record.stringPropertyNames()) {
                if (key.startsWith("native.") && key.endsWith(".sha256"))
                    hashes.put(key.substring("native.".length(), key.length() - ".sha256".length()), record.getProperty(key));
            }
            if (!hashes.keySet().equals(libraries.keySet())) throw new IOException("Candidate natives do not match their record: " + candidate);

            // A ZIP OF STORED NATIVES IN ONE XZ STREAM, SO ONE DICTIONARY SPANS EVERY LIBRARY: THE BCJ FILTER OF THE PLATFORM'S CPU TURNS
            // RELATIVE CALL TARGETS INTO ABSOLUTE ONES THAT REPEAT, THEN LZMA2 AT THE xz -9 PRESET WITH A 32 MiB DICTIONARY
            final Path output = staging.resolve("ffmpeg-" + platform.getKey() + ".zip.xz");
            final var lzma2 = new LZMA2Options(level);
            lzma2.setDictSize(DICTIONARY_BYTES);
            final FilterOptions[] filters = { platform.getValue().endsWith("-arm64") ? new ARM64Options() : new X86Options(), lzma2 };
            // THE VERSION GOES LAST SO AN INTERRUPTED EXTRACTION CANNOT LOOK COMPLETE
            final List<String> names = new ArrayList<>(libraries.keySet());
            names.add("version.cfg");
            try (final var zip = new ZipOutputStream(new XZOutputStream(new BufferedOutputStream(Files.newOutputStream(output)), filters))) {
                for (final String name: names) {
                    final byte[] bytes = name.equals("version.cfg") ? versionBytes : Files.readAllBytes(libraries.get(name));
                    if (hashes.containsKey(name) && !hash(bytes).equals(hashes.get(name))) throw new IOException("Candidate native SHA-256 mismatch: " + libraries.get(name));
                    final var crc = new CRC32();
                    crc.update(bytes);
                    final var entry = new ZipEntry(name);
                    entry.setTimeLocal(timestamp);
                    entry.setMethod(ZipEntry.STORED);
                    entry.setSize(bytes.length);
                    entry.setCompressedSize(bytes.length);
                    entry.setCrc(crc.getValue());
                    zip.putNextEntry(entry);
                    zip.write(bytes);
                    zip.closeEntry();
                }
            }

            // READ BACK EVERY BYTE AS NativeArchive DOES AND COMPARE ITS SHA-256 AGAINST THE VERIFIED SOURCE, THE MARKER LAST,
            // THEN DRAIN THE XZ STREAM SO ITS CHECKS AND INDEX GET VALIDATED TOO
            final var verified = new HashSet<String>();
            String last = null;
            try (final var xz = new XZInputStream(new BufferedInputStream(Files.newInputStream(output))); final var zip = new ZipInputStream(xz)) {
                ZipEntry entry;
                while ((entry = zip.getNextEntry()) != null) {
                    if (entry.getMethod() != ZipEntry.STORED || !verified.add(entry.getName()))
                        throw new IOException("Invalid archive entry: " + entry.getName());
                    if (!hash(zip.readAllBytes()).equals(entry.getName().equals("version.cfg") ? hash(versionBytes) : hashes.get(entry.getName())))
                        throw new IOException("Repacked native verification failed: " + entry.getName());
                    last = entry.getName();
                }
                xz.transferTo(OutputStream.nullOutputStream());
            }
            if (verified.size() != hashes.size() + 1 || !"version.cfg".equals(last)) throw new IOException("Incomplete native archive: " + output);
            final String key = platform.getKey();
            final String archiveHash = hash(Files.readAllBytes(output));
            manifest.append('\n').append(key).append(".archive=").append(output.getFileName()).append('\n')
                    .append(key).append(".archive.sha256=").append(archiveHash).append('\n')
                    .append(key).append(".archive.bytes=").append(Files.size(output)).append('\n')
                    .append(key).append(".libraries=").append(hashes.size()).append('\n')
                    .append(key).append(".recipe.sha256=").append(recipeHash).append('\n');
            for (final var library: hashes.entrySet()) {
                manifest.append(key).append(".native.").append(library.getKey()).append(".sha256=").append(library.getValue()).append('\n');
            }
            System.out.println(output.getFileName() + ": " + hashes.size() + " libraries, " + Files.size(output) + " bytes, SHA-256 " + archiveHash);
        }

        // INSTALL ONLY AFTER ALL SIX PACKAGES HAVE PASSED VERIFICATION; AN UNCHANGED ARCHIVE KEEPS ITS FILE AND THE DEFLATE ZIP OF
        // THE FORMER LAYOUT GOES, OR THE JAR WOULD CARRY BOTH
        for (final String platform: platforms.keySet()) {
            final String file = "ffmpeg-" + platform + ".zip.xz";
            final Path output = resources.resolve(file);
            if (Files.isRegularFile(output) && Files.mismatch(output, staging.resolve(file)) == -1L) Files.delete(staging.resolve(file));
            else Files.move(staging.resolve(file), output, StandardCopyOption.REPLACE_EXISTING);
            Files.deleteIfExists(resources.resolve("ffmpeg-" + platform + ".zip"));
        }
        final Path record = tools.resolve("ffmpeg-manifest.properties");
        if (!Files.isRegularFile(record) || !Files.readString(record).contentEquals(manifest))
            Files.writeString(record, manifest, StandardCharsets.UTF_8);
    }

    // UTILITY
    private static String hash(final byte[] bytes) throws Exception {
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
    }
}
