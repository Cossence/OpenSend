package main

// Fast paths for OpenSend, built on MTP requests that answer in one round trip.
// Not part of OpenMTP.

import (
	"bytes"
	"fmt"
	"os"
	"path"

	"github.com/ganeshrvel/go-mtpfs/mtp"
	"github.com/ganeshrvel/go-mtpx"
	jsoniter "github.com/json-iterator/go"
	"kalam/send_to_js"
)

/*	#include "stdint.h"
	typedef void (* on_cb_result_t)(char*);
*/
import "C"

type listFolderInput struct {
	StorageId uint32 `json:"storageId"`
	FullPath  string `json:"fullPath"`
	// The folder's object id from an earlier listing; 0 to look it up by path.
	ObjectId uint32 `json:"objectId"`
	// AllProps asks for every property in one request (for comparison in tests).
	AllProps bool `json:"allProps"`
}

// ListFolder lists one folder with a single GetObjectPropList request,
// instead of one GetObjectInfo request per item.
//
//export ListFolder
func ListFolder(inputJson *C.char, onDonePtr *C.on_cb_result_t) {
	done := (*send_to_js.SendCbResult)(onDonePtr)
	if err := lockMtp(); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	in := listFolderInput{}
	if err := jsoniter.ConfigFastest.UnmarshalFromString(C.GoString(inputJson), &in); err != nil {
		send_to_js.SendError(done, fmt.Errorf("error occured while Unmarshalling ListFolder input data %+v: ", err))
		return
	}
	if err := verifyMtpSession(verifyMtpSessionMode{skipDeviceChangeCheck: true}); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	files, err := listFolder(container.dev, in)
	if err != nil {
		send_to_js.SendError(done, err)
		return
	}
	send_to_js.SendWalk(done, files)
}

func listFolder(dev *mtp.Device, in listFolderInput) ([]*mtpx.FileInfo, error) {
	folder := path.Clean("/" + in.FullPath)
	var objects []*scanObject
	if folder == "/" {
		// The storage root has no object of its own: list its handles, then
		// fetch each one's details (the root holds few items).
		var handles mtp.Uint32Array
		if err := dev.GetObjectHandles(in.StorageId, 0, 0xFFFFFFFF, &handles); err != nil {
			return nil, err
		}
		for _, h := range handles.Values {
			objs, err := getProps(dev, h, 0, listingProps)
			if err != nil {
				return nil, err
			}
			objects = append(objects, objs...)
		}
	} else {
		handle := in.ObjectId
		if handle == 0 {
			fi, err := mtpx.GetObjectFromPath(dev, in.StorageId, folder)
			if err != nil {
				return nil, err
			}
			handle = fi.ObjectId
		}
		var objs []*scanObject
		var err error
		if in.AllProps {
			objs, err = getPropList(dev, handle, 1)
		} else {
			objs, err = getProps(dev, handle, 1, listingProps)
		}
		if err != nil {
			return nil, err
		}
		for _, o := range objs {
			if o.handle != handle {
				objects = append(objects, o)
			}
		}
	}
	result := make([]*mtpx.FileInfo, 0, len(objects))
	for _, o := range objects {
		if o.name == "" {
			continue
		}
		full := path.Join(folder, o.name)
		result = append(result, &mtpx.FileInfo{
			Size: o.size, IsDir: o.isDir, ModTime: o.modified, Name: o.name,
			FullPath: full, ParentPath: folder, Extension: path.Ext(o.name),
			ParentId: o.parent, ObjectId: o.handle,
		})
	}
	return result, nil
}

type thumbnailInput struct {
	ObjectId    uint32 `json:"objectId"`
	Destination string `json:"destination"`
}

// GetThumbnail saves the small preview the phone keeps for a photo or video
// (MTP GetThumb), so the Mac doesn't have to fetch the whole file.
//
//export GetThumbnail
func GetThumbnail(inputJson *C.char, onDonePtr *C.on_cb_result_t) {
	done := (*send_to_js.SendCbResult)(onDonePtr)
	if err := lockMtp(); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	in := thumbnailInput{}
	if err := jsoniter.ConfigFastest.UnmarshalFromString(C.GoString(inputJson), &in); err != nil {
		send_to_js.SendError(done, fmt.Errorf("error occured while Unmarshalling GetThumbnail input data %+v: ", err))
		return
	}
	if err := verifyMtpSession(verifyMtpSessionMode{skipDeviceChangeCheck: true}); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	var req, rep mtp.Container
	req.Code = mtp.OC_GetThumb
	req.Param = []uint32{in.ObjectId}
	var buf bytes.Buffer
	if err := container.dev.RunTransaction(&req, &rep, &buf, nil, 0, mtp.EmptyProgressFunc); err != nil {
		send_to_js.SendError(done, fmt.Errorf("ErrorNoThumbnail"))
		return
	}
	if buf.Len() == 0 {
		send_to_js.SendError(done, fmt.Errorf("ErrorNoThumbnail"))
		return
	}
	if err := os.WriteFile(in.Destination, buf.Bytes(), 0o644); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	send_to_js.SendWalk(done, nil)
}
