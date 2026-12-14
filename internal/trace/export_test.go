package trace

// SetMaxPending lowers the cap on unfinished execs for a spec and returns
// a function that restores it.
func SetMaxPending(n int) (restore func()) {
	old := maxPending
	maxPending = n
	return func() { maxPending = old }
}
