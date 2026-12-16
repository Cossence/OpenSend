package main

// DownloadObjects copies files from the phone by their MTP object ids, which
// the app remembers from listings. DownloadFiles instead finds each file by
// name, asking the phone about every item in every folder on the way, which
// costs hundreds of requests for a photo in a big folder. Not part of OpenMTP.

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/ganeshrvel/go-mtpx"
	jsoniter "github.com/json-iterator/go"
	"kalam/send_to_js"
)

/*	#include "stdint.h"
	typedef void (* on_cb_result_t)(char*);
*/
import "C"

type downloadObject struct {
	ObjectId uint32 `json:"objectId"`
	Path     string `json:"path"`
	Size     int64  `json:"size"`
	// Seconds since 1970; restored on the copy, like Finder keeps dates.
	Modified int64 `json:"modified"`
	// Full path of the file to write on the Mac.
	Destination string `json:"destination"`
}

type downloadObjectsInput struct {
	Files []downloadObject `json:"files"`
}

//export DownloadObjects
func DownloadObjects(inputJson *C.char, onPreprocessPtr, onProgressPtr, onDonePtr *C.on_cb_result_t) {
	progressPtr := (*send_to_js.SendCbResult)(onProgressPtr)
	done := (*send_to_js.SendCbResult)(onDonePtr)
	if err := lockMtp(); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	in := downloadObjectsInput{}
	if err := jsoniter.ConfigFastest.UnmarshalFromString(C.GoString(inputJson), &in); err != nil {
		send_to_js.SendError(done, fmt.Errorf("error occured while Unmarshalling DownloadObjects input data %+v: ", err))
		return
	}
	if err := verifyMtpSession(verifyMtpSessionMode{skipDeviceChangeCheck: true}); err != nil {
		send_to_js.SendError(done, err)
		return
	}

	resetCancel()
	var total int64
	for _, f := range in.Files {
		total += f.Size
	}
	start := time.Now()
	p := &mtpx.ProgressInfo{
		StartTime:      start,
		LatestSentTime: start,
		TotalFiles:     int64(len(in.Files)),
		ActiveFileSize: &mtpx.TransferSizeInfo{},
		BulkFileSize:   &mtpx.TransferSizeInfo{Total: total},
		FileInfo:       &mtpx.FileInfo{},
	}

	// Progress goes out at most 4 times a second, from its own goroutine.
	var mu sync.Mutex
	stop := make(chan struct{})
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		ticker := time.NewTicker(250 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-stop:
				return
			case <-ticker.C:
				mu.Lock()
				snapshot := *p
				active, bulk, info := *p.ActiveFileSize, *p.BulkFileSize, *p.FileInfo
				snapshot.ActiveFileSize, snapshot.BulkFileSize, snapshot.FileInfo = &active, &bulk, &info
				mu.Unlock()
				send_to_js.SendTransferFilesProgress(progressPtr, &snapshot)
			}
		}
	}()
	finish := func() {
		close(stop)
		<-finished
	}

	var doneBytes int64
	for _, f := range in.Files {
		if isCancelled() {
			finish()
			send_to_js.SendError(done, errCancelled)
			return
		}
		mu.Lock()
		p.FileInfo = &mtpx.FileInfo{Name: filepath.Base(f.Path), FullPath: f.Path, Size: f.Size, ObjectId: f.ObjectId}
		p.ActiveFileSize = &mtpx.TransferSizeInfo{Total: f.Size}
		mu.Unlock()

		if err := os.MkdirAll(filepath.Dir(f.Destination), 0o755); err != nil {
			finish()
			send_to_js.SendError(done, err)
			return
		}
		out, err := os.Create(f.Destination)
		if err != nil {
			finish()
			send_to_js.SendError(done, err)
			return
		}
		base := doneBytes
		err = container.dev.GetObject(f.ObjectId, out, func(sent int64) error {
			mu.Lock()
			now := time.Now()
			elapsed := now.Sub(start).Seconds()
			p.ActiveFileSize.Sent = sent
			p.ActiveFileSize.Progress = mtpx.Percent(float32(sent), float32(f.Size))
			p.BulkFileSize.Sent = base + sent
			p.BulkFileSize.Progress = mtpx.Percent(float32(base+sent), float32(total))
			if elapsed > 0 {
				p.Speed = float64(base+sent) / elapsed / 1_000_000
			}
			p.LatestSentTime = now
			mu.Unlock()
			return nil
		})
		closeErr := out.Close()
		if err == nil {
			err = closeErr
		}
		if err != nil {
			_ = os.Remove(f.Destination) // never leave half a file behind
			finish()
			send_to_js.SendError(done, err)
			return
		}
		if f.Modified > 0 {
			t := time.Unix(f.Modified, 0)
			_ = os.Chtimes(f.Destination, t, t)
		}
		doneBytes += f.Size
		mu.Lock()
		p.FilesSent++
		p.FilesSentProgress = mtpx.Percent(float32(p.FilesSent), float32(len(in.Files)))
		mu.Unlock()
	}
	finish()
	send_to_js.SendTransferFilesDone(done)
}
