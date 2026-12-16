#!/usr/bin/env python3
"""Minimal JWK (RSA, n/e) -> PEM converter. stdlib only. Usage: jwk2pem.py jwk.json [out.pem]"""
import base64, json, sys

def b64u(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))

def der_len(n):
    b = n.to_bytes((n.bit_length() + 7) // 8 or 1, "big")
    # for INTEGER content length uses same idea on content bytes
    return b

def tlv(tag, content):
    n = len(content)
    if n < 128:
        hdr = bytes([tag, n])
    else:
        nb = (n.bit_length() + 7) // 8
        hdr = bytes([tag, 0x80 | nb]) + n.to_bytes(nb, "big")
    return hdr + content

def der_int(x):
    b = x.to_bytes((x.bit_length() + 7) // 8, "big")
    if b[0] & 0x80:
        b = b"\x00" + b
    return tlv(0x02, b)

def main():
    jwk = json.load(open(sys.argv[1]))
    n = int.from_bytes(b64u(jwk["n"]), "big")
    e = int.from_bytes(b64u(jwk["e"]), "big")
    rsa_pub = tlv(0x30, der_int(n) + der_int(e))                     # SEQ { int n, int e }
    alg = tlv(0x30, tlv(0x06, bytes.fromhex("2A864886F70D010101")) + tlv(0x05, b""))  # rsaEncryption + NULL
    spki = tlv(0x30, alg + tlv(0x03, b"\x00" + rsa_pub))             # BIT STRING wrapper
    pem = "-----BEGIN PUBLIC KEY-----\n"
    b64 = base64.b64encode(spki).decode()
    pem += "\n".join(b64[i:i+64] for i in range(0, len(b64), 64)) + "\n"
    pem += "-----END PUBLIC KEY-----\n"
    if len(sys.argv) > 2:
        open(sys.argv[2], "w").write(pem)
    else:
        print(pem, end="")

if __name__ == "__main__":
    main()
