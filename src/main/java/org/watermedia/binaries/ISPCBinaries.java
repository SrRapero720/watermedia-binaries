package org.watermedia.binaries;

import org.apache.logging.log4j.Marker;
import org.apache.logging.log4j.MarkerManager;
import org.watermedia.tools.IOTool;

import java.io.IOException;
import java.nio.file.Path;
import java.util.Properties;

// INSTALLS THE BUNDLED ISPC NATIVES (THE LIBRARY ispc_texcomp AND ITS JNI GLUE), THE ONLY SOURCE OF THE BCN ENCODERS
final class ISPCBinaries {
    private static final Marker IT = MarkerManager.getMarker(ISPCBinaries.class.getSimpleName());

    private ISPCBinaries() {}

    // INTERNAL API
    // THE FOLDER OF THE INSTALLED NATIVES, OR NULL WHEN THIS JAR CARRIES NONE FOR THE PLATFORM. tools/BuildISPC.ps1 COMPILES THEM, SO A
    // LOCAL BUILD ONLY HAS THE PLATFORMS IT RAN FOR
    static Path start(final Path directory) throws IOException {
        final String platform = IOTool.platformClassifier();
        final var manifest = new Properties();
        try (final var input = ISPCBinaries.class.getResourceAsStream("/META-INF/ispc-" + platform + ".properties")) {
            if (input == null) {
                WaterMediaBinaries.LOGGER.warn(IT, "ISPC is unavailable, this jar has no natives for {}", IOTool.platform());
                return null;
            }
            manifest.load(input);
        }
        return NativeArchive.install("ISPC", directory, manifest, platform, "/libs/ispc-" + platform + ".zip.xz");
    }
}
