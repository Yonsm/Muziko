package library

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf16"
)

const (
	maxTagReadBytes   = 512 << 10 // 扫描标签最多读 512KB，兼顾速度与低内存
	maxCoverReadBytes = 4 << 20   // 提取封面最多读 4MB
)

// AudioMeta 保存从音频文件头部解析出的真实标签元数据。
type AudioMeta struct {
	Title    string
	Artist   string
	Album    string
	HasCover bool
}

// ReadAudioMeta 使用纯 Go 标准库解析 MP3(ID3v2) / FLAC(VorbisComment) / M4A(MP4 ilst) 标签。
func ReadAudioMeta(path string) AudioMeta {
	ext := strings.ToLower(filepath.Ext(path))
	switch ext {
	case ".mp3", ".flac", ".m4a", ".aac":
	default:
		return AudioMeta{}
	}
	f, err := os.Open(path)
	if err != nil {
		return AudioMeta{}
	}
	defer f.Close()
	return ReadAudioMetaFile(f, ext)
}

// ReadAudioMetaFile 从已定位到文件起始位置的句柄读取标签。
func ReadAudioMetaFile(f *os.File, ext string) AudioMeta {
	switch ext {
	case ".mp3":
		return readID3v2Meta(f)
	case ".flac":
		return readFLACMeta(f)
	case ".m4a", ".aac":
		return readMP4Meta(f)
	default:
		return AudioMeta{}
	}
}

// ExtractCover 从音频文件中提取内嵌专辑封面图片（JPEG/PNG/WebP）。
func ExtractCover(path string) ([]byte, string, bool) {
	ext := strings.ToLower(filepath.Ext(path))
	switch ext {
	case ".mp3":
		return extractID3v2Cover(path)
	case ".flac":
		return extractFLACCover(path)
	case ".m4a", ".aac":
		return extractMP4Cover(path)
	default:
		return nil, "", false
	}
}

/* ==================== MP3 ID3v2 解析 ==================== */

func readID3v2Header(f *os.File) (ver byte, tagSize int, ok bool) {
	var hdr [10]byte
	if _, err := io.ReadFull(f, hdr[:]); err != nil {
		return 0, 0, false
	}
	if string(hdr[0:3]) != "ID3" {
		return 0, 0, false
	}
	ver = hdr[3]
	if ver < 2 || ver > 4 {
		return 0, 0, false
	}
	tagSize = decodeSyncsafe(hdr[6:10])
	if tagSize <= 0 {
		return 0, 0, false
	}
	return ver, tagSize, true
}

func decodeSyncsafe(b []byte) int {
	if len(b) < 4 {
		return 0
	}
	return int(b[0]&0x7f)<<21 | int(b[1]&0x7f)<<14 | int(b[2]&0x7f)<<7 | int(b[3]&0x7f)
}

func readID3v2Meta(f *os.File) AudioMeta {
	ver, tagSize, ok := readID3v2Header(f)
	if !ok {
		return AudioMeta{}
	}
	remaining := min(tagSize, maxTagReadBytes)
	window := &io.LimitedReader{R: f, N: int64(remaining)}
	r := bufio.NewReaderSize(window, min(remaining, 1024))
	hdrLen := id3FrameHeaderLen(ver)
	var hdr [10]byte
	var meta AudioMeta
	for remaining >= hdrLen {
		if _, err := io.ReadFull(r, hdr[:hdrLen]); err != nil || hdr[0] == 0 {
			break
		}
		remaining -= hdrLen
		id, size := id3FrameHeader(ver, hdr[:hdrLen])
		var text *string
		switch id {
		case "TIT2", "TT2":
			text = &meta.Title
		case "TPE1", "TP1":
			text = &meta.Artist
		case "TALB", "TAL":
			text = &meta.Album
		case "APIC", "PIC":
			// 即使帧被截断，只要扫描窗口内还有实际载荷，仍标记封面存在。
			if remaining > 0 {
				if _, err := r.Peek(1); err == nil {
					meta.HasCover = true
				}
			}
		}
		if size <= 0 || size > remaining || (text == nil && meta.Title != "" && meta.Artist != "" && meta.Album != "" && meta.HasCover) {
			break
		}
		if text != nil && *text == "" {
			if size <= r.Size() {
				payload, err := r.Peek(size)
				if err != nil {
					break
				}
				*text = decodeID3Text(payload)
				_, _ = r.Discard(size)
			} else {
				payload := make([]byte, size)
				if _, err := io.ReadFull(r, payload); err != nil {
					break
				}
				*text = decodeID3Text(payload)
			}
		} else if skip := size - r.Buffered(); skip > 0 {
			// 跳过缓冲区之外的载荷，不把大封面读入内存。
			if _, err := f.Seek(int64(skip), io.SeekCurrent); err == nil {
				window.N -= int64(skip)
				r.Reset(window)
			} else if _, err := r.Discard(size); err != nil {
				break
			}
		} else {
			_, _ = r.Discard(size)
		}
		remaining -= size
		if meta.Title != "" && meta.Artist != "" && meta.Album != "" && meta.HasCover {
			break
		}
	}
	return meta
}

func extractID3v2Cover(path string) ([]byte, string, bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, "", false
	}
	defer f.Close()

	ver, tagSize, ok := readID3v2Header(f)
	if !ok {
		return nil, "", false
	}
	readLen := tagSize
	if readLen > maxCoverReadBytes {
		readLen = maxCoverReadBytes
	}
	buf := make([]byte, readLen)
	n, _ := io.ReadFull(f, buf)
	buf = buf[:n]

	var img []byte
	var mime string
	walkID3v2Frames(ver, buf, func(id string, payload []byte) bool {
		if id != "APIC" && id != "PIC" {
			return true
		}
		data, m, found := parseAPIC(id == "PIC", payload)
		if found {
			img = data
			mime = m
			return false
		}
		return true
	})
	if len(img) == 0 {
		return nil, "", false
	}
	return img, mime, true
}

func id3FrameHeaderLen(ver byte) int {
	if ver == 2 {
		return 6
	}
	return 10
}

func id3FrameHeader(ver byte, hdr []byte) (string, int) {
	switch ver {
	case 2:
		return string(hdr[:3]), int(hdr[3])<<16 | int(hdr[4])<<8 | int(hdr[5])
	case 4:
		return string(hdr[:4]), decodeSyncsafe(hdr[4:8])
	default:
		return string(hdr[:4]), int(binary.BigEndian.Uint32(hdr[4:8]))
	}
}

func walkID3v2Frames(ver byte, buf []byte, fn func(id string, payload []byte) bool) {
	pos := 0
	hdrLen := id3FrameHeaderLen(ver)
	for pos+hdrLen <= len(buf) {
		if buf[pos] == 0 {
			break
		}
		id, size := id3FrameHeader(ver, buf[pos:pos+hdrLen])
		pos += hdrLen
		if size <= 0 || size > len(buf)-pos {
			// 若是 APIC 帧被截断（如仅读了 512KB 头），标记 HasCover 仍有效
			if (id == "APIC" || id == "PIC") && pos < len(buf) {
				fn(id, buf[pos:])
			}
			break
		}
		if !fn(id, buf[pos:pos+size]) {
			break
		}
		pos += size
	}
}

func decodeID3Text(b []byte) string {
	if len(b) < 2 {
		return ""
	}
	enc := b[0]
	raw := b[1:]
	switch enc {
	case 0: // ISO-8859-1 / Latin-1（部分中文 MP3 也误标为 0 实为 UTF-8）
		raw = bytes.TrimRight(raw, "\x00")
		return strings.TrimSpace(string(raw))
	case 3: // UTF-8
		raw = bytes.TrimRight(raw, "\x00")
		return strings.TrimSpace(string(raw))
	case 1, 2: // UTF-16 (with BOM or BE)
		return strings.TrimSpace(decodeUTF16(raw, enc == 2))
	default:
		return ""
	}
}

func decodeUTF16(raw []byte, defaultBE bool) string {
	if len(raw) < 2 {
		return ""
	}
	bigEndian := defaultBE
	if raw[0] == 0xFF && raw[1] == 0xFE {
		bigEndian = false
		raw = raw[2:]
	} else if raw[0] == 0xFE && raw[1] == 0xFF {
		bigEndian = true
		raw = raw[2:]
	}
	n := len(raw) / 2
	u16 := make([]uint16, 0, n)
	for i := 0; i < n; i++ {
		var v uint16
		if bigEndian {
			v = binary.BigEndian.Uint16(raw[i*2 : i*2+2])
		} else {
			v = binary.LittleEndian.Uint16(raw[i*2 : i*2+2])
		}
		if v == 0 {
			break
		}
		u16 = append(u16, v)
	}
	return string(utf16.Decode(u16))
}

func parseAPIC(isV22 bool, b []byte) ([]byte, string, bool) {
	if len(b) < 6 {
		return nil, "", false
	}
	enc := b[0]
	pos := 1
	var mime string
	if isV22 {
		if pos+3 > len(b) {
			return nil, "", false
		}
		fmtStr := strings.ToUpper(string(b[pos : pos+3]))
		pos += 3
		if fmtStr == "PNG" {
			mime = "image/png"
		} else {
			mime = "image/jpeg"
		}
	} else {
		nul := bytes.IndexByte(b[pos:], 0)
		if nul < 0 {
			return nil, "", false
		}
		mime = strings.TrimSpace(string(b[pos : pos+nul]))
		pos += nul + 1
	}
	if pos >= len(b) {
		return nil, "", false
	}
	pos++ // picture type byte
	// skip description (null-terminated)
	if enc == 1 || enc == 2 {
		for pos+1 < len(b) {
			if b[pos] == 0 && b[pos+1] == 0 {
				pos += 2
				break
			}
			pos += 2
		}
	} else {
		nul := bytes.IndexByte(b[pos:], 0)
		if nul < 0 {
			return nil, "", false
		}
		pos += nul + 1
	}
	if pos >= len(b) {
		return nil, "", false
	}
	img := b[pos:]
	return img, detectImageMIME(img, mime), len(img) > 16
}

/* ==================== FLAC VorbisComment & PICTURE 解析 ==================== */

func readFLACMeta(f *os.File) AudioMeta {
	var magic [4]byte
	if _, err := io.ReadFull(f, magic[:]); err != nil || string(magic[:]) != "fLaC" {
		return AudioMeta{}
	}
	var meta AudioMeta
	for {
		var hdr [4]byte
		if _, err := io.ReadFull(f, hdr[:]); err != nil {
			break
		}
		isLast := (hdr[0] & 0x80) != 0
		blockType := hdr[0] & 0x7f
		length := int(hdr[1])<<16 | int(hdr[2])<<8 | int(hdr[3])

		if blockType == 4 && length > 0 && length <= maxTagReadBytes {
			buf := make([]byte, length)
			if _, err := io.ReadFull(f, buf); err == nil {
				parseVorbisComment(buf, &meta)
			}
		} else if blockType == 6 && length > 0 {
			meta.HasCover = true
			if _, err := f.Seek(int64(length), io.SeekCurrent); err != nil {
				break
			}
		} else {
			if _, err := f.Seek(int64(length), io.SeekCurrent); err != nil {
				break
			}
		}
		if isLast {
			break
		}
	}
	return meta
}

func parseVorbisComment(b []byte, meta *AudioMeta) {
	if len(b) < 8 {
		return
	}
	vendorLen := uint64(binary.LittleEndian.Uint32(b[0:4]))
	if vendorLen > uint64(len(b)-8) {
		return
	}
	pos := 4 + int(vendorLen)
	count := binary.LittleEndian.Uint32(b[pos : pos+4])
	pos += 4
	for i := uint32(0); i < count && pos+4 <= len(b); i++ {
		cLen := uint64(binary.LittleEndian.Uint32(b[pos : pos+4]))
		pos += 4
		if cLen > uint64(len(b)-pos) {
			break
		}
		kv := string(b[pos : pos+int(cLen)])
		pos += int(cLen)
		if k, v, ok := strings.Cut(kv, "="); ok {
			v = strings.TrimSpace(v)
			switch strings.ToUpper(strings.TrimSpace(k)) {
			case "TITLE":
				if meta.Title == "" {
					meta.Title = v
				}
			case "ARTIST":
				if meta.Artist == "" {
					meta.Artist = v
				}
			case "ALBUM":
				if meta.Album == "" {
					meta.Album = v
				}
			}
		}
	}
}

func extractFLACCover(path string) ([]byte, string, bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, "", false
	}
	defer f.Close()

	var magic [4]byte
	if _, err := io.ReadFull(f, magic[:]); err != nil || string(magic[:]) != "fLaC" {
		return nil, "", false
	}
	for {
		var hdr [4]byte
		if _, err := io.ReadFull(f, hdr[:]); err != nil {
			break
		}
		isLast := (hdr[0] & 0x80) != 0
		blockType := hdr[0] & 0x7f
		length := int(hdr[1])<<16 | int(hdr[2])<<8 | int(hdr[3])

		if blockType == 6 && length > 32 && length <= maxCoverReadBytes {
			buf := make([]byte, length)
			if _, err := io.ReadFull(f, buf); err == nil {
				// 4B type + 4B mimeLen + mime + 4B descLen + desc + 16B dims + 4B dataLen + data
				pos := 4
				if pos+4 <= len(buf) {
					mimeLen := uint64(binary.BigEndian.Uint32(buf[pos : pos+4]))
					pos += 4
					if mimeLen <= uint64(len(buf)-pos) && pos+int(mimeLen)+4 <= len(buf) {
						mime := string(buf[pos : pos+int(mimeLen)])
						pos += int(mimeLen)
						descLen := uint64(binary.BigEndian.Uint32(buf[pos : pos+4]))
						pos += 4
						if descLen+20 <= uint64(len(buf)-pos) {
							pos += int(descLen) + 16
							dataLen := uint64(binary.BigEndian.Uint32(buf[pos : pos+4]))
							pos += 4
							if dataLen > 16 && dataLen <= uint64(len(buf)-pos) {
								img := buf[pos : pos+int(dataLen)]
								return img, detectImageMIME(img, mime), true
							}
						}
					}
				}
			}
		} else {
			if _, err := f.Seek(int64(length), io.SeekCurrent); err != nil {
				break
			}
		}
		if isLast {
			break
		}
	}
	return nil, "", false
}

/* ==================== MP4 / M4A Atom (ilst) 解析 ==================== */

func readMP4Meta(f *os.File) AudioMeta {
	fi, err := f.Stat()
	if err != nil {
		return AudioMeta{}
	}
	var meta AudioMeta
	walkMP4Atoms(f, 0, fi.Size(), &meta, nil, 0)
	return meta
}

func extractMP4Cover(path string) ([]byte, string, bool) {
	f, err := os.Open(path)
	if err != nil {
		return nil, "", false
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		return nil, "", false
	}
	var cover []byte
	var meta AudioMeta
	walkMP4Atoms(f, 0, fi.Size(), &meta, &cover, 0)
	if len(cover) < 16 {
		return nil, "", false
	}
	return cover, detectImageMIME(cover, ""), true
}

func walkMP4Atoms(f *os.File, start, end int64, meta *AudioMeta, coverOut *[]byte, depth int) {
	if depth > 16 {
		return
	}
	pos := start
	var hdr [8]byte
	for pos+8 <= end {
		if _, err := f.ReadAt(hdr[:], pos); err != nil {
			return
		}
		size := int64(binary.BigEndian.Uint32(hdr[0:4]))
		typ := string(hdr[4:8])
		hdrLen := int64(8)
		if size == 1 && pos+16 <= end {
			var ext [8]byte
			if _, err := f.ReadAt(ext[:], pos+8); err != nil {
				return
			}
			size = int64(binary.BigEndian.Uint64(ext[:]))
			hdrLen = 16
		} else if size == 0 {
			size = end - pos
		}
		if size < hdrLen || pos+size > end {
			return
		}
		bodyStart := pos + hdrLen
		bodyEnd := pos + size

		switch typ {
		case "moov", "udta", "ilst":
			walkMP4Atoms(f, bodyStart, bodyEnd, meta, coverOut, depth+1)
		case "meta":
			// FullBox: 4 bytes version+flags
			if bodyStart+4 < bodyEnd {
				walkMP4Atoms(f, bodyStart+4, bodyEnd, meta, coverOut, depth+1)
			}
		case "\xa9nam", "\xa9ART", "\xa9alb":
			if val := readMP4DataString(f, bodyStart, bodyEnd); val != "" {
				switch typ {
				case "\xa9nam":
					if meta.Title == "" {
						meta.Title = val
					}
				case "\xa9ART":
					if meta.Artist == "" {
						meta.Artist = val
					}
				case "\xa9alb":
					if meta.Album == "" {
						meta.Album = val
					}
				}
			}
		case "covr":
			meta.HasCover = true
			if coverOut != nil && len(*coverOut) == 0 {
				if data := readMP4DataBytes(f, bodyStart, bodyEnd, maxCoverReadBytes); len(data) > 16 {
					*coverOut = data
				}
			}
		}
		pos += size
	}
}

func readMP4DataString(f *os.File, start, end int64) string {
	b := readMP4DataBytes(f, start, end, 4096)
	return strings.TrimSpace(string(b))
}

func readMP4DataBytes(f *os.File, start, end int64, maxLen int) []byte {
	// data atom: 4B size + "data" + 4B type + 4B locale + payload
	if end-start < 16 {
		return nil
	}
	var hdr [16]byte
	if _, err := f.ReadAt(hdr[:], start); err != nil {
		return nil
	}
	if string(hdr[4:8]) != "data" {
		return nil
	}
	size := int64(binary.BigEndian.Uint32(hdr[0:4]))
	if size <= 16 || start+size > end {
		return nil
	}
	payloadLen := int(size - 16)
	if payloadLen > maxLen {
		return nil
	}
	out := make([]byte, payloadLen)
	if _, err := f.ReadAt(out, start+16); err != nil {
		return nil
	}
	return out
}

func detectImageMIME(data []byte, fallback string) string {
	if len(data) >= 8 && bytes.Equal(data[:8], []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) {
		return "image/png"
	}
	if len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
		return "image/jpeg"
	}
	if len(data) >= 12 && string(data[0:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return "image/webp"
	}
	switch strings.ToLower(strings.TrimSpace(fallback)) {
	case "image/png", "image/jpeg", "image/webp", "image/gif":
		return strings.ToLower(strings.TrimSpace(fallback))
	}
	return "image/jpeg"
}
