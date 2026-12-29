package voxgigstruct_test

import (
	"encoding/json"
	"fmt"
	"reflect"
	"testing"

	vs "github.com/voxgig/struct/go"
)

type namedText string
type namedCount int
type namedRatio float64
type namedFlag bool

// The value with each scalar in it given a named type.
func named(val any) any {
	switch v := val.(type) {
	case string:
		return namedText(v)
	case int:
		return namedCount(v)
	case float64:
		return namedRatio(v)
	case bool:
		return namedFlag(v)
	case map[string]any:
		out := map[string]any{}
		for key, member := range v {
			out[key] = named(member)
		}
		return out
	case []any:
		out := []any{}
		for _, item := range v {
			out = append(out, named(item))
		}
		return out
	}
	return val
}

func faults(data any, spec any) string {
	errs := vs.ListRefCreate[any]()
	_, err := vs.Validate(data, vs.Clone(spec), &vs.Injection{Errs: errs})
	return fmt.Sprint(err, errs.List)
}

func TestNamedTypesReadAsTheirValues(t *testing.T) {
	list := func(items ...any) []any { return items }
	values := list("", "a", "abc", 1, 3, -2, 1.5, 2.0, true, false,
		map[string]any{"a": "x", "b": 1}, list("a", "a"), list(1, 2.5))
	specs := list("`$STRING`", "`$NUMBER`", "`$INTEGER`", "`$BOOLEAN`", "`$MAP`", "`$LIST`",
		list("`$NOF`", 1, "`$STRING`", "`$NUMBER`"),
		list("`$EXACT`", "abc", 3, 1.5, true),
		list("`$LEN`", map[string]any{"min": 2}),
		list("`$RANGE`", map[string]any{"max": 2}),
		list("`$LIKE`", "^a"),
		list("`$UNIQUE`"),
		list("`$CONTAINS`", 1, "a"))
	readers := map[string]func(val any) any{
		"Typify":  func(val any) any { return vs.Typify(val) },
		"IsKey":   func(val any) any { return vs.IsKey(val) },
		"IsEmpty": func(val any) any { return vs.IsEmpty(val) },
		"Size":    func(val any) any { return vs.Size(val) },
		"StrKey":  func(val any) any { return vs.StrKey(val) },
		"Pathify": func(val any) any { return vs.Pathify(val) },
		"Slice":   func(val any) any { return fmt.Sprint(vs.Slice(val, 0, 1)) },
		"GetProp": func(val any) any { return vs.GetProp(map[string]any{"a": 1, "3": 2}, val) },
		"GetElem": func(val any) any { return vs.GetElem(list("p", "q", "r", "s"), val) },
		"GetPath": func(val any) any { return fmt.Sprint(vs.GetPath(map[string]any{"a": 1, "3": 2}, val)) },
		"SetPath": func(val any) any { return fmt.Sprint(vs.SetPath(map[string]any{}, val, 1)) },
		"Join":    func(val any) any { return vs.Join(list("q", val, "z"), "/") },
		"JoinUrl": func(val any) any { return vs.JoinUrl(list(val, "/z")) },
	}

	for _, value := range values {
		twin := named(value)
		for _, spec := range specs {
			if want, got := faults(value, spec), faults(twin, spec); want != got {
				t.Errorf("validate %#v against %v: %s, not %s", twin, spec, got, want)
			}
		}
		for name, read := range readers {
			if want, got := read(value), read(twin); !reflect.DeepEqual(want, got) {
				t.Errorf("%s of %#v: %v, not %v", name, twin, got, want)
			}
		}
		if vs.IsNode(value) {
			continue
		}
		record := []any{map[string]any{"f": value}}
		if 1 != len(vs.Select(record, map[string]any{"f": twin})) {
			t.Errorf("select finds no %v by %#v", value, twin)
		}
		condensed := vs.Condense(map[string]any{"f": twin})
		if got := vs.GetPath(condensed, "f"); fmt.Sprint(value) != fmt.Sprint(got) {
			t.Errorf("condense keeps %v of %#v", got, twin)
		}
	}

	if kept := vs.GetPath(map[string]any{"id": namedText("p1")}, "id"); namedText("p1") != kept {
		t.Errorf("a value read back lost its type: %#v", kept)
	}
}

func TestNumbersCompareByValue(t *testing.T) {
	var record any
	if err := json.Unmarshal([]byte(`{"size":3}`), &record); nil != err {
		t.Fatal(err)
	}
	for _, size := range []any{3, int8(3), uint(3), float32(3), 3.0, json.Number("3")} {
		if 1 != len(vs.Select([]any{record}, map[string]any{"size": size})) {
			t.Errorf("no record of size 3 by %T", size)
		}
		if key := vs.StrKey(size); "3" != key {
			t.Errorf("the key of %T is %q", size, key)
		}
	}
	if got := faults(json.Number("5"), "`$INTEGER`"); "<nil> []" != got {
		t.Errorf("json.Number: %s", got)
	}
}
