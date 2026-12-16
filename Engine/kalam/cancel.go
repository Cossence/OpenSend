package main

// Stopping a copy. MTP has no safe way to abandon a file part-way (the phone
// keeps sending, and the session goes out of step), so copies check this flag
// between files: Stop finishes the file in flight, then stops. Not part of OpenMTP.

import (
	"errors"
	"sync/atomic"
)

import "C"

var transferCancelled int32

// errCancelled is reported to the app as errorType "ErrorCancelled".
var errCancelled = errors.New("ErrorCancelled")

// CancelTransfer asks the copy in progress to stop after its current file.
// Called directly, not through the app's serial engine queue, so it works
// while a copy is running.
//
//export CancelTransfer
func CancelTransfer() {
	atomic.StoreInt32(&transferCancelled, 1)
}

func resetCancel() { atomic.StoreInt32(&transferCancelled, 0) }

func isCancelled() bool { return atomic.LoadInt32(&transferCancelled) == 1 }
