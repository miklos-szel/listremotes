package bridge

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func setupTestConfig(t *testing.T, initial string) string {
	t.Helper()
	confPath := filepath.Join(t.TempDir(), "rclone.conf")
	if err := os.WriteFile(confPath, []byte(initial), 0o600); err != nil {
		t.Fatalf("write config: %v", err)
	}
	if err := LoadConfig(confPath); err != nil {
		t.Fatalf("LoadConfig: %v", err)
	}
	return confPath
}

func TestListRemotesEmptyReturnsJSONArray(t *testing.T) {
	setupTestConfig(t, "")
	got, err := ListRemotes()
	if err != nil {
		t.Fatalf("ListRemotes: %v", err)
	}
	if got != "[]" {
		t.Fatalf("expected [], got %q", got)
	}
}

func TestSetRemoteDeletesRemovedKeys(t *testing.T) {
	setupTestConfig(t, "")

	first := `{"type":"s3","provider":"AWS","region":"us-east-1","endpoint":"https://old.example"}`
	if err := SetRemote("myremote", first); err != nil {
		t.Fatalf("SetRemote first: %v", err)
	}

	second := `{"type":"sftp","host":"example.com","user":"alice"}`
	if err := SetRemote("myremote", second); err != nil {
		t.Fatalf("SetRemote second: %v", err)
	}

	paramsJSON, err := GetRemoteParams("myremote")
	if err != nil {
		t.Fatalf("GetRemoteParams: %v", err)
	}
	var params map[string]string
	if err := json.Unmarshal([]byte(paramsJSON), &params); err != nil {
		t.Fatalf("unmarshal params: %v", err)
	}
	if _, hasOld := params["provider"]; hasOld {
		t.Fatalf("expected old key 'provider' to be removed, got %v", params)
	}
	if _, hasOld := params["endpoint"]; hasOld {
		t.Fatalf("expected old key 'endpoint' to be removed, got %v", params)
	}
	if params["type"] != "sftp" || params["host"] != "example.com" || params["user"] != "alice" {
		t.Fatalf("unexpected params: %v", params)
	}
}

func TestListStatOpenRangeAndTraversal(t *testing.T) {
	root := t.TempDir()
	rootFile := filepath.Join(root, "hello world.txt")
	nestedDir := filepath.Join(root, "sub")
	nestedFile := filepath.Join(nestedDir, "café.txt")
	if err := os.MkdirAll(nestedDir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(rootFile, []byte("0123456789ABCDEF"), 0o644); err != nil {
		t.Fatalf("write rootFile: %v", err)
	}
	if err := os.WriteFile(nestedFile, []byte("nested-unicode-content"), 0o644); err != nil {
		t.Fatalf("write nestedFile: %v", err)
	}

	setupTestConfig(t, fmt.Sprintf("[localalias]\ntype = alias\nremote = %s\n", root))

	// List root
	listJSON, err := List("localalias", "")
	if err != nil {
		t.Fatalf("List root: %v", err)
	}
	var rows []entry
	if err := json.Unmarshal([]byte(listJSON), &rows); err != nil {
		t.Fatalf("unmarshal list: %v", err)
	}
	if len(rows) != 2 {
		t.Fatalf("expected 2 entries, got %d (%v)", len(rows), rows)
	}

	// Stat root-level file (regression test for old path.Dir("file") == "." bug)
	statJSON, err := Stat("localalias", "hello world.txt")
	if err != nil {
		t.Fatalf("Stat root file: %v", err)
	}
	var st entry
	if err := json.Unmarshal([]byte(statJSON), &st); err != nil {
		t.Fatalf("unmarshal stat: %v", err)
	}
	if st.Size != 16 || st.Name != "hello world.txt" {
		t.Fatalf("unexpected stat: %+v", st)
	}

	// OpenRange on root-level file
	h, err := OpenRange("localalias", "hello world.txt", 4, 6)
	if err != nil {
		t.Fatalf("OpenRange: %v", err)
	}
	chunk, err := Read(h, 64)
	if err != nil {
		t.Fatalf("Read: %v", err)
	}
	if string(chunk) != "456789" {
		t.Fatalf("expected '456789', got %q", string(chunk))
	}
	if err := Close(h); err != nil {
		t.Fatalf("Close: %v", err)
	}

	// Traversal rejected
	if _, err := List("localalias", "../etc"); err == nil {
		t.Fatalf("expected traversal error for List")
	}
	if _, err := Stat("localalias", "sub/../../etc/passwd"); err == nil {
		t.Fatalf("expected traversal error for Stat")
	}
}

func TestStartDownloadAndCancel(t *testing.T) {
	root := t.TempDir()
	payload := strings.Repeat("abcdefghij", 1024)
	if err := os.WriteFile(filepath.Join(root, "data.bin"), []byte(payload), 0o644); err != nil {
		t.Fatalf("write payload: %v", err)
	}
	setupTestConfig(t, fmt.Sprintf("[localalias]\ntype = alias\nremote = %s\n", root))

	dest := filepath.Join(t.TempDir(), "out.bin")
	id, err := StartDownload("localalias", "data.bin", dest)
	if err != nil {
		t.Fatalf("StartDownload: %v", err)
	}

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		p, err := DownloadProgress(id)
		if err != nil {
			t.Fatalf("DownloadProgress: %v", err)
		}
		if p == -1 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}

	got, err := os.ReadFile(dest)
	if err != nil {
		t.Fatalf("read dest: %v", err)
	}
	if string(got) != payload {
		t.Fatalf("downloaded payload mismatch: len %d vs %d", len(got), len(payload))
	}

	// Verify cancelling a job cleans up gracefully.
	dest2 := filepath.Join(t.TempDir(), "cancelled.bin")
	id2, err := StartDownload("localalias", "data.bin", dest2)
	if err != nil {
		t.Fatalf("StartDownload 2: %v", err)
	}
	CancelDownload(id2)
	for time.Now().Before(time.Now().Add(2 * time.Second)) {
		p, err := DownloadProgress(id2)
		if err != nil || p == -1 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestHTTPServerTokenEncodingAndRange(t *testing.T) {
	root := t.TempDir()
	content := "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	dir := filepath.Join(root, "My Videos")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "café clip.txt"), []byte(content), 0o644); err != nil {
		t.Fatalf("write file: %v", err)
	}
	setupTestConfig(t, fmt.Sprintf("[localalias]\ntype = alias\nremote = %s\n", root))

	token := strings.Repeat("ab", 32)
	port, err := StartHTTPServer(token)
	if err != nil {
		t.Fatalf("StartHTTPServer: %v", err)
	}
	defer func() { _ = StopHTTPServer() }()

	base := fmt.Sprintf("http://127.0.0.1:%d/v1/file", port)
	client := &http.Client{Timeout: 5 * time.Second}

	// 1. Wrong token -> 404
	resp, err := client.Get(base + "/" + strings.Repeat("cd", 32) + "/localalias/My%20Videos/caf%C3%A9%20clip.txt")
	if err != nil {
		t.Fatalf("GET bad token: %v", err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 for bad token, got %d", resp.StatusCode)
	}

	// 2. Spaces & Unicode -> 200
	goodURL := base + "/" + token + "/localalias/My%20Videos/caf%C3%A9%20clip.txt"
	resp, err = client.Get(goodURL)
	if err != nil {
		t.Fatalf("GET good: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK || string(body) != content {
		t.Fatalf("expected 200 with full body, got %d %q", resp.StatusCode, string(body))
	}

	// 3. HEAD request -> 200 with Content-Length and empty body
	resp, err = client.Head(goodURL)
	if err != nil {
		t.Fatalf("HEAD: %v", err)
	}
	headBody, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(headBody) != 0 || resp.ContentLength != int64(len(content)) {
		t.Fatalf("unexpected HEAD response: status=%d len=%d cl=%d", resp.StatusCode, len(headBody), resp.ContentLength)
	}

	// 4. Valid Range -> 206 Partial Content
	req, _ := http.NewRequest(http.MethodGet, goodURL, nil)
	req.Header.Set("Range", "bytes=10-15")
	resp, err = client.Do(req)
	if err != nil {
		t.Fatalf("GET range: %v", err)
	}
	part, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusPartialContent || string(part) != "ABCDEF" {
		t.Fatalf("expected 206 'ABCDEF', got %d %q", resp.StatusCode, string(part))
	}

	// 5. Out-of-bounds Range -> 416 Range Not Satisfiable
	reqOOB, _ := http.NewRequest(http.MethodGet, goodURL, nil)
	reqOOB.Header.Set("Range", "bytes=9999-10005")
	resp, err = client.Do(reqOOB)
	if err != nil {
		t.Fatalf("GET oob range: %v", err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		t.Fatalf("expected 416, got %d", resp.StatusCode)
	}
}
