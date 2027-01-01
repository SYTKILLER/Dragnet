package tunstack

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

func TestParseDNSUpstream(t *testing.T) {
	cases := []struct {
		raw       string
		wantProto DNSProto
		wantPort  uint16
		wantErr   bool
	}{
		{"223.5.5.5:53", DNSProtoUDP, 53, false},
		{"udp://119.29.29.29:53", DNSProtoUDP, 53, false},
		{"https://223.5.5.5/dns-query", DNSProtoDoH, 443, false},
		{"https://dns.alidns.com/dns-query", DNSProtoDoH, 443, false},
		{"https://1.1.1.1:8443/dns-query", DNSProtoDoH, 8443, false},
		{"tls://223.5.5.5:853", DNSProtoDoT, 853, false},
		{"tls://dns.alidns.com", DNSProtoDoT, 853, false},
		{"tls://1.1.1.1:1853", DNSProtoDoT, 1853, false},
		{"", DNSProtoUDP, 0, true},
		{"http://223.5.5.5/dns-query", DNSProtoUDP, 0, true},
		{"223.5.5.5", DNSProtoUDP, 0, true},
		{"223.5.5.5:0", DNSProtoUDP, 0, true},
		{"tls://", DNSProtoDoT, 0, true},
		{"https:///dns-query", DNSProtoDoH, 0, true},
	}
	for _, tc := range cases {
		spec, err := ParseDNSUpstream(tc.raw)
		if tc.wantErr {
			if err == nil {
				t.Errorf("ParseDNSUpstream(%q): expected error, got %+v", tc.raw, spec)
			}
			continue
		}
		if err != nil {
			t.Errorf("ParseDNSUpstream(%q): unexpected error: %v", tc.raw, err)
			continue
		}
		if spec.Proto != tc.wantProto || spec.Port != tc.wantPort {
			t.Errorf("ParseDNSUpstream(%q): got proto=%v port=%d, want %v/%d",
				tc.raw, spec.Proto, spec.Port, tc.wantProto, tc.wantPort)
		}
	}
}

func makeDummyDNSReply(t *testing.T, queryWire []byte) []byte {
	t.Helper()
	var q dnsmessage.Message
	if err := q.Unpack(queryWire); err != nil {
		t.Fatalf("unpack query: %v", err)
	}
	reply := dnsmessage.Message{
		Header: dnsmessage.Header{
			ID:                 q.ID,
			Response:           true,
			RecursionDesired:   q.RecursionDesired,
			RecursionAvailable: true,
		},
		Questions: q.Questions,
		Answers: []dnsmessage.Resource{{
			Header: dnsmessage.ResourceHeader{
				Name:  q.Questions[0].Name,
				Type:  dnsmessage.TypeA,
				Class: dnsmessage.ClassINET,
				TTL:   60,
			},
			Body: &dnsmessage.AResource{A: [4]byte{93, 184, 216, 34}},
		}},
	}
	out, err := reply.Pack()
	if err != nil {
		t.Fatalf("pack reply: %v", err)
	}
	return out
}

func TestDNSClientDoHLocalRoundTrip(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			t.Errorf("expected POST, got %s", r.Method)
		}
		if ct := r.Header.Get("Content-Type"); ct != "application/dns-message" {
			t.Errorf("unexpected content-type: %s", ct)
		}
		reqBody, err := io.ReadAll(r.Body)
		if err != nil {
			t.Fatalf("read body: %v", err)
		}
		w.Header().Set("Content-Type", "application/dns-message")
		_, _ = w.Write(makeDummyDNSReply(t, reqBody))
	}))
	defer srv.Close()

	spec, err := ParseDNSUpstream(srv.URL + "/dns-query")
	if err != nil {
		t.Fatalf("parse DoH url: %v", err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(srv.Certificate())
	ms, err := probeDNSWithTLS(spec, 3*time.Second, nil, &tls.Config{
		RootCAs:    pool,
		ServerName: spec.Host,
	})
	if err != nil {
		t.Fatalf("DoH probe failed: %v", err)
	}
	if ms < 1 {
		t.Fatalf("expected positive latency ms, got %d", ms)
	}
}

func TestDNSClientDoTLocalRoundTrip(t *testing.T) {
	// 生成测试用本地 127.0.0.1 自签名证书
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("gen key: %v", err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "127.0.0.1"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		t.Fatalf("create cert: %v", err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatalf("parse cert: %v", err)
	}
	tlsCert := tls.Certificate{Certificate: [][]byte{der}, PrivateKey: priv}
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{tlsCert}})
	if err != nil {
		t.Fatalf("tls listen: %v", err)
	}
	defer ln.Close()

	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		var lbuf [2]byte
		if _, err := io.ReadFull(conn, lbuf[:]); err != nil {
			return
		}
		qlen := binary.BigEndian.Uint16(lbuf[:])
		q := make([]byte, qlen)
		if _, err := io.ReadFull(conn, q); err != nil {
			return
		}
		reply := makeDummyDNSReply(t, q)
		frame := make([]byte, 2+len(reply))
		binary.BigEndian.PutUint16(frame[:2], uint16(len(reply)))
		copy(frame[2:], reply)
		_, _ = conn.Write(frame)
	}()

	spec, err := ParseDNSUpstream("tls://" + ln.Addr().String())
	if err != nil {
		t.Fatalf("parse DoT: %v", err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(cert)
	cli := newDNSClient(spec, 3*time.Second, nil, &tls.Config{
		RootCAs:    pool,
		ServerName: "127.0.0.1",
	})
	name, _ := dnsmessage.NewName("example.com.")
	wire, _ := (&dnsmessage.Message{
		Header: dnsmessage.Header{ID: 0x1234, RecursionDesired: true},
		Questions: []dnsmessage.Question{{
			Name:  name,
			Type:  dnsmessage.TypeA,
			Class: dnsmessage.ClassINET,
		}},
	}).Pack()

	resp, err := cli.Exchange(context.Background(), 0x1234, wire)
	if err != nil {
		t.Fatalf("DoT exchange failed: %v", err)
	}
	var parsed dnsmessage.Message
	if err := parsed.Unpack(resp); err != nil {
		t.Fatalf("unpack DoT reply: %v", err)
	}
	if len(parsed.Answers) != 1 {
		t.Fatalf("expected 1 A answer, got %d", len(parsed.Answers))
	}
}
