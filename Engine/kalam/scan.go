package main

// ScanStorage lists every file and folder on a storage as fast as the phone
// allows. Written for OpenSend; not part of OpenMTP.
//
// Walk asks the phone about one file at a time (GetObjectInfo), so a phone
// with 30,000 files needs 30,000 USB round trips. MTP's GetObjectPropList
// returns the details of many objects in a single request. This tries, in order:
// the whole device in one request (Android supports depth 0xFFFFFFFF from the
// root). If the phone can't do that, it returns an error and the app lists the
// phone folder by folder with Walk instead, showing progress as it goes.

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"path"
	"strings"
	"time"
	"unicode/utf16"

	"github.com/ganeshrvel/go-mtpfs/mtp"
	"github.com/ganeshrvel/go-mtpx"
	jsoniter "github.com/json-iterator/go"
	"kalam/send_to_js"
)

/*	#include "stdint.h"
	typedef void (* on_cb_result_t)(char*);
*/
import "C"

type scanInput struct {
	StorageId uint32 `json:"storageId"`
	// Mode "walk" forces the ordinary recursive Walk, for comparison in tests.
	Mode string `json:"mode"`
}

const (
	propStorageID    = 0xDC01
	propObjectFormat = 0xDC02
	propObjectSize   = 0xDC04
	propFileName     = 0xDC07
	propDateModified = 0xDC09
	propParent       = 0xDC0B
	formatFolder     = 0x3001
)

type scanObject struct {
	handle, parent, storage uint32
	name                    string
	size                    int64
	isDir                   bool
	modified                time.Time
}

//export ScanStorage
func ScanStorage(inputJson *C.char, onDonePtr *C.on_cb_result_t) {
	done := (*send_to_js.SendCbResult)(onDonePtr)
	if err := lockMtp(); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	in := scanInput{}
	if err := jsoniter.ConfigFastest.UnmarshalFromString(C.GoString(inputJson), &in); err != nil {
		send_to_js.SendError(done, fmt.Errorf("error occured while Unmarshalling ScanStorage input data %+v: ", err))
		return
	}
	if err := verifyMtpSession(verifyMtpSessionMode{}); err != nil {
		send_to_js.SendError(done, err)
		return
	}

	var files []*mtpx.FileInfo
	var err error
	if in.Mode == "walk" {
		files, err = _walk(in.StorageId, "/", true, false, false)
	} else if files, err = scanAll(container.dev, in.StorageId, in.Mode == "allProps"); err == nil && files == nil {
		err = fmt.Errorf("ErrorBatchListingUnsupported")
	}
	if err != nil {
		send_to_js.SendError(done, err)
		return
	}
	send_to_js.SendWalk(done, files)
}

// scanAll asks for every object on the device in one request.
func scanAll(dev *mtp.Device, storage uint32, allProps bool) ([]*mtpx.FileInfo, error) {
	var objects []*scanObject
	var err error
	if allProps {
		objects, err = getPropList(dev, 0xFFFFFFFF, 0xFFFFFFFF)
	} else {
		objects, err = getProps(dev, 0xFFFFFFFF, 0xFFFFFFFF, append([]uint16{propStorageID, propParent}, listingProps...))
	}
	if err != nil {
		return nil, err
	}
	var mine []*scanObject
	for _, o := range objects {
		if o.storage == storage {
			mine = append(mine, o)
		}
	}
	// Some phones answer with only the top level; then go folder by folder.
	folders, nested := 0, 0
	for _, o := range mine {
		if o.isDir {
			folders++
		}
		if o.parent != 0 && o.parent != 0xFFFFFFFF {
			nested++
		}
	}
	if len(mine) == 0 || (folders > 0 && nested == 0) {
		return nil, nil
	}
	return toFileInfos(mine), nil
}

// getProps asks for just the given properties, one batch request per property.
// Asking for "all properties" makes Android compute extra media details
// for every photo and video, which is much slower in big media folders.
func getProps(dev *mtp.Device, handle, depth uint32, codes []uint16) ([]*scanObject, error) {
	byHandle := map[uint32]*scanObject{}
	var order []*scanObject
	for _, code := range codes {
		objs, err := getPropListFor(dev, handle, depth, uint32(code))
		if err != nil {
			return nil, err
		}
		for _, o := range objs {
			existing := byHandle[o.handle]
			if existing == nil {
				byHandle[o.handle] = o
				order = append(order, o)
				continue
			}
			switch code {
			case propStorageID:
				existing.storage = o.storage
			case propObjectFormat:
				existing.isDir = o.isDir
			case propObjectSize:
				existing.size = o.size
			case propFileName:
				existing.name = o.name
			case propParent:
				existing.parent = o.parent
			case propDateModified:
				existing.modified = o.modified
			}
		}
	}
	return order, nil
}

var listingProps = []uint16{propFileName, propObjectFormat, propObjectSize, propDateModified}

// getPropList runs GetObjectPropList for all properties of an object (depth 0),
// its children (depth 1) or the whole device (handle and depth 0xFFFFFFFF).
func getPropList(dev *mtp.Device, handle, depth uint32) ([]*scanObject, error) {
	return getPropListFor(dev, handle, depth, 0xFFFFFFFF)
}

func getPropListFor(dev *mtp.Device, handle, depth, property uint32) ([]*scanObject, error) {
	var req, rep mtp.Container
	req.Code = mtp.OC_MTP_GetObjPropList
	req.Param = []uint32{handle, 0, property, 0, depth}
	var buf bytes.Buffer
	// The phone builds the whole answer before sending anything, which can take
	// longer than the usual 15 s for a big tree. Wait longer for this request only.
	saved := dev.Timeout
	dev.Timeout = 120000
	defer func() { dev.Timeout = saved }()
	if err := dev.RunTransaction(&req, &rep, &buf, nil, 0, mtp.EmptyProgressFunc); err != nil {
		return nil, err
	}
	return parsePropList(buf.Bytes())
}

func parsePropList(data []byte) ([]*scanObject, error) {
	r := bytes.NewReader(data)
	var count uint32
	if err := binary.Read(r, binary.LittleEndian, &count); err != nil {
		return nil, err
	}
	byHandle := map[uint32]*scanObject{}
	var order []*scanObject
	for i := uint32(0); i < count; i++ {
		var h uint32
		var code, kind uint16
		if err := binary.Read(r, binary.LittleEndian, &h); err != nil {
			return nil, err
		}
		if err := binary.Read(r, binary.LittleEndian, &code); err != nil {
			return nil, err
		}
		if err := binary.Read(r, binary.LittleEndian, &kind); err != nil {
			return nil, err
		}
		value, err := readValue(r, kind)
		if err != nil {
			return nil, err
		}
		o := byHandle[h]
		if o == nil {
			o = &scanObject{handle: h}
			byHandle[h] = o
			order = append(order, o)
		}
		switch code {
		case propStorageID:
			o.storage = uint32(asUint(value))
		case propObjectFormat:
			o.isDir = asUint(value) == formatFolder
		case propObjectSize:
			o.size = int64(asUint(value))
		case propFileName:
			o.name, _ = value.(string)
		case propParent:
			o.parent = uint32(asUint(value))
		case propDateModified:
			if s, ok := value.(string); ok {
				o.modified = parseMtpTime(s)
			}
		}
	}
	return order, nil
}

func asUint(v interface{}) uint64 {
	switch n := v.(type) {
	case uint64:
		return n
	case int64:
		return uint64(n)
	}
	return 0
}

// readValue reads one MTP dataset value of the given type.
func readValue(r *bytes.Reader, kind uint16) (interface{}, error) {
	readInt := func(size int, signed bool) (interface{}, error) {
		b := make([]byte, size)
		if _, err := io.ReadFull(r, b); err != nil {
			return nil, err
		}
		var u uint64
		for i := minInt(size, 8) - 1; i >= 0; i-- {
			u = u<<8 | uint64(b[i])
		}
		if signed {
			shift := 64 - 8*minInt(size, 8)
			return int64(u<<shift) >> shift, nil
		}
		return u, nil
	}
	switch kind {
	case 0x0001:
		return readInt(1, true)
	case 0x0002:
		return readInt(1, false)
	case 0x0003:
		return readInt(2, true)
	case 0x0004:
		return readInt(2, false)
	case 0x0005:
		return readInt(4, true)
	case 0x0006:
		return readInt(4, false)
	case 0x0007:
		return readInt(8, true)
	case 0x0008:
		return readInt(8, false)
	case 0x0009, 0x000A:
		return readInt(16, false)
	case 0xFFFF:
		return readString(r)
	}
	if kind >= 0x4001 && kind <= 0x400A {
		var n uint32
		if err := binary.Read(r, binary.LittleEndian, &n); err != nil {
			return nil, err
		}
		for i := uint32(0); i < n; i++ {
			if _, err := readValue(r, kind-0x4000); err != nil {
				return nil, err
			}
		}
		return nil, nil
	}
	return nil, fmt.Errorf("mtp: unknown property data type 0x%04x", kind)
}

func readString(r *bytes.Reader) (string, error) {
	n, err := r.ReadByte()
	if err != nil || n == 0 {
		return "", err
	}
	units := make([]uint16, n)
	if err := binary.Read(r, binary.LittleEndian, &units); err != nil {
		return "", err
	}
	if units[len(units)-1] == 0 {
		units = units[:len(units)-1]
	}
	return string(utf16.Decode(units)), nil
}

func parseMtpTime(s string) time.Time {
	s = strings.TrimSuffix(strings.SplitN(s, ".", 2)[0], "Z")
	if len(s) > 15 {
		s = s[:15]
	}
	t, err := time.Parse("20060102T150405", s)
	if err != nil {
		return time.Time{}
	}
	return t
}

// toFileInfos turns parent handles into full paths, like Walk's output.
func toFileInfos(objects []*scanObject) []*mtpx.FileInfo {
	byHandle := map[uint32]*scanObject{}
	for _, o := range objects {
		byHandle[o.handle] = o
	}
	paths := map[uint32]string{}
	var pathOf func(o *scanObject, depth int) string
	pathOf = func(o *scanObject, depth int) string {
		if p, ok := paths[o.handle]; ok {
			return p
		}
		parentPath := "/"
		if p := byHandle[o.parent]; p != nil && o.parent != 0 && depth < 64 {
			parentPath = pathOf(p, depth+1)
		}
		p := path.Join(parentPath, o.name)
		paths[o.handle] = p
		return p
	}
	result := make([]*mtpx.FileInfo, 0, len(objects))
	for _, o := range objects {
		if o.name == "" {
			continue
		}
		full := pathOf(o, 0)
		result = append(result, &mtpx.FileInfo{
			Size:       o.size,
			IsDir:      o.isDir,
			ModTime:    o.modified,
			Name:       o.name,
			FullPath:   full,
			ParentPath: path.Dir(full),
			Extension:  strings.TrimPrefix(path.Ext(o.name), "."),
			ParentId:   o.parent,
			ObjectId:   o.handle,
		})
	}
	return result
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}
