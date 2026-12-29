package voxgigstruct_test

import (
	"math"
	"testing"

	vs "github.com/voxgig/struct/go"
)

func TestKeysAndPathPartsKeepTheValue(t *testing.T) {
	for _, row := range []struct {
		num any
		key string
	}{
		{int64(9007199254740993), "9007199254740993"},
		{uint64(18446744073709551615), "18446744073709551615"},
		{namedCount(9007199254740993), "9007199254740993"},
		{1e19, "10000000000000000000"},
		{-1e19, "-10000000000000000000"},
		{1e21, "1e+21"},
		{-2.5, "-3"},
		{float32(-2.5), "-3"},
		{math.Copysign(0, -1), "0"},
		{math.Inf(1), "Infinity"},
	} {
		if key := vs.StrKey(row.num); key != row.key {
			t.Errorf("StrKey(%v) = %q, want %q", row.num, key, row.key)
		}
		if path := vs.Pathify([]any{"a", row.num}); path != "a."+row.key {
			t.Errorf("Pathify of %v = %q, want %q", row.num, path, "a."+row.key)
		}
	}
	if key := vs.StrKey(math.NaN()); key != "" {
		t.Errorf("StrKey(NaN) = %q, want no text", key)
	}
	if path := vs.Pathify(int64(9007199254740993)); path != "9007199254740993" {
		t.Errorf("Pathify of an int64 = %q", path)
	}
}

func TestCondenseKeepsNumbersApartPastADouble(t *testing.T) {
	val := []any{int64(9007199254740992), int64(9007199254740993), float64(5), 5}
	got := vs.Jsonify(vs.Expand(vs.Condense(val)), map[string]any{"indent": 0})
	if want := "[9007199254740992,9007199254740993,5,5]"; got != want {
		t.Errorf("Condense and Expand gave %s, want %s", got, want)
	}
}
