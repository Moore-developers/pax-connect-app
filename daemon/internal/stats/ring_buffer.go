package stats

// RingBufferCap is the fixed capacity of RingBuffer.
const RingBufferCap = 20

// RingBuffer is a fixed-capacity (20-slot), value-type circular buffer that
// retains the newest elements in chronological (oldest-to-newest) order with
// zero heap allocations on push.
type RingBuffer[T any] struct {
	buf   [RingBufferCap]T
	head  uint8
	count uint8
}

// Push appends v, evicting the oldest element if the buffer is full.
func (r *RingBuffer[T]) Push(v T) {
	if r.count < RingBufferCap {
		idx := (int(r.head) + int(r.count)) % RingBufferCap
		r.buf[idx] = v
		r.count++
		return
	}
	r.buf[r.head] = v
	r.head = uint8((int(r.head) + 1) % RingBufferCap)
}

// Len returns the number of elements currently stored.
func (r *RingBuffer[T]) Len() int {
	return int(r.count)
}

// At returns the i-th element in chronological (oldest-to-newest) order.
func (r *RingBuffer[T]) At(i int) T {
	return r.buf[(int(r.head)+i)%RingBufferCap]
}

// AppendTo appends all elements in chronological order to dst and returns it.
func (r *RingBuffer[T]) AppendTo(dst []T) []T {
	n := int(r.count)
	if n == 0 {
		return dst
	}
	head := int(r.head)
	first := min(n, RingBufferCap-head)
	dst = append(dst, r.buf[head:head+first]...)
	if rem := n - first; rem > 0 {
		dst = append(dst, r.buf[:rem]...)
	}
	return dst
}

// Slice returns a newly allocated slice of elements in chronological order.
func (r *RingBuffer[T]) Slice() []T {
	if r.count == 0 {
		return nil
	}
	return r.AppendTo(make([]T, 0, r.count))
}

// Reset clears the buffer.
func (r *RingBuffer[T]) Reset() {
	*r = RingBuffer[T]{}
}
