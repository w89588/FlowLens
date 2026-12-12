package engine

import (
	"bytes"
	"encoding/base64"
	"errors"
	"image"
	_ "image/jpeg"
	_ "image/png"

	"github.com/makiuchi-d/gozxing"
	qr "github.com/makiuchi-d/gozxing/qrcode"
)

func nodeQRText(encoded string) (text string, err error) {
	invalid := errors.New("无法识别节点二维码，请选择清晰的 PNG 或 JPEG 图片")
	defer func() {
		if recover() != nil {
			text = ""
			err = invalid
		}
	}()
	if base64.StdEncoding.DecodedLen(len(encoded)) > 4<<20+2 {
		return "", errors.New("二维码图片超过 4 MiB")
	}
	data, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(data) > 4<<20 {
		return "", invalid
	}
	info, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || (format != "jpeg" && format != "png") || info.Width < 21 || info.Height < 21 || info.Width > 4096 || info.Height > 4096 || info.Width*info.Height > 10_000_000 {
		return "", invalid
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return "", invalid
	}
	bitmap, err := gozxing.NewBinaryBitmapFromImage(img)
	if err != nil {
		return "", invalid
	}
	result, err := qr.NewQRCodeReader().DecodeWithoutHints(bitmap)
	if err != nil || result == nil {
		return "", invalid
	}
	if _, ok := shareContent(result.GetText()); !ok {
		return "", errors.New("二维码中没有可导入的节点分享链接")
	}
	return result.GetText(), nil
}
