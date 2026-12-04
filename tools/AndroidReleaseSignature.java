import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.DigestInputStream;
import java.security.KeyFactory;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.Signature;
import java.security.cert.Certificate;
import java.security.interfaces.RSAPrivateKey;
import java.security.interfaces.RSAPublicKey;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;

/** Signs the raw APK digest using the original Android release key. */
public final class AndroidReleaseSignature {
    private static final String ORIGINAL_CERT =
            "99167af34c5994925f657e7578d4be859fd19d31c14defcb516e99bc3b002f30";
    private static final String KEY_FILE = "ecosystem/oxwaldibook-android-release-spki.b64";
    private static final int RSA_BYTES = 512;

    public static void main(String[] args) throws Exception {
        RSAPublicKey trusted = readPublicKey();
        if (args.length == 3 && args[0].equals("verify")) {
            Path signature = Path.of(args[2]);
            if (Files.size(signature) != RSA_BYTES) {
                throw new IllegalArgumentException("The RSA release signature must contain 512 bytes.");
            }
            verify(trusted, digest(Path.of(args[1])), Files.readAllBytes(signature));
            return;
        }
        if ((args.length == 4 || args.length == 5) && args[0].equals("sign")) {
            char[] password = readPassword(args);
            try {
                byte[] digest = digest(Path.of(args[2]));
                byte[] signature = sign(trusted, Path.of(args[1]), password, digest);
                verify(trusted, digest, signature);
                Files.write(Path.of(args[3]), signature);
            } finally {
                Arrays.fill(password, '\0');
            }
            return;
        }
        throw new IllegalArgumentException(
                "Use verify APK SIGNATURE or sign PKCS12 APK SIGNATURE [PASSWORD_FILE].");
    }

    private static char[] readPassword(String[] args) throws Exception {
        String password;
        if (args.length == 5) {
            try (var reader = Files.newBufferedReader(Path.of(args[4]))) {
                password = reader.readLine();
            }
        } else {
            password = System.getenv("IBOOK_STORE_PASSWORD");
        }
        if (password == null || password.isEmpty()) {
            throw new IllegalStateException("The private Android signing password is missing.");
        }
        return password.toCharArray();
    }

    private static RSAPublicKey readPublicKey() throws Exception {
        byte[] encoded = Base64.getDecoder().decode(Files.readString(Path.of(KEY_FILE)).strip());
        var key = KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(encoded));
        if (!(key instanceof RSAPublicKey rsa) || rsa.getModulus().bitLength() != RSA_BYTES * 8) {
            throw new IllegalStateException("The trusted Android public key must be RSA-4096.");
        }
        return rsa;
    }

    private static byte[] digest(Path apk) throws Exception {
        var sha256 = MessageDigest.getInstance("SHA-256");
        try (var input = new DigestInputStream(Files.newInputStream(apk), sha256)) {
            input.transferTo(OutputStream.nullOutputStream());
        }
        return sha256.digest();
    }

    private static byte[] sign(RSAPublicKey trusted, Path store, char[] password, byte[] digest)
            throws Exception {
        var keys = KeyStore.getInstance("PKCS12");
        try (InputStream input = Files.newInputStream(store)) {
            keys.load(input, password);
        }
        var aliases = keys.aliases();
        while (aliases.hasMoreElements()) {
            String alias = aliases.nextElement();
            if (!keys.isKeyEntry(alias)) continue;
            Certificate cert = keys.getCertificate(alias);
            if (cert == null || !HexFormat.of().formatHex(
                    MessageDigest.getInstance("SHA-256").digest(cert.getEncoded())).equals(ORIGINAL_CERT)) {
                continue;
            }
            if (!Arrays.equals(trusted.getEncoded(), cert.getPublicKey().getEncoded())
                    || !(keys.getKey(alias, password) instanceof RSAPrivateKey privateKey)) {
                throw new IllegalStateException("The Android release key does not match the pinned public key.");
            }
            var signature = Signature.getInstance("SHA256withRSA");
            signature.initSign(privateKey);
            signature.update(digest);
            return signature.sign();
        }
        throw new IllegalStateException("The original Android release certificate was not found.");
    }

    private static void verify(RSAPublicKey key, byte[] digest, byte[] signed) throws Exception {
        var signature = Signature.getInstance("SHA256withRSA");
        signature.initVerify(key);
        signature.update(digest);
        if (signed.length != RSA_BYTES || !signature.verify(signed)) {
            throw new IllegalArgumentException("The RSA release signature does not match the APK digest.");
        }
    }
}
