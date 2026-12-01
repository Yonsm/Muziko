package library

import (
	"bytes"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func writeTempFile(t *testing.T, dir, rel string, data []byte) string {
	t.Helper()
	full := filepath.Join(dir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", full, err)
	}
	if err := os.WriteFile(full, data, 0o644); err != nil {
		t.Fatalf("write %s: %v", full, err)
	}
	return full
}

func encodeSyncsafe(n int) [4]byte {
	return [4]byte{byte((n >> 21) & 0x7f), byte((n >> 14) & 0x7f), byte((n >> 7) & 0x7f), byte(n & 0x7f)}
}

func buildID3v2(ver byte, frames ...struct {
	id   string
	data []byte
}) []byte {
	var body bytes.Buffer
	for _, fr := range frames {
		body.WriteString(fr.id)
		if ver == 4 {
			sz := encodeSyncsafe(len(fr.data))
			body.Write(sz[:])
		} else {
			_ = binary.Write(&body, binary.BigEndian, uint32(len(fr.data)))
		}
		body.Write([]byte{0, 0})
		body.Write(fr.data)
	}
	var out bytes.Buffer
	out.WriteString("ID3")
	out.Write([]byte{ver, 0, 0})
	sz := encodeSyncsafe(body.Len())
	out.Write(sz[:])
	out.Write(body.Bytes())
	return out.Bytes()
}

func buildFLAC(comments []string, img []byte, mime string) []byte {
	var out bytes.Buffer
	out.WriteString("fLaC")
	var vc bytes.Buffer
	_ = binary.Write(&vc, binary.LittleEndian, uint32(4))
	vc.WriteString("test")
	_ = binary.Write(&vc, binary.LittleEndian, uint32(len(comments)))
	for _, c := range comments {
		_ = binary.Write(&vc, binary.LittleEndian, uint32(len(c)))
		vc.WriteString(c)
	}
	writeBlock := func(blockType byte, last bool, payload []byte) {
		if last {
			blockType |= 0x80
		}
		n := len(payload)
		out.Write([]byte{blockType, byte(n >> 16), byte(n >> 8), byte(n)})
		out.Write(payload)
	}
	writeBlock(4, len(img) == 0, vc.Bytes())
	if len(img) > 0 {
		var pic bytes.Buffer
		_ = binary.Write(&pic, binary.BigEndian, uint32(3))
		_ = binary.Write(&pic, binary.BigEndian, uint32(len(mime)))
		pic.WriteString(mime)
		_ = binary.Write(&pic, binary.BigEndian, uint32(0)) // desc
		pic.Write(make([]byte, 16))                         // dims
		_ = binary.Write(&pic, binary.BigEndian, uint32(len(img)))
		pic.Write(img)
		writeBlock(6, true, pic.Bytes())
	}
	return out.Bytes()
}

func mp4Atom(typ string, body []byte) []byte {
	var b bytes.Buffer
	_ = binary.Write(&b, binary.BigEndian, uint32(8+len(body)))
	b.WriteString(typ)
	b.Write(body)
	return b.Bytes()
}

func mp4DataAtom(typ string, payload []byte) []byte {
	var d bytes.Buffer
	_ = binary.Write(&d, binary.BigEndian, uint32(16+len(payload)))
	d.WriteString("data")
	d.Write(make([]byte, 8))
	d.Write(payload)
	return mp4Atom(typ, d.Bytes())
}

func buildM4A(title, artist, album string, cover []byte) []byte {
	var ilst bytes.Buffer
	if title != "" {
		ilst.Write(mp4DataAtom("\xa9nam", []byte(title)))
	}
	if artist != "" {
		ilst.Write(mp4DataAtom("\xa9ART", []byte(artist)))
	}
	if album != "" {
		ilst.Write(mp4DataAtom("\xa9alb", []byte(album)))
	}
	if len(cover) > 0 {
		ilst.Write(mp4DataAtom("covr", cover))
	}
	metaBody := append([]byte{0, 0, 0, 0}, mp4Atom("ilst", ilst.Bytes())...)
	return mp4Atom("moov", mp4Atom("udta", mp4Atom("meta", metaBody)))
}

func TestReadAudioMetaAndExtractCover(t *testing.T) {
	dir := t.TempDir()
	fakeJPG := append([]byte{0xFF, 0xD8, 0xFF, 0xE0}, bytes.Repeat([]byte{0x11}, 24)...)
	fakePNG := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x22}, 24)...)

	utf16LETitle := []byte{1, 0xFF, 0xFE, 'H', 0, 'i', 0, 0, 0}
	apicJPG := append(append([]byte{0}, "image/jpeg\x00\x03\x00"...), fakeJPG...)

	cases := []struct {
		name     string
		file     string
		data     []byte
		wantMeta AudioMeta
		wantMIME string
	}{
		{
			name: "mp3_id3v23_utf16_and_apic",
			file: "a.mp3",
			data: buildID3v2(3,
				struct {
					id   string
					data []byte
				}{"TIT2", utf16LETitle},
				struct {
					id   string
					data []byte
				}{"TPE1", append([]byte{3}, "周杰伦"...)},
				struct {
					id   string
					data []byte
				}{"TALB", append([]byte{0}, "Fantasy\x00"...)},
				struct {
					id   string
					data []byte
				}{"APIC", apicJPG},
			),
			wantMeta: AudioMeta{Title: "Hi", Artist: "周杰伦", Album: "Fantasy", HasCover: true},
			wantMIME: "image/jpeg",
		},
		{
			name: "mp3_id3v24_syncsafe",
			file: "b.mp3",
			data: buildID3v2(4,
				struct {
					id   string
					data []byte
				}{"TIT2", append([]byte{3}, "Song 24"...)},
			),
			wantMeta: AudioMeta{Title: "Song 24"},
		},
		{
			name:     "flac_vorbis_and_picture",
			file:     "c.flac",
			data:     buildFLAC([]string{"TITLE=晴天", "artist=Jay", "ALBUM=叶惠美"}, fakePNG, "image/png"),
			wantMeta: AudioMeta{Title: "晴天", Artist: "Jay", Album: "叶惠美", HasCover: true},
			wantMIME: "image/png",
		},
		{
			name:     "m4a_ilst_and_covr",
			file:     "d.m4a",
			data:     buildM4A("稻香", "周杰伦", "魔杰座", fakePNG),
			wantMeta: AudioMeta{Title: "稻香", Artist: "周杰伦", Album: "魔杰座", HasCover: true},
			wantMIME: "image/png",
		},
		{
			name: "truncated_and_malformed_safe",
			file: "bad.mp3",
			data: []byte("ID3\x03\x00\x00\x00\x00\x00\x20TIT2\x00\x00\x00\xff"),
		},
		{
			name: "malformed_flac_safe",
			file: "bad.flac",
			data: []byte("fLaC\x84\x00\x00\x04\xff\xff\xff\xff"),
		},
		{
			name: "malformed_m4a_safe",
			file: "bad.m4a",
			data: []byte{0, 0, 0, 12, 'm', 'o', 'o', 'v', 0, 0, 0, 1},
		},
		{
			name: "unsupported_ext",
			file: "note.txt",
			data: []byte("hello"),
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := writeTempFile(t, dir, tc.file, tc.data)
			if got := ReadAudioMeta(p); got != tc.wantMeta {
				t.Fatalf("ReadAudioMeta = %+v, want %+v", got, tc.wantMeta)
			}
			img, mime, ok := ExtractCover(p)
			if tc.wantMIME == "" {
				if ok {
					t.Fatalf("expected no cover, got %s (%d bytes)", mime, len(img))
				}
				return
			}
			if !ok || mime != tc.wantMIME || len(img) < 16 {
				t.Fatalf("ExtractCover = (%d bytes, %q, %v), want mime %q", len(img), mime, ok, tc.wantMIME)
			}
		})
	}
}

func TestStoreScanFindPageAndDelete(t *testing.T) {
	root := t.TempDir()
	writeTempFile(t, root, "Jay/Fantasy/Jay - 爱在西元前.mp3", buildID3v2(3))
	writeTempFile(t, root, "Pop/Tagged.flac", buildFLAC([]string{"TITLE=七里香", "ARTIST=周杰伦", "ALBUM=七里香"}, nil, ""))
	writeTempFile(t, root, ".hidden/skip.mp3", buildID3v2(3))
	writeTempFile(t, root, "readme.txt", []byte("ignore"))

	st := New(root, 100)
	n, err := st.Scan()
	if err != nil || n != 2 {
		t.Fatalf("Scan = (%d, %v), want (2, nil)", n, err)
	}
	if f, ok := st.FindTrack("七里香", "周杰伦"); !ok || f != "Pop/Tagged.flac" {
		t.Fatalf("FindTrack tagged = (%q, %v)", f, ok)
	}
	if f, ok := st.FindTrack("爱在西元前", "Jay"); !ok || f != "Jay/Fantasy/Jay - 爱在西元前.mp3" {
		t.Fatalf("FindTrack fallback = (%q, %v)", f, ok)
	}

	page, total, _, _, dirs, counts := st.PageStatus(0, 10, nil, true)
	if total != 2 || len(page) != 2 || counts["Jay"] != 1 || counts["Jay/Fantasy"] != 1 || len(dirs) != 3 {
		t.Fatalf("PageStatus unexpected: total=%d len=%d dirs=%v counts=%v", total, len(page), dirs, counts)
	}
	outside := writeTempFile(t, filepath.Dir(root), "outside.mp3", []byte("keep"))
	_ = st.DeleteTrack("../outside.mp3")
	if _, err := os.Stat(outside); err != nil {
		t.Fatalf("outside file must not be deleted: %v", err)
	}
	if err := st.DeleteTrack("readme.txt"); err == nil {
		t.Fatal("expected unsupported ext rejection")
	}
	if err := st.DeleteTrack("Jay/Fantasy/Jay - 爱在西元前.mp3"); err != nil {
		t.Fatalf("DeleteTrack failed: %v", err)
	}
	if st.Count() != 1 {
		t.Fatalf("Count after delete = %d, want 1", st.Count())
	}
	if _, err := os.Stat(filepath.Join(root, "Jay")); !os.IsNotExist(err) {
		t.Fatalf("expected empty parent dir Jay to be removed")
	}
}

func TestSortByModTimeDescThenFileAsc(t *testing.T) {
	root := t.TempDir()
	base := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	for _, item := range []struct {
		file string
		at   time.Time
	}{
		{"a_old.mp3", base},
		{"b_same.mp3", base.Add(time.Minute)},
		{"a_same.mp3", base.Add(time.Minute)},
		{"z_new.mp3", base.Add(2 * time.Minute)},
	} {
		p := writeTempFile(t, root, item.file, buildID3v2(3))
		if err := os.Chtimes(p, item.at, item.at); err != nil {
			t.Fatalf("chtimes %s: %v", item.file, err)
		}
	}
	st := New(root, 10)
	if _, err := st.Scan(); err != nil {
		t.Fatalf("Scan: %v", err)
	}
	st.AddPublishedTrack(Track{File: "c_dl.mp3", ModTime: base.Add(3 * time.Minute).UnixNano()})
	got := st.Tracks()
	want := []string{"c_dl.mp3", "z_new.mp3", "a_same.mp3", "b_same.mp3", "a_old.mp3"}
	if len(got) != len(want) {
		t.Fatalf("len = %d, want %d", len(got), len(want))
	}
	for i, f := range want {
		if got[i].File != f {
			t.Fatalf("track[%d] = %q, want %q", i, got[i].File, f)
		}
	}
}
