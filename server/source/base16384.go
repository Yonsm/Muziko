package source

import (
	"bytes"
	"compress/flate"
	"errors"
	"io"
	"strings"
)

const (
	b16384Base = 0x4E00
	b16384Max  = 0x8DFF
	b16384Pad  = 0x3D00
)

// EncodeBase16384 将任意字节流编码为 Base16384 汉字串（7 字节 → 4 字，尾部余数以 U+3D01..U+3D06 标记）。
func EncodeBase16384(src []byte) string {
	if len(src) == 0 {
		return ""
	}
	var b strings.Builder
	b.Grow(((len(src)*8+13)/14 + 1) * 3)
	for i := 0; i < len(src); i += 7 {
		rem := len(src) - i
		var blk [7]byte
		copy(blk[:], src[i:i+min(7, rem)])
		vals := [4]uint16{
			uint16(blk[0])<<6 | uint16(blk[1])>>2,
			uint16(blk[1]&0x03)<<12 | uint16(blk[2])<<4 | uint16(blk[3])>>4,
			uint16(blk[3]&0x0f)<<10 | uint16(blk[4])<<2 | uint16(blk[5])>>6,
			uint16(blk[5]&0x3f)<<8 | uint16(blk[6]),
		}
		n := 4
		if rem < 7 {
			n = (rem*8 + 13) / 14
		}
		for j := range n {
			b.WriteRune(rune(b16384Base + vals[j]))
		}
		if rem < 7 {
			b.WriteRune(rune(b16384Pad + rem))
		}
	}
	return b.String()
}

// DecodeBase16384 解码 Base16384 汉字串为原始字节流。
func DecodeBase16384(s string) ([]byte, error) {
	n := len(s)
	// Base16384 码位（U+4E00..U+8DFF）与尾标（U+3D01..U+3D06）在 UTF-8 中均严格占 3 字节，O(1) 快速拒绝非候选串。
	if n == 0 || n%3 != 0 {
		return nil, errors.New("无效的 Base16384 长度")
	}
	rem := 0
	if n >= 3 && s[n-3] == 0xE3 && s[n-2] == 0xB4 && s[n-1] >= 0x81 && s[n-1] <= 0x86 {
		rem = int(s[n-1] - 0x80)
		n -= 3
	}
	tail := 0
	if rem > 0 {
		tail = (rem*8 + 13) / 14
	}
	numRunes := n / 3
	if numRunes < tail || (numRunes-tail)%4 != 0 {
		return nil, errors.New("无效的 Base16384 长度")
	}
	fullBytes := (numRunes - tail) * 3
	out := make([]byte, 0, (numRunes-tail)/4*7+rem)
	unpack := func(sub string, take int) error {
		var v [4]uint16
		for i, off := 0, 0; off < len(sub); i, off = i+1, off+3 {
			b0, b1, b2 := sub[off], sub[off+1], sub[off+2]
			r := rune(b0&0x0f)<<12 | rune(b1&0x3f)<<6 | rune(b2&0x3f)
			if b0&0xf0 != 0xe0 || b1&0xc0 != 0x80 || b2&0xc0 != 0x80 || r < b16384Base || r > b16384Max {
				return errors.New("包含非法 Base16384 字符")
			}
			v[i] = uint16(r - b16384Base)
		}
		blk := [7]byte{
			byte(v[0] >> 6),
			byte((v[0]&0x3f)<<2 | v[1]>>12),
			byte(v[1] >> 4),
			byte((v[1]&0x0f)<<4 | v[2]>>10),
			byte(v[2] >> 2),
			byte((v[2]&0x03)<<6 | v[3]>>8),
			byte(v[3]),
		}
		out = append(out, blk[:take]...)
		return nil
	}
	for off := 0; off < fullBytes; off += 12 {
		if err := unpack(s[off:off+12], 7); err != nil {
			return nil, err
		}
	}
	if rem > 0 {
		if err := unpack(s[fullBytes:n], rem); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// EncodeCompressedSources 将 JSON 字节流以 Raw Deflate + Base16384 压缩为裸单行汉字串。
func EncodeCompressedSources(raw []byte) (string, error) {
	var buf bytes.Buffer
	w, err := flate.NewWriter(&buf, flate.BestCompression)
	if err != nil {
		return "", err
	}
	if _, err := w.Write(raw); err != nil {
		return "", err
	}
	if err := w.Close(); err != nil {
		return "", err
	}
	return EncodeBase16384(buf.Bytes()), nil
}

// DecodeCompressedSources 将裸 Base16384 + Raw Deflate 汉字串还原为 JSON 对象字节流（解压上限 1MB）。
func DecodeCompressedSources(s string) ([]byte, error) {
	compressed, err := DecodeBase16384(s)
	if err != nil {
		return nil, err
	}
	const maxDecompressedBytes = 1 << 20
	fr := flate.NewReader(bytes.NewReader(compressed))
	defer fr.Close()
	raw, err := io.ReadAll(io.LimitReader(fr, maxDecompressedBytes+1))
	if err != nil {
		return nil, errors.New("解压音源配置失败")
	}
	if len(raw) > maxDecompressedBytes {
		return nil, errors.New("音源配置过大（超过 1MB）")
	}
	if len(raw) == 0 || raw[0] != '{' {
		return nil, errors.New("音源配置必须是 JSON 对象")
	}
	return raw, nil
}

// LooksLikeSources 判断输入是否为显式音源配置（http(s):// URL 或纯 JSON 对象）。
func LooksLikeSources(s string) bool {
	return isHTTPURL(s) || (len(s) >= 2 && s[0] == '{' && s[len(s)-1] == '}')
}
