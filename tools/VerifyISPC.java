import org.bytedeco.javacpp.BytePointer;
import org.bytedeco.javacpp.Loader;
import org.watermedia.natives.ispc.ISPC;
import org.watermedia.natives.ispc.ISPC.astc_enc_settings;
import org.watermedia.natives.ispc.ISPC.bc6h_enc_settings;
import org.watermedia.natives.ispc.ISPC.bc7_enc_settings;
import org.watermedia.natives.ispc.ISPC.etc_enc_settings;
import org.watermedia.natives.ispc.ISPC.rgba_surface;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.List;
import java.util.Random;

/** Verifies the ISPC natives of this platform against the bindings of the core: every encoder stays inside its output, and the blocks of BC1 to BC5 decode back to their picture. */
public final class VerifyISPC {
    private static final int GUARD_BYTES = 64;
    private static final byte UNTOUCHED = (byte) 0xCD;
    private static final List<ByteBuffer> PIXELS = new ArrayList<>(); // A SURFACE KEEPS ONLY THE ADDRESS OF ITS PIXELS, THIS KEEPS THEM ALIVE

    public static void main(final String[] args) {
        // new BytePointer(ByteBuffer) IS A NATIVE OF JAVACPP ITSELF, SO THE GLUE LOADS FIRST
        final String glue = Loader.load(ISPC.class);

        // THE PROFILES FILL THE SETTINGS OF THE ENCODERS THAT TAKE THEM
        final var bc7 = new bc7_enc_settings();
        ISPC.GetProfile_ultrafast(bc7);
        check(bc7.channels() == 3, "the BC7 profile of RGB");
        ISPC.GetProfile_alpha_basic(bc7);
        check(bc7.channels() == 4, "the BC7 profile of RGBA");
        final var bc6h = new bc6h_enc_settings();
        ISPC.GetProfile_bc6h_basic(bc6h);
        check(!bc6h.is_signed(), "the BC6H profile");
        final var etc = new etc_enc_settings();
        ISPC.GetProfile_etc_slow(etc);
        final var astc = new astc_enc_settings();
        ISPC.GetProfile_astc_alpha_fast(astc, 4, 4);
        check(astc.block_width() == 4 && astc.block_height() == 4, "the ASTC profile");

        // 64x64 PIXELS OF SMOOTH RAMPS DECODE BACK. BC2 AND BC3 HOLD THEIR ALPHA IN FRONT OF THE COLOR
        final var ramps = ByteBuffer.allocateDirect(64 * 64 * 4);
        for (int i = 0; i < 64 * 64; i++) ramps.put((byte) (i % 64 * 4)).put((byte) (i / 64 * 4)).put((byte) (i % 64 * 2 + i / 64 * 2)).put((byte) (255 - i % 64 * 4));
        final var picture = surface(ramps, 64, 4);
        final var bc1 = encode("BC1", picture, 8, ISPC::CompressBlocksBC1);
        final var bc2 = encode("BC2", picture, 16, ISPC::CompressBlocksBC2);
        final var bc3 = encode("BC3", picture, 16, ISPC::CompressBlocksBC3);
        final var bc4 = encode("BC4", picture, 8, ISPC::CompressBlocksBC4);
        final var bc4Signed = encode("BC4_SNORM", picture, 8, ISPC::CompressBlocksBC4_SNORM);
        final var bc5 = encode("BC5", picture, 16, ISPC::CompressBlocksBC5);
        final var bc5Signed = encode("BC5_SNORM", picture, 16, ISPC::CompressBlocksBC5_SNORM);
        for (int block = 0; block < 16 * 16; block++) {
            for (int i = 0; i < 16; i++) {
                final int pixel = (block / 16 * 4 + i / 4) * 64 + block % 16 * 4 + i % 4;
                final int alpha = (int) (bc2.getLong(block * 16) >>> i * 4 & 15) * 17;
                check(Math.abs(alpha - (ramps.get(pixel * 4 + 3) & 0xFF)) <= 9, "BC2 alpha of pixel " + pixel);
                for (int c = 0; c < 3; c++) {
                    final int expected = ramps.get(pixel * 4 + c) & 0xFF;
                    check(Math.abs(color(bc1, block * 8, i, c, true) - expected) <= 16, "BC1 channel " + c + " of pixel " + pixel);
                    check(Math.abs(color(bc2, block * 16 + 8, i, c, false) - expected) <= 16, "BC2 channel " + c + " of pixel " + pixel);
                    check(Math.abs(color(bc3, block * 16 + 8, i, c, false) - expected) <= 16, "BC3 channel " + c + " of pixel " + pixel);
                }
                check(Math.abs(channel(bc3, block * 16, i, false) - (ramps.get(pixel * 4 + 3) & 0xFF)) <= 4, "BC3 alpha of pixel " + pixel);
                check(Math.abs(channel(bc4, block * 8, i, false) - (ramps.get(pixel * 4) & 0xFF)) <= 4, "BC4 pixel " + pixel);
                check(Math.abs(channel(bc4Signed, block * 8, i, true) - ramps.get(pixel * 4)) <= 4, "BC4_SNORM pixel " + pixel);
                for (int c = 0; c < 2; c++) {
                    check(Math.abs(channel(bc5, block * 16 + c * 8, i, false) - (ramps.get(pixel * 4 + c) & 0xFF)) <= 4, "BC5 channel " + c + " of pixel " + pixel);
                    check(Math.abs(channel(bc5Signed, block * 16 + c * 8, i, true) - ramps.get(pixel * 4 + c)) <= 4, "BC5_SNORM channel " + c + " of pixel " + pixel);
                }
            }
        }
        final var pointer = new BytePointer(16 * 16 * 8);
        ISPC.CompressBlocksBC1(picture, pointer);
        for (int i = 0; i < 16 * 16 * 8; i++) check(pointer.get(i) == bc1.get(i), "BC1 through a BytePointer, byte " + i);

        // NOISE OF 8 TO 128 ROWS OF BLOCKS: NO BLOCK MODE MAY WRITE PAST ITS BLOCK. BC6H TAKES HALF FLOATS, 0x7BFF IS THE LARGEST FINITE ONE
        final var random = new Random(1);
        final var bytes = new byte[16 * 512 * 4];
        random.nextBytes(bytes);
        final var noise = surface(ByteBuffer.allocateDirect(bytes.length).put(bytes), 512, 4);
        final var halves = ByteBuffer.allocateDirect(16 * 512 * 8).order(ByteOrder.LITTLE_ENDIAN);
        while (halves.hasRemaining()) halves.putShort((short) random.nextInt(0x7C00));
        final var hdr = surface(halves, 512, 8);
        for (int height = 32; height <= 512; height += 32) {
            noise.height(height);
            encode("BC1", noise, 8, ISPC::CompressBlocksBC1);
            encode("BC2", noise, 16, ISPC::CompressBlocksBC2);
            encode("BC3", noise, 16, ISPC::CompressBlocksBC3);
            encode("BC4", noise, 8, ISPC::CompressBlocksBC4);
            encode("BC4_SNORM", noise, 8, ISPC::CompressBlocksBC4_SNORM);
            encode("BC5", noise, 16, ISPC::CompressBlocksBC5);
            encode("BC5_SNORM", noise, 16, ISPC::CompressBlocksBC5_SNORM);
            encode("BC6H", hdr.height(height), 16, (source, blocks) -> ISPC.CompressBlocksBC6H(source, blocks, bc6h));
            encode("BC7", noise, 16, (source, blocks) -> ISPC.CompressBlocksBC7(source, blocks, bc7));
            encode("ETC1", noise, 8, (source, blocks) -> ISPC.CompressBlocksETC1(source, blocks, etc));
            encode("ASTC", noise, 16, (source, blocks) -> ISPC.CompressBlocksASTC(source, blocks, astc));
        }

        // A 4x4 SLICE PAST THE LAST CORNER REPEATS THE LAST COLUMN AND ROW
        final var slice = new BytePointer(4 * 4 * 4);
        ISPC.ReplicateBorders(new rgba_surface().ptr(slice).width(4).height(4).stride(16), picture, 62, 62, 32);
        for (int i = 0; i < 16; i++) {
            final int pixel = Math.min(62 + i / 4, 63) * 64 + Math.min(62 + i % 4, 63);
            for (int c = 0; c < 4; c++) check(slice.get(i * 4L + c) == ramps.get(pixel * 4 + c), "ReplicateBorders pixel " + i);
        }

        System.out.println("Verified the ISPC natives: BC1 to BC7, ETC1 and ASTC through " + glue);
    }

    // UTILITY
    private static void check(final boolean valid, final String what) {
        if (!valid) throw new IllegalStateException("The ISPC natives failed on " + what);
    }

    private static rgba_surface surface(final ByteBuffer pixels, final int height, final int bytesPerPixel) {
        PIXELS.add(pixels);
        final var pointer = new BytePointer(pixels.clear());
        final int stride = pixels.capacity() / height;
        final var surface = new rgba_surface().ptr(pointer).width(stride / bytesPerPixel).height(height).stride(stride);
        check(surface.ptr().address() == pointer.address() && surface.height() == height && surface.stride() == stride, "the fields of rgba_surface");
        return surface;
    }

    // RUNS ONE ENCODER WITH A GUARD BEHIND ITS OUTPUT: EVERY BLOCK GETS WRITTEN AND NOTHING PAST THE LAST ONE
    private static ByteBuffer encode(final String name, final rgba_surface source, final int blockBytes, final Encoder encoder) {
        final int size = source.width() / 4 * (source.height() / 4) * blockBytes;
        final var blocks = ByteBuffer.allocateDirect(size + GUARD_BYTES).order(ByteOrder.LITTLE_ENDIAN);
        for (int i = 0; i < blocks.capacity(); i++) blocks.put(i, UNTOUCHED);
        encoder.encode(source, blocks);
        for (int i = 0; i < size; i += 8) check(blocks.getLong(i) != 0xCDCDCDCDCDCDCDCDL, name + ", nothing written at byte " + i);
        for (int i = size; i < blocks.capacity(); i++) check(blocks.get(i) == UNTOUCHED, name + ", written " + (i - size + 1) + " byte(s) past its output");
        return blocks;
    }

    // ONE CHANNEL OF A PIXEL OF A BC1 COLOR BLOCK: TWO RGB565 COLORS, THEN 2 BITS PER PIXEL. BC1 KEEPS TWO STEPS BETWEEN ITS COLORS ONLY
    // WHEN THE FIRST ONE IS LARGER, BC2 AND BC3 ALWAYS
    private static int color(final ByteBuffer blocks, final int offset, final int pixel, final int c, final boolean bc1) {
        final int first = blocks.getShort(offset) & 0xFFFF;
        final int second = blocks.getShort(offset + 2) & 0xFFFF;
        final int shift = c == 0 ? 11 : c == 1 ? 5 : 0;
        final int max = c == 1 ? 63 : 31;
        final int a = (first >> shift & max) * 255 / max;
        final int b = (second >> shift & max) * 255 / max;
        final boolean four = !bc1 || first > second;
        return switch (blocks.getInt(offset + 4) >>> pixel * 2 & 3) {
            case 0 -> a;
            case 1 -> b;
            case 2 -> four ? (2 * a + b) / 3 : (a + b) / 2;
            default -> four ? (a + 2 * b) / 3 : 0;
        };
    }

    // A PIXEL OF A BC4 BLOCK: TWO VALUES, THEN 3 BITS PER PIXEL
    private static int channel(final ByteBuffer blocks, final int offset, final int pixel, final boolean signed) {
        final int a = signed ? blocks.get(offset) : blocks.get(offset) & 0xFF;
        final int b = signed ? blocks.get(offset + 1) : blocks.get(offset + 1) & 0xFF;
        final int steps = a > b ? 7 : 5;
        final int index = (int) (blocks.getLong(offset) >>> 16 + pixel * 3 & 7);
        if (index < 2) return index == 0 ? a : b;
        if (index > steps) return index == 6 ? signed ? -127 : 0 : signed ? 127 : 255;
        return ((steps - index + 1) * a + (index - 1) * b) / steps;
    }

    // NESTED TYPES
    private interface Encoder {
        void encode(rgba_surface source, ByteBuffer blocks);
    }
}
