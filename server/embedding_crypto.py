"""AES-256-GCM for face embeddings at rest. Stored form: nonce (12) | ciphertext | tag (16)."""
from __future__ import annotations

import os

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

NONCE_BYTES = 12


def cipher() -> AESGCM:
    """The cipher; raises if EMBEDDING_KEY is missing or malformed."""
    try:
        key = bytes.fromhex(os.environ.get("EMBEDDING_KEY", ""))
    except ValueError:
        key = b""
    if len(key) != 32:
        raise RuntimeError("EMBEDDING_KEY must be 64 hex characters: openssl rand -hex 32")
    return AESGCM(key)


def _owner(user_id: int, model: str) -> bytes:
    """Authenticated with the vector, so it cannot be moved to another person's row."""
    return f"{user_id}:{model}".encode()


def encrypt(vec: bytes, user_id: int, model: str) -> bytes:
    nonce = os.urandom(NONCE_BYTES)     # never reuse one with the same key
    return nonce + cipher().encrypt(nonce, vec, _owner(user_id, model))


def decrypt(blob: bytes, user_id: int, model: str) -> bytes:
    return cipher().decrypt(blob[:NONCE_BYTES], blob[NONCE_BYTES:], _owner(user_id, model))
