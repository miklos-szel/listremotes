// Package bridge is the gomobile-exported API surface that the iOS app calls
// through Swift. It is deliberately small: every public function takes
// primitives, []byte, or string (JSON), and never returns a Go-native
// collection. Complex values are JSON-encoded so the Swift side can decode
// with Codable.
//
// gomobile threading note: each exported call may arrive on a different
// goroutine. State (config, open handles, downloads, HTTP server) lives in
// package-level mutexes.
package bridge

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	_ "github.com/rclone/rclone/backend/all" // register every backend rclone ships

	"github.com/rclone/rclone/fs"
	"github.com/rclone/rclone/fs/cache"
	"github.com/rclone/rclone/fs/config"
	"github.com/rclone/rclone/fs/config/configfile"
	"github.com/rclone/rclone/fs/config/obscure"
)

const lookupTimeout = 30 * time.Second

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
	out := make([]remoteSummary, 0)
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

// SetRemote replaces a section's parameters and persists. paramsJSON is a JSON
// object of string fields. Password fields are NOT auto-obscured here; the
// caller has already obscured them via Obscure() when needed.
func SetRemote(name, paramsJSON string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return errors.New("remote name cannot be empty")
	}

	var params map[string]string
	if err := json.Unmarshal([]byte(paramsJSON), &params); err != nil {
		return fmt.Errorf("parse params: %w", err)
	}

	configMu.Lock()
	defer configMu.Unlock()
	if !configLoaded {
		return errors.New("no config loaded")
	}

	// Clear stale keys from previous edits or remote-type changes.
	config.Data().DeleteSection(name)
	for k, v := range params {
		if v == "" && k != "type" {
			continue
		}
		config.Data().SetValue(name, k, v)
	}
	cache.Clear()
	return config.Data().Save()
}

// DeleteRemote removes a section by name and persists.
func DeleteRemote(name string) error {
	configMu.Lock()
	defer configMu.Unlock()
	if !configLoaded {
		return errors.New("no config loaded")
	}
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
// Listing & Stat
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
// the remote root.
func List(remote, dirPath string) (string, error) {
	if err := requireLoaded(); err != nil {
		return "", err
	}
	cleanedDir, err := cleanRelPath(dirPath)
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), lookupTimeout)
	defer cancel()

	f, err := getRemoteFs(ctx, remote)
	if err != nil {
		return "", fmt.Errorf("open fs %q: %w", remote, err)
	}
	entries, err := f.List(ctx, cleanedDir)
	if err != nil {
		return "", fmt.Errorf("list %q: %w", cleanedDir, err)
	}
	out := make([]entry, 0, len(entries))
	for _, e := range entries {
		base := path.Base(e.Remote())
		row := entry{
			Name:    base,
			Path:    path.Join(cleanedDir, base),
			Size:    e.Size(),
			ModTime: entryModTime(e.ModTime(ctx)),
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
	cleaned, err := cleanRelPath(filePath)
	if err != nil {
		return "", err
	}
	if cleaned == "" {
		return "", errors.New("file path cannot be empty")
	}

	ctx, cancel := context.WithTimeout(context.Background(), lookupTimeout)
	defer cancel()

	f, err := getRemoteFs(ctx, remote)
	if err != nil {
		return "", err
	}
	obj, err := f.NewObject(ctx, cleaned)
	if err != nil {
		return "", err
	}
	row := entry{
		Name:    path.Base(cleaned),
		Path:    cleaned,
		IsDir:   false,
		Size:    obj.Size(),
		ModTime: entryModTime(obj.ModTime(ctx)),
	}
	b, err := json.Marshal(row)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// ---------------------------------------------------------------------------
// Streaming reads (legacy handle API)
// ---------------------------------------------------------------------------

type openHandle struct {
	rc     io.ReadCloser
	cancel context.CancelFunc
}

var (
	handlesMu sync.Mutex
	handles   = map[int64]openHandle{}
	nextID    atomic.Int64
)

// OpenRange opens `remote:filePath` for reading at [offset, offset+length).
// length<=0 means "to EOF". Returns an opaque handle the caller must Close.
func OpenRange(remote, filePath string, offset, length int64) (int64, error) {
	if err := requireLoaded(); err != nil {
		return 0, err
	}
	cleaned, err := cleanRelPath(filePath)
	if err != nil {
		return 0, err
	}
	if cleaned == "" {
		return 0, errors.New("file path cannot be empty")
	}

	lookupCtx, lookupCancel := context.WithTimeout(context.Background(), lookupTimeout)
	f, err := getRemoteFs(lookupCtx, remote)
	if err != nil {
		lookupCancel()
		return 0, err
	}
	obj, err := f.NewObject(lookupCtx, cleaned)
	lookupCancel()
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

	readCtx, readCancel := context.WithCancel(context.Background())
	rc, err := obj.Open(readCtx, opts...)
	if err != nil {
		readCancel()
		return 0, err
	}

	id := nextID.Add(1)
	handlesMu.Lock()
	handles[id] = openHandle{rc: rc, cancel: readCancel}
	handlesMu.Unlock()
	return id, nil
}

// Read pulls up to max bytes from the handle. Returns an empty slice at EOF
// without an error (Swift-side: treat 0-length result + nil error as EOF).
func Read(handle int64, max int) ([]byte, error) {
	handlesMu.Lock()
	h, ok := handles[handle]
	handlesMu.Unlock()
	if !ok {
		return nil, fmt.Errorf("unknown handle %d", handle)
	}
	if max <= 0 {
		max = 64 * 1024
	}
	buf := make([]byte, max)
	n, err := io.ReadFull(h.rc, buf)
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
	h, ok := handles[handle]
	delete(handles, handle)
	handlesMu.Unlock()
	if !ok {
		return nil
	}
	h.cancel()
	return h.rc.Close()
}

// ---------------------------------------------------------------------------
// Zero-leak file downloads (Go writes directly to disk)
// ---------------------------------------------------------------------------

type downloadJob struct {
	written atomic.Int64
	done    atomic.Bool
	cancel  context.CancelFunc

	mu  sync.Mutex
	err error
}

var (
	downloadsMu sync.Mutex
	downloads   = map[int64]*downloadJob{}
)

// StartDownload streams `remote:filePath` directly to `destPath` inside Go so
// no NSData chunks ever cross the gomobile boundary. Returns an opaque job ID
// polled via DownloadProgress / cancelled via CancelDownload.
func StartDownload(remote, filePath, destPath string) (int64, error) {
	if err := requireLoaded(); err != nil {
		return 0, err
	}
	cleaned, err := cleanRelPath(filePath)
	if err != nil {
		return 0, err
	}
	if cleaned == "" {
		return 0, errors.New("file path cannot be empty")
	}
	if strings.TrimSpace(destPath) == "" {
		return 0, errors.New("destination path cannot be empty")
	}

	jobCtx, cancel := context.WithCancel(context.Background())
	job := &downloadJob{cancel: cancel}
	id := nextID.Add(1)

	downloadsMu.Lock()
	downloads[id] = job
	downloadsMu.Unlock()

	go runDownloadJob(jobCtx, job, remote, cleaned, destPath)
	return id, nil
}

func runDownloadJob(ctx context.Context, job *downloadJob, remote, filePath, destPath string) {
	var runErr error
	defer func() {
		job.cancel()
		if runErr != nil {
			_ = os.Remove(destPath)
			job.mu.Lock()
			job.err = runErr
			job.mu.Unlock()
		}
		job.done.Store(true)
	}()

	lookupCtx, lookupCancel := context.WithTimeout(ctx, lookupTimeout)
	f, err := getRemoteFs(lookupCtx, remote)
	if err != nil {
		lookupCancel()
		runErr = err
		return
	}
	obj, err := f.NewObject(lookupCtx, filePath)
	lookupCancel()
	if err != nil {
		runErr = err
		return
	}

	rc, err := obj.Open(ctx)
	if err != nil {
		runErr = err
		return
	}
	defer rc.Close()

	out, err := os.OpenFile(destPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		runErr = err
		return
	}

	buf := make([]byte, 256*1024)
	for {
		if err := ctx.Err(); err != nil {
			_ = out.Close()
			runErr = err
			return
		}
		n, readErr := rc.Read(buf)
		if n > 0 {
			if _, writeErr := out.Write(buf[:n]); writeErr != nil {
				_ = out.Close()
				runErr = writeErr
				return
			}
			job.written.Add(int64(n))
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			_ = out.Close()
			runErr = readErr
			return
		}
	}

	if closeErr := out.Close(); closeErr != nil {
		runErr = closeErr
		return
	}
}

// DownloadProgress returns bytes written so far (>= 0) while the download is
// active, -1 when finished cleanly, or an error on failure/cancellation. Once
// finished or failed, the job entry is removed.
func DownloadProgress(id int64) (int64, error) {
	downloadsMu.Lock()
	job, ok := downloads[id]
	if !ok {
		downloadsMu.Unlock()
		return 0, fmt.Errorf("unknown download %d", id)
	}
	if !job.done.Load() {
		downloadsMu.Unlock()
		return job.written.Load(), nil
	}
	delete(downloads, id)
	downloadsMu.Unlock()

	job.mu.Lock()
	err := job.err
	job.mu.Unlock()
	if err != nil {
		return 0, err
	}
	return -1, nil
}

// CancelDownload requests cancellation of an active download job.
func CancelDownload(id int64) {
	downloadsMu.Lock()
	job, ok := downloads[id]
	downloadsMu.Unlock()
	if ok {
		job.cancel()
	}
}

// ---------------------------------------------------------------------------
// Zero-leak concurrent loopback HTTP server
// ---------------------------------------------------------------------------

var (
	httpMu     sync.Mutex
	httpServer *http.Server
	httpLn     net.Listener
)

// StartHTTPServer starts a loopback-only HTTP server on 127.0.0.1:0 protected
// by the caller-supplied random token (>= 32 chars). Returns the bound TCP port.
func StartHTTPServer(token string) (int64, error) {
	if len(token) < 32 {
		return 0, errors.New("http server token too short")
	}

	httpMu.Lock()
	defer httpMu.Unlock()

	stopHTTPServerLocked()

	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return 0, fmt.Errorf("listen loopback: %w", err)
	}

	mux := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		serveRemoteFile(w, r, token)
	})

	srv := &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    16 * 1024,
	}

	httpServer = srv
	httpLn = ln
	go func() {
		_ = srv.Serve(ln)
	}()

	tcpAddr, ok := ln.Addr().(*net.TCPAddr)
	if !ok {
		stopHTTPServerLocked()
		return 0, errors.New("unexpected listener address")
	}
	return int64(tcpAddr.Port), nil
}

// StopHTTPServer shuts down the loopback HTTP server if running.
func StopHTTPServer() error {
	httpMu.Lock()
	defer httpMu.Unlock()
	stopHTTPServerLocked()
	return nil
}

func stopHTTPServerLocked() {
	if httpServer != nil {
		_ = httpServer.Close()
		httpServer = nil
	}
	if httpLn != nil {
		_ = httpLn.Close()
		httpLn = nil
	}
}

func serveRemoteFile(w http.ResponseWriter, r *http.Request, expectedToken string) {
	w.Header().Set("Connection", "close")
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	if err := requireLoaded(); err != nil {
		http.Error(w, "config not loaded", http.StatusServiceUnavailable)
		return
	}

	escapedPath := r.URL.EscapedPath()
	rawPieces := strings.Split(escapedPath, "/")
	pieces := make([]string, 0, len(rawPieces))
	for _, p := range rawPieces {
		if p != "" {
			pieces = append(pieces, p)
		}
	}
	if len(pieces) < 5 || pieces[0] != "v1" || pieces[1] != "file" {
		http.NotFound(w, r)
		return
	}

	if len(pieces[2]) != len(expectedToken) ||
		subtle.ConstantTimeCompare([]byte(pieces[2]), []byte(expectedToken)) != 1 {
		http.NotFound(w, r)
		return
	}

	remote, err := url.PathUnescape(pieces[3])
	if err != nil {
		http.Error(w, "bad remote encoding", http.StatusBadRequest)
		return
	}

	decodedSegments := make([]string, 0, len(pieces)-4)
	for _, seg := range pieces[4:] {
		dec, err := url.PathUnescape(seg)
		if err != nil {
			http.Error(w, "bad path encoding", http.StatusBadRequest)
			return
		}
		decodedSegments = append(decodedSegments, dec)
	}

	cleaned, err := cleanRelPath(strings.Join(decodedSegments, "/"))
	if err != nil || cleaned == "" {
		http.Error(w, "invalid file path", http.StatusBadRequest)
		return
	}

	lookupCtx, lookupCancel := context.WithTimeout(r.Context(), lookupTimeout)
	f, err := getRemoteFs(lookupCtx, remote)
	if err != nil {
		lookupCancel()
		http.Error(w, "failed to open remote", http.StatusBadGateway)
		return
	}
	obj, err := f.NewObject(lookupCtx, cleaned)
	lookupCancel()
	if err != nil {
		if errors.Is(err, fs.ErrorObjectNotFound) || errors.Is(err, fs.ErrorDirNotFound) {
			http.NotFound(w, r)
			return
		}
		http.Error(w, "failed to stat object", http.StatusBadGateway)
		return
	}

	size := obj.Size()
	rangeHeader := r.Header.Get("Range")
	hasRange := false
	var start, end int64

	if rangeHeader != "" {
		s, e, ok := parseByteRange(rangeHeader, size)
		if !ok {
			if size >= 0 {
				w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
			}
			http.Error(w, "range not satisfiable", http.StatusRequestedRangeNotSatisfiable)
			return
		}
		start, end, hasRange = s, e, true
	}

	contentType := mime.TypeByExtension(path.Ext(cleaned))
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Accept-Ranges", "bytes")

	if r.Method == http.MethodHead {
		if hasRange && size >= 0 {
			length := end - start + 1
			w.Header().Set("Content-Length", strconv.FormatInt(length, 10))
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
			w.WriteHeader(http.StatusPartialContent)
		} else {
			if size >= 0 {
				w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
			}
			w.WriteHeader(http.StatusOK)
		}
		return
	}

	var opts []fs.OpenOption
	if hasRange {
		opts = append(opts, &fs.RangeOption{Start: start, End: end})
	}
	rc, err := obj.Open(r.Context(), opts...)
	if err != nil {
		http.Error(w, "failed to open stream", http.StatusBadGateway)
		return
	}
	defer rc.Close()

	if hasRange {
		if size >= 0 {
			length := end - start + 1
			w.Header().Set("Content-Length", strconv.FormatInt(length, 10))
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		}
		w.WriteHeader(http.StatusPartialContent)
	} else {
		if size >= 0 {
			w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
		}
		w.WriteHeader(http.StatusOK)
	}

	buf := make([]byte, 256*1024)
	_, _ = io.CopyBuffer(w, rc, buf)
}

func parseByteRange(header string, size int64) (int64, int64, bool) {
	if !strings.HasPrefix(strings.ToLower(header), "bytes=") {
		return 0, 0, false
	}
	spec := strings.TrimSpace(header[len("bytes="):])
	// Reject multi-range specs for simplicity & strictness.
	if spec == "" || strings.Contains(spec, ",") {
		return 0, 0, false
	}
	dash := strings.IndexByte(spec, '-')
	if dash < 0 {
		return 0, 0, false
	}
	startStr := strings.TrimSpace(spec[:dash])
	endStr := strings.TrimSpace(spec[dash+1:])

	if size == 0 {
		return 0, 0, false
	}

	if startStr == "" {
		// Suffix range: bytes=-N
		suffix, err := strconv.ParseInt(endStr, 10, 64)
		if err != nil || suffix <= 0 || size < 0 {
			return 0, 0, false
		}
		if suffix >= size {
			return 0, size - 1, true
		}
		return size - suffix, size - 1, true
	}

	start, err := strconv.ParseInt(startStr, 10, 64)
	if err != nil || start < 0 {
		return 0, 0, false
	}
	if size >= 0 && start >= size {
		return 0, 0, false
	}

	if endStr == "" {
		if size < 0 {
			return start, -1, true
		}
		return start, size - 1, true
	}

	end, err := strconv.ParseInt(endStr, 10, 64)
	if err != nil || end < start {
		return 0, 0, false
	}
	if size >= 0 && end >= size {
		end = size - 1
	}
	return start, end, true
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

func getRemoteFs(ctx context.Context, remote string) (fs.Fs, error) {
	if remote == "" || strings.ContainsAny(remote, ":/\x00") {
		return nil, fmt.Errorf("invalid remote name: %q", remote)
	}
	return cache.Get(ctx, remote+":")
}

func cleanRelPath(p string) (string, error) {
	if strings.ContainsRune(p, '\x00') {
		return "", errors.New("invalid path: null byte")
	}
	trimmed := strings.TrimLeft(p, "/")
	if trimmed == "" || trimmed == "." {
		return "", nil
	}
	for _, seg := range strings.Split(trimmed, "/") {
		if seg == ".." {
			return "", errors.New("invalid path: traversal not allowed")
		}
	}
	cleaned := strings.TrimPrefix(path.Clean("/"+trimmed), "/")
	if cleaned == "." {
		return "", nil
	}
	return cleaned, nil
}

func entryModTime(t time.Time) int64 {
	if t.IsZero() {
		return -1
	}
	return t.Unix()
}
