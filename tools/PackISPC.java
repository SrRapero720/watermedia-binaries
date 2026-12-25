import org.tukaani.xz.ARM64Options;
import org.tukaani.xz.FilterOptions;
import org.tukaani.xz.LZMA2Options;
import org.tukaani.xz.X86Options;
import org.tukaani.xz.XZOutputStream;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.LocalDateTime;
import java.util.HexFormat;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/** Packs the ISPC natives of one platform into the archive and the manifest that the Binaries jar ships. */
public final class PackISPC {
    private static final int DICTIONARY_BYTES = 8 * 1024 * 1024; // LARGER THAN THE NATIVES OF ANY PLATFORM, SO MORE SAVES NOTHING

    public static void main(final String[] args) throws Exception {
        if (args.length < 3) throw new IllegalArgumentException("Usage: PackISPC <natives-directory> <platform> <output-directory> [key=value]...");
        final Path natives = Path.of(args[0]);
        final String platform = args[1];
        final Path output = Files.createDirectories(Path.of(args[2]));
        final Path archive = output.resolve("ispc-" + platform + ".zip.xz");
        // AVOID THE JDK'S 1980-01-01 SENTINEL, WHICH ADDS TIME ZONE DEPENDENT METADATA
        final var timestamp = LocalDateTime.of(1980, 1, 2, 0, 0);

        // THE PROVENANCE COMES FIRST, version NAMES THE FOLDER OF THE INSTALL
        final var manifest = new StringBuilder();
        for (int i = 3; i < args.length; i++) manifest.append(args[i]).append('\n');

        // THE FORMAT OF THE FFMPEG ARCHIVES: A ZIP OF STORED NATIVES IN ONE XZ STREAM, WITH THE BCJ FILTER OF THE PLATFORM'S CPU BEFORE LZMA2
        final var lzma2 = new LZMA2Options(9);
        lzma2.setDictSize(DICTIONARY_BYTES);
        final FilterOptions[] filters = { platform.endsWith("-arm64") ? new ARM64Options() : new X86Options(), lzma2 };
        final String name = platform.startsWith("windows") ? "%s.dll" : platform.startsWith("macos") ? "lib%s.dylib" : "lib%s.so";
        long total = 0;
        try (final var zip = new ZipOutputStream(new XZOutputStream(Files.newOutputStream(archive), filters))) {
            for (final String library: new String[] { "ispc_texcomp", "jniISPC" }) {
                final String file = String.format(name, library);
                final byte[] data = Files.readAllBytes(natives.resolve(file));
                final var crc = new CRC32();
                crc.update(data);
                final var entry = new ZipEntry(file);
                entry.setTimeLocal(timestamp);
                entry.setMethod(ZipEntry.STORED);
                entry.setSize(data.length);
                entry.setCompressedSize(data.length);
                entry.setCrc(crc.getValue());
                zip.putNextEntry(entry);
                zip.write(data);
                zip.closeEntry();
                manifest.append(platform).append(".native.").append(file).append(".sha256=")
                        .append(HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(data))).append('\n');
                total += data.length;
            }
        }
        Files.writeString(output.resolve("ispc-" + platform + ".properties"), manifest, StandardCharsets.UTF_8);
        System.out.println(archive.getFileName() + ": " + total + " bytes of natives in " + Files.size(archive) + " bytes");
    }
}
