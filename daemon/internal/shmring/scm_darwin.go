//go:build darwin

package shmring

import (
	"errors"
	"net"

	"golang.org/x/sys/unix"
)

// SendFD sends an open file descriptor and optional metadata over a Unix domain socket using SCM_RIGHTS.
func SendFD(conn *net.UnixConn, fd int, meta []byte) error {
	if len(meta) == 0 {
		meta = []byte{0}
	}
	rights := unix.UnixRights(fd)
	n, oobn, err := conn.WriteMsgUnix(meta, rights, nil)
	if err != nil {
		return err
	}
	if n != len(meta) || oobn != len(rights) {
		return errors.New("shmring: short SCM_RIGHTS send")
	}
	return nil
}

// RecvFD receives a file descriptor and metadata sent by SendFD over a Unix domain socket.
func RecvFD(conn *net.UnixConn) (int, []byte, error) {
	buf := make([]byte, 256)
	oob := make([]byte, unix.CmsgSpace(4))
	n, oobn, _, _, err := conn.ReadMsgUnix(buf, oob)
	if err != nil {
		return -1, nil, err
	}
	scms, err := unix.ParseSocketControlMessage(oob[:oobn])
	if err != nil {
		return -1, nil, err
	}
	for _, scm := range scms {
		fds, err := unix.ParseUnixRights(&scm)
		if err != nil {
			continue
		}
		if len(fds) > 0 {
			// Close any extra fds if present.
			for _, extra := range fds[1:] {
				_ = unix.Close(extra)
			}
			return fds[0], buf[:n], nil
		}
	}
	return -1, nil, errors.New("shmring: no file descriptor received")
}
