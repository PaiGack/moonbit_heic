// To regenerate scripts/deep_golden.json, copy this file into a checkout of
// github.com/gen2brain/h265 at hevc/export_deep_golden_test.go, then run:
//
//   DEEP_GOLDEN_OUT=/abs/path/to/heic/scripts/deep_golden.json \
//     go test -tags noasm ./hevc/ -run TestExportDeepGolden -count=1 -v
//
// It drives the REAL upstream decoder on the two high-bit 4:2:0 fixtures the
// repository ships (10 and 12 bits) and packs the first decoded picture's
// Y/Cb/Cr samples as big-endian 16-bit bytes, which is the layout the MoonBit
// decoder returns. -tags noasm forces the readable pure-Go DSP path.

package hevc

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestExportDeepGolden(t *testing.T) {
	out := os.Getenv("DEEP_GOLDEN_OUT")
	if out == "" {
		t.Fatal("DEEP_GOLDEN_OUT is not set")
	}

	// The shipped 12-bit conformance stream uses WPP, which this port does
	// not implement. Make a single-slice 12-bit I frame with upstream's own
	// encoder so both sides decode the same supported access unit.
	encoded := filepath.Join("testdata", "encoded12_64x64.h265")
	frame := Frame{
		StrideY: 64, StrideC: 32,
		Y16: make([]uint16, 64*64), Cb16: make([]uint16, 32*32), Cr16: make([]uint16, 32*32),
	}
	for y := 0; y < 64; y++ {
		for x := 0; x < 64; x++ {
			frame.Y16[y*64+x] = uint16((x*4 + y*3) % 4096)
		}
	}
	for y := 0; y < 32; y++ {
		for x := 0; x < 32; x++ {
			frame.Cb16[y*32+x] = uint16(2048 + (x*7+y*5)%512)
			frame.Cr16[y*32+x] = uint16(2048 + (x*3+y*11)%512)
		}
	}
	enc, err := NewEncoder(EncoderOptions{Width: 64, Height: 64, QP: 32, BitDepth: 12})
	if err != nil {
		t.Fatal(err)
	}
	nals, err := enc.Encode(frame)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(encoded, MarshalAnnexB(nals), 0o644); err != nil {
		t.Fatal(err)
	}

	fixtures := []string{"10bit_128x128.h265", "encoded12_64x64.h265"}
	cases := []map[string]any{}

	for _, name := range fixtures {
		data, err := os.ReadFile(filepath.Join("testdata", name))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}

		// The MoonBit entry point decodes one single-slice I picture. Keep
		// only the parameter sets and the first VCL NAL, so both sides see
		// the same access unit.
		u := SplitAnnexB(data)
		cut := len(u)
		for i, nal := range u {
			if (nal.Type >= 1 && nal.Type <= 5) || (nal.Type >= 19 && nal.Type <= 21) {
				cut = i + 1
				break
			}
		}

		var d Decoder
		var pics []*Picture
		for i, nal := range u[:cut] {
			ready, err := d.DecodeNAL(nal)
			if err != nil {
				t.Fatalf("%s: NAL %d (type %d): %v", name, i, nal.Type, err)
			}
			pics = append(pics, ready...)
		}
		pics = append(pics, d.Flush()...)
		if len(pics) == 0 {
			t.Fatalf("%s: no picture decoded", name)
		}

		// Slice the original Annex B bytes after the `cut` start code.
		starts := []int{}
		for i := 0; i+3 < len(data); i++ {
			if data[i] == 0 && data[i+1] == 0 && (data[i+2] == 1 || (data[i+2] == 0 && data[i+3] == 1)) {
				starts = append(starts, i)
				i += 2
			}
		}
		if len(starts) < cut {
			t.Fatalf("%s: %d start codes for %d NALs", name, len(starts), cut)
		}
		end := len(data)
		if cut < len(starts) {
			end = starts[cut]
		}
		trimmed := data[:end]
		t.Logf("%s: %d NALs, cut=%d, starts=%v, %d -> %d bytes", name, len(u), cut, starts, len(data), len(trimmed))

		p := pics[0]
		for _, s := range d.sps {
			t.Logf("%s: sps depth=%d/%d extended=%v", name, s.bitDepthLuma, s.bitDepthChroma, s.extendedPrecision)
		}
		if d.ctu != nil {
			t.Logf("%s: slice qp=%d", name, d.ctu.sh.qpY)
		}
		if p.Y16 == nil || p.Cb16 == nil || p.Cr16 == nil {
			t.Fatalf("%s: expected 16-bit planes, got depth %d/%d", name, p.BitDepth, p.BitDepthC)
		}

		pack := func(plane []uint16, stride, w, h int) []byte {
			b := make([]byte, 0, w*h*2)
			for y := 0; y < h; y++ {
				for x := 0; x < w; x++ {
					v := plane[y*stride+x]
					b = append(b, byte(v>>8), byte(v))
				}
			}
			return b
		}

		yuv := []byte{}
		yuv = append(yuv, pack(p.Y16, p.StrideY, p.Width, p.Height)...)
		yuv = append(yuv, pack(p.Cb16, p.StrideC, p.WidthC, p.HeightC)...)
		yuv = append(yuv, pack(p.Cr16, p.StrideC, p.WidthC, p.HeightC)...)

		cases = append(cases, map[string]any{
			"name":              name,
			"stream":            base64.StdEncoding.EncodeToString(trimmed),
			"yuv":               base64.StdEncoding.EncodeToString(yuv),
			"width":             p.Width,
			"height":            p.Height,
			"bit_depth_luma":    p.BitDepth,
			"bit_depth_chroma":  p.BitDepthC,
			"chroma_format_idc": p.ChromaFormat,
		})
		t.Logf("%s: %dx%d depth %d/%d, %d YUV bytes", name, p.Width, p.Height, p.BitDepth, p.BitDepthC, len(yuv))
	}

	payload, err := json.MarshalIndent(cases, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(out, payload, 0o644); err != nil {
		t.Fatal(err)
	}
}
