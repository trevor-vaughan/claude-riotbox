// Package piauth gives RiotBox sessions Pi's sign-ins without giving them the
// host's files. Pi runs a "key" in auth.json that starts with "!" as a shell
// command, and an entry can name the server Pi talks to. So a session that
// could write the host's auth.json could run commands on the host.
//
// All sessions share one copy of each file: many providers accept a refresh
// token once, so sessions with a copy each would sign each other out. Pi's lock
// is a directory beside the file, which sessions of different projects do not
// share, so two that renew at the same moment still can. A container has the
// copy mounted read-write; everything in it is untrusted.
//
// One thing goes back to the host: a refresh token, for a sign-in the host
// has and has not changed itself since the copy was made, with the same client,
// server and account as far as the entry names them. Pi then gets the access
// token from the provider. An access token is not taken, because for some
// providers it names the server to use.
//
// Beside the copies, a "seen" file that no container can reach records what
// the host's entries were when the copy was made. It tells which side changed.
package piauth

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/trevor-vaughan/claude-riotbox/internal/display"
	"github.com/trevor-vaughan/claude-riotbox/internal/lock"
)

const (
	maxFile  = 1 << 20
	maxToken = 16 << 10
	// Pi takes its own lock over after this long without a sign of life.
	piLockStale = 30 * time.Second
	// Of earlier tokens of an entry, remember this many.
	maxPast = 50
	// Of names that a session chose, print this much.
	maxNames, maxName = 5, 64
)

// refreshToken is what a refresh token may be made of. Pi sends it to the
// provider as is; "!" and "$" would mean something to Pi in a key.
var refreshToken = regexp.MustCompile(`^[A-Za-z0-9._~+/=|:%-]+$`)

// piLockWait is how long to wait for Pi's lock; a var so specs can lower it.
var piLockWait = 3 * time.Second

// Steps that specs make fail, and moments at which they act.
var (
	rename         = os.Rename
	chmod          = os.Chmod
	afterHostWrite = func() error { return nil }
	onLockHeld     = func() {}
	onReread       = func() {}
	onCopyRead     = func() {}
)

var errLocked = errors.New("pi holds its lock")

// entries is one of Pi's files: a provider's or an MCP server's name to its
// entry. Values stay raw, so what is not changed is written as it was.
type entries map[string]json.RawMessage

// kind is what differs between Pi's two files.
type kind struct {
	file string
	// refresh returns the entry's refresh token, "" for an entry without.
	refresh func(json.RawMessage) string
	// renew returns the entry with the refresh token and an expired access
	// token.
	renew func(json.RawMessage, string) (json.RawMessage, error)
	// bound are the fields a refresh token belongs to. When one differs, the
	// session signed in anew: its token is of no use with the host's entry.
	bound []string
	// access is the path of the access token, and expiry that of its end.
	access, expiry []string
}

var kinds = []kind{
	{file: "auth.json", refresh: signInRefresh, renew: func(raw json.RawMessage, token string) (json.RawMessage, error) {
		return with(raw, map[string]any{"refresh": token, "expires": 0})
	}, bound: []string{"clientId", "dpopKey", "enterpriseUrl", "accountId"}, access: []string{"access"}, expiry: []string{"expires"}},
	{file: "mcp-auth.json", refresh: serverRefresh, renew: func(raw json.RawMessage, token string) (json.RawMessage, error) {
		tokens, err := with(object(raw)["tokens"], map[string]any{"refresh_token": token})
		if err != nil {
			return nil, err
		}
		return with(raw, map[string]any{"tokens": tokens, "tokensExpireAt": 0})
	}, bound: []string{"serverUrl", "clientInformation"}, access: []string{"tokens", "access_token"}, expiry: []string{"tokensExpireAt"}},
}

// Seed prepares the copies for a launch and returns the paths of those to
// mount, after taking back what earlier sessions renewed. A file without an
// entry gets no copy, so a sign-in made in the session is kept there. What
// cannot be used is reported on stderr and gets no copy.
func Seed(hostDir, copyRoot string, stderr io.Writer) ([]string, error) {
	dir := copyDir(hostDir, copyRoot)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	release, err := acquire(dir, stderr)
	if err != nil {
		return nil, err
	}
	defer func() { _ = release() }()

	var copies []string
	for _, k := range kinds {
		mount, err := k.seed(filepath.Join(hostDir, k.file), filepath.Join(dir, k.file), stderr)
		if err != nil {
			_, _ = fmt.Fprintf(stderr, "WARNING: %v\n", err)
		}
		if mount {
			copies = append(copies, filepath.Join(dir, k.file))
		}
	}
	return copies, nil
}

// seed prepares one copy and reports whether to mount it. It may be mounted
// despite an error: then it holds the only valid token.
func (k kind) seed(hostFile, copyFile string, stderr io.Writer) (mount bool, err error) {
	host, err := load(hostFile, false)
	if err != nil {
		return false, fmt.Errorf("%s: %w; the session starts without Pi's sign-ins from it", display.Quote(hostFile), err)
	}
	if len(host) == 0 {
		// Signed out: do not keep what the host has dropped.
		if _, err := os.Lstat(copyFile); errors.Is(err, fs.ErrNotExist) {
			return false, nil
		}
		return false, k.fill(copyFile, host)
	}
	// A running session can save a renewed token at any moment. Look again
	// right before writing over the copy.
	for range 5 {
		fresh, copied, backErr := k.takeBack(hostFile, copyFile, host, stderr)
		if backErr != nil {
			// Keep the renewed tokens, and nothing else a session wrote. The
			// record stays, so the next launch still takes them back.
			if fresh, err = k.withRenewed(copyFile, host, copied); err != nil {
				return false, errors.Join(backErr, err)
			}
		} else {
			host = fresh
		}
		onCopyRead()
		if now, _ := loadCopy(copyFile); !k.same(now, copied) {
			continue
		}
		if backErr != nil {
			if err := k.put(copyFile, fresh); err != nil {
				return false, errors.Join(backErr, fmt.Errorf("%s: %w; the session starts without Pi's sign-ins", display.Quote(copyFile), err))
			}
			return true, backErr
		}
		if err := k.fill(copyFile, host); err != nil {
			return false, fmt.Errorf("%s: %w; the session starts without Pi's sign-ins", display.Quote(copyFile), err)
		}
		return true, nil
	}
	return true, fmt.Errorf("%s keeps changing, so it was left as it is", display.Quote(copyFile))
}

// Back takes back what the sessions renewed, after a session.
func Back(hostDir, copyRoot string, stderr io.Writer) error {
	dir := copyDir(hostDir, copyRoot)
	if _, err := os.Stat(dir); errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	release, err := acquire(dir, stderr)
	if err != nil {
		return err
	}
	defer func() { _ = release() }()

	var errs []error
	for _, k := range kinds {
		hostFile := filepath.Join(hostDir, k.file)
		host, err := load(hostFile, false)
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %w", display.Quote(hostFile), err))
			continue
		}
		if len(host) == 0 {
			continue
		}
		_, _, err = k.takeBack(hostFile, filepath.Join(dir, k.file), host, stderr)
		errs = append(errs, err)
	}
	return errors.Join(errs...)
}

// takeBack writes the refresh tokens that were renewed in the copy to the
// host's file and says what else of the copy it leaves out. It returns the
// host's entries and the copy's, as it read them. An error means that a renewed
// token is still only in the copy.
func (k kind) takeBack(hostFile, copyFile string, host entries, stderr io.Writer) (_, copied entries, err error) {
	copied, err = loadCopy(copyFile)
	if err != nil {
		// The host's entries are all there is to go on, but not in silence.
		_, _ = fmt.Fprintf(stderr, "WARNING: %s cannot be read (%v), so a sign-in that a session renewed may be lost.\n         If pi on the host asks you to, sign in again.\n", display.Quote(copyFile), err)
		return host, copied, nil
	}
	if len(copied) == 0 {
		return host, copied, nil
	}
	seen := loadSeen(copyFile)
	renewed, left := k.compare(host, copied, seen)
	if len(left) > 0 {
		_, _ = fmt.Fprintf(stderr, "NOTE: Pi sign-ins or keys that were added or changed in a session are not copied to the host: %s.\n      To keep one, sign in with pi on the host.\n", names(left))
	}
	if len(renewed) > 0 {
		if host, err = k.store(hostFile, copyFile, copied, seen); err != nil {
			return host, copied, fmt.Errorf("a session renewed Pi's sign-in, but %s could not be updated (%w). The next launch tries again; until then Pi on the host may ask you to sign in", display.Quote(hostFile), err)
		}
	}
	return host, copied, nil
}

// withRenewed returns the host's entries with the tokens that were renewed in
// the copy.
func (k kind) withRenewed(copyFile string, host, copied entries) (entries, error) {
	out := maps.Clone(host)
	renewed, _ := k.compare(host, copied, loadSeen(copyFile))
	for name, token := range renewed {
		raw, err := k.renew(host[name], token)
		if err != nil {
			return nil, err
		}
		out[name] = raw
	}
	return out, nil
}

// store writes the renewed tokens to the host's file, under Pi's lock, and
// returns the host's entries.
func (k kind) store(hostFile, copyFile string, copied entries, seen record) (entries, error) {
	unlock, err := lockPi(hostFile)
	if err != nil {
		return nil, err
	}
	defer unlock()
	// Again, now that Pi cannot change it.
	host, err := load(hostFile, false)
	if err != nil {
		return nil, err
	}
	renewed, _ := k.compare(host, copied, seen)
	if len(renewed) == 0 {
		return host, nil
	}
	for name, token := range renewed {
		raw, err := k.renew(host[name], token)
		if err != nil {
			return host, err
		}
		// Until the host's file is written it has one of the two.
		seen.Now[name] = []string{k.id(host[name]), k.id(raw)}
		host[name] = raw
	}
	if err := replace(copyFile+".seen", mustJSON(seen), 0o600); err != nil {
		return host, err
	}
	real, err := filepath.EvalSymlinks(hostFile)
	if err != nil {
		return host, err
	}
	info, err := os.Stat(real)
	if err != nil {
		return host, err
	}
	if err := replace(real, mustJSON(host), info.Mode().Perm()); err != nil {
		return host, err
	}
	if err := afterHostWrite(); err != nil {
		return host, err
	}
	for name := range renewed {
		seen.step(name, k.id(host[name]))
	}
	return host, replace(copyFile+".seen", mustJSON(seen), 0o600)
}

// compare returns the renewed refresh tokens in the copy, and the names of
// the entries a session changed in any other way.
func (k kind) compare(host, copied entries, seen record) (renewed map[string]string, left []string) {
	renewed = map[string]string{}
	for name, raw := range moved(copied, host) {
		id, was := k.id(raw), seen.Now[name]
		hostRaw, onHost := host[name]
		if onHost && id == k.id(hostRaw) {
			if !k.sameLogin(raw, hostRaw) {
				left = append(left, name)
			}
			continue
		}
		if len(was) == 1 && id == was[0] || slices.Contains(seen.Past[name], id) {
			continue // Not renewed: the host has a later one.
		}
		if len(was) > 0 && (!onHost || !slices.Contains(was, k.id(hostRaw))) {
			continue // The host changed it too, and wins.
		}
		token := k.refresh(raw)
		if len(was) > 0 && k.refresh(hostRaw) != "" && k.sameLogin(raw, hostRaw) && len(token) <= maxToken && refreshToken.MatchString(token) {
			renewed[name] = token
			continue
		}
		left = append(left, name)
	}
	slices.Sort(left)
	return renewed, left
}

// moved returns the copy's entries under the host's names. Older versions of Pi
// named an MCP entry by its URL alone, and Pi renames such an entry to
// "<server>|<URL>" when it loads it.
func moved(copied, host entries) entries {
	out := maps.Clone(copied)
	for old := range host {
		if _, ok := copied[old]; ok {
			continue
		}
		for _, name := range slices.Sorted(maps.Keys(copied)) {
			if _, ok := host[name]; !ok && strings.HasSuffix(name, "|"+old) {
				out[old] = copied[name]
				delete(out, name)
				break
			}
		}
	}
	return out
}

func (k kind) sameLogin(a, b json.RawMessage) bool {
	oa, ob := object(a), object(b)
	for _, field := range k.bound {
		if !bytes.Equal(canonical(oa[field]), canonical(ob[field])) {
			return false
		}
	}
	return true
}

// same reports whether two readings of a file differ in no more than access
// tokens. A session may keep the one it has.
func (k kind) same(a, b entries) bool {
	if len(a) != len(b) {
		return false
	}
	for name, raw := range a {
		other, ok := b[name]
		if !ok || !bytes.Equal(k.settled(raw), k.settled(other)) {
			return false
		}
	}
	return true
}

// settled returns the entry without its access token, if that is all it is:
// GitHub Copilot's also names the server to use.
func (k kind) settled(raw json.RawMessage) []byte {
	token := str(raw, k.access...)
	if k.refresh(raw) == "" || token == "" || strings.Contains(token, "proxy-ep=") {
		return canonical(raw)
	}
	return canonical(without(without(raw, k.access), k.expiry))
}

// id tells entries apart: by the refresh token, where there is one. The
// access token changes without one, and nothing has to happen then.
func (k kind) id(raw json.RawMessage) string {
	text, label := k.refresh(raw), "refresh:"
	if text == "" {
		text, label = string(canonical(raw)), "entry:"
	}
	sum := sha256.Sum256([]byte(text))
	return label + hex.EncodeToString(sum[:])
}

// fill makes the copy say what the host says, and records that.
func (k kind) fill(copyFile string, host entries) error {
	if host == nil {
		host = entries{}
	}
	if err := k.put(copyFile, host); err != nil {
		return err
	}
	seen := loadSeen(copyFile)
	for name, raw := range host {
		seen.step(name, k.id(raw))
	}
	return replace(copyFile+".seen", mustJSON(seen), 0o600)
}

// put writes the entries to the copy. It is written only when it differs, and in
// place: running sessions have this very file mounted.
func (k kind) put(copyFile string, all entries) error {
	if copied, err := loadCopy(copyFile); err == nil && copied != nil && k.same(copied, all) {
		return nil
	}
	data := mustJSON(all)
	if overwrite(copyFile, data) == nil {
		return nil
	}
	// A session can have taken the file from us. The directory is ours.
	if err := os.Remove(copyFile); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return overwrite(copyFile, data)
}

// overwrite writes a regular file in place, creating it if need be.
func overwrite(path string, data []byte) error {
	if info, err := os.Lstat(path); err == nil && !info.Mode().IsRegular() {
		return errors.New("not a regular file")
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_TRUNC|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0o600)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	return errors.Join(err, f.Close())
}

// copyDir is where the copies for this agent directory are.
func copyDir(hostDir, copyRoot string) string {
	if real, err := filepath.EvalSymlinks(hostDir); err == nil {
		hostDir = real
	}
	sum := sha256.Sum256([]byte(hostDir))
	return filepath.Join(copyRoot, hex.EncodeToString(sum[:8]))
}

func acquire(dir string, stderr io.Writer) (func() error, error) {
	return lock.Acquire(filepath.Join(dir, ".lock"), "Waiting for another launch to finish with Pi's sign-ins…", stderr)
}

// loadCopy reads a copy. The container owns the file, so it can have taken our
// rights away. Pi empties the file and then writes it, so one that makes no
// sense gets a moment.
func loadCopy(path string) (all entries, err error) {
	if info, err := os.Lstat(path); err == nil && info.Mode().IsRegular() && info.Mode().Perm() != 0o600 {
		_ = chmod(path, 0o600) // if it fails, so does load
	}
	for range 10 {
		if all, err = load(path, true); err == nil && all != nil || errors.Is(err, fs.ErrPermission) {
			break
		}
		if _, statErr := os.Lstat(path); statErr != nil {
			break
		}
		onReread()
		time.Sleep(10 * time.Millisecond)
	}
	return all, err
}

// load reads one of Pi's files. One that is absent or empty has no entries,
// as for Pi. A copy is untrusted: it must be a regular file.
func load(path string, isCopy bool) (entries, error) {
	flags := os.O_RDONLY | syscall.O_NONBLOCK
	if isCopy {
		flags |= syscall.O_NOFOLLOW
	}
	f, err := os.OpenFile(path, flags, 0)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("not a regular file")
	}
	data, err := io.ReadAll(io.LimitReader(f, maxFile+1))
	if err != nil {
		return nil, err
	}
	if len(data) > maxFile {
		return nil, errors.New("larger than 1 MiB")
	}
	data = bytes.TrimPrefix(data, []byte("\xef\xbb\xbf"))
	if len(bytes.TrimSpace(data)) == 0 {
		return nil, nil
	}
	var all entries
	// The decoder's message can quote the file, so it is not passed on.
	if json.Unmarshal(data, &all) != nil || all == nil {
		return nil, errors.New("not a JSON object")
	}
	return all, nil
}

// record is what is known of the host's entries, by name.
type record struct {
	// Now is the id an entry had when it was last in step with the copy. There
	// are two while the host's file is being changed.
	Now map[string][]string `json:"now"`
	// Past are ids it had before, latest last. A session that read the copy
	// earlier can write such a token back; it is not a renewed one.
	Past map[string][]string `json:"past"`
}

// loadSeen reads the record beside a copy. Without one nothing is taken back.
func loadSeen(copyFile string) record {
	var seen record
	data, err := os.ReadFile(copyFile + ".seen")
	if err != nil || json.Unmarshal(data, &seen) != nil {
		seen = record{}
	}
	if seen.Now == nil {
		seen.Now = map[string][]string{}
	}
	if seen.Past == nil {
		seen.Past = map[string][]string{}
	}
	return seen
}

// step records that the host's entry and the copy's both have this id now.
func (r record) step(name, id string) {
	past := append(r.Past[name], r.Now[name]...)
	r.Now[name] = []string{id}
	past = slices.DeleteFunc(past, func(old string) bool { return old == id })
	r.Past[name] = past[max(0, len(past)-maxPast):]
}

// lockPi takes the lock Pi takes to write the file: a directory beside it.
func lockPi(hostFile string) (unlock func(), err error) {
	real, err := filepath.EvalSymlinks(hostFile)
	if err != nil {
		return nil, err
	}
	dir := real + ".lock"
	var removeErr error
	for deadline := time.Now().Add(piLockWait); ; time.Sleep(50 * time.Millisecond) {
		err := os.Mkdir(dir, 0o700)
		if err == nil {
			return func() { _ = os.Remove(dir) }, nil
		}
		if !errors.Is(err, fs.ErrExist) {
			return nil, err
		}
		onLockHeld()
		if info, statErr := os.Stat(dir); statErr == nil && time.Since(info.ModTime()) > piLockStale {
			// One that cannot be removed must not be tried for ever.
			if removeErr = os.Remove(dir); removeErr == nil {
				continue
			}
		}
		if time.Now().After(deadline) {
			if removeErr != nil {
				return nil, fmt.Errorf("the stale lock %s cannot be removed: %w", display.Quote(dir), removeErr)
			}
			return nil, fmt.Errorf("%w: %s", errLocked, display.Quote(dir))
		}
	}
}

// replace writes a file so that a reader sees the old or the new one.
func replace(path string, data []byte, mode os.FileMode) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), "."+filepath.Base(path)+".*")
	if err != nil {
		return err
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	_, err = tmp.Write(data)
	if err = errors.Join(err, tmp.Chmod(mode), tmp.Sync(), tmp.Close()); err != nil {
		return err
	}
	err = rename(tmp.Name(), path)
	if errors.Is(err, syscall.EBUSY) {
		// The file is itself a mount: a RiotBox inside a session.
		return overwrite(path, data)
	}
	return err
}

func signInRefresh(raw json.RawMessage) string {
	o := object(raw)
	if str(o["type"]) != "oauth" {
		return ""
	}
	return str(o["refresh"])
}

func serverRefresh(raw json.RawMessage) string {
	return str(object(raw)["tokens"], "refresh_token")
}

// str returns a JSON string, inside the object under the keys, or "".
func str(raw json.RawMessage, keys ...string) string {
	for _, key := range keys {
		raw = object(raw)[key]
	}
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	return s
}

func object(raw json.RawMessage) map[string]json.RawMessage {
	var o map[string]json.RawMessage
	if json.Unmarshal(raw, &o) != nil {
		return nil
	}
	return o
}

// with returns the object with some of its values replaced.
func with(raw json.RawMessage, values map[string]any) (json.RawMessage, error) {
	o := object(raw)
	if o == nil {
		return nil, errors.New("an entry is not an object")
	}
	for key, value := range values {
		o[key] = mustJSON(value)
	}
	return mustJSON(o), nil
}

// without returns the object, compact, without the value at the path.
func without(raw json.RawMessage, path []string) json.RawMessage {
	o := object(raw)
	if len(path) == 1 {
		delete(o, path[0])
	} else if inner, ok := o[path[0]]; ok {
		o[path[0]] = without(inner, path[1:])
	}
	out, err := json.Marshal(o)
	if err != nil {
		return nil
	}
	return out
}

// canonical returns JSON in one form for one value. It is compact: indents
// would make deeply nested input from a container grow without bound.
func canonical(raw json.RawMessage) []byte {
	var value any
	if json.Unmarshal(raw, &value) != nil {
		return nil
	}
	out, err := json.Marshal(value)
	if err != nil {
		return nil
	}
	return out
}

// mustJSON encodes what was decoded from the host's JSON or made here, which
// cannot fail. It writes two-space indents, as Pi does, and leaves <, > and & as they are.
func mustJSON(value any) []byte {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(value); err != nil {
		panic(err)
	}
	return b.Bytes()
}

// names lists names a session chose, safe to print.
func names(all []string) string {
	var out []string
	for i, name := range all {
		if i == maxNames {
			out = append(out, fmt.Sprintf("and %d more", len(all)-maxNames))
			break
		}
		if len(name) > maxName {
			name = name[:maxName]
		}
		out = append(out, display.Quote(name))
	}
	return strings.Join(out, ", ")
}
