package com.zdroid.home;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Pure-Java binary AndroidManifest.xml package name extractor (zero hidden Android APIs).
 * Invoked via:
 *   CLASSPATH=/system/priv-app/ZDroidHome/ZDroidHome.apk \
 *     app_process /system/bin com.zdroid.home.ApkPkgReader /data/local/tmp/zdinst.apk
 */
public final class ApkPkgReader {
    private static final int RES_STRING_POOL_TYPE = 0x0001;
    private static final int RES_XML_TYPE = 0x0003;
    private static final int RES_XML_START_ELEMENT_TYPE = 0x0102;
    private static final int FLAG_UTF8 = 0x00000100;
    private static final int TYPE_STRING = 0x03;
    private static final int MAX_MANIFEST_BYTES = 2 * 1024 * 1024;

    private ApkPkgReader() {}

    public static void main(String[] args) {
        if (args == null || args.length < 1 || args[0] == null || args[0].isEmpty()) {
            System.exit(1);
            return;
        }
        try {
            String pkg = readPackageName(args[0]);
            if (isValidPackageName(pkg)) {
                System.out.println(pkg);
                return;
            }
        } catch (Throwable ignored) {
        }
        System.exit(1);
    }

    public static String readPackageName(String apkPath) throws Exception {
        byte[] xml;
        ZipFile zf = new ZipFile(apkPath);
        try {
            ZipEntry entry = zf.getEntry("AndroidManifest.xml");
            if (entry == null) return null;
            InputStream is = zf.getInputStream(entry);
            try {
                ByteArrayOutputStream baos = new ByteArrayOutputStream();
                byte[] buf = new byte[4096];
                int n;
                int total = 0;
                while ((n = is.read(buf)) > 0) {
                    total += n;
                    if (total > MAX_MANIFEST_BYTES) return null;
                    baos.write(buf, 0, n);
                }
                xml = baos.toByteArray();
            } finally {
                is.close();
            }
        } finally {
            zf.close();
        }
        return parseManifestPackage(xml);
    }

    private static String parseManifestPackage(byte[] xml) {
        if (xml == null || xml.length < 8) return null;
        ByteBuffer bb = ByteBuffer.wrap(xml).order(ByteOrder.LITTLE_ENDIAN);
        int fileType = bb.getShort(0) & 0xFFFF;
        int fileHeaderSize = bb.getShort(2) & 0xFFFF;
        if (fileType != RES_XML_TYPE || fileHeaderSize < 8 || fileHeaderSize > xml.length) {
            return null;
        }

        String[] strings = null;
        int pos = fileHeaderSize;
        while (pos + 8 <= xml.length) {
            int chunkType = bb.getShort(pos) & 0xFFFF;
            int headerSize = bb.getShort(pos + 2) & 0xFFFF;
            int chunkSize = bb.getInt(pos + 4);
            if (chunkSize < 8 || chunkSize > xml.length - pos) break;

            if (chunkType == RES_STRING_POOL_TYPE && strings == null) {
                strings = parseStringPool(xml, bb, pos, headerSize, chunkSize);
            } else if (chunkType == RES_XML_START_ELEMENT_TYPE && strings != null) {
                // ResXMLTree_node (16 bytes) + ResXMLTree_attrExt (20 bytes)
                if (headerSize >= 16 && headerSize <= chunkSize - 20) {
                    int ext = pos + headerSize;
                    int elemNsIdx = bb.getInt(ext);
                    int nameIdx = bb.getInt(ext + 4);
                    int attrStart = bb.getShort(ext + 8) & 0xFFFF;
                    int attrSize = bb.getShort(ext + 10) & 0xFFFF;
                    int attrCount = bb.getShort(ext + 12) & 0xFFFF;
                    String elemName = getString(strings, nameIdx);
                    if (isEmptyNs(strings, elemNsIdx) && "manifest".equals(elemName)
                            && attrSize >= 20 && attrStart <= chunkSize - headerSize) {
                        long aPos = (long) ext + attrStart;
                        long chunkEnd = (long) pos + chunkSize;
                        for (int i = 0; i < attrCount; i++) {
                            long offL = aPos + (long) i * attrSize;
                            if (offL < aPos || offL + 20 > chunkEnd) break;
                            int off = (int) offL;
                            int nsIdx = bb.getInt(off);
                            int aNameIdx = bb.getInt(off + 4);
                            int rawValIdx = bb.getInt(off + 8);
                            int valType = bb.get(off + 15) & 0xFF;
                            int valData = bb.getInt(off + 16);
                            if (isEmptyNs(strings, nsIdx) && "package".equals(getString(strings, aNameIdx))) {
                                String pkg = getString(strings, rawValIdx);
                                if (pkg == null && valType == TYPE_STRING) {
                                    pkg = getString(strings, valData);
                                }
                                return pkg;
                            }
                        }
                        return null;
                    }
                }
            }
            pos += chunkSize;
        }
        return null;
    }

    private static String[] parseStringPool(byte[] xml, ByteBuffer bb, int chunkStart,
                                            int headerSize, int chunkSize) {
        if (headerSize < 28 || chunkStart + 28 > xml.length) return null;
        int stringCount = bb.getInt(chunkStart + 8);
        int flags = bb.getInt(chunkStart + 16);
        int stringsStart = bb.getInt(chunkStart + 20);
        if (stringCount <= 0 || stringCount > 65536) return null;
        if (stringsStart < headerSize || stringsStart >= chunkSize) return null;

        boolean isUtf8 = (flags & FLAG_UTF8) != 0;
        int offsetsBase = chunkStart + headerSize;
        int dataBase = chunkStart + stringsStart;
        int chunkEnd = chunkStart + chunkSize;
        if (offsetsBase + stringCount * 4 > dataBase || dataBase >= chunkEnd) return null;

        String[] out = new String[stringCount];
        for (int i = 0; i < stringCount; i++) {
            int strOff = dataBase + bb.getInt(offsetsBase + i * 4);
            if (strOff < dataBase || strOff >= chunkEnd) continue;
            if (isUtf8) {
                int p = strOff;
                // Skip UTF-16 char count (1 or 2 bytes)
                int u16len = xml[p++] & 0xFF;
                if ((u16len & 0x80) != 0) {
                    if (p >= chunkEnd) continue;
                    p++;
                }
                if (p >= chunkEnd) continue;
                // Read UTF-8 byte length (1 or 2 bytes)
                int u8len = xml[p++] & 0xFF;
                if ((u8len & 0x80) != 0) {
                    if (p >= chunkEnd) continue;
                    u8len = ((u8len & 0x7F) << 8) | (xml[p++] & 0xFF);
                }
                if (u8len >= 0 && u8len <= chunkEnd - p) {
                    out[i] = new String(xml, p, u8len, StandardCharsets.UTF_8);
                }
            } else {
                int p = strOff;
                if (p + 2 > chunkEnd) continue;
                int charLen = bb.getShort(p) & 0xFFFF;
                p += 2;
                if ((charLen & 0x8000) != 0) {
                    if (p + 2 > chunkEnd) continue;
                    charLen = ((charLen & 0x7FFF) << 16) | (bb.getShort(p) & 0xFFFF);
                    p += 2;
                }
                if (charLen >= 0 && charLen <= (chunkEnd - p) / 2) {
                    out[i] = new String(xml, p, charLen * 2, StandardCharsets.UTF_16LE);
                }
            }
        }
        return out;
    }

    private static String getString(String[] pool, int idx) {
        if (pool == null || idx < 0 || idx >= pool.length) return null;
        return pool[idx];
    }

    private static boolean isEmptyNs(String[] pool, int idx) {
        return idx == -1 || "".equals(getString(pool, idx));
    }

    private static boolean isValidPackageName(String pkg) {
        if (pkg == null || pkg.length() < 3 || pkg.length() > 128) return false;
        if (pkg.indexOf('.') <= 0 || pkg.endsWith(".") || pkg.contains("..")) return false;
        for (int i = 0; i < pkg.length(); i++) {
            char c = pkg.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
                    || (c >= '0' && c <= '9') || c == '_' || c == '.';
            if (!ok) return false;
        }
        return true;
    }
}
