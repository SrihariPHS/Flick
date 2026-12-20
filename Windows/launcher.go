// Build with GOOS=windows GOARCH=amd64 go build -ldflags="-H windowsgui" launcher.go
package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"unsafe"
)

func main() {
	path, err := os.Executable()
	if err == nil {
		base := filepath.Join(filepath.Dir(path), "runtime")
		cmd := exec.Command(filepath.Join(base, "pythonw.exe"), "-I", filepath.Join(base, "flick.py"))
		cmd.Dir = base
		err = cmd.Run()
	}
	if err != nil {
		msg, _ := syscall.UTF16PtrFromString("Flick couldn't start. Extract the entire ZIP before opening Flick.exe.\n" + err.Error())
		title, _ := syscall.UTF16PtrFromString("Flick")
		syscall.NewLazyDLL("user32.dll").NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(msg)), uintptr(unsafe.Pointer(title)), 16)
	}
}
