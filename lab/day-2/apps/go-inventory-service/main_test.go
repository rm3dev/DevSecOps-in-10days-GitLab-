package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
)

func TestHealth(t *testing.T) {
	s := newStore()
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/health", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"ok"`) {
		t.Fatalf("bad health: code=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestSeedItemListed(t *testing.T) {
	s := newStore()
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/items", nil))
	var items []Item
	if err := json.Unmarshal(rec.Body.Bytes(), &items); err != nil || len(items) == 0 {
		t.Fatalf("seed missing: %v %s", err, rec.Body.String())
	}
}

func TestCreateAndGet(t *testing.T) {
	s := newStore()
	body := bytes.NewBufferString(`{"sku":"SKU-9","qty":7}`)
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/items", body))
	if rec.Code != http.StatusCreated {
		t.Fatalf("create failed: %d", rec.Code)
	}
	var created Item
	_ = json.Unmarshal(rec.Body.Bytes(), &created)
	rec2 := httptest.NewRecorder()
	s.routes().ServeHTTP(rec2, httptest.NewRequest(http.MethodGet, "/items/"+strconv.Itoa(created.ID), nil))
	if rec2.Code != http.StatusOK || !strings.Contains(rec2.Body.String(), "SKU-9") {
		t.Fatalf("get after create failed: %d %s", rec2.Code, rec2.Body.String())
	}
}

func TestUnknownID404(t *testing.T) {
	s := newStore()
	rec := httptest.NewRecorder()
	s.routes().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/items/999999", nil))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("want 404, got %d", rec.Code)
	}
}
