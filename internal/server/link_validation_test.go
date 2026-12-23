package server

import (
	"context"
	"testing"

	"github.com/satcomprojects/gonetem/internal/proto"
	"gopkg.in/yaml.v3"
)

func TestSplitPeer(t *testing.T) {
	node, idx, err := splitPeer("R1.12")
	if err != nil {
		t.Fatalf("splitPeer returned an error: %v", err)
	}
	if node != "R1" || idx != 12 {
		t.Fatalf("unexpected result: %q %d", node, idx)
	}

	for _, peer := range []string{"", "R1", "R1.x", "R1.-1", ".0", "R1."} {
		if _, _, err := splitPeer(peer); err == nil {
			t.Errorf("splitPeer(%q) unexpectedly succeeded", peer)
		}
	}
}

func TestGetLinkRejectsMalformedPeer(t *testing.T) {
	manager := &NetemTopologyManager{}

	defer func() {
		if r := recover(); r != nil {
			t.Fatalf("GetLink panicked: %v", r)
		}
	}()

	if _, _, err := manager.GetLink("no-dot", "R2.0"); err == nil {
		t.Fatal("GetLink unexpectedly accepted a peer without an interface suffix")
	}
}

func TestLinkAddUnknownNodeReturnsError(t *testing.T) {
	manager := &NetemTopologyManager{
		nodes: make([]NetemNode, 0),
		links: make([]*NetemLink, 0),
	}

	defer func() {
		if r := recover(); r != nil {
			t.Fatalf("LinkAdd panicked: %v", r)
		}
	}()

	err := manager.LinkAdd(LinkConfig{
		Peer1: "ghost.0",
		Peer2: "ghost2.0",
	}, false)
	if err == nil {
		t.Fatal("LinkAdd unexpectedly accepted unknown nodes")
	}
}

func TestLinkDelMissingLinkReturnsError(t *testing.T) {
	prjID := "tst"
	server := testServerWithProject(t, &NetemProject{
		Id:       prjID,
		Topology: &NetemTopologyManager{links: make([]*NetemLink, 0)},
	})

	defer func() {
		if r := recover(); r != nil {
			t.Fatalf("LinkDel panicked: %v", r)
		}
	}()

	_, err := server.LinkDel(context.Background(), &proto.LinkRequest{
		PrjId: prjID,
	})
	if err == nil {
		t.Fatal("LinkDel unexpectedly accepted a request without a link")
	}
}

func TestPreciseLinkRequest(t *testing.T) {
	cfg := getLinkConfig(&proto.LinkConfig{
		Peer1Qos: &proto.LinkConfig_QoSConfig{Delay: 1, DelayNs: 123457},
		Peer2Qos: &proto.LinkConfig_QoSConfig{Delay: 7},
	})
	if cfg.Peer1QoS.Delay != 0.123457 || cfg.Peer2QoS.Delay != 7 {
		t.Fatalf("unexpected delays: %+v", cfg)
	}
}

func TestFractionalDelayYAML(t *testing.T) {
	var cfg LinkConfig
	if err := yaml.Unmarshal([]byte("delay: 0.000001\npeer2qos: {delay: 1.834603, rate: 1000}"), &cfg); err != nil {
		t.Fatal(err)
	}
	if err := cfg.Validate(); err != nil {
		t.Fatal(err)
	}
	if cfg.GetPeer1QoS().Delay != 0.000001 || cfg.GetPeer2QoS().Delay != 1.834603 {
		t.Fatalf("fractional delay lost: %+v", cfg)
	}
	for _, value := range []float64{-0.1, 0.0000001, maxDelayMS + 0.1} {
		cfg.Delay = value
		if cfg.Validate() == nil {
			t.Errorf("accepted invalid delay %g", value)
		}
	}
}
