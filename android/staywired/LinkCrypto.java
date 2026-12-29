package staywired;

import java.io.ByteArrayOutputStream;
import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.PublicKey;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPublicKeySpec;
import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * One connection's protection, on top of Bluetooth's own. Both sides make a new P-256 key pair, prove with the shared
 * key that the public halves are theirs, and derive one AES-256-GCM key for each direction. Messages are numbered, so
 * one that is changed, repeated, dropped or reordered is refused.
 */
final class LinkCrypto {
    static final int PUBLIC_KEY_BYTES = 65;

    private final byte[] sharedKey, phone, computer;
    private final SecretKeySpec sealKey, openKey;
    private long sealed, opened;

    LinkCrypto(byte[] sharedKey, KeyPair mine, byte[] computer) throws GeneralSecurityException {
        this.sharedKey = sharedKey;
        this.computer = computer;
        phone = encode((ECPublicKey) mine.getPublic());
        KeyAgreement agreement = KeyAgreement.getInstance("ECDH");
        agreement.init(mine.getPrivate());
        agreement.doPhase(decode(computer, (ECPublicKey) mine.getPublic()), true);
        byte[] secret = agreement.generateSecret();
        sealKey = new SecretKeySpec(hmac("seal phone", secret), "AES");
        openKey = new SecretKeySpec(hmac("seal computer", secret), "AES");
    }

    static KeyPair newKeyPair() throws GeneralSecurityException {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec("secp256r1"));
        return generator.generateKeyPair();
    }

    byte[] proof(String role) throws GeneralSecurityException { return hmac("proof " + role, new byte[0]); }

    boolean isProof(byte[] proof, String role) throws GeneralSecurityException { return MessageDigest.isEqual(proof, proof(role)); }

    byte[] seal(byte[] message) throws GeneralSecurityException { return cipher(Cipher.ENCRYPT_MODE, sealKey, sealed++).doFinal(message); }

    byte[] open(byte[] message) throws GeneralSecurityException { return cipher(Cipher.DECRYPT_MODE, openKey, opened++).doFinal(message); }

    private static Cipher cipher(int mode, SecretKeySpec key, long number) throws GeneralSecurityException {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, key, new GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(number).array()));
        return cipher;
    }

    private byte[] hmac(String purpose, byte[] secret) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(sharedKey, "HmacSHA256"));
        mac.update(purpose.getBytes(StandardCharsets.UTF_8));
        mac.update(phone);
        mac.update(computer);
        return mac.doFinal(secret);
    }

    static byte[] encode(ECPublicKey key) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(4);
        for (BigInteger part : new BigInteger[] {key.getW().getAffineX(), key.getW().getAffineY()}) {
            byte[] bytes = part.toByteArray();
            for (int i = bytes.length; i < 32; i++) out.write(0);
            int extra = Math.max(0, bytes.length - 32);
            out.write(bytes, extra, bytes.length - extra);
        }
        return out.toByteArray();
    }

    private static PublicKey decode(byte[] bytes, ECPublicKey sameCurve) throws GeneralSecurityException {
        if (bytes.length != PUBLIC_KEY_BYTES || bytes[0] != 4) throw new GeneralSecurityException("not a public key");
        BigInteger x = new BigInteger(1, java.util.Arrays.copyOfRange(bytes, 1, 33)), y = new BigInteger(1, java.util.Arrays.copyOfRange(bytes, 33, 65));
        BigInteger p = ((java.security.spec.ECFieldFp) sameCurve.getParams().getCurve().getField()).getP();
        BigInteger right = x.pow(3).add(sameCurve.getParams().getCurve().getA().multiply(x)).add(sameCurve.getParams().getCurve().getB()).mod(p);
        if (x.compareTo(p) >= 0 || y.compareTo(p) >= 0 || !y.pow(2).mod(p).equals(right)) throw new GeneralSecurityException("point is not on the curve");
        return KeyFactory.getInstance("EC").generatePublic(new ECPublicKeySpec(new ECPoint(x, y), sameCurve.getParams()));
    }
}
