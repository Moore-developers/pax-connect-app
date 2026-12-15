// Package siteicon owns bounded website icon decoding and private cache lifetime.
// It accepts anonymous bytes from an injected network boundary, never routes or proto.
package siteicon

import (
	"bytes"
	"encoding/binary"
	"errors"
	"golang.org/x/image/bmp"
	"golang.org/x/image/draw"
	_ "golang.org/x/image/webp"
	"golang.org/x/net/idna"
	"image"
	_ "image/jpeg"
	"image/png"
	"net/netip"
	"strings"
)

var ErrTarget = errors.New("icon_target_disallowed")
var ErrImage = errors.New("icon_invalid_image")

// Host accepts only public DNS-shaped hostnames, never URLs or literal addresses.
func Host(raw string) (string, error) {
	host := strings.ToLower(strings.TrimSuffix(raw, "."))
	if len(host) == 0 || len(host) > 253 || strings.ContainsAny(host, "/:@?#\\\x00 \t\r\n") {
		return "", ErrTarget
	}
	host, err := idna.Lookup.ToASCII(host)
	if err != nil {
		return "", ErrTarget
	}
	if _, e := netip.ParseAddr(host); e == nil {
		return "", ErrTarget
	}
	if !strings.Contains(host, ".") {
		return "", ErrTarget
	}
	for _, suffix := range []string{"localhost", "local", "internal", "home", "lan", "test", "invalid", "onion", "arpa"} {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return "", ErrTarget
		}
	}
	for _, part := range strings.Split(host, ".") {
		if len(part) == 0 || len(part) > 63 || part[0] == '-' || part[len(part)-1] == '-' {
			return "", ErrTarget
		}
		for _, c := range part {
			if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' {
				continue
			}
			return "", ErrTarget
		}
	}
	return host, nil
}

// Decode64 validates dimensions, decodes ICO/PNG/JPEG/WebP, and scales to 64×64 NRGBA.
func Decode64(raw []byte) (*image.NRGBA, error) {
	if len(raw) == 0 || len(raw) > 1<<20 {
		return nil, ErrImage
	}
	if len(raw) >= 6 && binary.LittleEndian.Uint16(raw[:2]) == 0 && binary.LittleEndian.Uint16(raw[2:4]) == 1 {
		count := int(binary.LittleEndian.Uint16(raw[4:6]))
		if count == 0 || count > 256 || 6+count*16 > len(raw) {
			return nil, ErrImage
		}
		type icoCand struct {
			data  []byte
			isPNG bool
			bpp   int
			area  int
		}
		var cands []icoCand
		for i := 0; i < count; i++ {
			entry := raw[6+i*16:]
			w, h := int(entry[0]), int(entry[1])
			if w == 0 {
				w = 256
			}
			if h == 0 {
				h = 256
			}
			bpp := int(binary.LittleEndian.Uint16(entry[6:8]))
			n, o := uint64(binary.LittleEndian.Uint32(entry[8:12])), uint64(binary.LittleEndian.Uint32(entry[12:16]))
			if o+n > uint64(len(raw)) || n == 0 {
				continue
			}
			slice := raw[o : o+n]
			cands = append(cands, icoCand{
				data:  slice,
				isPNG: bytes.HasPrefix(slice, []byte("\x89PNG\r\n\x1a\n")),
				bpp:   bpp,
				area:  w * h,
			})
		}
		if len(cands) == 0 {
			return nil, ErrImage
		}
		// Pick best decodable candidate: prefer PNG or 32-bit, then highest area.
		for pass := 0; pass < 3; pass++ {
			bestIdx := -1
			bestArea := -1
			for idx, c := range cands {
				if pass == 0 && !c.isPNG {
					continue
				}
				if pass == 1 && c.bpp != 32 {
					continue
				}
				if c.area > bestArea {
					bestArea = c.area
					bestIdx = idx
				}
			}
			if bestIdx < 0 {
				continue
			}
			cand := cands[bestIdx]
			if cand.isPNG {
				raw = cand.data
				goto decodeStandard
			}
			if img, ok := decodeICODIB(cand.data); ok {
				return scale64(img), nil
			}
		}
		// Fallback: try every remaining candidate in order of descending area.
		for _, cand := range cands {
			if cand.isPNG {
				raw = cand.data
				goto decodeStandard
			}
			if img, ok := decodeICODIB(cand.data); ok {
				return scale64(img), nil
			}
		}
		return nil, ErrImage
	}
decodeStandard:
	cfg, format, err := image.DecodeConfig(bytes.NewReader(raw))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > 1024 || cfg.Height > 1024 {
		return nil, ErrImage
	}
	if format != "png" && format != "jpeg" && format != "webp" {
		return nil, ErrImage
	}
	img, _, err := image.Decode(bytes.NewReader(raw))
	if err != nil {
		return nil, ErrImage
	}
	return scale64(img), nil
}

// decodeICODIB decodes 32/24/8/4-bit ICO BMP DIB entries and properly applies the
// trailing 1-bit AND transparency mask so transparent corners never turn solid black.
func decodeICODIB(best []byte) (image.Image, bool) {
	if len(best) < 40 || binary.LittleEndian.Uint32(best[:4]) != 40 {
		return nil, false
	}
	w := int(int32(binary.LittleEndian.Uint32(best[4:8])))
	h := int(int32(binary.LittleEndian.Uint32(best[8:12]))) / 2
	bits := int(binary.LittleEndian.Uint16(best[14:16]))
	compression := binary.LittleEndian.Uint32(best[16:20])
	if w <= 0 || h <= 0 || w > 1024 || h > 1024 || compression != 0 {
		return nil, false
	}
	if bits != 32 && bits != 24 && bits != 8 && bits != 4 {
		return nil, false
	}

	// Row stride in BMP XOR plane (4-byte aligned) and 1-bit AND mask plane (4-byte aligned).
	xorStride := ((w*bits + 31) / 32) * 4
	andStride := ((w + 31) / 32) * 4

	var dst *image.NRGBA
	var andOffset int

	if bits == 32 {
		xorBytes := xorStride * h
		if 40+xorBytes > len(best) {
			return nil, false
		}
		dst = image.NewNRGBA(image.Rect(0, 0, w, h))
		hasAlpha := false
		for y := 0; y < h; y++ {
			srcRow := best[40+(h-1-y)*xorStride:]
			for x := 0; x < w; x++ {
				b := srcRow[x*4+0]
				g := srcRow[x*4+1]
				r := srcRow[x*4+2]
				a := srcRow[x*4+3]
				if a != 0 {
					hasAlpha = true
				}
				off := dst.PixOffset(x, y)
				dst.Pix[off+0] = r
				dst.Pix[off+1] = g
				dst.Pix[off+2] = b
				dst.Pix[off+3] = a
			}
		}
		andOffset = 40 + xorBytes
		if !hasAlpha {
			// Legacy 32-bit ICO with all-zero alpha: treat XOR pixels as opaque, then apply AND mask.
			for i := 3; i < len(dst.Pix); i += 4 {
				dst.Pix[i] = 255
			}
			applyICOANDMask(dst, best, andOffset, w, h, andStride)
		}
		return dst, true
	}

	// 24/8/4-bit DIB: decode via standard BMP decoder, then apply the 1-bit AND mask.
	dib := append([]byte(nil), best...)
	binary.LittleEndian.PutUint32(dib[8:12], uint32(h))
	paletteBytes := 0
	if bits <= 8 {
		used := int(binary.LittleEndian.Uint32(best[32:36]))
		if used == 0 {
			used = 1 << bits
		}
		if used > 256 {
			return nil, false
		}
		paletteBytes = used * 4
	}
	file := make([]byte, 14)
	copy(file, "BM")
	binary.LittleEndian.PutUint32(file[2:6], uint32(len(dib)+14))
	binary.LittleEndian.PutUint32(file[10:14], uint32(54+paletteBytes))
	file = append(file, dib...)
	decoded, err := bmp.Decode(bytes.NewReader(file))
	if err != nil {
		return nil, false
	}
	dst = image.NewNRGBA(image.Rect(0, 0, w, h))
	draw.Draw(dst, dst.Bounds(), decoded, decoded.Bounds().Min, draw.Src)
	andOffset = 40 + paletteBytes + xorStride*h
	applyICOANDMask(dst, best, andOffset, w, h, andStride)
	return dst, true
}

func applyICOANDMask(dst *image.NRGBA, dib []byte, andOffset, w, h, andStride int) {
	if andOffset < 0 || andOffset+andStride*h > len(dib) {
		return
	}
	for y := 0; y < h; y++ {
		maskRow := dib[andOffset+(h-1-y)*andStride:]
		for x := 0; x < w; x++ {
			if (maskRow[x/8] & (0x80 >> (x % 8))) != 0 {
				off := dst.PixOffset(x, y)
				dst.Pix[off+0] = 0
				dst.Pix[off+1] = 0
				dst.Pix[off+2] = 0
				dst.Pix[off+3] = 0
			}
		}
	}
}

// PNG validates dimensions before decoding and strips metadata into a 64px PNG.
func PNG(raw []byte) ([]byte, error) {
	dst, err := Decode64(raw)
	if err != nil {
		return nil, err
	}
	return encodePNG(dst)
}

// BGRA64 converts a 64×64 NRGBA image into 16,384 bytes of premultiplied BGRA8888
// (CoreAnimation / Metal native pixel layout, zero conversion on macOS).
func BGRA64(dst *image.NRGBA) []byte {
	out := make([]byte, 64*64*4)
	pix := dst.Pix
	for i := 0; i < len(out); i += 4 {
		r := uint32(pix[i])
		g := uint32(pix[i+1])
		b := uint32(pix[i+2])
		a := uint32(pix[i+3])
		if a == 255 {
			out[i] = byte(b)
			out[i+1] = byte(g)
			out[i+2] = byte(r)
			out[i+3] = 255
		} else if a > 0 {
			out[i] = byte((b*a + 127) / 255)
			out[i+1] = byte((g*a + 127) / 255)
			out[i+2] = byte((r*a + 127) / 255)
			out[i+3] = byte(a)
		}
	}
	return out
}

func scale64(img image.Image) *image.NRGBA {
	dst := image.NewNRGBA(image.Rect(0, 0, 64, 64))
	bounds := img.Bounds()
	w, h := 64, 64
	if bounds.Dx() > bounds.Dy() {
		h = max(1, 64*bounds.Dy()/bounds.Dx())
	} else {
		w = max(1, 64*bounds.Dx()/bounds.Dy())
	}
	draw.ApproxBiLinear.Scale(dst, image.Rect((64-w)/2, (64-h)/2, (64+w)/2, (64+h)/2), img, bounds, draw.Src, nil)
	return dst
}

// PNGFromBGRA64 reconstructs a 64×64 PNG from premultiplied BGRA8888 pixels.
func PNGFromBGRA64(bgra []byte) ([]byte, error) {
	if len(bgra) != 64*64*4 {
		return nil, ErrImage
	}
	dst := image.NewNRGBA(image.Rect(0, 0, 64, 64))
	pix := dst.Pix
	for i := 0; i < len(bgra); i += 4 {
		b := uint32(bgra[i])
		g := uint32(bgra[i+1])
		r := uint32(bgra[i+2])
		a := uint32(bgra[i+3])
		if a == 255 {
			pix[i] = byte(r)
			pix[i+1] = byte(g)
			pix[i+2] = byte(b)
			pix[i+3] = 255
		} else if a > 0 {
			pix[i] = byte(min(255, (r*255+a/2)/a))
			pix[i+1] = byte(min(255, (g*255+a/2)/a))
			pix[i+2] = byte(min(255, (b*255+a/2)/a))
			pix[i+3] = byte(a)
		}
	}
	return encodePNG(dst)
}

func encodePNG(dst *image.NRGBA) ([]byte, error) {
	var buffer bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.BestSpeed}
	if err := enc.Encode(&buffer, dst); err != nil {
		return nil, ErrImage
	}
	return buffer.Bytes(), nil
}
