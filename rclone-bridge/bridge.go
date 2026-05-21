// Package bridge is the gomobile-exported API surface that the iOS app calls
// through Swift. It is deliberately small: every public function takes
// primitives, []byte, or string (JSON), and never returns a Go-native
// collection. Complex values are JSON-encoded so the Swift side can decode
// with Codable.
//
// gomobile threading note: each exported call may arrive on a different
// goroutine. State (config, open handles) lives in package-level mutexes.
package bridge

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path"
	"sync"
	"sync/atomic"

	_ "github.com/rclone/rclone/backend/all" // register every backend rclone ships

	"github.com/rclone/rclone/fs"
	"github.com/rclone/rclone/fs/cache"
	"github.com/rclone/rclone/fs/config"
	"github.com/rclone/rclone/fs/config/configfile"
	"github.com/rclone/rclone/fs/config/obscure"
)

// ---------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------

var (
	configMu     sync.Mutex
	configLoaded bool
)

// LoadConfig points rclone at the given on-disk config file and re-reads it.
// Safe to call repeatedly when the user replaces the file.
func LoadConfig(filePath string) error {
	configMu.Lock()
	defer configMu.Unlock()

	config.SetConfigPath(filePath)
	configfile.Install()
	if err := config.Data().Load(); err != nil {
		return fmt.Errorf("load config: %w", err)
	}
	// Invalidate any cached Fs so the new config takes effect.
	cache.Clear()
	configLoaded = true
	return nil
}

// SaveConfig writes the in-memory config (after edits via SetRemote) back to
// disk at whatever path LoadConfig last used.
func SaveConfig() error {
	configMu.Lock()
	defer configMu.Unlock()
	if !configLoaded {
		return errors.New("no config loaded")
	}
	return config.Data().Save()
}

// ListRemotes returns a JSON array of {name, type} for every section.
func ListRemotes() (string, error) {
	configMu.Lock()
	defer configMu.Unlock()

	type remoteSummary struct {
		Name string `json:"name"`
		Type string `json:"type"`
	}
	var out []remoteSummary
	for _, name := range config.Data().GetSectionList() {
		t, _ := config.Data().GetValue(name, "type")
		out = append(out, remoteSummary{Name: name, Type: t})
	}
	b, err := json.Marshal(out)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// GetRemoteParams returns a JSON object of every key=value in the named
// section. Obscured fields are returned as stored (still obscured); the Swift
// editor calls Reveal() explicitly when it needs plaintext.
func GetRemoteParams(name string) (string, error) {
	configMu.Lock()
	defer configMu.Unlock()
	if !config.Data().HasSection(name) {
		return "", fmt.Errorf("no such remote: %s", name)
	}
	params := map[string]string{}
	for _, k := range config.Data().GetKeyList(name) {
		v, _ := config.Data().GetValue(name, k)
		params[k] = v
	}
	b, err := json.Marshal(params)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// SetRemote upserts a section. paramsJSON is a JSON object of string fields.
// Password fields are NOT auto-obscured here; the caller has already obscured
// them via Obscure() so the writer can store the exact value rclone expects.
func SetRemote(name, paramsJSON string) error {
	configMu.Lock()
	defer configMu.Unlock()

	var params map[string]string
	if err := json.Unmarshal([]byte(paramsJSON), &params); err != nil {
		return fmt.Errorf("parse params: %w", err)
	}
	for k, v := range params {
		config.Data().SetValue(name, k, v)
	}
	cache.Clear()
	return config.Data().Save()
}

// DeleteRemote removes a section by name and persists.
func DeleteRemote(name string) error {
	configMu.Lock()
	defer configMu.Unlock()
	config.Data().DeleteSection(name)
	cache.Clear()
	return config.Data().Save()
}

// Obscure runs rclone's password obfuscation (used in rclone.conf for
// password / password2 fields). The result is what should be written to disk.
func Obscure(plaintext string) (string, error) {
	return obscure.Obscure(plaintext)
}

// Reveal inverts Obscure.
func Reveal(obscured string) (string, error) {
	return obscure.Reveal(obscured)
}

// ---------------------------------------------------------------------------
// Listing
// ---------------------------------------------------------------------------

// Entry mirrors what we surface to Swift for each directory/file row.
type entry struct {
	Name    string `json:"name"`
	Path    string `json:"path"`
	IsDir   bool   `json:"isDir"`
	Size    int64  `json:"size"`
	ModTime int64  `json:"modTime"` // unix seconds; -1 if unknown
	MimeStr string `json:"mime,omitempty"`
}

// List returns a JSON array of entries for `remote:dirPath`. dirPath="" means
// the remote root. This is a one-shot listing — pagination would mean a
// streaming Go API which gomobile makes painful; we accept that as a Phase 1
// limitation. Phase 2 will use rclone's walker directly inside the extension.
func List(remote, dirPath string) (string, error) {
	if err := requireLoaded(); err != nil {
		return "", err
	}
	ctx := context.Background()
	f, err := cache.Get(ctx, remote+":"+dirPath)
	if err != nil {
		return "", fmt.Errorf("open fs %q: %w", remote, err)
	}
	entries, err := f.List(ctx, "")
	if err != nil {
		return "", fmt.Errorf("list %q: %w", dirPath, err)
	}
	out := make([]entry, 0, len(entries))
	for _, e := range entries {
		row := entry{
			Name:    path.Base(e.Remote()),
			Path:    path.Join(dirPath, path.Base(e.Remote())),
			Size:    e.Size(),
			ModTime: e.ModTime(ctx).Unix(),
		}
		if _, isDir := e.(fs.Directory); isDir {
			row.IsDir = true
			row.Size = -1
		}
		out = append(out, row)
	}
	b, err := json.Marshal(out)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// Stat returns a single JSON-encoded entry for a file at `remote:filePath`.
func Stat(remote, filePath string) (string, error) {
	if err := requireLoaded(); err != nil {
		return "", err
	}
	ctx := context.Background()
	f, err := cache.Get(ctx, remote+":"+path.Dir(filePath))
	if err != nil {
		return "", err
	}
	obj, err := f.NewObject(ctx, path.Base(filePath))
	if err != nil {
		return "", err
	}
	row := entry{
		Name:    path.Base(filePath),
		Path:    filePath,
		IsDir:   false,
		Size:    obj.Size(),
		ModTime: obj.ModTime(ctx).Unix(),
	}
	b, err := json.Marshal(row)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// ---------------------------------------------------------------------------
// Streaming reads (used by LocalHTTPServer + the FileProvider extension)
// ---------------------------------------------------------------------------

var (
	handlesMu sync.Mutex
	handles   = map[int64]io.ReadCloser{}
	nextID    atomic.Int64
)

// OpenRange opens `remote:filePath` for reading at [offset, offset+length).
// length<=0 means "to EOF". Returns an opaque handle the caller must Close.
func OpenRange(remote, filePath string, offset, length int64) (int64, error) {
	if err := requireLoaded(); err != nil {
		return 0, err
	}
	ctx := context.Background()
	f, err := cache.Get(ctx, remote+":"+path.Dir(filePath))
	if err != nil {
		return 0, err
	}
	obj, err := f.NewObject(ctx, path.Base(filePath))
	if err != nil {
		return 0, err
	}

	var opts []fs.OpenOption
	if offset > 0 || length > 0 {
		ro := &fs.RangeOption{Start: offset, End: -1}
		if length > 0 {
			ro.End = offset + length - 1
		}
		opts = append(opts, ro)
	}
	rc, err := obj.Open(ctx, opts...)
	if err != nil {
		return 0, err
	}

	id := nextID.Add(1)
	handlesMu.Lock()
	handles[id] = rc
	handlesMu.Unlock()
	return id, nil
}

// Read pulls up to max bytes from the handle. Returns an empty slice at EOF
// without an error (Swift-side: treat 0-length result + nil error as EOF).
func Read(handle int64, max int) ([]byte, error) {
	handlesMu.Lock()
	rc, ok := handles[handle]
	handlesMu.Unlock()
	if !ok {
		return nil, fmt.Errorf("unknown handle %d", handle)
	}
	if max <= 0 {
		max = 64 * 1024
	}
	buf := make([]byte, max)
	n, err := io.ReadFull(rc, buf)
	if err == io.EOF || err == io.ErrUnexpectedEOF {
		return buf[:n], nil
	}
	if err != nil {
		return nil, err
	}
	return buf[:n], nil
}

// Close releases an OpenRange handle.
func Close(handle int64) error {
	handlesMu.Lock()
	rc, ok := handles[handle]
	delete(handles, handle)
	handlesMu.Unlock()
	if !ok {
		return nil
	}
	return rc.Close()
}

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

func requireLoaded() error {
	configMu.Lock()
	defer configMu.Unlock()
	if !configLoaded {
		return errors.New("rclone config not loaded; call LoadConfig first")
	}
	return nil
}
