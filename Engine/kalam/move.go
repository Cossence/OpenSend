package main

// MoveObjects moves files and folders to another folder on the phone with
// MTP's MoveObject, so nothing is copied through the Mac. Not part of OpenMTP.

import (
	"fmt"

	"github.com/ganeshrvel/go-mtpfs/mtp"
	"github.com/ganeshrvel/go-mtpx"
	jsoniter "github.com/json-iterator/go"
	"kalam/send_to_js"
)

/*	#include "stdint.h"
	typedef void (* on_cb_result_t)(char*);
*/
import "C"

type moveObject struct {
	Path     string `json:"path"`
	ObjectId uint32 `json:"objectId"`
}

type moveObjectsInput struct {
	StorageId   uint32       `json:"storageId"`
	Objects     []moveObject `json:"objects"`
	ParentId    uint32       `json:"parentId"`
	Destination string       `json:"destination"`
}

//export MoveObjects
func MoveObjects(inputJson *C.char, onDonePtr *C.on_cb_result_t) {
	done := (*send_to_js.SendCbResult)(onDonePtr)
	if err := lockMtp(); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	in := moveObjectsInput{}
	if err := jsoniter.ConfigFastest.UnmarshalFromString(C.GoString(inputJson), &in); err != nil {
		send_to_js.SendError(done, fmt.Errorf("error occured while Unmarshalling MoveObjects input data %+v: ", err))
		return
	}
	if err := verifyMtpSession(verifyMtpSessionMode{skipDeviceChangeCheck: true}); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	dev := container.dev

	// MoveObject takes 0 for the top of the storage.
	parent := in.ParentId
	if in.Destination != "/" && in.Destination != "" && parent == 0 {
		fi, err := mtpx.GetObjectFromPath(dev, in.StorageId, in.Destination)
		if err != nil {
			send_to_js.SendError(done, err)
			return
		}
		parent = fi.ObjectId
	}
	for _, o := range in.Objects {
		handle := o.ObjectId
		if handle == 0 {
			fi, err := mtpx.GetObjectFromPath(dev, in.StorageId, o.Path)
			if err != nil {
				send_to_js.SendError(done, err)
				return
			}
			handle = fi.ObjectId
		}
		var req, rep mtp.Container
		req.Code = mtp.OC_MoveObject
		req.Param = []uint32{handle, in.StorageId, parent}
		if err := dev.RunTransaction(&req, &rep, nil, nil, 0, func(int64) error { return nil }); err != nil {
			if rc, ok := err.(mtp.RCError); ok && rc == mtp.RC_OperationNotSupported {
				send_to_js.SendError(done, fmt.Errorf("ErrorMoveUnsupported"))
				return
			}
			send_to_js.SendError(done, err)
			return
		}
	}
	send_to_js.SendWalk(done, []*mtpx.FileInfo{})
}
