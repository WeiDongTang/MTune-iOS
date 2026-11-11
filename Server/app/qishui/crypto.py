"""spade_a(PlayAuth) → 32 位 hex AES-128 密钥。

算法精确移植自开源项目 soda-decrypt 的 lib/decode-spade.js
（其注释标注原始逆向来自 jixunmoe / export_music 讨论）：

1. Base64 解码 spade_a 得到 bytes；
2. paddingLength = (bytes[0] ^ bytes[1] ^ bytes[2]) - 48，
   有效数据为 bytes[1 .. len-padding]；
3. 内层解密：buff = [0xfa, 0x55] + payload，
   第 i 字节 raw = (payload[i] ^ buff[i]) - popcount(i) - 21，
   负值按 mod 255 归位（非负按 mod 256 写入字节）；
4. 结果首字节经 base36 解码得到尾部跳过的字节数，
   tmp[1 : endIndex] UTF-8 解码即 32 位 hex 密钥。

另提供 CENC 单样本 AES-128-CTR 解密工具（供加密资源离线解密参考，
服务端 /qishui/audio/stream 当前只透传未加密直链，见 README 已知限制）。
"""

from __future__ import annotations

import base64
import binascii
import re

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

_SPADE_PREFIX = bytes((0xFA, 0x55))
_HEX_KEY_RE = re.compile(r"^[0-9a-fA-F]{32}$")


def _decode_base36(value: int) -> int:
    """0-9 / a-z 的 base36 数值；非法字符返回 0xff（与 JS 实现一致）。"""
    if 48 <= value <= 57:
        return value - 48
    if 97 <= value <= 122:
        return value - 97 + 10
    return 0xFF


def _decrypt_inner(payload: bytes) -> bytes:
    buff = _SPADE_PREFIX + payload
    out = bytearray(len(payload))
    for i in range(len(payload)):
        raw = (payload[i] ^ buff[i]) - bin(i).count("1") - 21
        if raw >= 0:
            out[i] = raw % 256
        else:
            out[i] = ((raw % 255) + 255) % 255
    return bytes(out)


def decode_spade_a(spade_a: str) -> str:
    """把 spade_a 解成 32 位小写 hex 密钥；任何异常抛 ValueError。"""
    try:
        raw = base64.b64decode(str(spade_a or ""))
    except (binascii.Error, ValueError) as exc:
        raise ValueError("spade_a 不是合法的 base64") from exc
    if len(raw) < 3:
        raise ValueError("spade_a 太短")
    padding = (raw[0] ^ raw[1] ^ raw[2]) - 48
    if len(raw) < padding + 2:
        raise ValueError("spade_a padding 无效")
    payload = raw[1:len(raw) - padding]
    tmp = _decrypt_inner(payload)
    if not tmp:
        raise ValueError("内层解密失败")
    end_index = 1 + (len(raw) - padding - 2) - _decode_base36(tmp[0])
    key = bytes(tmp[1:end_index]).decode("utf-8", errors="replace")
    if not _HEX_KEY_RE.match(key):
        raise ValueError("未能提取 32 位 hex 密钥")
    return key.lower()


def hex_key_to_bytes(hex_key: str) -> bytes:
    """32 位 hex 字符串 → 16 字节 AES 密钥。"""
    if not _HEX_KEY_RE.match(hex_key or ""):
        raise ValueError("hex_key 必须是 32 位十六进制字符")
    return bytes.fromhex(hex_key)


def aes_ctr_decrypt_sample(key: bytes, iv8: bytes, data: bytes) -> bytes:
    """CENC 单样本 AES-128-CTR 解密：8 字节 IV 置于高 8 字节，低 8 字节补 0。"""
    if len(key) != 16:
        raise ValueError("AES-128 密钥必须 16 字节")
    counter = bytes(iv8)[:8].ljust(8, b"\x00") + b"\x00" * 8
    decryptor = Cipher(algorithms.AES(key), modes.CTR(counter)).decryptor()
    return decryptor.update(data) + decryptor.finalize()
