package source

import (
	"bytes"
	"errors"
	"image"
	"image/color"
	"image/png"
)

type qrVerSpec struct {
	ver, ec, g1, d1, g2, d2 int
	align                   []int
	verInfo                 uint32
}

// ISO/IEC 18004 EC Level L (Versions 1..10, max 271 bytes in Byte mode, fixed mask 0).
var qrVersL = []qrVerSpec{
	{1, 7, 1, 19, 0, 0, nil, 0},
	{2, 10, 1, 34, 0, 0, []int{6, 18}, 0},
	{3, 15, 1, 55, 0, 0, []int{6, 22}, 0},
	{4, 20, 1, 80, 0, 0, []int{6, 26}, 0},
	{5, 26, 1, 108, 0, 0, []int{6, 30}, 0},
	{6, 18, 2, 68, 0, 0, []int{6, 34}, 0},
	{7, 20, 2, 78, 0, 0, []int{6, 22, 38}, 0x07C94},
	{8, 24, 2, 97, 0, 0, []int{6, 24, 42}, 0x085BC},
	{9, 30, 2, 116, 0, 0, []int{6, 26, 46}, 0x09A99},
	{10, 18, 2, 68, 2, 69, []int{6, 28, 50}, 0x0A4D3},
}

// EncodeQRPNG 将文本编码为标准黑白二维码 PNG（零外部依赖，固定掩码 0，支持最多 271 字节）。
func EncodeQRPNG(content string, scale int) ([]byte, error) {
	if scale < 1 {
		scale = 6
	}
	grid, size, err := buildQRMatrix([]byte(content))
	if err != nil {
		return nil, err
	}
	const quiet = 4
	imgSize := (size + quiet*2) * scale
	img := image.NewPaletted(image.Rect(0, 0, imgSize, imgSize), color.Palette{color.White, color.Black})
	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			if !grid[y*size+x] {
				continue
			}
			px, py := (x+quiet)*scale, (y+quiet)*scale
			for dy := 0; dy < scale; dy++ {
				for dx := 0; dx < scale; dx++ {
					img.SetColorIndex(px+dx, py+dy, 1)
				}
			}
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func buildQRMatrix(data []byte) ([]bool, int, error) {
	var sp *qrVerSpec
	for i := range qrVersL {
		s := &qrVersL[i]
		cc := 8
		if s.ver >= 10 {
			cc = 16
		}
		if 4+cc+len(data)*8 <= (s.g1*s.d1+s.g2*s.d2)*8 {
			sp = s
			break
		}
	}
	if sp == nil {
		return nil, 0, errors.New("QR 内容过长")
	}

	totalData := sp.g1*sp.d1 + sp.g2*sp.d2
	bits := make([]byte, 0, totalData*8)
	push := func(v, n int) {
		for i := n - 1; i >= 0; i-- {
			bits = append(bits, byte((v>>i)&1))
		}
	}
	push(0b0100, 4)
	if sp.ver >= 10 {
		push(len(data), 16)
	} else {
		push(len(data), 8)
	}
	for _, b := range data {
		push(int(b), 8)
	}
	push(0, min(4, totalData*8-len(bits)))
	for len(bits)%8 != 0 {
		bits = append(bits, 0)
	}
	cw := make([]byte, 0, totalData)
	for i := 0; i < len(bits); i += 8 {
		var b byte
		for j := 0; j < 8; j++ {
			b = (b << 1) | bits[i+j]
		}
		cw = append(cw, b)
	}
	for pad := 0; len(cw) < totalData; pad++ {
		cw = append(cw, []byte{0xEC, 0x11}[pad&1])
	}

	gen := rsGen(sp.ec)
	var dBlks, eBlks [][]byte
	off := 0
	for _, grp := range [][2]int{{sp.g1, sp.d1}, {sp.g2, sp.d2}} {
		for i := 0; i < grp[0]; i++ {
			blk := cw[off : off+grp[1]]
			off += grp[1]
			dBlks = append(dBlks, blk)
			eBlks = append(eBlks, rsRem(blk, gen))
		}
	}
	stream := make([]byte, 0, totalData+(sp.g1+sp.g2)*sp.ec)
	for i := 0; i < max(sp.d1, sp.d2); i++ {
		for _, blk := range dBlks {
			if i < len(blk) {
				stream = append(stream, blk[i])
			}
		}
	}
	for i := 0; i < sp.ec; i++ {
		for _, blk := range eBlks {
			stream = append(stream, blk[i])
		}
	}

	size := sp.ver*4 + 17
	grid, fn := make([]bool, size*size), make([]bool, size*size)
	setFn := func(x, y int, dark bool) {
		if x >= 0 && y >= 0 && x < size && y < size {
			grid[y*size+x], fn[y*size+x] = dark, true
		}
	}
	for _, c := range [][2]int{{3, 3}, {size - 4, 3}, {3, size - 4}} {
		for dy := -4; dy <= 4; dy++ {
			for dx := -4; dx <= 4; dx++ {
				d := max(absInt(dx), absInt(dy))
				setFn(c[0]+dx, c[1]+dy, d != 2 && d != 4)
			}
		}
	}
	for i := 0; i < size; i++ {
		if !fn[6*size+i] {
			setFn(i, 6, i%2 == 0)
		}
		if !fn[i*size+6] {
			setFn(6, i, i%2 == 0)
		}
	}
	for iy, cy := range sp.align {
		for ix, cx := range sp.align {
			last := len(sp.align) - 1
			if (ix == 0 && iy == 0) || (ix == 0 && iy == last) || (ix == last && iy == 0) {
				continue
			}
			for dy := -2; dy <= 2; dy++ {
				for dx := -2; dx <= 2; dx++ {
					setFn(cx+dx, cy+dy, max(absInt(dx), absInt(dy)) != 1)
				}
			}
		}
	}

	// Format info (EC Level L, mask 0 => 0x77C4) + dark module + Version info (>= 7).
	const fmtL0 uint16 = 0x77C4
	fbit := func(i int) bool { return ((fmtL0 >> i) & 1) != 0 }
	for i := 0; i <= 5; i++ {
		setFn(8, i, fbit(i))
	}
	setFn(8, 7, fbit(6))
	setFn(8, 8, fbit(7))
	setFn(7, 8, fbit(8))
	for i := 9; i < 15; i++ {
		setFn(14-i, 8, fbit(i))
	}
	for i := 0; i < 8; i++ {
		setFn(size-1-i, 8, fbit(i))
	}
	for i := 8; i < 15; i++ {
		setFn(8, size-15+i, fbit(i))
	}
	setFn(8, size-8, true)
	if sp.verInfo != 0 {
		for i := 0; i < 18; i++ {
			b := ((sp.verInfo >> i) & 1) != 0
			setFn(size-11+i%3, i/3, b)
			setFn(i/3, size-11+i%3, b)
		}
	}

	// Place data bits in zigzag order with fixed mask 0: (x+y)%2 == 0.
	bitIdx, totalBits := 0, len(stream)*8
	for right := size - 1; right >= 1; right -= 2 {
		if right == 6 {
			right = 5
		}
		up := ((right + 1) & 2) == 0
		for step := 0; step < size; step++ {
			y := step
			if up {
				y = size - 1 - step
			}
			for dx := 0; dx < 2; dx++ {
				x := right - dx
				if fn[y*size+x] {
					continue
				}
				var dark bool
				if bitIdx < totalBits {
					dark = ((stream[bitIdx>>3] >> (7 - (bitIdx & 7))) & 1) != 0
					bitIdx++
				}
				if (x+y)%2 == 0 {
					dark = !dark
				}
				grid[y*size+x] = dark
			}
		}
	}
	return grid, size, nil
}

func gfMul(x, y byte) byte {
	var z byte
	for i := 7; i >= 0; i-- {
		if z&0x80 != 0 {
			z = (z << 1) ^ 0x1D
		} else {
			z <<= 1
		}
		if (y>>i)&1 != 0 {
			z ^= x
		}
	}
	return z
}

func rsGen(deg int) []byte {
	res := make([]byte, deg)
	res[deg-1] = 1
	var root byte = 1
	for i := 0; i < deg; i++ {
		for j := 0; j < deg; j++ {
			res[j] = gfMul(res[j], root)
			if j+1 < deg {
				res[j] ^= res[j+1]
			}
		}
		root = gfMul(root, 2)
	}
	return res
}

func rsRem(data, gen []byte) []byte {
	rem := make([]byte, len(gen))
	for _, b := range data {
		f := b ^ rem[0]
		copy(rem, rem[1:])
		rem[len(rem)-1] = 0
		for i, g := range gen {
			rem[i] ^= gfMul(g, f)
		}
	}
	return rem
}

func absInt(x int) int {
	if x < 0 {
		return -x
	}
	return x
}
