package main

// UploadObjects copies files and folders from the Mac into a phone folder
// whose MTP handle the app already knows, one file at a time, so a copy can be
// stopped between files. UploadFiles instead looks every folder up by name and
// can only be stopped by quitting. Not part of OpenMTP.
//
// The app resolves name clashes (Replace / Keep Both / Skip) before calling,
// so this never overwrites: it creates every file and folder new.

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"github.com/ganeshrvel/go-mtpfs/mtp"
	"github.com/ganeshrvel/go-mtpx"
	jsoniter "github.com/json-iterator/go"
	"kalam/send_to_js"
)

/*	#include "stdint.h"
	typedef void (* on_cb_result_t)(char*);
*/
import "C"

type uploadSource struct {
	// Full path on the Mac.
	Source string `json:"source"`
	// Name to give it on the phone (Keep Both picks a new one).
	Name string `json:"name"`
}

type uploadObjectsInput struct {
	StorageId uint32 `json:"storageId"`
	// Handle of the destination folder; 0 to look it up from Destination.
	ParentId    uint32         `json:"parentId"`
	Destination string         `json:"destination"`
	Files       []uploadSource `json:"files"`
	// Phone names for files inside folders that need a different name there
	// (Android refuses some characters), by full Mac path.
	Renames map[string]string `json:"renames"`
}

// One thing to create on the phone, in order: folders before their contents.
type uploadStep struct {
	local     string
	name      string
	isDir     bool
	size      int64
	modTime   time.Time
	parent    int // index of the parent folder step, or -1 for the destination
	phonePath string
}

//export UploadObjects
func UploadObjects(inputJson *C.char, onPreprocessPtr, onProgressPtr, onDonePtr *C.on_cb_result_t) {
	progressPtr := (*send_to_js.SendCbResult)(onProgressPtr)
	done := (*send_to_js.SendCbResult)(onDonePtr)
	if err := lockMtp(); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	in := uploadObjectsInput{}
	if err := jsoniter.ConfigFastest.UnmarshalFromString(C.GoString(inputJson), &in); err != nil {
		send_to_js.SendError(done, fmt.Errorf("error occured while Unmarshalling UploadObjects input data %+v: ", err))
		return
	}
	if err := verifyMtpSession(verifyMtpSessionMode{skipDeviceChangeCheck: true}); err != nil {
		send_to_js.SendError(done, err)
		return
	}
	resetCancel()
	dev := container.dev

	parentId := in.ParentId
	if in.Destination == "/" || in.Destination == "" {
		parentId = mtpx.ParentObjectId
	} else if parentId == 0 {
		fi, err := mtpx.GetObjectFromPath(dev, in.StorageId, in.Destination)
		if err != nil {
			send_to_js.SendError(done, err)
			return
		}
		parentId = fi.ObjectId
	}

	// List everything first, for the totals.
	var steps []uploadStep
	var total int64
	var files int64
	for _, src := range in.Files {
		root := len(steps)
		info, err := os.Stat(src.Source)
		if err != nil {
			send_to_js.SendError(done, err)
			return
		}
		steps = append(steps, uploadStep{local: src.Source, name: src.Name, isDir: info.IsDir(), size: info.Size(),
			modTime: info.ModTime(), parent: -1, phonePath: joinPhone(in.Destination, src.Name)})
		if !info.IsDir() {
			total += info.Size()
			files++
			continue
		}
		// Folder: walk it, keeping folders before their contents.
		index := map[string]int{src.Source: root}
		var paths []string
		_ = filepath.Walk(src.Source, func(path string, fi os.FileInfo, err error) error {
			if err != nil || path == src.Source {
				return nil
			}
			name := fi.Name()
			if name == ".DS_Store" || name == ".localized" || (len(name) > 2 && name[:2] == "._") {
				if fi.IsDir() {
					return filepath.SkipDir
				}
				return nil
			}
			if fi.Mode()&os.ModeSymlink != 0 {
				return nil
			}
			paths = append(paths, path)
			return nil
		})
		sort.Strings(paths)
		for _, path := range paths {
			fi, err := os.Stat(path)
			if err != nil {
				continue
			}
			parent, ok := index[filepath.Dir(path)]
			if !ok {
				continue
			}
			name := fi.Name()
			if renamed, ok := in.Renames[path]; ok && renamed != "" {
				name = renamed
			}
			index[path] = len(steps)
			steps = append(steps, uploadStep{local: path, name: name, isDir: fi.IsDir(), size: fi.Size(),
				modTime: fi.ModTime(), parent: parent, phonePath: joinPhone(steps[parent].phonePath, name)})
			if !fi.IsDir() {
				total += fi.Size()
				files++
			}
		}
	}

	start := time.Now()
	p := &mtpx.ProgressInfo{
		StartTime:      start,
		LatestSentTime: start,
		TotalFiles:     files,
		ActiveFileSize: &mtpx.TransferSizeInfo{},
		BulkFileSize:   &mtpx.TransferSizeInfo{Total: total},
		FileInfo:       &mtpx.FileInfo{},
	}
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
	fail := func(err error) {
		close(stop)
		<-finished
		send_to_js.SendError(done, err)
	}

	handles := make([]uint32, len(steps))
	var doneBytes int64
	for i, step := range steps {
		if isCancelled() {
			fail(errCancelled)
			return
		}
		parent := parentId
		if step.parent >= 0 {
			parent = handles[step.parent]
		}
		if step.isDir {
			obj := mtp.ObjectInfo{StorageID: in.StorageId, ObjectFormat: mtp.OFC_Association, ParentObject: parent,
				Filename: step.name, AssociationType: 1, ModificationDate: step.modTime}
			_, _, h, err := dev.SendObjectInfo(in.StorageId, parent, &obj)
			if err != nil {
				fail(err)
				return
			}
			handles[i] = h
			continue
		}

		mu.Lock()
		p.FileInfo = &mtpx.FileInfo{Name: step.name, FullPath: step.phonePath, Size: step.size}
		p.ActiveFileSize = &mtpx.TransferSizeInfo{Total: step.size}
		mu.Unlock()

		f, err := os.Open(step.local)
		if err != nil {
			fail(err)
			return
		}
		compressed := uint32(0xFFFFFFFF) // files over 4 GB say "see the data"
		if step.size < 0xFFFFFFFF {
			compressed = uint32(step.size)
		}
		obj := mtp.ObjectInfo{StorageID: in.StorageId, ObjectFormat: mtp.OFC_Undefined, ParentObject: parent,
			Filename: step.name, CompressedSize: compressed, ModificationDate: step.modTime}
		_, _, h, err := dev.SendObjectInfo(in.StorageId, parent, &obj)
		if err != nil {
			f.Close()
			fail(err)
			return
		}
		base := doneBytes
		err = dev.SendObject(f, step.size, func(sent int64) error {
			mu.Lock()
			now := time.Now()
			p.ActiveFileSize.Sent = sent
			p.ActiveFileSize.Progress = mtpx.Percent(float32(sent), float32(step.size))
			p.BulkFileSize.Sent = base + sent
			p.BulkFileSize.Progress = mtpx.Percent(float32(base+sent), float32(total))
			if elapsed := now.Sub(start).Seconds(); elapsed > 0 {
				p.Speed = float64(base+sent) / elapsed / 1_000_000
			}
			p.LatestSentTime = now
			mu.Unlock()
			return nil
		})
		f.Close()
		if err != nil {
			// Don't leave half a file on the phone (if it's still reachable).
			_ = dev.DeleteObject(h)
			fail(err)
			return
		}
		handles[i] = h
		doneBytes += step.size
		mu.Lock()
		p.FilesSent++
		p.FilesSentProgress = mtpx.Percent(float32(p.FilesSent), float32(files))
		mu.Unlock()
	}
	close(stop)
	<-finished
	send_to_js.SendTransferFilesDone(done)
}

func joinPhone(folder, name string) string {
	if folder == "/" || folder == "" {
		return "/" + name
	}
	return folder + "/" + name
}
