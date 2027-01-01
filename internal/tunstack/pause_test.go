package tunstack

import (
	"net/netip"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/SYTKILLER/Dragnet/internal/rules"
	"github.com/SYTKILLER/Dragnet/internal/verdict"
)

func TestHandlerPauseAtomicBypassAndAutoResume(t *testing.T) {
	rulePath := filepath.Join(t.TempDir(), "test.txt")
	if err := os.WriteFile(rulePath, []byte("||doubleclick.net^\n"), 0o600); err != nil {
		t.Fatalf("write temp rule: %v", err)
	}
	var holder rules.Holder
	if err := holder.Load([]rules.Source{
		{Name: "test", Path: rulePath},
	}); err != nil {
		t.Fatalf("load rules: %v", err)
	}

	h := New(Config{Holder: &holder})
	dst := netip.MustParseAddrPort("1.2.3.4:443")

	// 初始状态：未暂停，广告域命中阻断
	if h.IsPaused() {
		t.Fatal("expected not paused initially")
	}
	if res := h.match("doubleclick.net", dst, ""); res.Action != verdict.ActionBlock {
		t.Fatalf("expected BLOCK when active, got %v", res.Action)
	}

	// 暂停 10 秒：无锁透传返回 NoMatch，Snapshot 透出有效截止时间
	until := h.PauseFor(10 * time.Second)
	if until <= time.Now().Unix() {
		t.Fatalf("expected future until timestamp, got %d", until)
	}
	if !h.IsPaused() {
		t.Fatal("expected IsPaused() == true during pause window")
	}
	if snap := h.Snapshot(); snap.PausedUntil != until {
		t.Fatalf("expected Snapshot.PausedUntil=%d, got %d", until, snap.PausedUntil)
	}
	if res := h.match("doubleclick.net", dst, ""); res.Action != verdict.ActionNoMatch {
		t.Fatalf("expected NOMATCH while paused, got %v", res.Action)
	}

	// 模拟已到期时间戳：读取时自动清零并恢复拦截
	h.pausedUntil.Store(time.Now().Add(-1 * time.Second).Unix())
	if h.IsPaused() {
		t.Fatal("expected expired pause to auto-resume")
	}
	if h.PauseUntil() != 0 || h.Snapshot().PausedUntil != 0 {
		t.Fatal("expected expired pausedUntil cleared to 0")
	}
	if res := h.match("doubleclick.net", dst, ""); res.Action != verdict.ActionBlock {
		t.Fatalf("expected BLOCK after auto-resume, got %v", res.Action)
	}

	// 主动恢复（d <= 0）
	h.PauseFor(30 * time.Second)
	if got := h.PauseFor(0); got != 0 {
		t.Fatalf("expected 0 on resume, got %d", got)
	}
	if h.IsPaused() {
		t.Fatal("expected not paused after explicit resume")
	}
}
