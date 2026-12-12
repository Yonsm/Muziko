//go:build windows

package service

import (
	"errors"
	"syscall"
)

const (
	wsaENETDOWN    = syscall.Errno(10050)
	wsaENETUNREACH = syscall.Errno(10051)
	wsaECONNREFUSED = syscall.Errno(10061)
	wsaEHOSTUNREACH = syscall.Errno(10065)
)

func isOfflineErrno(err error) bool {
	return errors.Is(err, wsaENETUNREACH) ||
		errors.Is(err, wsaEHOSTUNREACH) ||
		errors.Is(err, wsaENETDOWN)
}

func isConnRefused(err error) bool {
	return errors.Is(err, wsaECONNREFUSED)
}
