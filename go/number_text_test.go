package voxgigstruct_test

import (
	"encoding/json"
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

func TestNeighbouringIdsStayApart(t *testing.T) {
	for _, pair := range [][2]any{
		{int64(9007199254740992), int64(9007199254740993)},
		{int64(-9007199254740993), int64(-9007199254740992)},
		{int64(math.MinInt64), int64(math.MinInt64 + 1)},
		{namedCount(9007199254740992), json.Number("9007199254740993")},
		{int64(math.MaxInt64), uint64(math.MaxInt64 + 1)},
		{uint64(math.MaxUint64 - 1), uint64(math.MaxUint64)},
	} {
		low, high := pair[0], pair[1]
		for _, query := range []any{
			high,
			map[string]any{"`$GT`": low},
			[]any{"`$RANGE`", map[string]any{"gt": low}},
		} {
			records := []any{map[string]any{"id": low}, map[string]any{"id": high}}
			got := vs.Select(records, map[string]any{"id": query})
			if 1 != len(got) || high != vs.GetProp(got[0], "id") {
				t.Errorf("Select by %v gave %v", query, got)
			}
		}
		if got := vs.Slice(high); vs.StrKey(high) != vs.StrKey(got) {
			t.Errorf("Slice(%v) = %v", high, got)
		}
		if _, err := vs.Validate([]any{low, high}, []any{"`$UNIQUE`"}); nil != err {
			t.Errorf("$UNIQUE took %v and %v for one: %v", low, high, err)
		}
	}

	if got := vs.Slice(int64(9007199254740993), 0, 10); 9 != got {
		t.Errorf("Slice to an end = %v, want 9", got)
	}
	if got := vs.Slice(math.NaN()); vs.T_noval != vs.Typify(got) {
		t.Errorf("Slice(NaN) = %v", got)
	}
}
