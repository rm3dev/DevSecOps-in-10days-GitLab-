// Package main: go-inventory-service — Day 2 Lab.
// Go standard library only: zero external module downloads (offline-safe).
package main

import (
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"sync"
)

type Item struct {
	ID  int    `json:"id"`
	SKU string `json:"sku"`
	Qty int    `json:"qty"`
}

type store struct {
	mu    sync.Mutex
	seq   int
	items []Item
}

func newStore() *store {
	return &store{seq: 1000, items: []Item{{ID: 1000, SKU: "SKU-DEMO", Qty: 25}}}
}

func (s *store) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("/items", s.handleItems)
	mux.HandleFunc("/items/", s.handleItemByID)
	return mux
}

func (s *store) handleItems(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		s.mu.Lock()
		defer s.mu.Unlock()
		writeJSON(w, http.StatusOK, s.items)
	case http.MethodPost:
		var in struct {
			SKU string `json:"sku"`
			Qty int    `json:"qty"`
		}
		if err := json.NewDecoder(r.Body).Decode(&in); err != nil || in.SKU == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid body (need sku)"})
			return
		}
		s.mu.Lock()
		s.seq++
		rec := Item{ID: s.seq, SKU: in.SKU, Qty: in.Qty}
		s.items = append(s.items, rec)
		s.mu.Unlock()
		writeJSON(w, http.StatusCreated, rec)
	default:
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
	}
}

func (s *store) handleItemByID(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(strings.TrimPrefix(r.URL.Path, "/items/"))
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "bad id"})
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, it := range s.items {
		if it.ID == id {
			writeJSON(w, http.StatusOK, it)
			return
		}
	}
	writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func main() {
	s := newStore()
	_ = http.ListenAndServe(":8080", s.routes())
}
