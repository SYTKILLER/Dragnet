package tunstack

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/sagernet/sing/common/control"
	"golang.org/x/net/dns/dnsmessage"
)

// DNSProto 标识出站 DNS 上游协议。
type DNSProto uint8

const (
	DNSProtoUDP DNSProto = iota
	DNSProtoDoH
	DNSProtoDoT
)

func (p DNSProto) String() string {
	switch p {
	case DNSProtoDoH:
		return "doh"
	case DNSProtoDoT:
		return "dot"
	default:
		return "udp"
	}
}

// DNSUpstreamSpec 是解析后的出站 DNS 上游配置。
type DNSUpstreamSpec struct {
	Raw      string
	Proto    DNSProto
	Host     string         // 域名或 IP 字符串（TLS SNI 依据）
	Port     uint16         // UDP=53 / DoT=853 / DoH=443
	AddrPort netip.AddrPort // Host 为 IP 字面量时有效
	DoHURL   string         // Proto==DNSProtoDoH 时为完整 https:// URL
}

// ParseDNSUpstream 解析出站 DNS 上游：
//   - 明文 UDP：`223.5.5.5:53` 或 `udp://223.5.5.5:53`
//   - DoH（RFC 8484）：`https://223.5.5.5/dns-query` / `https://dns.alidns.com/dns-query`
//   - DoT（RFC 7858）：`tls://223.5.5.5:853` / `tls://dns.alidns.com`（缺省端口 853）
func ParseDNSUpstream(raw string) (DNSUpstreamSpec, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return DNSUpstreamSpec{}, fmt.Errorf("DNS 上游不能为空")
	}
	lower := strings.ToLower(s)

	if strings.HasPrefix(lower, "https://") {
		u, err := url.Parse(s)
		if err != nil {
			return DNSUpstreamSpec{}, fmt.Errorf("DoH URL 非法: %w", err)
		}
		host := u.Hostname()
		if host == "" {
			return DNSUpstreamSpec{}, fmt.Errorf("DoH URL 缺少主机名")
		}
		port := uint16(443)
		if pStr := u.Port(); pStr != "" {
			p, err := parsePort(pStr)
			if err != nil {
				return DNSUpstreamSpec{}, err
			}
			port = p
		}
		if u.Path == "" {
			u.Path = "/dns-query"
		}
		spec := DNSUpstreamSpec{
			Raw:    s,
			Proto:  DNSProtoDoH,
			Host:   host,
			Port:   port,
			DoHURL: u.String(),
		}
		if addr, err := netip.ParseAddr(host); err == nil {
			spec.AddrPort = netip.AddrPortFrom(addr, port)
		}
		return spec, nil
	}

	if strings.HasPrefix(lower, "tls://") {
		rest := s[len("tls://"):]
		if idx := strings.IndexByte(rest, '/'); idx >= 0 {
			rest = rest[:idx]
		}
		if rest == "" {
			return DNSUpstreamSpec{}, fmt.Errorf("DoT 地址缺少主机名")
		}
		host, port, err := splitHostOptionalPort(rest, 853)
		if err != nil {
			return DNSUpstreamSpec{}, err
		}
		spec := DNSUpstreamSpec{
			Raw:   s,
			Proto: DNSProtoDoT,
			Host:  host,
			Port:  port,
		}
		if addr, err := netip.ParseAddr(host); err == nil {
			spec.AddrPort = netip.AddrPortFrom(addr, port)
		}
		return spec, nil
	}

	if strings.HasPrefix(lower, "udp://") {
		s = s[len("udp://"):]
	} else if strings.Contains(s, "://") {
		return DNSUpstreamSpec{}, fmt.Errorf("不支持的 DNS 协议: %s", raw)
	}

	ap, err := netip.ParseAddrPort(s)
	if err != nil {
		return DNSUpstreamSpec{}, fmt.Errorf("UDP 上游需为 ip:port: %w", err)
	}
	if ap.Port() == 0 {
		return DNSUpstreamSpec{}, fmt.Errorf("端口不可为 0")
	}
	return DNSUpstreamSpec{
		Raw:      s,
		Proto:    DNSProtoUDP,
		Host:     ap.Addr().String(),
		Port:     ap.Port(),
		AddrPort: ap,
	}, nil
}

func splitHostOptionalPort(hostport string, defaultPort uint16) (string, uint16, error) {
	if strings.HasPrefix(hostport, "[") {
		if strings.Contains(hostport, "]:") {
			h, pStr, err := net.SplitHostPort(hostport)
			if err != nil {
				return "", 0, err
			}
			p, err := parsePort(pStr)
			if err != nil {
				return "", 0, err
			}
			return h, p, nil
		}
		h := strings.Trim(hostport, "[]")
		if h == "" {
			return "", 0, fmt.Errorf("主机名为空")
		}
		return h, defaultPort, nil
	}
	if strings.Count(hostport, ":") == 1 {
		h, pStr, err := net.SplitHostPort(hostport)
		if err != nil {
			return "", 0, err
		}
		if h == "" {
			return "", 0, fmt.Errorf("主机名为空")
		}
		p, err := parsePort(pStr)
		if err != nil {
			return "", 0, err
		}
		return h, p, nil
	}
	if strings.Contains(hostport, ":") {
		// 裸 IPv6 地址（无方括号无端口）
		if _, err := netip.ParseAddr(hostport); err != nil {
			return "", 0, fmt.Errorf("非法主机地址: %s", hostport)
		}
		return hostport, defaultPort, nil
	}
	return hostport, defaultPort, nil
}

func parsePort(s string) (uint16, error) {
	var n int
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, fmt.Errorf("非法端口: %s", s)
		}
		n = n*10 + int(c-'0')
		if n > 65535 {
			return 0, fmt.Errorf("端口越界: %s", s)
		}
	}
	if n <= 0 {
		return 0, fmt.Errorf("端口范围须在 1-65535")
	}
	return uint16(n), nil
}

// ── 统一出站客户端（支持防回环 protectBind + 引导解析缓存）──────────────────

var defaultBootstrapAddrs = []netip.AddrPort{
	netip.MustParseAddrPort("223.5.5.5:53"),
	netip.MustParseAddrPort("119.29.29.29:53"),
	netip.MustParseAddrPort("1.1.1.1:53"),
}

type bootstrapEntry struct {
	ip      netip.Addr
	expires time.Time
}

type dnsClient struct {
	spec       DNSUpstreamSpec
	timeout    time.Duration
	bind       control.Func
	tlsConfig  *tls.Config // 测试可注入自定义 RootCAs；生产默认 nil（系统根证书）
	httpClient *http.Client

	bootMu    sync.RWMutex
	bootCache map[string]bootstrapEntry
}

func newDNSClient(spec DNSUpstreamSpec, timeout time.Duration, bind control.Func, tlsCfg *tls.Config) *dnsClient {
	if timeout <= 0 {
		timeout = 3 * time.Second
	}
	c := &dnsClient{
		spec:      spec,
		timeout:   timeout,
		bind:      bind,
		tlsConfig: tlsCfg,
		bootCache: make(map[string]bootstrapEntry),
	}
	if spec.Proto == DNSProtoDoH {
		var baseTLS *tls.Config
		if tlsCfg != nil {
			baseTLS = tlsCfg.Clone()
		} else {
			baseTLS = &tls.Config{MinVersion: tls.VersionTLS12}
		}
		if baseTLS.ServerName == "" {
			baseTLS.ServerName = spec.Host
		}
		tr := &http.Transport{
			DialContext:         c.dialProtected,
			TLSClientConfig:     baseTLS,
			ForceAttemptHTTP2:   true,
			MaxIdleConns:        8,
			MaxIdleConnsPerHost: 4,
			IdleConnTimeout:     60 * time.Second,
			TLSHandshakeTimeout: timeout,
		}
		c.httpClient = &http.Client{
			Transport: tr,
			Timeout:   timeout + time.Second,
		}
	}
	return c
}

// Exchange 发送原始 DNS 线格式请求并返回应答报文。
func (c *dnsClient) Exchange(ctx context.Context, queryID uint16, payload []byte) ([]byte, error) {
	switch c.spec.Proto {
	case DNSProtoDoH:
		return c.exchangeDoH(ctx, payload)
	case DNSProtoDoT:
		return c.exchangeDoT(ctx, payload)
	default:
		return c.exchangeUDP(ctx, c.spec.AddrPort, queryID, payload)
	}
}

func (c *dnsClient) exchangeUDP(ctx context.Context, target netip.AddrPort, queryID uint16, payload []byte) ([]byte, error) {
	lc := net.ListenConfig{Control: c.bind}
	network := "udp4"
	localAddr := "0.0.0.0:0"
	if target.Addr().Is6() {
		network = "udp6"
		localAddr = "[::]:0"
	}
	pc, err := lc.ListenPacket(ctx, network, localAddr)
	if err != nil {
		return nil, err
	}
	defer pc.Close()
	_ = pc.SetDeadline(time.Now().Add(c.timeout))

	remote := net.UDPAddrFromAddrPort(target)
	if _, err := pc.WriteTo(payload, remote); err != nil {
		return nil, err
	}
	rbuf := make([]byte, 4096)
	for range 3 { // 最多容忍 2 个错包/晚到的应答
		n, _, err := pc.ReadFrom(rbuf)
		if err != nil {
			return nil, err
		}
		if n >= 12 && binaryID(rbuf[:n]) == queryID {
			out := make([]byte, n)
			copy(out, rbuf[:n])
			return out, nil
		}
	}
	return nil, fmt.Errorf("上游应答不匹配")
}

func (c *dnsClient) exchangeDoH(ctx context.Context, payload []byte) ([]byte, error) {
	reqCtx, cancel := context.WithTimeout(ctx, c.timeout+time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, c.spec.DoHURL, bytes.NewReader(payload))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/dns-message")
	req.Header.Set("Accept", "application/dns-message")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 512))
		return nil, fmt.Errorf("DoH HTTP %d", resp.StatusCode)
	}
	// DNS 报文上限 64KB
	body, err := io.ReadAll(io.LimitReader(resp.Body, 65536))
	if err != nil {
		return nil, err
	}
	if len(body) < 12 {
		return nil, fmt.Errorf("DoH 应答过短(%dB)", len(body))
	}
	return body, nil
}

func (c *dnsClient) exchangeDoT(ctx context.Context, payload []byte) ([]byte, error) {
	if len(payload) > 65535 {
		return nil, fmt.Errorf("DNS 报文超长")
	}
	reqCtx, cancel := context.WithTimeout(ctx, c.timeout+time.Second)
	defer cancel()

	addr := net.JoinHostPort(c.spec.Host, fmt.Sprint(c.spec.Port))
	rawConn, err := c.dialProtected(reqCtx, "tcp", addr)
	if err != nil {
		return nil, err
	}
	var cfg *tls.Config
	if c.tlsConfig != nil {
		cfg = c.tlsConfig.Clone()
	} else {
		cfg = &tls.Config{MinVersion: tls.VersionTLS12}
	}
	if cfg.ServerName == "" {
		cfg.ServerName = c.spec.Host
	}
	tlsConn := tls.Client(rawConn, cfg)
	defer tlsConn.Close()
	_ = tlsConn.SetDeadline(time.Now().Add(c.timeout))
	if err := tlsConn.HandshakeContext(reqCtx); err != nil {
		return nil, err
	}

	frame := make([]byte, 2+len(payload))
	binary.BigEndian.PutUint16(frame[:2], uint16(len(payload)))
	copy(frame[2:], payload)
	if _, err := tlsConn.Write(frame); err != nil {
		return nil, err
	}

	var lenBuf [2]byte
	if _, err := io.ReadFull(tlsConn, lenBuf[:]); err != nil {
		return nil, err
	}
	respLen := int(binary.BigEndian.Uint16(lenBuf[:]))
	if respLen < 12 {
		return nil, fmt.Errorf("DoT 应答过短(%dB)", respLen)
	}
	resp := make([]byte, respLen)
	if _, err := io.ReadFull(tlsConn, resp); err != nil {
		return nil, err
	}
	return resp, nil
}

// dialProtected 防回环出站拨号：若目标为域名，则通过受 protect 保护的引导 DNS
// 解析出 IP 后再直连，避免 DoH/DoT 域名走回 TUN 形成死锁。
func (c *dnsClient) dialProtected(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	dialAddr := address
	if _, err := netip.ParseAddr(host); err != nil {
		ip, rerr := c.resolveBootstrap(ctx, host)
		if rerr != nil {
			return nil, fmt.Errorf("引导解析 %s 失败: %w", host, rerr)
		}
		dialAddr = net.JoinHostPort(ip.String(), port)
	}
	d := net.Dialer{Timeout: c.timeout, Control: c.bind}
	return d.DialContext(ctx, network, dialAddr)
}

func (c *dnsClient) resolveBootstrap(ctx context.Context, host string) (netip.Addr, error) {
	now := time.Now()
	c.bootMu.RLock()
	if ent, ok := c.bootCache[host]; ok && now.Before(ent.expires) {
		c.bootMu.RUnlock()
		return ent.ip, nil
	}
	c.bootMu.RUnlock()

	qname := host
	if !strings.HasSuffix(qname, ".") {
		qname += "."
	}
	name, err := dnsmessage.NewName(qname)
	if err != nil {
		return netip.Addr{}, err
	}
	qid := uint16(now.UnixNano() & 0xffff)
	msg := dnsmessage.Message{
		Header: dnsmessage.Header{ID: qid, RecursionDesired: true},
		Questions: []dnsmessage.Question{{
			Name:  name,
			Type:  dnsmessage.TypeA,
			Class: dnsmessage.ClassINET,
		}},
	}
	wire, err := msg.Pack()
	if err != nil {
		return netip.Addr{}, err
	}

	var lastErr error
	for _, boot := range defaultBootstrapAddrs {
		resp, err := c.exchangeUDP(ctx, boot, qid, wire)
		if err != nil {
			lastErr = err
			continue
		}
		var parsed dnsmessage.Message
		if err := parsed.Unpack(resp); err != nil {
			lastErr = err
			continue
		}
		for _, ans := range parsed.Answers {
			if a, ok := ans.Body.(*dnsmessage.AResource); ok {
				ip := netip.AddrFrom4(a.A)
				c.bootMu.Lock()
				c.bootCache[host] = bootstrapEntry{ip: ip, expires: time.Now().Add(10 * time.Minute)}
				c.bootMu.Unlock()
				return ip, nil
			}
		}
	}
	if lastErr != nil {
		return netip.Addr{}, lastErr
	}
	return netip.Addr{}, fmt.Errorf("未返回 A 记录")
}

// ProbeDNSUpstream 对指定 DNS 上游（UDP/DoH/DoT）发起一次轻量化 A 记录探测，
// 返回耗时（毫秒）。若配置非法或超时/失败返回错误。
func ProbeDNSUpstream(raw string, timeout time.Duration, bind control.Func) (int64, error) {
	spec, err := ParseDNSUpstream(raw)
	if err != nil {
		return 0, err
	}
	if timeout <= 0 {
		timeout = 4 * time.Second
	}
	return probeDNSWithTLS(spec, timeout, bind, nil)
}

func probeDNSWithTLS(spec DNSUpstreamSpec, timeout time.Duration, bind control.Func, tlsCfg *tls.Config) (int64, error) {
	cli := newDNSClient(spec, timeout, bind, tlsCfg)
	name, err := dnsmessage.NewName("example.com.")
	if err != nil {
		return 0, err
	}
	qid := uint16(time.Now().UnixNano() & 0xffff)
	wire, err := (&dnsmessage.Message{
		Header: dnsmessage.Header{ID: qid, RecursionDesired: true},
		Questions: []dnsmessage.Question{{
			Name:  name,
			Type:  dnsmessage.TypeA,
			Class: dnsmessage.ClassINET,
		}},
	}).Pack()
	if err != nil {
		return 0, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	start := time.Now()
	resp, err := cli.Exchange(ctx, qid, wire)
	if err != nil {
		return 0, err
	}
	var parsed dnsmessage.Message
	if err := parsed.Unpack(resp); err != nil {
		return 0, err
	}
	ms := time.Since(start).Milliseconds()
	if ms < 1 {
		ms = 1
	}
	return ms, nil
}
