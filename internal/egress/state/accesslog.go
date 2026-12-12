package state

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"slices"
	"strings"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/envoyconfig"
)

// LogRecord is one access-log line as riotbox shows it: every text field
// reduced to printable ASCII and cut to maxLogField bytes, a null field as
// "-", and a verdict that is none of envoyconfig's as "?". The proxy writes the log, so it is
// untrusted (openUntrusted).
type LogRecord struct {
	Time, Method, Authority, Verdict string
	Status                           int
}

// maxLogField bounds each LogRecord text field, so what is printed of one
// record stays small however long the proxy made it.
const maxLogField = 256

// rawRecord is a line as Envoy writes it; a null field decodes as nil.
type rawRecord struct {
	Time      *string `json:"time"`
	Method    *string `json:"method"`
	Authority *string `json:"authority"`
	Status    int     `json:"status"`
	Verdict   *string `json:"verdict"`
}

// record returns r as a LogRecord, its text made safe to print.
func (r rawRecord) record() LogRecord {
	text := func(p *string) string {
		if p == nil || *p == "" {
			return "-"
		}
		b := []byte(*p)
		for i, c := range b {
			if c < 0x20 || c > 0x7e {
				b[i] = '?'
			}
		}
		if len(b) > maxLogField {
			b = append(b[:maxLogField-3], "..."...)
		}
		return string(b)
	}
	verdict := text(r.Verdict)
	switch verdict {
	case "-", envoyconfig.VerdictAllow, envoyconfig.VerdictDeny, envoyconfig.VerdictWouldDeny:
	default:
		verdict = "?"
	}
	return LogRecord{Time: text(r.Time), Method: text(r.Method), Authority: text(r.Authority), Verdict: verdict, Status: r.Status}
}

// eachLogLine calls fn with each non-blank line of r and its number,
// starting at 1, and whether it ended in a newline (a final line without
// one may be torn: Envoy may have been killed mid-write). A line over
// 1 MiB is an error naming path and the line.
func eachLogLine(r io.Reader, path string, fn func(n int, line []byte, terminated bool) error) error {
	br := bufio.NewReaderSize(r, maxLogLine+1)
	for n := 1; ; n++ {
		line, err := br.ReadSlice('\n')
		if errors.Is(err, bufio.ErrBufferFull) {
			return fmt.Errorf("%s:%d: line longer than 1 MiB", path, n)
		}
		if err != nil && !errors.Is(err, io.EOF) {
			return fmt.Errorf("%s:%d: %w", path, n, err)
		}
		terminated := err == nil
		if len(bytes.TrimSpace(line)) > 0 {
			if ferr := fn(n, line, terminated); ferr != nil {
				return ferr
			}
		}
		if !terminated {
			return nil
		}
	}
}

// CountDenied returns how many requests the access log at path records as
// denied by the proxy, and how many as would-deny. The verdict decides: deny
// is denied, would-deny is would-deny, allow is neither (an upstream's own
// 403 is not a proxy denial). A record with no verdict (an older session, or
// a request refused before routing) is denied when its status is 403. A
// missing log counts none; a line of over 1 MiB, or one that ends in a newline yet does not
// decode as JSON, is an error naming the line. A final line with no newline
// is skipped when it does not decode: Envoy may have been killed mid-write.
// The log is untrusted (see openUntrusted) and is read a line at a time.
func CountDenied(path string) (denied, wouldDeny int, err error) {
	f, _, err := openUntrusted(path)
	if errors.Is(err, fs.ErrNotExist) {
		return 0, 0, nil
	}
	if err != nil {
		return 0, 0, err
	}
	defer func() { _ = f.Close() }() // read-only
	err = eachLogLine(f, path, func(n int, line []byte, terminated bool) error {
		var rec rawRecord
		switch jerr := json.Unmarshal(line, &rec); {
		case jerr == nil && rec.Verdict != nil && *rec.Verdict == envoyconfig.VerdictDeny:
			denied++
		case jerr == nil && rec.Verdict != nil && *rec.Verdict == envoyconfig.VerdictWouldDeny:
			wouldDeny++
		case jerr == nil && rec.Verdict == nil && rec.Status == 403:
			denied++
		case jerr != nil && terminated:
			return fmt.Errorf("%s:%d: %w", path, n, jerr)
		}
		return nil
	})
	if err != nil {
		return 0, 0, err
	}
	return denied, wouldDeny, nil
}

// ReadAccessLog returns every record of the access log at path, in order,
// and how many complete lines it skipped because they did not decode: the
// log is advisory here, unlike CountDenied's. A torn last line is skipped
// without counting it. A missing log has none. It fails on a link, a
// non-regular file and a line over 1 MiB. It holds every record, each
// bounded by maxLogField; that is acceptable because the log is emptied at
// each session start.
func ReadAccessLog(path string) (recs []LogRecord, skipped int, err error) {
	f, _, err := openUntrusted(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	defer func() { _ = f.Close() }() // read-only
	err = eachLogLine(f, path, func(_ int, line []byte, terminated bool) error {
		var raw rawRecord
		if json.Unmarshal(line, &raw) != nil {
			if terminated {
				skipped++
			}
			return nil
		}
		recs = append(recs, raw.record())
		return nil
	})
	return recs, skipped, err
}

// SummaryRow is one authority's requests with one verdict.
type SummaryRow struct {
	Verdict, Authority string
	Count              int
	Methods            []string // sorted, each once
	Last               string   // the latest record's time
}

// verdictRank orders the summary: what would be or was refused first.
var verdictRank = map[string]int{envoyconfig.VerdictWouldDeny: 0, envoyconfig.VerdictDeny: 1, envoyconfig.VerdictAllow: 2, "-": 3, "?": 4}

// Summarize groups recs by verdict and authority, ordered by verdictRank,
// then by count (most first), then by authority.
func Summarize(recs []LogRecord) []SummaryRow {
	type key struct{ verdict, authority string }
	index := map[key]int{}
	var rows []SummaryRow
	var methods []map[string]struct{} // methods[i] is rows[i]'s method set
	for _, r := range recs {
		k := key{r.Verdict, r.Authority}
		i, ok := index[k]
		if !ok {
			i = len(rows)
			index[k] = i
			rows = append(rows, SummaryRow{Verdict: r.Verdict, Authority: r.Authority})
			methods = append(methods, map[string]struct{}{})
		}
		rows[i].Count++
		rows[i].Last = r.Time
		methods[i][r.Method] = struct{}{}
	}
	for i := range rows {
		rows[i].Methods = slices.Sorted(maps.Keys(methods[i]))
	}
	slices.SortStableFunc(rows, func(a, b SummaryRow) int {
		if d := verdictRank[a.Verdict] - verdictRank[b.Verdict]; d != 0 {
			return d
		}
		if d := b.Count - a.Count; d != 0 {
			return d
		}
		return strings.Compare(a.Authority, b.Authority)
	})
	return rows
}

// Follower reads the records Envoy appends to an access log after it was
// created: Poll returns the complete lines written since the last Poll. A
// log that shrank or was replaced is read again from its start; one that
// does not exist yet is read from its start once it does. Polling cannot
// see a log replaced by one reusing its inode, or emptied and regrown past
// offset, between two Polls.
type Follower struct {
	path       string
	offset     int64
	file       os.FileInfo // the file offset belongs to; nil before it exists
	primed     bool        // the first Poll skips what is already there
	discarding bool        // offset is inside a line over 1 MiB, skipped through its newline
}

// NewFollower follows the access log at path.
func NewFollower(path string) *Follower { return &Follower{path: path} }

// Poll returns the new complete records. Lines that do not decode, and
// lines over 1 MiB, are dropped; a final line with no newline is left for
// the next Poll, unless it is already over 1 MiB, when what there is of it
// is skipped and so is the rest, through its newline, as it arrives. It
// fails as ReadAccessLog does on a link or a non-regular file.
func (f *Follower) Poll() ([]LogRecord, error) {
	fh, info, err := openUntrusted(f.path)
	if errors.Is(err, fs.ErrNotExist) {
		f.primed, f.file, f.offset, f.discarding = true, nil, 0, false
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer func() { _ = fh.Close() }() // read-only
	switch {
	case !f.primed:
		f.primed, f.file, f.offset = true, info, info.Size()
		return nil, nil
	case f.file == nil || !os.SameFile(f.file, info) || info.Size() < f.offset:
		f.file, f.offset, f.discarding = info, 0, false
	}
	if _, err := fh.Seek(f.offset, io.SeekStart); err != nil {
		return nil, err
	}
	// Its own loop, not eachLogLine: a blank line must still advance offset.
	br := bufio.NewReaderSize(io.LimitReader(fh, info.Size()-f.offset), maxLogLine+1)
	var recs []LogRecord
	for {
		line, err := br.ReadSlice('\n')
		switch {
		case errors.Is(err, bufio.ErrBufferFull):
			f.offset += int64(len(line))
			f.discarding = true
			continue
		case errors.Is(err, io.EOF): // a torn line stays for the next Poll
			if f.discarding {
				f.offset += int64(len(line))
			}
			return recs, nil
		case err != nil:
			return recs, fmt.Errorf("%s: %w", f.path, err)
		}
		f.offset += int64(len(line))
		if f.discarding {
			f.discarding = false
			continue
		}
		var raw rawRecord
		if len(bytes.TrimSpace(line)) > 0 && json.Unmarshal(line, &raw) == nil {
			recs = append(recs, raw.record())
		}
	}
}
