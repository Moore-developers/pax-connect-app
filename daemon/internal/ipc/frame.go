package ipc

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"sync"
	"sync/atomic"
)

const (
	// FrameHeaderBytes is the fixed 12-byte big-endian frame header:
	// [4B PayloadLen][2B MsgType][4B ReqID][2B Flags].
	FrameHeaderBytes = 12

	// MaxFramePayload bounds any single control or event frame to 16 MiB.
	MaxFramePayload = 16 << 20

	FrameFlagRequest  uint16 = 0x0000
	FrameFlagResponse uint16 = 0x0001
	FrameFlagError    uint16 = 0x0002
	FrameFlagPush     uint16 = 0x0004
)

var (
	ErrFrameTooLarge  = errors.New("ipc: frame payload exceeds limit")
	ErrFrameClosed    = errors.New("ipc: frame connection closed")
	ErrFrameBadHeader = errors.New("ipc: malformed frame header")
)

// Frame is one multiplexed binary frame over a local Unix Domain Socket.
// ReqID == 0 denotes a server-initiated push frame (FrameFlagPush).
type Frame struct {
	MsgType uint16
	ReqID   uint32
	Flags   uint16
	Payload []byte
}

// FrameError is returned when the remote peer replies with FrameFlagError.
type FrameError struct {
	Code string
}

func (e *FrameError) Error() string { return e.Code }

// EncodeFrameHeader writes the 12-byte big-endian header into dst (len >= 12).
func EncodeFrameHeader(dst []byte, payloadLen uint32, msgType uint16, reqID uint32, flags uint16) {
	binary.BigEndian.PutUint32(dst[0:4], payloadLen)
	binary.BigEndian.PutUint16(dst[4:6], msgType)
	binary.BigEndian.PutUint32(dst[6:10], reqID)
	binary.BigEndian.PutUint16(dst[10:12], flags)
}

// WriteFrame writes one length-prefixed frame atomically using a single write buffer.
func WriteFrame(w io.Writer, f Frame) error {
	if len(f.Payload) > MaxFramePayload {
		return ErrFrameTooLarge
	}
	var hdr [FrameHeaderBytes]byte
	EncodeFrameHeader(hdr[:], uint32(len(f.Payload)), f.MsgType, f.ReqID, f.Flags)
	if len(f.Payload) == 0 {
		_, err := w.Write(hdr[:])
		return err
	}
	bufs := net.Buffers{hdr[:], f.Payload}
	_, err := bufs.WriteTo(w)
	return err
}

// ReadFrame reads one length-prefixed frame from r.
func ReadFrame(r io.Reader) (Frame, error) {
	var hdr [FrameHeaderBytes]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return Frame{}, err
	}
	n := binary.BigEndian.Uint32(hdr[0:4])
	if n > MaxFramePayload {
		return Frame{}, ErrFrameTooLarge
	}
	var payload []byte
	if n > 0 {
		payload = make([]byte, n)
		if _, err := io.ReadFull(r, payload); err != nil {
			return Frame{}, err
		}
	}
	return Frame{
		MsgType: binary.BigEndian.Uint16(hdr[4:6]),
		ReqID:   binary.BigEndian.Uint32(hdr[6:10]),
		Flags:   binary.BigEndian.Uint16(hdr[10:12]),
		Payload: payload,
	}, nil
}

// FrameHandler handles one incoming request frame and returns response bytes or an error.
type FrameHandler func(ctx context.Context, msgType uint16, payload []byte) ([]byte, error)

// FramePushHandler handles one incoming server-push frame (ReqID == 0).
type FramePushHandler func(msgType uint16, payload []byte)

// FrameConn multiplexes concurrent request/response calls and server-push frames
// over one Unix Domain Socket without HTTP/2 or gRPC overhead (Pax Connect 2.0 M3).
type FrameConn struct {
	conn    net.Conn
	writeMu sync.Mutex

	nextReqID atomic.Uint32
	pendingMu sync.Mutex
	pending   map[uint32]chan Frame
	closed    bool

	onPush FramePushHandler
	done   chan struct{}
}

// NewFrameConn wraps an established UDS connection and starts its read loop.
// handler may be nil for client-only connections; onPush may be nil for server-only connections.
func NewFrameConn(conn net.Conn, handler FrameHandler, onPush FramePushHandler) *FrameConn {
	fc := &FrameConn{
		conn:    conn,
		pending: make(map[uint32]chan Frame),
		onPush:  onPush,
		done:    make(chan struct{}),
	}
	go fc.readLoop(handler)
	return fc
}

// Call sends a request frame and waits for the matching response frame or ctx cancellation.
func (c *FrameConn) Call(ctx context.Context, msgType uint16, payload []byte) ([]byte, error) {
	id := c.nextReqID.Add(1)
	if id == 0 {
		id = c.nextReqID.Add(1)
	}
	ch := make(chan Frame, 1)

	c.pendingMu.Lock()
	if c.closed {
		c.pendingMu.Unlock()
		return nil, ErrFrameClosed
	}
	c.pending[id] = ch
	c.pendingMu.Unlock()

	if err := c.send(Frame{
		MsgType: msgType,
		ReqID:   id,
		Flags:   FrameFlagRequest,
		Payload: payload,
	}); err != nil {
		c.removePending(id)
		return nil, err
	}

	select {
	case resp, ok := <-ch:
		if !ok {
			return nil, ErrFrameClosed
		}
		if resp.Flags&FrameFlagError != 0 {
			return nil, &FrameError{Code: string(resp.Payload)}
		}
		return resp.Payload, nil
	case <-ctx.Done():
		c.removePending(id)
		return nil, ctx.Err()
	case <-c.done:
		c.removePending(id)
		return nil, ErrFrameClosed
	}
}

// SendPush sends an unsolicited server-push frame (ReqID == 0).
func (c *FrameConn) SendPush(msgType uint16, payload []byte) error {
	return c.send(Frame{
		MsgType: msgType,
		ReqID:   0,
		Flags:   FrameFlagPush,
		Payload: payload,
	})
}

// Close closes the underlying socket and wakes all pending callers.
func (c *FrameConn) Close() error {
	c.failAllPending()
	return c.conn.Close()
}

// Done is closed when the read loop exits.
func (c *FrameConn) Done() <-chan struct{} { return c.done }

func (c *FrameConn) send(f Frame) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	return WriteFrame(c.conn, f)
}

func (c *FrameConn) removePending(id uint32) {
	c.pendingMu.Lock()
	delete(c.pending, id)
	c.pendingMu.Unlock()
}

func (c *FrameConn) failAllPending() {
	c.pendingMu.Lock()
	if !c.closed {
		c.closed = true
		for id, ch := range c.pending {
			close(ch)
			delete(c.pending, id)
		}
	}
	c.pendingMu.Unlock()
}

func (c *FrameConn) readLoop(handler FrameHandler) {
	defer func() {
		c.failAllPending()
		close(c.done)
	}()
	for {
		f, err := ReadFrame(c.conn)
		if err != nil {
			return
		}
		if f.Flags&FrameFlagPush != 0 || f.ReqID == 0 {
			if c.onPush != nil {
				c.onPush(f.MsgType, f.Payload)
			}
			continue
		}
		if f.Flags&(FrameFlagResponse|FrameFlagError) != 0 {
			c.pendingMu.Lock()
			ch := c.pending[f.ReqID]
			delete(c.pending, f.ReqID)
			c.pendingMu.Unlock()
			if ch != nil {
				ch <- f
			}
			continue
		}
		// Incoming request frame: dispatch concurrently so slow handlers never block the reader.
		if handler == nil {
			_ = c.send(Frame{
				MsgType: f.MsgType,
				ReqID:   f.ReqID,
				Flags:   FrameFlagError,
				Payload: []byte("unhandled_request"),
			})
			continue
		}
		go c.dispatchRequest(handler, f)
	}
}

func (c *FrameConn) dispatchRequest(handler FrameHandler, f Frame) {
	defer func() {
		if r := recover(); r != nil {
			_ = c.send(Frame{
				MsgType: f.MsgType,
				ReqID:   f.ReqID,
				Flags:   FrameFlagError,
				Payload: []byte(fmt.Sprintf("internal_panic:%v", r)),
			})
		}
	}()
	resp, err := handler(context.Background(), f.MsgType, f.Payload)
	if err != nil {
		_ = c.send(Frame{
			MsgType: f.MsgType,
			ReqID:   f.ReqID,
			Flags:   FrameFlagError,
			Payload: []byte(err.Error()),
		})
		return
	}
	_ = c.send(Frame{
		MsgType: f.MsgType,
		ReqID:   f.ReqID,
		Flags:   FrameFlagResponse,
		Payload: resp,
	})
}
