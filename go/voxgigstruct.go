/* Copyright (c) 2025 Voxgig Ltd. MIT LICENSE. */

package voxgigstruct

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"math/bits"
	"reflect"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const Version = "0.1.0"

// String constants are explicitly defined.

const (
	// Mode value for inject step (bitfield).
	M_KEYPRE  = 1
	M_KEYPOST = 2
	M_VAL     = 4

	// Special keys.
	S_DKEY  = "$KEY"
	S_DMETA = "`$META`"
	S_DTOP  = "$TOP"
	S_DERRS = "$ERRS"

	// General strings.
	S_any      = "any"
	S_noval    = "noval"
	S_array    = "array"
	S_list     = "list"
	S_map      = "map"
	S_boolean  = "boolean"
	S_decimal  = "decimal"
	S_integer  = "integer"
	S_function = "function"
	S_symbol   = "symbol"
	S_instance = "instance"
	S_number   = "number"
	S_object   = "object"
	S_string   = "string"
	S_scalar   = "scalar"
	S_node     = "node"
	S_null     = "null"
	S_key      = "key"
	S_parent   = "parent"
	S_MT       = ""
	S_SP       = " "
	S_BT       = "`"
	S_DS       = "$"
	S_DT       = "."
	S_CN       = ":"
	S_KEY      = "KEY"
	S_base     = "base"
	S_BEXACT   = "`$EXACT`"
	S_BOPEN    = "`$OPEN`"
	S_BKEY     = "`$KEY`"
	S_BANNO    = "`$ANNO`"
	S_BVAL     = "`$VAL`"
	S_DSPEC    = "$SPEC"
	S_VIZ      = ": "
	S_FUNCVIZ  = "<function>"
)

// Type bits - using bit positions from 31 downward, matching the TS implementation.
const (
	T_any      = (1 << 31) - 1 // All bits set.
	T_noval    = 1 << 30       // Absent value (no value at all). NOT a scalar.
	T_boolean  = 1 << 29
	T_decimal  = 1 << 28
	T_integer  = 1 << 27
	T_number   = 1 << 26
	T_string   = 1 << 25
	T_function = 1 << 24
	T_symbol   = 1 << 23
	T_null     = 1 << 22
	T_list     = 1 << 14
	T_map      = 1 << 13
	T_instance = 1 << 12
	T_scalar   = 1 << 7
	T_node     = 1 << 6
)

// TYPENAME maps bit position (via leading zeros count) to type name string.
var TYPENAME = [...]string{
	S_any,
	S_noval,
	S_boolean,
	S_decimal,
	S_integer,
	S_number,
	S_string,
	S_function,
	S_symbol,
	S_null,
	"", "", "",
	"", "", "", "",
	S_list,
	S_map,
	S_instance,
	"", "", "", "",
	S_scalar,
	S_node,
}

// Sentinel values for control flow in inject/transform.
type _sentinel struct{ name string }

var SKIP = &_sentinel{"SKIP"}
var DELETE = &_sentinel{"DELETE"}

var NOVAL = &_sentinel{"NOVAL"}

// A list key as String(n) prints an integer: "01", "+1" and "-0" are not.
var reIntegerKey = regexp.MustCompile(`^(0|-?[1-9][0-9]*)$`)

// Meta path syntax regex: matches patterns like "q0$=x1" or "q0$~x1"
var reMetaPath = regexp.MustCompile(`^([^$]+)\$([=~])(.+)$`)

var reInjectionFull = regexp.MustCompile("^`(\\$[A-Z]+|[^`]*)[0-9]*`$")
var reTransformName = regexp.MustCompile("`\\$([A-Z]+)`")
var reCheckerName = regexp.MustCompile(`^\$[A-Z]+$`)
var reCommandFull = regexp.MustCompile("^`\\$[A-Z]+[0-9]*`$")

// Text that Number() reads as a number.
var reDecimal = regexp.MustCompile(
	`^[+-]?(Infinity|([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?)$`)
var reRadix = regexp.MustCompile(`^0([xX][0-9a-fA-F]+|[oO][0-7]+|[bB][01]+)$`)

// The standard undefined value for this language.
// NOTE: `nil` must be used directly.

// Keys are strings for maps, or integers for lists.
type PropKey any

// Handle value injections using backtick escape sequences:
// - `a.b.c`: insert value at {a:{b:{c:1}}}
// - `$FOO`: apply transform FOO
type Injector func(
	inj *Injection, // Injection inj.
	val any, // Injection value specification.
	ref *string, // Original injection reference string.
	store any, // Current source root value.
) any

// Injection inj used for recursive injection into JSON-like data structures.
type Injection struct {
	Mode    int              // Injection mode: M_KEYPRE, M_VAL, M_KEYPOST (bitfield).
	Full    bool             // Transform escape was full key name.
	KeyI    int              // Index of parent key in list of parent keys.
	Keys    *ListRef[string] // List of parent keys.
	Key     string           // Current parent key.
	Val     any              // Current child value.
	Parent  any              // Current parent (in transform specification).
	Path    *ListRef[string] // Path to current node.
	Nodes   *ListRef[any]    // Stack of ancestor nodes.
	Handler Injector         // Custom handler for injections.
	Errs    *ListRef[any]    // Error collector.
	Meta    map[string]any   // Custom meta data.
	Dparent any              // Current data parent node (contains current data value).
	Dpath   []string         // Current data value path.
	Base    string           // Base key for data in store, if any.
	Modify  Modify           // Modify injection output.
	Prior   *Injection       // Parent (aka prior) injection.
	Extra   any              // Extra data.
	Named   bool             // Current map node names keys of its own (not $ commands).
}

// Apply a custom modification to injections.
type Modify func(
	val any, // Value.
	key any, // Value key, if any,
	parent any, // Parent node, if any.
	inj *Injection, // Injection inj, if any.
	store any, // Store, if any
)

// Create a child injection inj sharing errs/meta/modify/handler with parent.
func (inj *Injection) child(keyI int, keys []string) *Injection {
	key := StrKey(keys[keyI])
	val := inj.Val

	childPath := make([]string, len(inj.Path.List))
	copy(childPath, inj.Path.List)
	childPath = append(childPath, key)

	childNodes := make([]any, len(inj.Nodes.List))
	copy(childNodes, inj.Nodes.List)
	childNodes = append(childNodes, val)

	childDpath := make([]string, len(inj.Dpath))
	copy(childDpath, inj.Dpath)

	cinj := &Injection{
		Mode:    inj.Mode,
		Full:    false,
		KeyI:    keyI,
		Keys:    &ListRef[string]{List: keys},
		Key:     key,
		Val:     GetProp(val, key),
		Parent:  val,
		Path:    &ListRef[string]{List: childPath},
		Nodes:   &ListRef[any]{List: childNodes},
		Handler: inj.Handler,
		Modify:  inj.Modify,
		Base:    inj.Base,
		Meta:    inj.Meta,
		Errs:    inj.Errs,
		Prior:   inj,
		Dpath:   childDpath,
		Dparent: inj.Dparent,
	}

	return cinj
}

// Set value in parent or ancestor node.
func (inj *Injection) setval(val any, ancestor ...int) any {
	anc := 0
	if len(ancestor) > 0 {
		anc = ancestor[0]
	}

	if anc < 2 {
		// A list keeps the removed slot as a hole until Inject's loop ends.
		if val == nil && IsList(inj.Parent) {
			SetProp(inj.Parent, inj.Key, SKIP)
		} else if val == nil {
			inj.Parent = DelProp(inj.Parent, inj.Key)
		} else {
			SetProp(inj.Parent, inj.Key, val)
		}
		return inj.Parent
	} else {
		aval := GetElem(inj.Nodes.List, 0-anc)
		akey := GetElem(inj.Path.List, 0-anc)
		if val == nil {
			DelProp(aval, akey)
		} else {
			SetProp(aval, akey, val)
		}
		return aval
	}
}

// Resolve current node in store for local paths.
func (inj *Injection) descend() any {
	if inj.Meta == nil {
		inj.Meta = map[string]any{}
	}

	// Increment depth counter
	d, _ := inj.Meta["__d"].(int)
	inj.Meta["__d"] = d + 1

	parentkey := ""
	if len(inj.Path.List) >= 2 {
		parentkey = inj.Path.List[len(inj.Path.List)-2]
	}

	if inj.Dparent == nil {
		// Even if there's no data, dpath should continue to match path
		if len(inj.Dpath) > 1 {
			inj.Dpath = append(inj.Dpath, parentkey)
		}
	} else {
		if parentkey != "" {
			inj.Dparent = GetProp(inj.Dparent, parentkey)

			lastpart := ""
			if len(inj.Dpath) > 0 {
				lastpart = inj.Dpath[len(inj.Dpath)-1]
			}
			if lastpart == "$:"+parentkey {
				inj.Dpath = inj.Dpath[:len(inj.Dpath)-1]
			} else {
				inj.Dpath = append(inj.Dpath, parentkey)
			}
		}
	}

	return inj.Dparent
}

// String returns a human-readable representation of the Injection inj.
func (inj *Injection) String(prefix ...string) string {
	pfx := ""
	if len(prefix) > 0 && prefix[0] != "" {
		pfx = "/" + prefix[0]
	}
	fullStr := ""
	if inj.Full {
		fullStr = "/full"
	}

	pathStr := ""
	if inj.Path != nil {
		pathStr = Pathify(inj.Path.List, 1)
	}

	keysStr := ""
	if inj.Keys != nil {
		keysStr = fmt.Sprintf("%v", inj.Keys.List)
	}

	rootVal := ""
	if inj.Nodes != nil && len(inj.Nodes.List) > 0 {
		top := inj.Nodes.List[0]
		if topMap, ok := top.(map[string]any); ok {
			rootVal = Stringify(topMap[S_DTOP], -1, 1)
		}
	}

	return "INJ" + pfx + ":" +
		Pad(pathStr) +
		MODENAME[inj.Mode] + fullStr + ":" +
		"key=" + fmt.Sprintf("%d", inj.KeyI) + "/" + inj.Key + "/" + keysStr +
		"  p=" + Stringify(inj.Parent, -1, 1) +
		"  m=" + Stringify(inj.Meta, -1, 1) +
		"  d/" + Pathify(inj.Dpath, 1) + "=" + Stringify(inj.Dparent, -1, 1) +
		"  r=" + rootVal
}

// Function applied to each node and leaf when walking a node structure depth first.
// The `path` argument is a single mutable slice per depth, shared across all
// callback invocations for the lifetime of a top-level Walk call. Callbacks
// that need to retain the path MUST clone it (e.g. `append([]string(nil), path...)`);
// otherwise its contents will be overwritten by subsequent visits.
type WalkApply func(
	// Map keys are strings, list keys are numbers, top key is nil
	key *string,
	val any,
	parent any,
	path []string,
) any

// Value is a node - defined, and a map (hash) or list (array).
func IsNode(val any) bool {
	if val == nil {
		return false
	}

	return IsMap(val) || IsList(val)
}

// Value is a defined map (hash) with string keys.
func IsMap(val any) bool {
	if val == nil {
		return false
	}
	_, ok := val.(map[string]any)
	return ok
}

// Value is a defined list (array) with integer keys (indexes).
func IsList(val any) bool {
	if val == nil {
		return false
	}
	if _, ok := val.(*ListRef[any]); ok {
		return true
	}
	rv := reflect.ValueOf(val)
	kind := rv.Kind()
	return kind == reflect.Slice || kind == reflect.Array
}

// The built-in value that a value of a named type holds, such as a type ID
// string, and the number that a json.Number holds. Any other value is itself.
func _plain(val any) any {
	switch v := val.(type) {
	case nil, string, bool, int, int64, float64, map[string]any, []any, *ListRef[any]:
		return val
	case json.Number:
		if n, err := v.Int64(); nil == err {
			return n
		}
		if f, err := v.Float64(); nil == err {
			return f
		}
	}

	ref := reflect.ValueOf(val)
	if "" == ref.Type().PkgPath() {
		return val
	}

	switch ref.Kind() {
	case reflect.String:
		return ref.String()
	case reflect.Bool:
		return ref.Bool()
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return ref.Int()
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		return ref.Uint()
	case reflect.Float32, reflect.Float64:
		return ref.Float()
	}
	return val
}

// Value is a defined string (non-empty) or integer key.
func IsKey(val any) bool {
	switch k := _plain(val).(type) {
	case string:
		return k != S_MT
	case int, float64, int8, int16, int32, int64:
		return true
	case uint8, uint16, uint32, uint64, uint, float32:
		return true
	default:
		return false
	}
}

// Check for an "empty" value - nil, empty string, array, object.

func denoval(val any) any {
	if NOVAL == val {
		return nil
	}
	return val
}

// A list slot setval removed, left until Inject's loop for the list ends.
func _ishole(val any) bool {
	return SKIP == val
}

func IsEmpty(val any) bool {
	val = denoval(val)
	if val == nil {
		return true
	}
	switch vv := _plain(val).(type) {
	case string:
		return vv == S_MT
	case *ListRef[any]:
		return len(vv.List) == 0
	case []any:
		return len(vv) == 0
	case map[string]any:
		return len(vv) == 0
	}
	return false
}

// Value is a function.
func IsFunc(val any) bool {
	return reflect.ValueOf(val).Kind() == reflect.Func
}

// Get a defined value. Returns alt if val is nil or NOVAL.
func GetDef(val any, alt any) any {
	val = denoval(val)
	if nil == val {
		return alt
	}
	return val
}

// Determine the type of a value as a bitset.
// Use bitwise AND to test: 0 < (T_string & Typify(val))
// Use Typename to get the string name.
func Typify(value any) int {
	value = _plain(value)

	if value == nil {
		return T_scalar | T_null
	}

	// Before the reflect dispatch: NOVAL is a struct pointer, and reflect
	// would class it as a node.
	if NOVAL == value {
		return T_noval
	}

	if _, ok := value.(*ListRef[any]); ok {
		return T_node | T_list
	}

	val := reflect.ValueOf(value)
	if !val.IsValid() {
		return T_scalar | T_null
	}

	switch val.Type().Kind() {
	case reflect.Bool:
		return T_scalar | T_boolean

	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return T_scalar | T_number | T_integer

	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		return T_scalar | T_number | T_integer

	case reflect.Float32, reflect.Float64:
		f, err := _toFloat64(value)
		if err == nil && f == math.Trunc(f) && !math.IsNaN(f) && !math.IsInf(f, 0) {
			return T_scalar | T_number | T_integer
		}
		if err == nil && math.IsNaN(f) {
			return T_noval
		}
		return T_scalar | T_number | T_decimal

	case reflect.String:
		return T_scalar | T_string

	case reflect.Func:
		return T_scalar | T_function

	case reflect.Slice, reflect.Array:
		return T_node | T_list

	case reflect.Map:
		return T_node | T_map

	default:
		return T_node | T_map
	}
}

// Convert a type bitset to its string name using leading zeros count.
func Typename(t int) string {
	if t <= 0 {
		return S_any
	}
	idx := bits.LeadingZeros32(uint32(t)) // #nosec G115 -- t is a small type bitcode (well under 2^31).
	if idx < len(TYPENAME) && TYPENAME[idx] != "" {
		return TYPENAME[idx]
	}
	return S_any
}

// The integer size of the value. For lists and maps, the number of entries.
// For strings, the length. For numbers, the integer part.
// For booleans, true is 1 and false is 0. For all other values, 0.
func Size(val any) int {
	if IsList(val) {
		list, ok := _asList(val)
		if ok {
			return len(list)
		}
		return len(_listify(val))
	} else if IsMap(val) {
		return len(val.(map[string]any))
	}

	switch v := _plain(val).(type) {
	case string:
		return len(v)
	case bool:
		if v {
			return 1
		}
		return 0
	default:
		f, err := _toFloat64(val)
		if err == nil {
			return int(math.Floor(f))
		}
		return 0
	}
}

// Extract part of a list or string into a new value, from the start
// point to the end point. If no end is specified, extract to the
// full length. Negative arguments count from the end. For numbers,
// perform min and max bounding (start inclusive, end exclusive).
func Slice(val any, args ...any) any {
	val = _plain(val)

	var startP, endP *int
	var mutate bool

	if len(args) > 0 && args[0] != nil {
		if f, err := _toFloat64(args[0]); err == nil {
			i := int(f)
			startP = &i
		}
	}
	if len(args) > 1 && args[1] != nil {
		if f, err := _toFloat64(args[1]); err == nil {
			i := int(f)
			endP = &i
		}
	}
	if len(args) > 2 {
		if b, ok := args[2].(bool); ok {
			mutate = b
		}
	}

	// Number case: clamp between start (inclusive) and end-1 (exclusive->inclusive).
	if _, ok := val.(string); !ok && !IsNode(val) {
		if f, err := _toFloat64(val); err == nil {
			result := f
			if startP != nil {
				result = math.Max(result, float64(*startP))
			}
			if endP != nil {
				result = math.Min(result, float64(*endP)-1)
			}
			// An int may not hold it, and a float64 not all of a large one's digits.
			if math.IsNaN(f) || (result == f && (math.Floor(f) != f || 1<<53 <= math.Abs(f))) {
				return val
			}
			return int(result)
		}
	}

	vlen := Size(val)

	if endP != nil && startP == nil {
		zero := 0
		startP = &zero
	}

	if startP == nil {
		return val
	}

	start := *startP
	end := vlen

	if start < 0 {
		end = vlen + start
		if end < 0 {
			end = 0
		}
		start = 0
	} else if endP != nil {
		end = *endP
		if end < 0 {
			end = vlen + end
			if end < 0 {
				end = 0
			}
		} else if vlen < end {
			end = vlen
		}
	}

	if vlen < start {
		start = vlen
	}

	if start >= 0 && start <= end && end <= vlen {
		if IsList(val) {
			list, _ := _asList(val)
			if list == nil {
				list = _listify(val)
			}
			if mutate {
				for i, j := 0, start; j < end; i, j = i+1, j+1 {
					list[i] = list[j]
				}
				list = list[:end-start]
				if lr, ok := val.(*ListRef[any]); ok {
					lr.List = list
					return lr
				}
				return list
			}
			return append([]any{}, list[start:end]...)
		} else if s, ok := val.(string); ok {
			return s[start:end]
		}
	} else {
		if IsList(val) {
			return []any{}
		} else if _, ok := val.(string); ok {
			return S_MT
		}
	}

	return val
}

// String padding. Positive padding right-pads, negative left-pads.
// Default padding is 44, default pad character is space.
func Pad(str any, args ...any) string {
	var s string
	if ss, ok := str.(string); ok {
		s = ss
	} else {
		s = Stringify(str)
	}

	padding := 44
	if len(args) > 0 && args[0] != nil {
		if f, err := _toFloat64(args[0]); err == nil {
			padding = int(f)
		}
	}

	padchar := S_SP
	if len(args) > 1 && args[1] != nil {
		if pc, ok := args[1].(string); ok && len(pc) > 0 {
			padchar = string(pc[0])
		}
	}

	if padding >= 0 {
		for len(s) < padding {
			s += padchar
		}
	} else {
		target := -padding
		for len(s) < target {
			s = padchar + s
		}
	}

	return s
}

// Get a list element; a negative integer key counts from the end.
func GetElem(val any, key any, alts ...any) any {
	var alt any
	if len(alts) > 0 {
		alt = alts[0]
	}

	val = denoval(val)
	key = denoval(key)

	if nil == val || nil == key {
		return alt
	}

	var out any

	if IsList(val) {
		list, ok := _asList(val)
		if !ok {
			list = _listify(val)
		}
		if ki, ok := _listkey(key); ok {
			if 0 > ki {
				ki += len(list)
			}
			if 0 <= ki && ki < len(list) {
				out = list[ki]
			}
		}
	}

	if nil == denoval(out) {
		if 0 < (T_function & Typify(alt)) {
			fn := reflect.ValueOf(alt)
			results := fn.Call(nil)
			if len(results) > 0 {
				return results[0].Interface()
			}
			return nil
		}
		return alt
	}

	return out
}

// Safely get a property of a node. Nil arguments return nil.
// If the key is not found, return the alternative value, if any.
func GetProp(val any, key any, alts ...any) any {
	var out any
	var alt any

	if len(alts) > 0 {
		alt = alts[0]
	}

	val = denoval(val)
	key = denoval(key)

	if nil == val || nil == key {
		return alt
	}

	if IsNode(val) {
		out = _readprop(val, key)

	} else if ks, ok := _keystr(key); ok {
		valRef := reflect.ValueOf(val)
		if valRef.Kind() == reflect.Pointer {
			valRef = valRef.Elem()
		}

		if valRef.Kind() == reflect.Struct {
			field := valRef.FieldByName(ks)
			if field.IsValid() {
				out = field.Interface()
			}
		}
	}

	if nil == denoval(out) {
		return alt
	}

	return out
}

// The value stored at key in a map or list, nil included, or NOVAL. A list
// reads a non-negative list key, a map a string or number key.
func _readprop(val any, key any) any {
	if m, ok := val.(map[string]any); ok {
		if ks, ok := _keystr(key); ok {
			if out, has := m[ks]; has {
				return out
			}
		}
		return NOVAL
	}

	if !IsList(val) {
		return NOVAL
	}

	ki, ok := _listkey(key)
	if !ok || 0 > ki {
		return NOVAL
	}

	switch list := val.(type) {
	case *ListRef[any]:
		if ki < len(list.List) {
			return list.List[ki]
		}
	case []any:
		if ki < len(list) {
			return list[ki]
		}
	default:
		if rv := reflect.ValueOf(val); ki < rv.Len() {
			return rv.Index(ki).Interface()
		}
	}

	return NOVAL
}

// A list key's index: an integral number, or the string String(n) prints for
// one. An index beyond int saturates, so it stays past that end of any list.
func _listkey(key any) (int, bool) {
	switch k := _plain(key).(type) {
	case int:
		return k, true
	case string:
		if !reIntegerKey.MatchString(k) {
			return 0, false
		}
		if n, err := strconv.Atoi(k); nil == err {
			return n, true
		}
		if '-' == k[0] {
			return math.MinInt, true
		}
		return math.MaxInt, true
	}

	f, err := _toFloat64(key)
	if nil != err || f != math.Trunc(f) || math.IsInf(f, 0) {
		return 0, false
	}
	if f >= math.MaxInt {
		return math.MaxInt, true
	}
	if f <= math.MinInt {
		return math.MinInt, true
	}
	return int(f), true
}

// The string a key names in a map: a string itself, a number as String(n)
// prints it. Anything else names no key.
func _keystr(key any) (string, bool) {
	switch k := _plain(key).(type) {
	case string:
		return k, true
	case *string:
		if nil != k {
			return *k, true
		}
		return S_MT, false
	}

	if _, err := _toFloat64(key); nil != err {
		return S_MT, false
	}
	return _numstr(key), true
}

// The string JavaScript's String(n) prints for a number.
func _numstr(n any) string {
	n = _plain(n)
	switch n.(type) {
	case int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64:
		return fmt.Sprintf("%d", n)
	}

	f, _ := _toFloat64(n)
	switch {
	case 0 == f:
		return "0"
	case math.IsNaN(f):
		return "NaN"
	case math.IsInf(f, 1):
		return "Infinity"
	case math.IsInf(f, -1):
		return "-Infinity"
	}

	// encoding/json writes a float as ES6 Number.prototype.toString does.
	b, _ := json.Marshal(f)
	return string(b)
}

// Sorted keys of a map, or indexes of a list.
func KeysOf(val any) []string {
	if IsMap(val) {
		m := val.(map[string]any)

		keys := make([]string, 0, len(m))
		for k := range m {
			keys = append(keys, k)
		}

		sort.Strings(keys)

		return keys

	} else if IsList(val) {
		list, _ := _asList(val)
		if list == nil {
			list = _listify(val)
		}
		keys := make([]string, len(list))
		for i := range list {
			keys[i] = StrKey(i)
		}
		return keys
	}

	return make([]string, 0)
}

// Value of property with name key in node val is defined.
func HasKey(val any, key any) bool {
	return nil != GetProp(val, key)
}

// List the sorted keys of a map or list as an array of tuples of the form [key, value].
func Items(val any) [][2]any {
	if IsMap(val) {
		m := val.(map[string]any)
		out := make([][2]any, 0, len(m))

		keys := KeysOf(val)

		for _, k := range keys {
			out = append(out, [2]any{k, m[k]})
		}
		return out

	} else if IsList(val) {
		list, _ := _asList(val)
		if list == nil {
			list = _listify(val)
		}
		out := make([][2]any, 0, len(list))
		for i, v := range list {
			out = append(out, [2]any{strconv.Itoa(i), v})
		}
		return out
	}

	return make([][2]any, 0)
}

// List items with an optional apply callback that maps over each [key, value] tuple.
func ItemsApply(val any, apply func([2]any) any) []any {
	items := Items(val)
	out := make([]any, len(items))
	for i, item := range items {
		out[i] = apply(item)
	}
	return out
}

// Flatten a nested list to a given depth (default 1).
// Non-list inputs are returned as-is.
func Flatten(list any, depths ...int) any {
	if !IsList(list) {
		return list
	}

	depth := 1
	if len(depths) > 0 {
		depth = depths[0]
	}

	arr, ok := _asList(list)
	if !ok {
		arr = _listify(list)
	}

	return _flattenDepth(arr, depth)
}

func _flattenDepth(arr []any, depth int) []any {
	result := make([]any, 0)
	for _, item := range arr {
		if depth > 0 {
			if sub, ok := _asList(item); ok {
				result = append(result, _flattenDepth(sub, depth-1)...)
				continue
			}
		}
		result = append(result, item)
	}
	return result
}

// Filter item values using check function.
// Returns values where the check function returns true.
func Filter(val any, check func([2]any) bool) []any {
	all := Items(val)
	out := make([]any, 0)
	for _, item := range all {
		if check(item) {
			out = append(out, item[1])
		}
	}
	return out
}

// Escape regular expression.
func EscRe(s string) string {
	if s == "" {
		return ""
	}
	re := regexp.MustCompile(`[.*+?^${}()|\[\]\\]`)
	return re.ReplaceAllString(s, `\${0}`)
}

// ---------------------------------------------------------------------------
// Regex utility — uniform Re* API (see /REGEX_API.md). Go's stdlib `regexp`
// IS the RE2 reference implementation, so the wrappers are direct passthroughs.
// ---------------------------------------------------------------------------

// ReCompile compiles a pattern. Accepts a string or an already-compiled *regexp.Regexp.
func ReCompile(pattern string) *regexp.Regexp {
	return regexp.MustCompile(pattern)
}

// ReFind returns [whole, capture1, ...] for the first match, or nil.
func ReFind(pattern, input string) []string {
	return regexp.MustCompile(pattern).FindStringSubmatch(input)
}

// ReFindRe is the *regexp.Regexp form.
func ReFindRe(re *regexp.Regexp, input string) []string {
	return re.FindStringSubmatch(input)
}

// ReFindAll returns all non-overlapping match-group arrays.
func ReFindAll(pattern, input string) [][]string {
	return regexp.MustCompile(pattern).FindAllStringSubmatch(input, -1)
}

func ReReplace(pattern, input, replacement string) string {
	return regexp.MustCompile(pattern).ReplaceAllString(input, replacement)
}

// ReReplaceFunc replaces every match via the callback.
func ReReplaceFunc(pattern, input string, fn func([]string) string) string {
	re := regexp.MustCompile(pattern)
	return re.ReplaceAllStringFunc(input, func(m string) string {
		groups := re.FindStringSubmatch(m)
		return fn(groups)
	})
}

// ReTest reports whether the input matches.
func ReTest(pattern, input string) bool {
	return regexp.MustCompile(pattern).MatchString(input)
}

// ReEscape is an alias for EscRe.
func ReEscape(s string) string { return EscRe(s) }

// Escape URLs. Mirrors the canonical encodeURIComponent: every byte is
// percent-encoded except the unreserved set A-Za-z0-9 and -_.!~*'().
// In particular a space encodes as %20 (url.QueryEscape would emit '+').
func EscUrl(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'A' && c <= 'Z') ||
			(c >= 'a' && c <= 'z') ||
			(c >= '0' && c <= '9') ||
			strings.IndexByte("-_.!~*'()", c) >= 0 {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}

var (
	reNonSlashSlash = regexp.MustCompile(`([^/])/+`)
	reTrailingSlash = regexp.MustCompile(`/+$`)
	reLeadingSlash  = regexp.MustCompile(`^/+`)
)

// Concatenate url part strings, merging forward slashes as needed.
func JoinUrl(parts []any) string {
	var filtered []string
	for _, p := range parts {
		p = _plain(p)
		if p != "" && p != nil {
			ps, ok := p.(string)
			if !ok {
				ps = Stringify(p)
			}
			filtered = append(filtered, ps)
		}
	}

	for i, s := range filtered {
		if i == 0 {
			// For the first part, only remove trailing slashes
			s = reTrailingSlash.ReplaceAllString(s, "")
		} else {
			// For remaining parts, handle both leading and trailing slashes
			s = reNonSlashSlash.ReplaceAllString(s, `$1/`)
			s = reLeadingSlash.ReplaceAllString(s, "")
			s = reTrailingSlash.ReplaceAllString(s, "")
		}
		filtered[i] = s
	}

	finalParts := filtered[:0]
	for _, s := range filtered {
		if s != "" {
			finalParts = append(finalParts, s)
		}
	}

	return strings.Join(finalParts, "/")
}

// Concatenate string array elements, merging separator chars as needed.
// Optional args: sep (string, default ","), url (bool, default false).
func Join(arr []any, args ...any) string {
	sarr := Size(arr)

	sep := ","
	urlMode := false

	if len(args) > 0 && args[0] != nil {
		if s, ok := args[0].(string); ok {
			sep = s
		}
	}
	if len(args) > 1 && args[1] != nil {
		if b, ok := args[1].(bool); ok {
			urlMode = b
		}
	}

	var sepre string
	if len(sep) == 1 {
		sepre = EscRe(sep)
	}

	// Filter to only non-empty strings
	filtered := Filter(arr, func(n [2]any) bool {
		t := Typify(n[1])
		return (0 < (T_string & t)) && S_MT != _plain(n[1])
	})

	// Process each element for separator handling
	processed := Items(filtered)

	var parts []string
	for _, kv := range processed {
		idx := 0
		if kstr, ok := kv[0].(string); ok {
			n, err := strconv.Atoi(kstr)
			if err == nil {
				idx = n
			}
		}
		s, ok := _plain(kv[1]).(string)
		if !ok {
			continue
		}

		if sepre != "" && sepre != S_MT {
			reTrailing := regexp.MustCompile(sepre + `+$`)
			reLeading := regexp.MustCompile(`^` + sepre + `+`)
			// A match uses up the character after its run, which hides a run right
			// behind that character, so the pattern runs twice.
			reInternal := regexp.MustCompile(
				`([^` + sepre + `]` + sepre + `)` + sepre + `+([^` + sepre + `])`)

			if urlMode && idx == 0 {
				s = reTrailing.ReplaceAllString(s, S_MT)
			} else {
				if 0 < idx {
					s = reLeading.ReplaceAllString(s, S_MT)
				}

				if idx < sarr-1 || !urlMode {
					s = reTrailing.ReplaceAllString(s, S_MT)
				}

				s = reInternal.ReplaceAllString(s, "$1$2")
				s = reInternal.ReplaceAllString(s, "$1$2")
			}
		}

		if s != S_MT {
			parts = append(parts, s)
		}
	}

	return strings.Join(parts, sep)
}

func Jsonify(val any, flags ...map[string]any) string {
	str := S_null

	indent := 2
	offset := 0

	if len(flags) > 0 && flags[0] != nil {
		if v, ok := flags[0]["indent"]; ok {
			if n, ok := v.(int); ok {
				indent = n
			}
		}
		if v, ok := flags[0]["offset"]; ok {
			if n, ok := v.(int); ok {
				offset = n
			}
		}
	}

	if nil != val {
		// Canonical: indent==0 → compact JSON (json.Marshal). Otherwise
		// pretty-print with the given indent and prefix.
		var b []byte
		var err error
		if indent == 0 {
			b, err = json.Marshal(val)
		} else {
			indentStr := strings.Repeat(" ", indent)
			offsetStr := strings.Repeat(" ", offset)
			b, err = json.MarshalIndent(val, offsetStr, indentStr)
		}
		if err != nil {
			str = S_null
		} else {
			str = string(b)
		}
	}

	return str
}

// Safely stringify a value for humans (NOT JSON!).
//
// In Go, nil represents a JSON null (there is no separate undefined),
// so it stringifies to the literal "null" — matching the canonical
// JSON.stringify(null) === "null".
func Stringify(val any, maxlen ...int) string {
	if nil == val {
		return S_null
	}

	if lr, ok := val.(*ListRef[any]); ok {
		return Stringify(lr.List, maxlen...)
	}

	// Strings are returned directly without JSON serialization.
	if s, ok := val.(string); ok {
		jsonStr := s
		if len(maxlen) > 0 && maxlen[0] > 0 {
			ml := maxlen[0]
			if len(jsonStr) > ml {
				if ml >= 3 {
					jsonStr = jsonStr[:ml-3] + "..."
				} else {
					jsonStr = jsonStr[:ml]
				}
			}
		}
		return jsonStr
	}

	// Unwrap any nested ListRefs before marshaling to JSON.
	val = _unwrapListRefs(val)

	// Unescaped, as JSON.stringify writes them: Marshal would print < as \u003c.
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(val); err != nil {
		return "__STRINGIFY_FAILED__"
	}
	jsonStr := strings.TrimSuffix(buf.String(), "\n")

	jsonStr = strings.ReplaceAll(jsonStr, `"`, "")

	if len(maxlen) > 0 && maxlen[0] > 0 {
		ml := maxlen[0]
		if len(jsonStr) > ml {
			if ml >= 3 {
				jsonStr = jsonStr[:ml-3] + "..."
			} else {
				jsonStr = jsonStr[:ml]
			}
		}
	}

	return jsonStr
}

// Build a human friendly path string.
func Pathify(val any, from ...int) string {
	var pathstr *string

	var path []any = nil

	if IsList(val) {
		path = _listify(val)
	} else {
		str, ok := _plain(val).(string)
		if ok {
			path = append(path, str)
		} else {
			if _, err := _toFloat64(val); nil == err {
				path = append(path, StrKey(val))
			}
		}
	}

	var start int
	if 0 == len(from) {
		start = 0

	} else {
		start = from[0]
		if start < 0 {
			start = 0
		}
	}

	end := 0
	if len(from) > 1 {
		end = from[1]
		if end < 0 {
			end = 0
		}
	}

	if nil != path && 0 <= start {
		if len(path) < start {
			start = len(path)
		}

		endIdx := len(path) - end
		if endIdx < start {
			endIdx = start
		}

		sliced := path[start:endIdx]
		if len(sliced) == 0 {
			root := "<root>"
			pathstr = &root

		} else {
			var filtered []any
			for _, p := range sliced {
				switch x := _plain(p).(type) {
				case string:
					filtered = append(filtered, x)
				case int, int8, int16, int32, int64,
					float32, float64, uint, uint8, uint16, uint32, uint64:
					filtered = append(filtered, x)
				}
			}

			var mapped []string
			for _, p := range filtered {
				switch x := p.(type) {
				case string:
					replaced := strings.ReplaceAll(x, S_DT, S_MT)
					mapped = append(mapped, replaced)
				default:
					if _, err := _toFloat64(x); nil == err {
						mapped = append(mapped, StrKey(x))
					}
				}
			}

			joined := strings.Join(mapped, S_DT)
			pathstr = &joined
		}
	}

	if nil == pathstr {
		var sb strings.Builder
		sb.WriteString("<unknown-path")
		if val == nil {
			sb.WriteString(S_MT)
		} else {
			sb.WriteString(S_CN)
			sb.WriteString(Stringify(val, 33))
		}
		sb.WriteString(">")
		updesc := sb.String()
		pathstr = &updesc
	}

	return *pathstr
}

// Clone a JSON-like data structure.
// NOTE: function value references are copied, *not* cloned.
func Clone(val any) any {
	return CloneFlags(val, nil)
}

func CloneFlags(val any, flags map[string]bool) any {
	val = denoval(val)
	if val == nil {
		return nil
	}

	if nil == flags {
		flags = map[string]bool{}
	}

	if _, ok := flags["func"]; !ok {
		flags["func"] = true
	}

	typ := reflect.TypeOf(val)
	if typ.Kind() == reflect.Func {
		if flags["func"] {
			return val
		}
		return nil
	}

	switch v := val.(type) {
	case map[string]any:
		newMap := make(map[string]any, len(v))
		for key, value := range v {
			newMap[key] = CloneFlags(value, flags)
		}
		return newMap
	case *ListRef[any]:
		newSlice := make([]any, len(v.List))
		for i, value := range v.List {
			newSlice[i] = CloneFlags(value, flags)
		}
		if flags["unwrap"] {
			return newSlice
		}
		return &ListRef[any]{List: newSlice}
	case []any:
		newSlice := make([]any, len(v))
		for i, value := range v {
			newSlice[i] = CloneFlags(value, flags)
		}
		if flags["wrap"] {
			return &ListRef[any]{List: newSlice}
		}
		return newSlice
	default:
		return v
	}
}

// Jm defines a JSON object from alternating key/value arguments.
// Jm("a", 1, "b", 2) => {"a": 1, "b": 2}
func Jm(kv ...any) map[string]any {
	o := make(map[string]any)
	kvsize := len(kv)
	for i := 0; i < kvsize; i += 2 {
		k := GetProp(kv, i, S_DS+S_KEY+strconv.Itoa(i))
		ks, ok := k.(string)
		if !ok {
			ks = Stringify(k)
		}
		o[ks] = GetProp(kv, i+1)
	}
	return o
}

// Jt defines a JSON array (tuple) from positional arguments.
// Jt(1, "x", true) => [1, "x", true]
func Jt(v ...any) []any {
	a := make([]any, len(v))
	for i := 0; i < len(v); i++ {
		a[i] = GetProp(v, i)
	}
	return a
}

// Safely delete a property from a map or list element.
// For maps, the property is deleted. For lists, the element at the
// index is removed and remaining elements are shifted down.
// Returns the (possibly modified) parent.
func DelProp(parent any, key any) any {
	if !IsKey(key) {
		return parent
	}

	if IsCondensed(parent) {
		panic(errCondensedImmutable)
	}

	if IsMap(parent) {
		ks := StrKey(key)
		delete(parent.(map[string]any), ks)
	} else if IsList(parent) {
		ki, ok := _listkey(key)
		if !ok {
			return parent
		}
		if lr, isLR := parent.(*ListRef[any]); isLR {
			psize := len(lr.List)
			if 0 <= ki && ki < psize {
				copy(lr.List[ki:], lr.List[ki+1:])
				lr.List = lr.List[:psize-1]
			}
			return parent
		}

		arr, genarr := parent.([]any)
		if !genarr {
			rv := reflect.ValueOf(parent)
			arr = make([]any, rv.Len())
			for i := 0; i < rv.Len(); i++ {
				arr[i] = rv.Index(i).Interface()
			}
		}

		psize := len(arr)
		if 0 <= ki && ki < psize {
			copy(arr[ki:], arr[ki+1:])
			arr = arr[:psize-1]
		}

		if !genarr {
			return _makeArrayType(arr, parent)
		}
		return arr
	}

	return parent
}

// Safely set a property. A list key past the end appends and a negative key
// prepends. A nil value is stored like any other; DelProp removes a key.
// Returns the parent, which for a slice may be a new slice: keep the result.
func SetProp(parent any, key any, newval any) any {
	if !IsKey(key) {
		return parent
	}

	if IsCondensed(parent) {
		panic(errCondensedImmutable)
	}

	if IsMap(parent) {
		ks, _ := _keystr(key)
		parent.(map[string]any)[ks] = newval

	} else if IsList(parent) {
		ki, ok := _listkey(key)
		if !ok {
			return parent
		}

		// ListRef: modify .List in place, return same pointer for reference stability.
		if lr, isLR := parent.(*ListRef[any]); isLR {
			if ki >= 0 {
				if ki >= len(lr.List) {
					lr.List = append(lr.List, newval)
				} else {
					lr.List[ki] = newval
				}
				return parent
			}
			if ki < 0 {
				lr.List = append([]any{newval}, lr.List...)
				return parent
			}
			return parent
		}

		arr, genarr := parent.([]any)

		if !genarr {
			rv := reflect.ValueOf(parent)
			arr = make([]any, rv.Len())
			for i := 0; i < rv.Len(); i++ {
				arr[i] = rv.Index(i).Interface()
			}
		}

		// If ki >= 0, set or append
		if ki >= 0 {
			if ki >= len(arr) {
				arr = append(arr, newval)
			} else {
				arr[ki] = newval
			}

			if !genarr {
				return _makeArrayType(arr, parent)
			} else {
				return arr
			}
		}

		// If ki < 0, prepend
		if ki < 0 {
			// prepend
			newarr := make([]any, 0, len(arr)+1)
			newarr = append(newarr, newval)
			newarr = append(newarr, arr...)
			if !genarr {
				return _makeArrayType(newarr, parent)
			} else {
				return newarr
			}
		}
	}

	return parent
}

func Walk(
	val any,
	apply WalkApply,
	opts ...any,
) any {
	val = denoval(val)
	var after WalkApply
	maxdepth := 32

	if len(opts) > 0 {
		if opts[0] != nil {
			if fn, ok := opts[0].(WalkApply); ok {
				after = fn
			} else if fn, ok := opts[0].(func(*string, any, any, []string) any); ok {
				after = fn
			}
		}
	}
	if len(opts) > 1 {
		if opts[1] != nil {
			switch md := opts[1].(type) {
			case int:
				maxdepth = md
			case float64:
				maxdepth = int(md)
			}
		}
	}

	// Allocate the path-pool once per top-level Walk. pool[n] is a backing
	// array of length n that holds the current path for depth n; it is
	// grown on demand and mutated in place by _walkDescend.
	pool := [][]string{nil}

	if after != nil {
		// Two-callback mode: apply is before, after is after.
		return _walkDescend(val, apply, after, maxdepth, nil, nil, nil, pool)
	}

	// Single-callback mode: apply is called before children (pre-order),
	// matching the TS implementation where walk(val, before) is pre-order.
	return _walkDescend(val, apply, nil, maxdepth, nil, nil, nil, pool)
}

// WalkDescend performs a post-order walk from an arbitrary start point
// (with explicit key, parent, and path). Unlike Walk it does not share a
// pool across recursive calls: it allocates per-call path arrays. Intended
// for ad-hoc recursive descents from a non-root position.
func WalkDescend(
	val any,
	apply WalkApply,
	key *string,
	parent any,
	path []string,
) any {
	return _walkDescendAlloc(val, nil, apply, 32, key, parent, path)
}

// _walkDescend is the pool-threaded core used by Walk. The `path` slice it
// hands to callbacks is reused across sibling visits: each recursive call
// reuses pool[depth+1] (growing the pool on demand), writes its own key in
// the last slot, and passes the slice down. Callbacks must clone it if they
// want to retain it.
func _walkDescend(
	val any,
	before WalkApply,
	after WalkApply,
	maxdepth int,
	key *string,
	parent any,
	path []string,
	pool [][]string,
) any {

	if path == nil {
		path = pool[0]
	}
	depth := len(path)

	out := val

	// Apply before callback.
	if nil != before {
		out = before(key, out, parent, path)
	}

	// Check depth limit.
	if 0 == maxdepth || (0 < maxdepth && maxdepth <= depth) {
		return out
	}

	if IsNode(out) {
		childDepth := depth + 1
		// Grow pool on demand.
		for len(pool) <= childDepth {
			pool = append(pool, nil)
		}
		childPath := pool[childDepth]
		if childPath == nil {
			childPath = make([]string, childDepth)
			pool[childDepth] = childPath
		}
		// Sync prefix [0..depth-1] from the current path. Only needed
		// once per parent: siblings share the same prefix and will each
		// overwrite slot [depth] below.
		for i := 0; i < depth; i++ {
			childPath[i] = path[i]
		}

		for _, kv := range Items(out) {
			ckey := kv[0]
			child := kv[1]
			ckeyStr := StrKey(ckey)
			childPath[depth] = ckeyStr
			newChild := _walkDescend(child, before, after, maxdepth, &ckeyStr, out, childPath, pool)
			out = SetProp(out, ckey, newChild)
		}

		if nil != parent && nil != key {
			SetProp(parent, *key, out)
		}
	}

	// Apply after callback.
	if nil != after {
		out = after(key, out, parent, path)
	}

	return out
}

// _walkDescendAlloc is the legacy per-call-allocating descent used by
// WalkDescend, preserved for callers that enter the recursion at an
// arbitrary point without a shared pool.
func _walkDescendAlloc(
	val any,
	before WalkApply,
	after WalkApply,
	maxdepth int,
	key *string,
	parent any,
	path []string,
) any {

	out := val

	if nil != before {
		out = before(key, out, parent, path)
	}

	if 0 == maxdepth || (nil != path && 0 < maxdepth && maxdepth <= len(path)) {
		return out
	}

	if IsNode(out) {
		for _, kv := range Items(out) {
			ckey := kv[0]
			child := kv[1]
			ckeyStr := StrKey(ckey)
			newPath := make([]string, len(path)+1)
			copy(newPath, path)
			newPath[len(path)] = ckeyStr
			newChild := _walkDescendAlloc(child, before, after, maxdepth, &ckeyStr, out, newPath)
			out = SetProp(out, ckey, newChild)
		}

		if nil != parent && nil != key {
			SetProp(parent, *key, out)
		}
	}

	if nil != after {
		out = after(key, out, parent, path)
	}

	return out
}

// Merge a list of values into each other. Later values have
// precedence.  Nodes override scalars. Node kinds (list or map)
// override each other, and do *not* merge.  The first element is
// modified.
// Optional maxdepth parameter limits recursion depth.
func Merge(val any, maxdepths ...int) any {
	val = denoval(val)
	md := 32
	if len(maxdepths) > 0 {
		if maxdepths[0] < 0 {
			md = 0
		} else {
			md = maxdepths[0]
		}
	}

	var out any

	if !IsList(val) {
		return val
	}

	list := _listify(val)
	lenlist := len(list)

	if 0 == lenlist {
		return nil
	}

	if 1 == lenlist {
		return list[0]
	}

	// Merge a list of values.
	out = GetProp(list, 0, make(map[string]any))

	for i := 1; i < lenlist; i++ {
		obj := list[i]

		if !IsNode(obj) {
			// Nodes win.
			out = obj
		} else {
			// Current value at path end in overriding node.
			cur := make([]any, 33)
			cur[0] = out

			// Current value at path end in destination node.
			dst := make([]any, 33)
			dst[0] = out

			before := func(
				key *string,
				val any,
				_parent any,
				path []string,
			) any {
				pI := len(path)

				if md <= pI {
					if key != nil {
						cur[pI-1] = SetProp(cur[pI-1], *key, val)
					}
				} else if !IsNode(val) {
					// Scalars just override directly.
					cur[pI] = val
				} else {
					// Descend into override node.
					if 0 < pI && key != nil {
						dst[pI] = GetProp(dst[pI-1], *key)
					}
					tval := dst[pI]

					if Typify(val) == Typify(tval) {
						// Matching override and destination, continue with their values.
						cur[pI] = tval
					} else if 0 == (T_instance & Typify(val)) {
						// Otherwise the override wins: a plain node is copied, taking
						// nothing from the destination, so no later merge writes into it.
						if IsList(val) {
							cur[pI] = make([]any, 0)
						} else {
							cur[pI] = make(map[string]any)
						}
						dst[pI] = nil
					} else {
						// A class instance is kept as is, so there is nothing to descend.
						cur[pI] = val
						val = nil
					}
				}

				return val
			}

			after := func(
				key *string,
				_val any,
				parent any,
				path []string,
			) any {
				cI := len(path)

				// Root node: nothing to set on parent.
				if nil == key || cI <= 0 {
					return cur[0]
				}

				cur[cI-1] = SetProp(cur[cI-1], *key, cur[cI])

				// Walk writes this back into the override, so it is the
				// override's own child, leaving the override unchanged.
				return GetProp(parent, *key)
			}

			// Walk overriding node, creating paths in output as needed.
			Walk(obj, before, after, md)

			out = cur[0]
		}
	}

	if 0 == md {
		out = GetElem(list, -1)
		if IsList(out) {
			out = make([]any, 0)
		} else if IsMap(out) {
			out = make(map[string]any)
		}
	}

	return out
}

func GetPath(store any, path any, injdefs ...*Injection) any {
	var inj *Injection
	if len(injdefs) > 0 {
		inj = injdefs[0]
	}

	var parts []string

	// Operate on a string array: a number part reads as String(n), and any
	// other part that is not a string makes the whole path miss.
	switch pp := _plain(path).(type) {
	case []string:
		parts = make([]string, len(pp))
		copy(parts, pp)

	case string:
		if pp == "" {
			parts = []string{S_MT}
		} else {
			parts = strings.Split(pp, S_DT)
		}
	default:
		if IsList(path) {
			list := _listify(path)
			parts = make([]string, len(list))
			for i, part := range list {
				ps, ok := _keystr(part)
				if !ok {
					return nil
				}
				parts[i] = ps
			}
		} else if _, err := _toFloat64(path); nil == err {
			parts = []string{_numstr(path)}
		} else {
			return nil
		}
	}

	// A condensed store reads as the node it was built from, touching only the
	// nodes on the path. A base changes what the walk below starts from, so a
	// read with one expands the store instead.
	if IsCondensed(store) {
		if nil == inj || S_MT == inj.Base {
			root := _condenseInt(store.(map[string]any)[S_condroot])
			return _condenseMaterialise(store, _condenseResolve(store, root, parts))
		}
		store = Expand(store)
	}

	val := store
	var base any = nil
	if nil != inj {
		base = inj.Base
	}

	src := GetProp(store, base, store)
	var dparent any
	if inj != nil {
		dparent = inj.Dparent
	}

	numparts := len(parts)

	// An empty path (incl empty string) just finds the store.
	if nil == path || nil == store || (1 == numparts && S_MT == parts[0]) {
		val = src

	} else if 0 < numparts {

		// Check for $ACTIONs
		if 1 == numparts {
			val = GetProp(store, parts[0])
		}

		if !IsFunc(val) {
			val = src

			// Meta path syntax: "q0$=x1" or "q0$~x1"
			m := reMetaPath.FindStringSubmatch(parts[0])
			if m != nil && inj != nil && inj.Meta != nil {
				val = GetProp(inj.Meta, m[1])
				parts[0] = m[3]
			}

			var dpath []string
			if inj != nil {
				dpath = inj.Dpath
			}

			for pI := 0; val != nil && pI < numparts; pI++ {
				part := parts[pI]

				if inj != nil && part == "$KEY" {
					part = inj.Key
				} else if inj != nil && strings.HasPrefix(part, "$GET:") {
					// $GET:path$ -> get store value, use as path part
					subpath := part[5 : len(part)-1]
					result := GetPath(src, subpath)
					part = Stringify(result)
				} else if inj != nil && strings.HasPrefix(part, "$REF:") {
					// $REF:refpath$ -> get spec value, use as path part
					subpath := part[5 : len(part)-1]
					specVal := GetProp(store, S_DSPEC)
					if specVal != nil {
						result := GetPath(specVal, subpath)
						part = Stringify(result)
					}
				} else if inj != nil && strings.HasPrefix(part, "$META:") {
					// $META:metapath$ -> get meta value, use as path part
					subpath := part[6 : len(part)-1]
					result := GetPath(inj.Meta, subpath)
					part = Stringify(result)
				}

				// $$ escapes $
				part = strings.ReplaceAll(part, "$$", "$")

				if S_MT == part {
					ascends := 0
					for 1+pI < numparts && S_MT == parts[1+pI] {
						ascends++
						pI++
					}

					if inj != nil && 0 < ascends {
						if pI == numparts-1 {
							ascends--
						}

						if 0 == ascends {
							val = dparent
						} else {
							// Build fullpath from dpath + remaining parts
							cutLen := len(dpath) - ascends
							if cutLen < 0 {
								cutLen = 0
							}
							fullpath := make([]string, 0)
							fullpath = append(fullpath, dpath[:cutLen]...)
							if pI+1 < numparts {
								fullpath = append(fullpath, parts[pI+1:]...)
							}

							if ascends <= len(dpath) {
								val = GetPath(store, fullpath)
							} else {
								val = nil
							}
							break
						}
					} else {
						val = dparent
					}
				} else {
					val = GetProp(val, part)
				}
			}
		}
	}

	if nil != inj && inj.Handler != nil {
		ref := Pathify(path)
		val = inj.Handler(inj, val, &ref, store)
	}

	return val
}

// Set a value at a path inside a store. Missing intermediate path
// parts are created (maps for string keys, lists for numeric keys).
// String paths are split on ".". If val is the DELETE sentinel,
// the final key is deleted instead of set.
func SetPath(store any, path any, val any, injdefs ...map[string]any) any {
	if IsCondensed(store) {
		panic(errCondensedImmutable)
	}

	pathType := Typify(path)

	var parts []any
	if 0 < (T_list & pathType) {
		parts = _listify(path)
	} else if 0 < (T_string & pathType) {
		splitParts := strings.Split(_plain(path).(string), S_DT)
		parts = make([]any, len(splitParts))
		for i, s := range splitParts {
			parts[i] = s
		}
	} else if 0 < (T_number & pathType) {
		parts = []any{path}
	} else {
		return nil
	}

	var base any
	if len(injdefs) > 0 && injdefs[0] != nil {
		base = GetProp(injdefs[0], S_base)
	}

	numparts := len(parts)

	// The nodes above parent on the path, and the key that leads down from each.
	var holders []any
	var keys []any

	parent := store
	if HasKey(store, base) {
		parent = GetProp(store, base)
		holders = []any{store}
		keys = []any{base}
	}

	for pI := 0; pI < numparts-1; pI++ {
		partKey := GetElem(parts, pI)
		nextParent := GetProp(parent, partKey)
		if !IsNode(nextParent) {
			nextPartKey := GetElem(parts, pI+1)
			if 0 < (T_number & Typify(nextPartKey)) {
				nextParent = []any{}
			} else {
				nextParent = map[string]any{}
			}
			slot := _listSlot(parent, partKey)
			parent = _keepList(holders, keys, parent, SetProp(parent, partKey, nextParent))
			partKey = slot
		}
		holders = append(holders, parent)
		keys = append(keys, partKey)
		parent = nextParent
	}

	lastKey := GetElem(parts, -1)
	if val == DELETE {
		return _keepList(holders, keys, parent, DelProp(parent, lastKey))
	}
	return _keepList(holders, keys, parent, SetProp(parent, lastKey, val))
}

// The index where SetProp puts a value written to list under key.
func _listSlot(list any, key any) any {
	ki, ok := _listkey(key)
	if !ok || !IsList(list) {
		return key
	}
	return max(0, min(ki, Size(list)))
}

// A write to a slice can return a new slice, so it goes back into the holder,
// and on up the path while each holder is a slice in turn.
func _keepList(holders []any, keys []any, list any, written any) any {
	out := written
	for i := len(holders) - 1; 0 <= i && IsList(list); i-- {
		list = holders[i]
		written = _writeBack(list, keys[i], written)
		holders[i] = written
	}
	return out
}

// A map slot that already holds the list takes the grown slice directly:
// SetProp refuses some keys GetProp reads, such as "".
func _writeBack(holder any, key any, val any) any {
	if m, ok := holder.(map[string]any); ok {
		if ks, ok := _keystr(key); ok {
			if _, has := m[ks]; has {
				m[ks] = val
				return m
			}
		}
	}
	return SetProp(holder, key, val)
}

func _injectStr(
	val string,
	store any,
	inj *Injection,
) any {
	if val == S_MT {
		return S_MT
	}

	fullRe := regexp.MustCompile("^`(\\$[A-Z]+|[^`]*)[0-9]*`$")
	matches := fullRe.FindStringSubmatch(val)

	// Full string of the val is an injection.
	if matches != nil {
		if nil != inj {
			inj.Full = true
		}
		pathref := matches[1]

		// Special escapes inside injection.
		if len(pathref) > 3 {
			pathref = strings.ReplaceAll(pathref, "$BT", S_BT)
			pathref = strings.ReplaceAll(pathref, "$DS", S_DS)
		}

		// Get the extracted path reference.
		out := GetPath(store, pathref, inj)

		return out
	}

	// Check for injections within the string.
	partialRe := regexp.MustCompile("`([^`]+)`")
	out := partialRe.ReplaceAllStringFunc(val, func(m string) string {
		ref := strings.Trim(m, "`")

		// Special escapes inside injection.
		if 3 < len(ref) {
			ref = strings.ReplaceAll(ref, "$BT", S_BT)
			ref = strings.ReplaceAll(ref, "$DS", S_DS)
		}
		if nil != inj {
			inj.Full = false
		}
		found := GetPath(store, ref, inj)

		if nil == found {
			return S_MT
		}
		switch fv := found.(type) {
		case map[string]any, []any:
			b, _ := json.Marshal(fv)
			return string(b)
		case *ListRef[any]:
			b, _ := json.Marshal(fv.List)
			return string(b)
		default:
			return _stringifyValue(found)
		}
	})

	// Also call the inj handler on the entire string, providing the
	// option for custom injection.
	if nil != inj && IsFunc(inj.Handler) {
		inj.Full = true
		result := inj.Handler(inj, out, &val, store)
		if s, ok := result.(string); ok {
			out = s
		} else {
			out = fmt.Sprint(result)
		}
	}

	return out
}

func Inject(
	val any,
	store any,
	injdefs ...*Injection,
) any {
	var inj *Injection
	if len(injdefs) > 0 {
		inj = injdefs[0]
	}
	valType := Typify(val)

	// Create inj if at root of injection. The input value is placed
	// inside a virtual parent holder to simplify edge cases.
	if inj == nil || inj.Mode == 0 {
		parent := map[string]any{
			S_DTOP: val,
		}

		newInj := &Injection{
			Mode:    M_VAL,
			Full:    false,
			KeyI:    0,
			Keys:    &ListRef[string]{List: []string{S_DTOP}},
			Key:     S_DTOP,
			Val:     val,
			Parent:  parent,
			Path:    &ListRef[string]{List: []string{S_DTOP}},
			Nodes:   &ListRef[any]{List: []any{parent}},
			Handler: injectHandler,
			Base:    S_DTOP,
			Modify:  nil,
			Errs:    GetProp(store, S_DERRS, ListRefCreate[any]()).(*ListRef[any]),
			Meta:    make(map[string]any),
			Dparent: store,
			Dpath:   []string{S_DTOP},
		}
		newInj.Meta["__d"] = 0

		if inj != nil {
			// Partial init provided (like TS injdef)
			if inj.Modify != nil {
				newInj.Modify = inj.Modify
			}
			if inj.Extra != nil {
				newInj.Extra = inj.Extra
			}
			if inj.Meta != nil {
				newInj.Meta = inj.Meta
			}
			if inj.Handler != nil {
				newInj.Handler = inj.Handler
			}
			if inj.Errs != nil {
				newInj.Errs = inj.Errs
			}
			if inj.Dparent != nil {
				newInj.Dparent = inj.Dparent
			}
			if inj.Dpath != nil {
				newInj.Dpath = inj.Dpath
			}
		}

		inj = newInj
	}

	inj.descend()

	inj.Named = false

	// Descend into node
	if IsNode(val) {
		childkeys := KeysOf(val)

		// Keys are sorted alphanumerically to ensure determinism.
		// Injection transforms ($FOO) are processed *after* other keys.
		var normalKeys []string
		var transformKeys []string
		for _, k := range childkeys {
			if strings.Contains(k, S_DS) {
				transformKeys = append(transformKeys, k)
			} else {
				normalKeys = append(normalKeys, k)
			}
		}

		sort.Strings(normalKeys)
		sort.Strings(transformKeys)
		nodekeys := append(normalKeys, transformKeys...)
		inj.Named = IsMap(val) && 0 < len(normalKeys)

		nkI := 0
		for nkI < len(nodekeys) {
			nodekey := nodekeys[nkI]

			childinj := inj.child(nkI, nodekeys)
			childinj.Mode = M_KEYPRE

			// Perform the key:pre mode injection on the child key.
			preKey := _injectStr(nodekey, store, childinj)

			// The injection may modify child processing.
			nkI = childinj.KeyI
			nodekeys = childinj.Keys.List
			val = childinj.Parent

			if preKey != nil {
				childval := GetProp(val, preKey)
				childinj.Val = childval
				childinj.Mode = M_VAL

				// Perform the val mode injection on the child value.
				Inject(childval, store, childinj)

				// Perform the key:post mode injection on the child key.
				childinj.Mode = M_KEYPOST
				_injectStr(nodekey, store, childinj)

				// The injection may modify child processing.
				nkI = childinj.KeyI
				nodekeys = childinj.Keys.List
				val = childinj.Parent
			}

			nkI = nkI + 1
		}

		if lr, ok := val.(*ListRef[any]); ok {
			lr.List = slices.DeleteFunc(lr.List, _ishole)
		} else if list, ok := val.([]any); ok && slices.ContainsFunc(list, _ishole) {
			val = slices.DeleteFunc(list, _ishole)
			SetProp(inj.Parent, inj.Key, val)
		}

	} else if 0 < (T_string & valType) {

		// Inject paths into string scalars.
		inj.Mode = M_VAL
		strVal, ok := val.(string)
		if ok {
			val = _injectStr(strVal, store, inj)
			if val != SKIP {
				inj.setval(val)
			}
		}
	}

	// Custom modification
	if nil != inj.Modify && val != SKIP {
		mkey := inj.Key
		mparent := inj.Parent
		mval := GetProp(mparent, mkey)
		if _ishole(mval) {
			mval = nil
		}
		inj.Modify(
			mval,
			mkey,
			mparent,
			inj,
			store,
		)
	}

	inj.Val = val

	rval := GetProp(inj.Parent, S_DTOP)

	return rval
}

// Default inject handler for transforms. If the path resolves to a function,
// call the function passing the injection inj. This is how transforms operate.
var injectHandler Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	out := val
	iscmd := IsFunc(val) && (nil == ref || strings.HasPrefix(*ref, S_DS))

	if iscmd {
		fnih, ok := val.(Injector)

		if ok {
			out = fnih(inj, val, ref, store)
		} else {
			// In Go, as a convenience, allow injection functions that have no arguments.
			fn0, ok := val.(func() any)
			if ok {
				out = fn0()
			}
		}
	} else if M_VAL == inj.Mode && inj.Full {
		// Update parent with value. Ensures references remain in node tree.
		inj.setval(val)
	}

	return out
}

// The transform_* functions are special command inject handlers (see Injector).

// Delete a key from a map or list.
var Transform_DELETE Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	inj.setval(nil)
	return nil
}

// Copy value from source data.
var Transform_COPY Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if !CheckPlacement(M_VAL, "COPY", T_any, inj) {
		return nil
	}

	out := GetProp(inj.Dparent, inj.Key)
	inj.setval(out)

	return out
}

// As a value, inject the key of the parent node.
// As a key, defined the name of the key property in the source object.
var Transform_KEY Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if inj.Mode != M_VAL {
		return nil
	}

	// Key is defined by $KEY meta property.
	keyspec := GetProp(inj.Parent, S_BKEY)
	if keyspec != nil {
		DelProp(inj.Parent, S_BKEY)
		return GetProp(inj.Dparent, keyspec)
	}

	// Key is defined within general purpose $ANNO object.
	anno := GetProp(inj.Parent, S_BANNO)
	pkey := GetProp(anno, S_KEY)
	if pkey != nil {
		return pkey
	}

	// fallback to the second-last path element
	if len(inj.Path.List) >= 2 {
		return inj.Path.List[len(inj.Path.List)-2]
	}

	return nil
}

// Store meta data about a node.  Does nothing itself, just used by
// other injectors, and is removed when called.
var Transform_META Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	DelProp(inj.Parent, S_DMETA)
	return nil
}

// Annotate node. Does nothing itself, just used by other injectors, and is removed when called.
var Transform_ANNO Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	DelProp(inj.Parent, S_BANNO)
	return nil
}

// Merge a list of objects into the current object.
// Must be a key in an object. The value is merged over the current object.
// If the value is an array, the elements are first merged using `merge`.
// If the value is the empty string, merge the top level store.
// Format: { '`$MERGE`': '`source-path`' | ['`source-paths`', ...] }
var Transform_MERGE Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if M_KEYPRE == inj.Mode {
		return inj.Key
	}

	if M_KEYPOST == inj.Mode {
		args := GetProp(inj.Parent, inj.Key)
		if S_MT == args {
			args = []any{GetProp(store, S_DTOP)}
		} else if IsList(args) {
			// do nothing
		} else {
			// wrap in array
			args = []any{args}
		}

		// Remove the $MERGE command from a parent map.
		DelProp(inj.Parent, inj.Key)

		list, ok := _asList(args)
		if !ok {
			return inj.Key
		}

		mergeList := []any{inj.Parent}
		mergeList = append(mergeList, list...)
		mergeList = append(mergeList, Clone(inj.Parent))

		Merge(mergeList)

		return inj.Key
	}

	// Ensures $MERGE is removed from parent list.
	return nil
}

// Convert a node to a list.
// Format: ['`$EACH`', '`source-path-of-node`', child-template]
var Transform_EACH Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	ijname := "EACH"

	if !CheckPlacement(M_VAL, ijname, T_list, inj) {
		return nil
	}

	// Remove remaining keys to avoid spurious processing.
	if inj.Keys != nil && len(inj.Keys.List) > 0 {
		inj.Keys.List = inj.Keys.List[:1]
	}

	// Get arguments: ['`$EACH`', 'source-path', child-template]
	parentList := _listify(inj.Parent)
	var sliced []any
	if len(parentList) > 1 {
		sliced = parentList[1:]
	}
	args := InjectorArgs([]int{T_string, T_any}, sliced)
	if args[0] != nil {
		inj.Errs.Append("$" + ijname + ": " + args[0].(string))
		return nil
	}

	srcpath := args[1].(string)
	child := args[2]

	// Source data.
	srcstore := GetProp(store, inj.Base, store)
	src := GetPath(srcstore, srcpath, inj)
	srctype := Typify(src)

	// Create parallel data structures
	var tcur any
	var tval any

	tkey := ""
	if len(inj.Path.List) >= 2 {
		tkey = inj.Path.List[len(inj.Path.List)-2]
	}
	var target any
	if len(inj.Nodes.List) >= 2 {
		target = inj.Nodes.List[len(inj.Nodes.List)-2]
	}
	if target == nil && len(inj.Nodes.List) > 0 {
		target = inj.Nodes.List[len(inj.Nodes.List)-1]
	}

	// Create clones of the child template for each value of the current source.
	if 0 < (T_list & srctype) {
		srcList := _listify(src)
		newlist := make([]any, len(srcList))
		for i := range srcList {
			newlist[i] = Clone(child)
		}
		tval = newlist
	} else if 0 < (T_map & srctype) {
		srcItems := Items(src)
		newlist := make([]any, len(srcItems))
		for i, item := range srcItems {
			cclone := Clone(child)
			cclone = Merge([]any{
				cclone,
				map[string]any{S_BANNO: map[string]any{S_KEY: item[0]}},
			})
			newlist[i] = cclone
		}
		tval = newlist
	}

	rval := []any{}

	if tval != nil && len(_listify(tval)) > 0 {
		if src != nil {
			srcVals := make([]any, 0)
			if IsMap(src) {
				for _, item := range Items(src) {
					srcVals = append(srcVals, item[1])
				}
			} else {
				srcVals = _listify(src)
			}
			tcur = srcVals
		}

		ckey := ""
		if len(inj.Path.List) >= 2 {
			ckey = inj.Path.List[len(inj.Path.List)-2]
		}

		tpath := make([]string, len(inj.Path.List)-1)
		copy(tpath, inj.Path.List[:len(inj.Path.List)-1])

		dpath := []string{S_DTOP}
		dpath = append(dpath, strings.Split(srcpath, S_DT)...)
		dpath = append(dpath, "$:"+ckey)

		// Parent structure.
		tcur = map[string]any{ckey: tcur}

		if len(tpath) > 1 {
			pkey := S_DTOP
			if len(inj.Path.List) >= 3 {
				pkey = inj.Path.List[len(inj.Path.List)-3]
			}
			tcur = map[string]any{pkey: tcur}
			dpath = append(dpath, "$:"+pkey)
		}

		tinj := inj.child(0, []string{ckey})
		tinj.Path = &ListRef[string]{List: tpath}

		tnodeslist := make([]any, 1)
		copy(tnodeslist, inj.Nodes.List[len(inj.Nodes.List)-1:])
		tinj.Nodes = &ListRef[any]{List: tnodeslist}

		tinj.Parent = tinj.Nodes.List[len(tinj.Nodes.List)-1]
		SetProp(tinj.Parent, ckey, tval)

		tinj.Val = tval
		tinj.Dpath = dpath
		tinj.Dparent = tcur

		Inject(tval, store, tinj)
		rval = _listify(tinj.Val)
	}

	SetProp(target, tkey, rval)

	if len(rval) > 0 {
		return rval[0]
	}
	return nil
}

var Transform_PACK Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	ijname := "EACH" // TS uses EACH for checkPlacement name

	if !CheckPlacement(M_KEYPRE, ijname, T_map, inj) {
		return nil
	}

	// Get arguments.
	args := GetProp(inj.Parent, inj.Key)
	argsList := _listify(args)
	injArgs := InjectorArgs([]int{T_string, T_any}, argsList)
	if injArgs[0] != nil {
		inj.Errs.Append("$" + ijname + ": " + injArgs[0].(string))
		return nil
	}

	srcpath := injArgs[1].(string)
	origchildspec := injArgs[2]

	// Find key and target node.
	tkey := ""
	if len(inj.Path.List) >= 2 {
		tkey = inj.Path.List[len(inj.Path.List)-2]
	}
	pathsize := len(inj.Path.List)
	var target any
	if pathsize >= 2 {
		target = inj.Nodes.List[pathsize-2]
	}
	if target == nil {
		target = inj.Nodes.List[pathsize-1]
	}

	// Source data
	srcstore := GetProp(store, inj.Base, store)
	src := GetPath(srcstore, srcpath, inj)

	// Prepare source as a list.
	if !IsList(src) {
		if IsMap(src) {
			srcItems := Items(src)
			srcList := make([]any, len(srcItems))
			for i, item := range srcItems {
				node := item[1]
				if IsMap(node) {
					SetProp(node, S_BANNO, map[string]any{S_KEY: item[0]})
				}
				srcList[i] = node
			}
			src = srcList
		} else {
			return nil
		}
	}

	if src == nil {
		return nil
	}

	// Get keypath.
	keypath := GetProp(origchildspec, S_BKEY)
	childspec := DelProp(origchildspec, S_BKEY)

	child := GetProp(childspec, S_BVAL, childspec)

	// Build parallel target object.
	tval := map[string]any{}
	srclist := _listify(src)

	// Helper to resolve key for a src item at given index
	resolveKey := func(srcItem any, idx int) string {
		if keypath == nil {
			return strconv.Itoa(idx)
		}
		keypathStr, isStr := keypath.(string)
		if !isStr {
			return ""
		}
		if strings.HasPrefix(keypathStr, "`") {
			keyStore := Merge([]any{map[string]any{}, store, map[string]any{S_DTOP: srcItem}})
			keyResult := Inject(keypathStr, keyStore)
			if ks, ok := keyResult.(string); ok {
				return ks
			}
		} else {
			kval := GetPath(srcItem, keypathStr, inj)
			if ks, ok := kval.(string); ok {
				return ks
			}
		}
		return ""
	}

	for i, srcItem := range srclist {
		srcnode := srcItem
		key := resolveKey(srcnode, i)

		if key == "" {
			continue
		}

		tchild := Clone(child)
		tval[key] = tchild

		anno := GetProp(srcnode, S_BANNO)
		if anno == nil {
			if tchildMap, ok := tchild.(map[string]any); ok {
				delete(tchildMap, S_BANNO)
			}
		} else {
			if IsMap(tchild) {
				SetProp(tchild, S_BANNO, anno)
			}
		}
	}

	rval := map[string]any{}

	if !IsEmpty(tval) {
		// Build parallel source object
		tsrc := map[string]any{}
		for i, srcItem := range srclist {
			kn := resolveKey(srcItem, i)
			if kn != "" {
				tsrc[kn] = srcItem
			}
		}

		tpath := make([]string, len(inj.Path.List)-1)
		copy(tpath, inj.Path.List[:len(inj.Path.List)-1])

		ckey := ""
		if len(inj.Path.List) >= 2 {
			ckey = inj.Path.List[len(inj.Path.List)-2]
		}

		dpath := []string{S_DTOP}
		dpath = append(dpath, strings.Split(srcpath, S_DT)...)
		dpath = append(dpath, "$:"+ckey)

		tcur := map[string]any{ckey: tsrc}

		if len(tpath) > 1 {
			pkey := S_DTOP
			if len(inj.Path.List) >= 3 {
				pkey = inj.Path.List[len(inj.Path.List)-3]
			}
			tcur = map[string]any{pkey: tcur}
			dpath = append(dpath, "$:"+pkey)
		}

		tinj := inj.child(0, []string{ckey})
		tinj.Path = &ListRef[string]{List: tpath}

		tnodeslist := make([]any, 1)
		copy(tnodeslist, inj.Nodes.List[len(inj.Nodes.List)-1:])
		tinj.Nodes = &ListRef[any]{List: tnodeslist}

		tinj.Parent = tinj.Nodes.List[len(tinj.Nodes.List)-1]
		tinj.Val = tval

		tinj.Dpath = dpath
		tinj.Dparent = tcur

		Inject(tval, store, tinj)
		if r, ok := tinj.Val.(map[string]any); ok {
			rval = r
		}
	}

	SetProp(target, tkey, rval)

	// Drop transform key.
	return nil
}

var Transform_REF Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if inj.Mode != M_VAL {
		return nil
	}

	// ['`$REF`', 'ref-path']: a relative path starts where this slot is, so .x is a sibling.
	refpath := GetProp(inj.Parent, 1)
	inj.KeyI = len(inj.Keys.List)

	// Spec reference.
	specFn := GetProp(store, S_DSPEC)
	if specFn == nil {
		return nil
	}
	var spec any
	if fn, ok := specFn.(func() any); ok {
		spec = fn()
	} else {
		return nil
	}

	dpath := make([]string, 0)
	if n := len(inj.Path.List); n > 3 {
		dpath = append(dpath, inj.Path.List[1:n-2]...)
	}
	refinj := &Injection{Dpath: dpath, Dparent: GetPath(spec, dpath)}
	refResult := GetPath(spec, refpath, refinj)

	// A chain of references that comes back to a path it has named names nothing.
	seen := []any{refpath}
	for next := refResult; IsList(next) && "`$REF`" == GetProp(next, 0); {
		nextpath := GetProp(next, 1)
		if slices.ContainsFunc(seen, func(p any) bool { return _deepequal(p, nextpath) }) {
			refResult = nil
			break
		}
		seen = append(seen, nextpath)
		next = GetPath(spec, nextpath, refinj)
	}

	hasSubRef := false
	if IsNode(refResult) {
		Walk(refResult, func(k *string, v any, parent any, path []string) any {
			if s, ok := v.(string); ok && s == "`$REF`" {
				hasSubRef = true
			}
			return v
		})
	}

	// A recursive reference stops where the data does.
	tval := GetPath(store, inj.Path.List[:len(inj.Path.List)-1])
	var rval any
	if !hasSubRef || tval != nil {
		// Wrapped as the injected spec is: a list directive rewrites its list in place.
		rval = CloneFlags(refResult, map[string]bool{"wrap": true})
	}

	// The enclosing loop injects the referenced spec in this list's place, so
	// neither this pass nor this element leaves a value for modify to check.
	grandparent := inj.setval(rval, 2)

	if prior := inj.Prior; prior != nil {
		prior.Modify = nil
		if IsList(grandparent) || rval != nil {
			prior.KeyI--
		}
	}

	return SKIP
}

var Transform_APPLY Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	ijname := "APPLY"

	// Skip remaining keys
	if inj.Keys != nil && len(inj.Keys.List) > 0 {
		inj.Keys.List = inj.Keys.List[:1]
	}

	if !CheckPlacement(M_VAL, ijname, T_list, inj) {
		return nil
	}

	parentList := _listify(inj.Parent)
	var sliced []any
	if len(parentList) > 1 {
		sliced = parentList[1:]
	}
	args := InjectorArgs([]int{T_function, T_any}, sliced)

	tkey := ""
	if len(inj.Path.List) >= 2 {
		tkey = inj.Path.List[len(inj.Path.List)-2]
	}
	var target any
	if len(inj.Nodes.List) >= 2 {
		target = inj.Nodes.List[len(inj.Nodes.List)-2]
	}

	if args[0] != nil {
		inj.Errs.Append("$" + ijname + ": " + args[0].(string))
		if target != nil {
			DelProp(target, tkey)
		}
		return nil
	}

	applyFn := args[1]
	child := args[2]

	// Resolve child via injection
	cinj := InjectChild(child, store, inj)
	resolved := cinj.Val

	// Call the apply function
	fn := reflect.ValueOf(applyFn)
	fnType := fn.Type()

	var out any
	switch fnType.NumIn() {
	case 1:
		results := fn.Call([]reflect.Value{reflect.ValueOf(resolved)})
		if len(results) > 0 {
			out = results[0].Interface()
		}
	case 3:
		results := fn.Call([]reflect.Value{
			reflect.ValueOf(resolved),
			reflect.ValueOf(store),
			reflect.ValueOf(cinj),
		})
		if len(results) > 0 {
			out = results[0].Interface()
		}
	default:
		results := fn.Call([]reflect.Value{reflect.ValueOf(resolved)})
		if len(results) > 0 {
			out = results[0].Interface()
		}
	}

	// Set on parent output
	if target != nil {
		SetProp(target, tkey, out)
	}

	return out
}

func InjectChild(child any, store any, inj *Injection) *Injection {
	cinj := inj

	if inj.Prior != nil {
		if inj.Prior.Prior != nil {
			cinj = inj.Prior.Prior.child(inj.Prior.KeyI, inj.Prior.Keys.List)
			cinj.Val = child
			SetProp(cinj.Parent, inj.Prior.Key, child)
		} else {
			cinj = inj.Prior.child(inj.KeyI, inj.Keys.List)
			cinj.Val = child
			SetProp(cinj.Parent, inj.Key, child)
		}
	}

	Inject(child, store, cinj)

	return cinj
}

var Transform_FORMAT Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	// Remove remaining keys to avoid spurious processing.
	if inj.Keys != nil && len(inj.Keys.List) > 0 {
		inj.Keys.List = inj.Keys.List[:1]
	}

	if inj.Mode != M_VAL {
		return nil
	}

	// Get arguments: ['`$FORMAT`', 'name', child].
	name := GetProp(inj.Parent, 1)
	child := GetProp(inj.Parent, 2)

	// Resolve child via injection using injectChild
	cinj := InjectChild(child, store, inj)
	resolved := cinj.Val

	tkey := ""
	if len(inj.Path.List) >= 2 {
		tkey = inj.Path.List[len(inj.Path.List)-2]
	}
	var target any
	if len(inj.Nodes.List) >= 2 {
		target = inj.Nodes.List[len(inj.Nodes.List)-2]
	}
	if target == nil && len(inj.Nodes.List) > 0 {
		target = inj.Nodes.List[len(inj.Nodes.List)-1]
	}

	// Convert nil to "null" string for formatting purposes
	_fmtStr := func(v any) string {
		if v == nil {
			return "null"
		}
		return fmt.Sprint(v)
	}

	// Get formatter
	var formatter func(key *string, val any, parent any, path []string) any

	if IsFunc(name) {
		fn := reflect.ValueOf(name)
		formatter = func(key *string, val any, parent any, path []string) any {
			results := fn.Call([]reflect.Value{
				reflect.ValueOf(key),
				reflect.ValueOf(val),
				reflect.ValueOf(parent),
				reflect.ValueOf(path),
			})
			if len(results) > 0 {
				return results[0].Interface()
			}
			return val
		}
	} else if nameStr, ok := name.(string); ok {
		switch nameStr {
		case "upper":
			formatter = func(_ *string, val any, _ any, _ []string) any {
				if IsNode(val) {
					return val
				}
				return strings.ToUpper(_fmtStr(val))
			}
		case "lower":
			formatter = func(_ *string, val any, _ any, _ []string) any {
				if IsNode(val) {
					return val
				}
				return strings.ToLower(_fmtStr(val))
			}
		case "string":
			formatter = func(_ *string, val any, _ any, _ []string) any {
				if IsNode(val) {
					return val
				}
				return _fmtStr(val)
			}
		case "number":
			formatter = func(_ *string, val any, _ any, _ []string) any {
				if IsNode(val) {
					return val
				}
				switch v := val.(type) {
				case int:
					return v
				case float64:
					return v
				default:
					n := _jsNumber(val)
					if math.IsNaN(n) {
						return 0
					}
					if n == float64(int(n)) {
						return int(n)
					}
					return n
				}
			}
		case "integer":
			formatter = func(_ *string, val any, _ any, _ []string) any {
				if IsNode(val) {
					return val
				}
				switch v := val.(type) {
				case int:
					return v
				case float64:
					return int(v)
				default:
					n := _jsNumber(val)
					if math.IsNaN(n) || math.IsInf(n, 0) {
						return 0
					}
					return int(n)
				}
			}
		case "concat":
			formatter = func(key *string, val any, _ any, _ []string) any {
				if key == nil && IsList(val) {
					parts := []string{}
					list := _listify(val)
					for _, v := range list {
						if IsNode(v) {
							parts = append(parts, "")
						} else {
							parts = append(parts, _fmtStr(v))
						}
					}
					return strings.Join(parts, "")
				}
				return val
			}
		case "identity":
			formatter = func(_ *string, val any, _ any, _ []string) any {
				return val
			}
		default:
			inj.Errs.Append("$FORMAT: unknown format: " + nameStr + ".")
			if target != nil {
				DelProp(target, tkey)
			}
			return nil
		}
	} else {
		inj.Errs.Append("$FORMAT: unknown format: " + Stringify(name) + ".")
		if target != nil {
			DelProp(target, tkey)
		}
		return nil
	}

	out := Walk(resolved, formatter)

	// Set on parent output
	if target != nil {
		SetProp(target, tkey, out)
	}

	return out
}

// ---------------------------------------------------------------------
// Transform function: top-level

func Transform(
	data any, // source data
	spec any, // transform specification
	injdefs ...*Injection,
) (any, error) {
	if len(injdefs) > 0 && injdefs[0] != nil {
		injdef := injdefs[0]

		// A caller-supplied collector means the errors are theirs to
		// inspect, and canonical generates nothing.
		collecterrs := injdef.Errs
		errs := collecterrs
		if nil == errs {
			errs = ListRefCreate[any]()
		}

		out := TransformModifyHandler(
			data,
			spec,
			injdef.Extra,
			injdef.Modify,
			injdef.Handler,
			errs,
			injdef.Meta,
		)

		if nil != collecterrs {
			return out, nil
		}
		return out, generatederr(errs)
	}

	out, errs := transformModifyCore(data, spec, nil, nil)
	return out, generatederr(errs)
}

// generatederr joins collected error strings into the single error canonical
// throws. Nil when nothing was collected.
func generatederr(errs *ListRef[any]) error {
	if nil == errs || 0 == len(errs.List) {
		return nil
	}

	errmsgs := make([]string, len(errs.List))
	for i, e := range errs.List {
		if s, ok := e.(string); ok {
			errmsgs[i] = s
		} else {
			errmsgs[i] = fmt.Sprintf("%v", e)
		}
	}

	return errors.New(strings.Join(errmsgs, " | "))
}

// TransformModifyHandler is like TransformModify but allows a custom handler and injection inj.
func TransformModifyHandler(
	data any,
	spec any,
	extra any,
	modify Modify,
	handler Injector,
	errs *ListRef[any],
	meta map[string]any,
) any {
	// Clone and wrap
	wrapFlags := map[string]bool{"wrap": true}
	origspec := spec
	spec = CloneFlags(spec, wrapFlags)

	// Split extra transforms from extra data
	extraTransforms := map[string]any{}
	extraData := map[string]any{}

	if extra != nil {
		pairs := Items(extra)
		for _, kv := range pairs {
			k, _ := kv[0].(string)
			v := kv[1]
			if strings.HasPrefix(k, S_DS) {
				extraTransforms[k] = v
			} else {
				extraData[k] = v
			}
		}
	}

	// Without extra data the clone is already a private copy, so no merge.
	var dataClone any
	if data == nil {
		dataClone = nil
	} else if 0 == len(extraData) {
		dataClone = CloneFlags(data, wrapFlags)
	} else {
		dataClone = Merge([]any{
			CloneFlags(extraData, wrapFlags),
			CloneFlags(data, wrapFlags),
		})
	}

	// Save original spec for $REF
	_ = origspec

	store := map[string]any{
		S_DTOP:  dataClone,
		S_DSPEC: func() any { return origspec },
		"$BT":   func() any { return S_BT },
		"$DS":   func() any { return S_DS },
		"$WHEN": func() any {
			return time.Now().UTC().Format(time.RFC3339)
		},
		"$DELETE": Transform_DELETE,
		"$COPY":   Transform_COPY,
		"$KEY":    Transform_KEY,
		"$META":   Transform_META,
		"$ANNO":   Transform_ANNO,
		"$MERGE":  Transform_MERGE,
		"$EACH":   Transform_EACH,
		"$PACK":   Transform_PACK,
		"$REF":    Transform_REF,
		"$APPLY":  Transform_APPLY,
		"$FORMAT": Transform_FORMAT,
	}

	for k, v := range extraTransforms {
		store[k] = v
	}

	if errs == nil {
		errs = ListRefCreate[any]()
	}
	store[S_DERRS] = errs

	// Create injection inj with handler
	injState := &Injection{
		Modify:  modify,
		Handler: handler,
		Errs:    errs,
		Meta:    meta,
	}

	out := Inject(spec, store, injState)
	out = CloneFlags(out, map[string]bool{"unwrap": true})
	return out
}

// transformModifyCore is the internal implementation that collects errors.
func transformModifyCore(
	data any,
	spec any,
	extra any,
	modify Modify,
) (any, *ListRef[any]) {

	// Clone and wrap: clone the structures and convert bare lists to ListRefs
	// for reference stability, in a single pass.
	wrapFlags := map[string]bool{"wrap": true}

	// Save original spec for $REF as a separate wrapped clone (not modified by injection)
	origspec := CloneFlags(spec, wrapFlags)
	spec = CloneFlags(spec, wrapFlags)

	// Split extra transforms from extra data
	extraTransforms := map[string]any{}
	extraData := map[string]any{}

	if extra != nil {
		pairs := Items(extra)
		for _, kv := range pairs {
			k, _ := kv[0].(string)
			v := kv[1]
			if strings.HasPrefix(k, S_DS) {
				extraTransforms[k] = v
			} else {
				extraData[k] = v
			}
		}
	}

	// Create empty map if nil
	if data == nil {
		data = map[string]any{}
	}

	// Without extra data the clone is already a private copy, so no merge.
	var dataClone any
	if 0 == len(extraData) {
		dataClone = CloneFlags(data, wrapFlags)
	} else {
		dataClone = Merge([]any{
			CloneFlags(extraData, wrapFlags),
			CloneFlags(data, wrapFlags),
		})
	}

	// Collect errors from transform operations
	errs := ListRefCreate[any]()

	// The injection store with transform functions
	store := map[string]any{
		// Merged data is at $TOP
		S_DTOP: dataClone,

		// Reference to original spec for $REF
		S_DSPEC: func() any { return origspec },

		// Handy escapes
		"$BT": func() any { return S_BT },
		"$DS": func() any { return S_DS },

		// Insert current date/time
		"$WHEN": func() any {
			return time.Now().UTC().Format(time.RFC3339)
		},

		// Built-in transform functions
		"$DELETE": Transform_DELETE,
		"$COPY":   Transform_COPY,
		"$KEY":    Transform_KEY,
		"$META":   Transform_META,
		"$ANNO":   Transform_ANNO,
		"$MERGE":  Transform_MERGE,
		"$EACH":   Transform_EACH,
		"$PACK":   Transform_PACK,
		"$REF":    Transform_REF,
		"$APPLY":  Transform_APPLY,
		"$FORMAT": Transform_FORMAT,
	}

	// Add any extra transforms
	for k, v := range extraTransforms {
		store[k] = v
	}

	// Pass errs via injection inj to avoid Merge converting ListRef to []any
	injState := &Injection{
		Modify: modify,
		Errs:   errs,
	}

	out := Inject(spec, store, injState)

	// Clone output, unwrapping ListRefs back to bare lists.
	out = CloneFlags(out, map[string]bool{"unwrap": true})

	return out, errs
}

func TransformModify(
	data any, // source data
	spec any, // transform specification
	extra any, // extra store
	modify Modify, // optional modify
) any {
	out, _ := transformModifyCore(data, spec, extra, modify)
	return out
}

// TransformCollect is like Transform but also returns collected error strings.
func TransformCollect(
	data any,
	spec any,
) (any, []string) {
	out, errs := transformModifyCore(data, spec, nil, nil)
	errStrs := make([]string, 0, len(errs.List))
	for _, e := range errs.List {
		if s, ok := e.(string); ok {
			errStrs = append(errStrs, s)
		}
	}
	return out, errStrs
}

var validate_STRING Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	out := GetProp(inj.Dparent, inj.Key)
	if nil == out {
		out = _lookup(inj.Dparent, inj.Key)
	}

	t := Typify(out)
	if 0 == (T_string & t) {
		msg := _invalidTypeMsg(inj.Path.List, S_string, Typename(t), denoval(out))
		inj.Errs.Append(msg)
		return _checked(inj, out)
	}

	if S_MT == _plain(out) {
		msg := "Empty string at " + Pathify(inj.Path.List, 1)
		inj.Errs.Append(msg)
	}

	return out
}

var validate_ANY Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	out := GetProp(inj.Dparent, inj.Key)
	if nil == out {
		out = _lookup(inj.Dparent, inj.Key)
	}
	return _checked(inj, out)
}

// Generic type validator: handles $INTEGER, $DECIMAL, $NULL, $NIL, $MAP, $LIST, $INSTANCE
var validate_TYPE Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	if ref == nil {
		return nil
	}

	tname := strings.ToLower((*ref)[1:]) // e.g. "$DECIMAL" → "decimal"

	// Find the type bit from the TYPENAME array
	var typev int
	for i, name := range TYPENAME {
		if name == tname {
			typev = 1 << (31 - i)
			break
		}
	}

	// GetProp reads a missing field as nil, and _lookup tells it from a stored
	// null as NOVAL, which $NULL refuses.
	out := GetProp(inj.Dparent, inj.Key)
	if nil == out {
		out = _lookup(inj.Dparent, inj.Key)
	}
	t := Typify(out)

	// $NIL is absent or null.
	if tname == "nil" && nil == denoval(out) {
		return _checked(inj, out)
	}

	if 0 == (t & typev) {
		msg := _invalidTypeMsg(inj.Path.List, tname, Typename(t), denoval(out))
		inj.Errs.Append(msg)
	}

	return _checked(inj, out)
}

// A checker's result from a _lookup read. setval deletes on nil, so a null
// the data holds is written into the slot here, and inject skips the slot.
func _checked(inj *Injection, out any) any {
	if nil == out && M_VAL == inj.Mode && inj.Full {
		SetProp(inj.Parent, inj.Key, nil)
		return SKIP
	}
	return denoval(out)
}

var validate_CHILD Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	// Map syntax
	if inj.Mode == M_KEYPRE {
		child := GetProp(inj.Parent, inj.Key)

		pkey := inj.Path.List[len(inj.Path.List)-2]
		tval := GetProp(inj.Dparent, pkey)

		if nil == tval {
			tval = map[string]any{}

		} else if !IsMap(tval) {
			// The validation modify reports the mismatch, once.
			return nil
		}

		// For each key in tval, clone the child into parent
		ckeys := _ownkeys(inj, tval)
		for _, ckey := range ckeys {
			SetProp(inj.Parent, ckey, Clone(child))
			inj.Keys.Append(ckey)
		}

		DelProp(inj.Parent, inj.Key)

		return nil
	}

	// List syntax
	if inj.Mode == M_VAL {

		if !IsList(inj.Parent) {
			inj.Errs.Append("Invalid $CHILD as value")
			return nil
		}

		child := GetProp(inj.Parent, 1)
		dparent := inj.Dparent

		// If dparent is nil => empty list default
		if nil == dparent {
			if lr, ok := inj.Parent.(*ListRef[any]); ok {
				lr.List = []any{}
			} else {
				inj.Parent = []any{}
			}
			return nil
		}

		// Not a list: the validation modify reports the mismatch.
		if !IsList(dparent) {
			parentList := _listify(inj.Parent)
			inj.KeyI = len(parentList)
			return dparent
		}

		// Otherwise, dparent is a list => clone child for each element
		currentList := _listify(dparent)
		length := len(currentList)

		// Make a new slice to hold the child clones, sized to length
		newParent := make([]any, length)
		for i := 0; i < length; i++ {
			newParent[i] = Clone(child)
		}

		if lr, ok := inj.Parent.(*ListRef[any]); ok {
			lr.List = newParent
		} else {
			inj.Parent = newParent
		}

		// NOTE: modifying inj! This extends the child value loop in inject
		// to cover every cloned child.
		for ckeyI := len(inj.Keys.List); ckeyI < length; ckeyI++ {
			inj.Keys.Append(StrKey(ckeyI))
		}

		// Restart the child value loop at the first element (the loop
		// increments KeyI on resume) so that the first element is also
		// validated against the child template.
		inj.KeyI = -1

		// SKIP leaves the cloned child template in place at the first
		// element so the resumed loop can validate it.
		return SKIP
	}

	return nil
}

// The members a spec does not name: the map form is a key, the list form a
// tuple's last item. Each places clones of its spec for the loop to check.
var validate_REST Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	if M_KEYPRE == inj.Mode {
		resttm := denoval(_lookup(inj.Parent, inj.Key))
		tval := GetProp(inj.Dparent, inj.Path.List[len(inj.Path.List)-2])

		if IsMap(tval) {
			for _, ckey := range _ownkeys(inj, tval) {
				if !slices.Contains(inj.Keys.List, ckey) {
					SetProp(inj.Parent, ckey, Clone(resttm))
					inj.Keys.Append(ckey)
				}
			}
		}

		inj.setval(nil)
		return nil
	}

	prior := inj.Prior
	if M_VAL != inj.Mode || nil == prior || !IsList(prior.Parent) || 0 != inj.KeyI {
		inj.Errs.Append(_restmsg(inj.Path.List[1:], " must be the last element of an array."))
		return nil
	}

	inj.KeyI = len(inj.Keys.List)
	prior.Modify = nil

	tuple := prior.Parent
	slot, _ := _listkey(prior.Key)
	dlist := prior.Dparent
	numitems := 0
	if IsList(dlist) {
		numitems = Size(dlist)
	}

	if numitems <= slot {
		inj.setval(nil, 2)
		return SKIP
	}

	resttm := denoval(_lookup(inj.Parent, 1))
	for i := slot; i < numitems; i++ {
		SetProp(tuple, i, Clone(resttm))
	}
	for i := len(prior.Keys.List); i < numitems; i++ {
		prior.Keys.Append(StrKey(i))
	}

	prior.KeyI--
	return SKIP
}

func _restmsg(path []string, problem string) string {
	return "The $REST validator at field " + Pathify(path) + problem
}

// The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
// Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
var validate_MATCH Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	path := inj.Path.List

	if M_KEYPRE != inj.Mode {
		inj.Errs.Append(_keyonlymsg("$MATCH", path))
		return nil
	}

	matchtm := _lookup(inj.Parent, inj.Key)
	tval := GetProp(inj.Dparent, path[len(path)-2])
	field := "The $MATCH validator at field " + Pathify(path, 1, 1)

	inj.setval(nil)

	// Patterns name keys, so the map is closed even when they find none.
	inj.Prior.Named = true

	if !IsMap(matchtm) {
		inj.Errs.Append(field + " must be a map of patterns.")
		return nil
	}

	pats := KeysOf(matchtm)
	likes := make([]*regexp.Regexp, 0, len(pats))
	for _, pat := range pats {
		like := _likere(pat)
		if nil == like {
			inj.Errs.Append(field + " has an invalid pattern: " + pat + ".")
			return nil
		}
		likes = append(likes, like)
	}

	if IsMap(tval) {
		for _, ckey := range _ownkeys(inj, tval) {
			if slices.Contains(inj.Keys.List, ckey) {
				continue
			}

			found := []any{}
			for pI, pat := range pats {
				if likes[pI].MatchString(ckey) {
					found = append(found, Clone(_lookup(matchtm, pat)))
				}
			}

			if 0 < len(found) {
				if 1 == len(found) {
					SetProp(inj.Parent, ckey, found[0])
				} else {
					SetProp(inj.Parent, ckey, append([]any{"`$ALL`"}, found...))
				}
				inj.Keys.Append(ckey)
			}
		}
	}

	return nil
}

// Definitions a $REF can name, which the data is never matched against:
// { '`$DEFS`': { name: spec, ... } }.
var validate_DEFS Injector = func(
	inj *Injection,
	_val any,
	ref *string,
	store any,
) any {
	if M_KEYPRE != inj.Mode {
		inj.Errs.Append(_keyonlymsg("$DEFS", inj.Path.List))
		return nil
	}

	inj.setval(nil)
	return nil
}

func _keyonlymsg(name string, path []string) string {
	return "The " + name + " validator at field " + Pathify(path, 1) + " must be a key of a map."
}

// Set after Validate is defined: these validators call Validate.
var validate_NOF Injector
var validate_ALL Injector
var validate_LEN Injector
var validate_RANGE Injector
var validate_LIKE Injector

var validate_KEYS Injector
var validate_CONTAINS Injector
var validate_UNIQUE Injector
var validate_IF Injector

// Forward declaration for validate_EXACT
var validate_EXACT Injector

func init_validate_count() {
	// Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
	// count is an integer, or a map holding min, max or both.
	validate_NOF = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validatecount(inj, store, "$NOF", true)
	}

	// Every spec admits the value: ['`$ALL`', spec, ...].
	validate_ALL = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validatecount(inj, store, "$ALL", false)
	}

	// The value's length is within a bound: ['`$LEN`', bound, spec?], where the
	// bound is as for a $NOF count. A string's length is in code points.
	validate_LEN = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validatebound(inj, store, "$LEN")
	}

	// The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
	// bound holds min or gt, max or lt, or one of each.
	validate_RANGE = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validatebound(inj, store, "$RANGE")
	}

	validate_LIKE = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validatebound(inj, store, "$LIKE")
	}

	// Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
	validate_KEYS = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		path := inj.Path.List

		if M_KEYPRE != inj.Mode {
			inj.Errs.Append(_keyonlymsg("$KEYS", path))
			return nil
		}

		keyspec := denoval(_lookup(inj.Parent, inj.Key))
		tval := GetProp(inj.Dparent, path[len(path)-2])

		if IsMap(tval) {
			for _, ckey := range _ownkeys(inj, tval) {
				if !_admits(ckey, keyspec, inj, store) {
					inj.Errs.Append("Expected key " + ckey +
						" at field " + Pathify(path, 1, 1) +
						" to match " + _specdesc(keyspec) + ".")
				}
			}
		}

		inj.setval(nil)
		return nil
	}

	// The number of a list's items that a spec admits is within a count:
	// ['`$CONTAINS`', count, spec], where the count is as for $NOF.
	validate_CONTAINS = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validateitems(inj, store, "$CONTAINS")
	}

	// No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
	// its map items hold equal values there: ['`$UNIQUE`', key].
	validate_UNIQUE = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		return _validateitems(inj, store, "$UNIQUE")
	}

	// The spec a condition picks: ['`$IF`', cond, then, else?], then when the
	// condition admits the value. The condition is read as a select query is.
	validate_IF = func(
		inj *Injection,
		_val any,
		ref *string,
		store any,
	) any {
		if M_VAL != inj.Mode {
			return nil
		}

		if !IsList(inj.Parent) || 0 != inj.KeyI {
			inj.Errs.Append("The $IF validator at field " +
				Pathify(inj.Path.List, 1, 1) +
				" must be the first element of an array.")
			return nil
		}

		cval := _slotval(inj)
		prior := inj.Prior
		nargs := Size(inj.Parent) - 1

		inj.KeyI = len(inj.Keys.List)

		if nargs < 2 || 3 < nargs {
			_setslot(inj, cval)
			inj.Errs.Append("The $IF validator at field " +
				Pathify(inj.Path.List, 1, 1) +
				" must have a condition, a spec, and at most one other spec.")
			return SKIP
		}

		admitted := _admitsquery(cval, denoval(_lookup(inj.Parent, 1)), inj, store)

		// Without an else, a value the condition refuses stands as it is.
		if !admitted && 2 == nargs {
			_setslot(inj, cval)
			return SKIP
		}

		branchI := 3
		if admitted {
			branchI = 2
		}
		branch := CloneFlags(denoval(_lookup(inj.Parent, branchI)), map[string]bool{"wrap": true})

		// The branch takes this list's place and is validated there. Neither this
		// pass nor this element leaves a value for modify to check.
		prior.Modify = nil

		if nil == prior.Prior {
			// A root has no enclosing loop to inject the branch, so validate it here.
			vstore, _ := Merge([]any{map[string]any{}, store}, 1).(map[string]any)
			if nil == vstore {
				vstore = map[string]any{}
			}
			vstore[S_DTOP] = cval
			if nil != inj.Meta {
				vstore["meta"] = inj.Meta
			}
			out, _ := Validate(cval, branch, &Injection{Extra: vstore, Errs: inj.Errs})
			_setslot(inj, out)
		} else {
			_setslot(inj, branch)
			prior.KeyI--
		}

		return SKIP
	}
}

func init_validate_EXACT() {
	validate_EXACT = func(
		inj *Injection,
		_val any,
		ref *string,
		_store any,
	) any {
		// Only operate in "val mode" (list mode).
		if inj.Mode == M_VAL {
			if !IsList(inj.Parent) || inj.KeyI != 0 {
				inj.Errs.Append("The $EXACT validator at field " +
					Pathify(inj.Path.List, 1, 1) +
					" must be the first element of an array.")
				return nil
			}

			cval := _slotval(inj)

			inj.KeyI = len(inj.Keys.List)

			// Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
			_setslot(inj, cval)

			inj.Path.List = inj.Path.List[:len(inj.Path.List)-1]

			tvals := Slice(inj.Parent, 1).([]any)
			if len(tvals) == 0 {
				inj.Errs.Append("The $EXACT validator at field " +
					Pathify(inj.Path.List, 1, 1) +
					" must have at least one argument.")
				return SKIP
			}

			for _, tval := range tvals {
				if _deepequal(tval, cval) {
					return SKIP
				}
			}

			prefix := ""
			if len(inj.Path.List) <= 1 {
				prefix = "value "
			}

			oneOf := ""
			if len(tvals) > 1 {
				oneOf = "one of "
			}

			found := denoval(cval)
			msg := _invalidTypeMsg(
				inj.Path.List,
				prefix+"exactly equal to "+oneOf+_valdesc(tvals),
				Typename(Typify(found)),
				found,
				"V0110",
			)
			inj.Errs.Append(msg)

			return SKIP
		} else {
			DelProp(inj.Parent, inj.Key)
		}

		return nil
	}
}

// The counting list directives. Without a count, every spec has to admit.
func _validatecount(inj *Injection, store any, name string, counted bool) any {
	if M_VAL != inj.Mode {
		return nil
	}

	if !IsList(inj.Parent) || 0 != inj.KeyI {
		inj.Errs.Append("The " + name + " validator at field " +
			Pathify(inj.Path.List, 1, 1) +
			" must be the first element of an array.")
		return nil
	}

	cval := _slotval(inj)

	inj.KeyI = len(inj.Keys.List)

	// Replace the directive's list with the data value. Each return is SKIP, so
	// that inject leaves the detached list alone and validates nothing in it.
	_setslot(inj, cval)

	inj.Path.List = inj.Path.List[:len(inj.Path.List)-1]

	var count any = NOVAL
	argsfrom := 1
	if counted {
		count = _lookup(inj.Parent, 1)
		argsfrom = 2
	}
	tvals := Slice(inj.Parent, argsfrom).([]any)
	numtvals := len(tvals)
	field := "The " + name + " validator at field " + Pathify(inj.Path.List, 1)

	if 0 == numtvals {
		if counted {
			inj.Errs.Append(field + " must have a count and at least one argument.")
		} else {
			inj.Errs.Append(field + " must have at least one argument.")
		}
		return SKIP
	}

	lo, hi, countdesc := numtvals, numtvals, "all"
	if counted {
		lo, hi, countdesc = _nofcount(count, numtvals)
	}

	if "" == countdesc {
		inj.Errs.Append(field + " has an invalid count: " + Stringify(denoval(count)) + ".")
		return SKIP
	}

	admitted := 0
	for tI := 0; tI < numtvals; tI++ {
		left := numtvals - tI

		// Stop once the specs left cannot change the verdict.
		if hi < admitted || admitted+left < lo || (lo <= admitted && admitted+left <= hi) {
			break
		}

		if _admits(cval, tvals[tI], inj, store) {
			admitted++
		}
	}

	if admitted < lo || hi < admitted {
		found := denoval(cval)
		inj.Errs.Append(_invalidTypeMsg(
			inj.Path.List,
			countdesc+" of "+_valdesc(tvals),
			Typename(Typify(found)),
			found,
			"V0310",
		))
	}

	return SKIP
}

// The bounding list directives: a bound or pattern, then at most one spec that also admits.
func _validatebound(inj *Injection, store any, name string) any {
	if M_VAL != inj.Mode {
		return nil
	}

	if !IsList(inj.Parent) || 0 != inj.KeyI {
		inj.Errs.Append("The " + name + " validator at field " +
			Pathify(inj.Path.List, 1, 1) +
			" must be the first element of an array.")
		return nil
	}

	cval := _slotval(inj)

	inj.KeyI = len(inj.Keys.List)

	// As for the counting directives: SKIP keeps inject off the detached list.
	_setslot(inj, cval)

	inj.Path.List = inj.Path.List[:len(inj.Path.List)-1]

	field := "The " + name + " validator at field " + Pathify(inj.Path.List, 1)
	nargs := Size(inj.Parent) - 1
	islen := "$LEN" == name
	islike := "$LIKE" == name
	argname := "bound"
	if islike {
		argname = "pattern"
	}

	if nargs < 1 || 2 < nargs {
		inj.Errs.Append(field + " must have a " + argname + " and at most one spec.")
		return SKIP
	}

	bound := _lookup(inj.Parent, 1)
	pattern, _ := _plain(bound).(string)
	lo, hi, desc := 0, 0, ""
	if islen {
		lo, hi, desc = _lenbound(bound)
	} else if !islike {
		desc = _rangedesc(bound)
	} else if nil != _likere(bound) {
		desc = "like /" + pattern + "/"
	}

	if "" == desc {
		inj.Errs.Append(field + " has an invalid " + argname + ": " + Stringify(denoval(bound)) + ".")
		return SKIP
	}

	found := denoval(cval)
	ctypename := Typename(Typify(found))

	if 2 == nargs {
		spec := _lookup(inj.Parent, 2)
		if !_admits(cval, spec, inj, store) {
			inj.Errs.Append(_invalidTypeMsg(inj.Path.List, _valdesc([]any{spec}), ctypename, found, "V0410"))
			return SKIP
		}
	}

	needtype, needbits := S_number, T_number
	if islen {
		needtype, needbits = "string, list or map", T_string|T_list|T_map
	} else if islike {
		needtype, needbits = S_string, T_string
	}

	if 0 == (needbits & Typify(cval)) {
		inj.Errs.Append(_invalidTypeMsg(inj.Path.List, needtype, ctypename, found, "V0420"))
		return SKIP
	}

	inbound := false
	if islen {
		length := Size(cval)
		if IsMap(cval) {
			length = len(_ownkeys(inj, cval))
		}
		if s, ok := _plain(cval).(string); ok {
			length = utf8.RuneCountInString(s)
		}
		inbound = lo <= length && (-1 == hi || length <= hi)
	} else if islike {
		inbound = ReTest(pattern, _plain(cval).(string))
	} else {
		inbound = _inrange(bound, cval)
	}

	if !inbound {
		prefix := ""
		if len(inj.Path.List) <= 1 {
			prefix = "value "
		}
		inj.Errs.Append(_invalidTypeMsg(inj.Path.List, prefix+desc, ctypename, found, "V0430"))
	}

	return SKIP
}

// The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
// which are "" when the bound is invalid.
func _lenbound(bound any) (int, int, string) {
	lo, hi, countdesc := _nofcount(bound, -1)

	if "" == countdesc {
		return 0, 0, ""
	}

	desc := ""
	if lo == hi {
		desc = strconv.Itoa(lo)
	} else if -1 == hi {
		desc = "at least " + strconv.Itoa(lo)
	} else if 0 == lo {
		desc = "at most " + strconv.Itoa(hi)
	} else {
		desc = strconv.Itoa(lo) + " to " + strconv.Itoa(hi)
	}

	return lo, hi, "of length " + desc
}

// A $LIKE pattern compiled by the port's own regex engine; nil unless it
// compiles. ReCompile panics on a pattern regexp refuses.
func _likere(pattern any) (like *regexp.Regexp) {
	s, ok := _plain(pattern).(string)
	if !ok {
		return nil
	}
	defer func() {
		if nil != recover() {
			like = nil
		}
	}()
	return ReCompile(s)
}

// The words for a $RANGE bound, which are "" when the bound is invalid.
func _rangedesc(bound any) string {
	if !IsMap(bound) {
		return ""
	}

	cmin := _lookup(bound, "min")
	cmax := _lookup(bound, "max")
	gt := _lookup(bound, "gt")
	lt := _lookup(bound, "lt")

	lower := cmin
	if NOVAL == cmin {
		lower = gt
	}
	upper := cmax
	if NOVAL == cmax {
		upper = lt
	}

	numkeys := 0
	for _, n := range []any{cmin, cmax, gt, lt} {
		if NOVAL != n {
			if 0 == (T_number & Typify(n)) {
				return ""
			}
			numkeys++
		}
	}

	lowerf, _ := _toFloat64(lower)
	upperf, _ := _toFloat64(upper)

	valid := 0 < Size(bound) &&
		Size(bound) == numkeys &&
		(NOVAL == cmin || NOVAL == gt) &&
		(NOVAL == cmax || NOVAL == lt) &&
		(NOVAL == lower || NOVAL == upper || lowerf <= upperf)

	if !valid {
		return ""
	}

	parts := []string{}
	if NOVAL != cmin {
		parts = append(parts, "at least "+Stringify(cmin))
	} else if NOVAL != gt {
		parts = append(parts, "greater than "+Stringify(gt))
	}
	if NOVAL != cmax {
		parts = append(parts, "at most "+Stringify(cmax))
	} else if NOVAL != lt {
		parts = append(parts, "less than "+Stringify(lt))
	}

	return strings.Join(parts, " and ")
}

// A number within a valid $RANGE bound.
func _inrange(bound any, val any) bool {
	against := func(key string, absent int) int {
		limit := _lookup(bound, key)
		if _, err := _toFloat64(limit); nil != err {
			return absent
		}
		return _numcmp(val, limit)
	}

	return 0 <= against("min", 0) && against("max", 0) <= 0 &&
		0 < against("gt", 1) && against("lt", -1) < 0
}

// A spec as an error message shows it.
func _specdesc(spec any) string {
	return _valdesc([]any{spec})
}

// The list directives that read a list's items.
func _validateitems(inj *Injection, store any, name string) any {
	if M_VAL != inj.Mode {
		return nil
	}

	if !IsList(inj.Parent) || 0 != inj.KeyI {
		inj.Errs.Append("The " + name + " validator at field " +
			Pathify(inj.Path.List, 1, 1) +
			" must be the first element of an array.")
		return nil
	}

	cval := _slotval(inj)

	inj.KeyI = len(inj.Keys.List)

	// As for the counting directives: SKIP keeps inject off the detached list.
	_setslot(inj, cval)

	inj.Path.List = inj.Path.List[:len(inj.Path.List)-1]

	field := "The " + name + " validator at field " + Pathify(inj.Path.List, 1)
	nargs := Size(inj.Parent) - 1
	contains := "$CONTAINS" == name

	if contains && 2 != nargs {
		inj.Errs.Append(field + " must have a count and one spec.")
		return SKIP
	} else if !contains && 1 < nargs {
		inj.Errs.Append(field + " must have at most one key.")
		return SKIP
	}

	arg := _lookup(inj.Parent, 1)
	items, _ := _asList(cval)
	numitems := len(items)
	lo, hi, countdesc := 0, 0, ""
	validarg := false
	argname := "key"
	if contains {
		lo, hi, countdesc = _nofcount(arg, numitems)
		validarg = "" != countdesc
		argname = "count"
	} else {
		skey, isstr := arg.(string)
		validarg = 0 == nargs || (isstr && S_MT != skey)
	}

	if !validarg {
		inj.Errs.Append(field + " has an invalid " + argname + ": " + Stringify(denoval(arg)) + ".")
		return SKIP
	}

	found := denoval(cval)
	if !IsList(cval) {
		inj.Errs.Append(_invalidTypeMsg(inj.Path.List, S_list, Typename(Typify(found)), found, "V0510"))
		return SKIP
	}

	if contains {
		tval := denoval(_lookup(inj.Parent, 2))

		admitted := 0
		for iI := 0; iI < numitems; iI++ {
			left := numitems - iI

			// Stop once the items left cannot change the verdict.
			if hi < admitted || admitted+left < lo || (lo <= admitted && admitted+left <= hi) {
				break
			}

			if _admits(items[iI], tval, inj, store) {
				admitted++
			}
		}

		if admitted < lo || hi < admitted {
			needtype := "a list containing " + countdesc + " of " + _specdesc(tval)
			inj.Errs.Append(_invalidTypeMsg(inj.Path.List, needtype, Typename(Typify(found)), found, "V0520"))
		}

		return SKIP
	}

	// The values to compare, and the item each came from. With a key, an item
	// that lacks it is not compared.
	ukey, _ := arg.(string)
	uvals := []any{}
	uitems := []int{}
	for iI, item := range items {
		if 0 == nargs {
			uvals = append(uvals, item)
			uitems = append(uitems, iI)
		} else if !IsMap(item) {
			ipath := append(append(make([]string, 0, len(inj.Path.List)+1), inj.Path.List...), StrKey(iI))
			inj.Errs.Append(_invalidTypeMsg(ipath, S_map, Typename(Typify(item)), item, "V0610"))
		} else if uval := _lookup(item, ukey); NOVAL != uval {
			uvals = append(uvals, uval)
			uitems = append(uitems, iI)
		}
	}

	for bI := 1; bI < len(uvals); bI++ {
		for aI := 0; aI < bI; aI++ {
			if _deepequal(uvals[aI], uvals[bI]) {
				what := ukey
				if 0 == nargs {
					what = "items"
				}
				inj.Errs.Append("Expected unique " + what +
					" at field " + Pathify(inj.Path.List, 1) +
					", but " + strconv.Itoa(uitems[aI]) +
					" and " + strconv.Itoa(uitems[bI]) +
					" are both: " + Stringify(uvals[bI]) + ".")
				return SKIP
			}
		}
	}

	return SKIP
}

func makeValidation(exact bool) Modify {
	return func(
		val any,
		key any,
		parent any,
		inj *Injection,
		_store any,
	) {
		if inj == nil {
			return
		}

		if val == SKIP {
			return
		}

		// Current val to verify — use dparent from injection inj.
		cval := GetProp(inj.Dparent, key)
		if !exact && cval == nil {
			return
		}

		pval := val
		ptype := Typify(pval)

		// Skip only a whole command: any other text that holds a $ is compared.
		if strVal, ok := pval.(string); ok && reCommandFull.MatchString(strVal) {
			return
		}

		ctype := Typify(cval)

		// Type mismatch.
		if ptype != ctype && pval != nil {
			inj.Errs.Append(_invalidTypeMsg(inj.Path.List, Typename(ptype), Typename(ctype), cval))
			return
		}

		if IsMap(cval) {
			if !IsMap(val) {
				var errType string
				if IsList(val) {
					errType = S_array
				} else {
					errType = Typename(ptype)
				}
				inj.Errs.Append(_invalidTypeMsg(inj.Path.List, errType, Typename(ctype), cval))
				return
			}

			ckeys := _ownkeys(inj, cval)
			pkeys := KeysOf(pval)

			// Only a spec written as {} is open, even if named keys resolved away.
			if (len(pkeys) > 0 || inj.Named) && GetProp(pval, "`$OPEN`") != true {
				// Literal presence: the shape DECLARES ckey even when its value
				// is nil. Canonical uses `NONE === _lookup`; HasKey is Group A
				// (value-based) and would drop records with a nil field from an
				// open ($AND) select. Test map key presence on the shape (pval).
				badkeys := []string{}
				pvalMap, pvalIsMap := pval.(map[string]any)
				for _, ckey := range ckeys {
					_, present := pvalMap[ckey]
					if !pvalIsMap || !present {
						badkeys = append(badkeys, ckey)
					}
				}

				// Closed object, so reject extra keys not in shape.
				if len(badkeys) > 0 {
					inj.Errs.Append("Unexpected keys at field " + Pathify(inj.Path.List, 1) +
						": " + strings.Join(badkeys, ", "))
				}
			} else {
				// Object is open, so merge in extra keys.
				Merge([]any{pval, cval})
				if IsNode(pval) {
					DelProp(pval, "`$OPEN`")
				}
			}
		} else if IsList(cval) {
			if !IsList(val) {
				inj.Errs.Append(_invalidTypeMsg(inj.Path.List, Typename(ptype), Typename(ctype), cval))
			} else if 0 < Size(pval) {
				// Closed list, so reject items past the end of the shape.
				badkeys := []string{}
				for i := Size(pval); i < Size(cval); i++ {
					badkeys = append(badkeys, StrKey(i))
				}
				if len(badkeys) > 0 {
					inj.Errs.Append("Unexpected keys at field " + Pathify(inj.Path.List, 1) +
						": " + strings.Join(badkeys, ", "))
				}
			} else {
				// Empty spec list [] means list can be open (any items).
				Merge([]any{pval, cval})
			}
		} else if exact {
			// Select needs exact matches for scalar values.
			if !_deepequal(cval, pval) {
				pathmsg := ""
				if len(inj.Path.List) > 1 {
					pathmsg = "at field " + Pathify(inj.Path.List, 1) + ": "
				}
				inj.Errs.Append("Value " + pathmsg + fmt.Sprintf("%v", cval) +
					" should equal " + fmt.Sprintf("%v", pval) + ".")
			}
		} else {
			// Spec value was a default, copy over data
			SetProp(parent, key, cval)
		}
	}
}

// Default validation modify (non-exact mode).
var validation Modify = makeValidation(false)

// _validatehandler processes meta path operators in validation.
var _validatehandler Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	var out any

	refStr := ""
	if ref != nil {
		refStr = *ref
	}

	// Only a value's reference in backticks leads to metadata: a plain text is its own ref.
	var m []string
	if inj.Mode == M_VAL && inj.Val != refStr {
		m = reMetaPath.FindStringSubmatch(refStr)
	}
	ismetapath := m != nil

	if ismetapath {
		if m[2] == "=" {
			inj.setval([]any{S_BEXACT, val})
		} else {
			inj.setval(val)
		}
		inj.KeyI = -1
		out = SKIP
	} else {
		out = injectHandler(inj, val, ref, store)
	}

	return out
}

func Validate(
	data any, // The input data
	spec any, // The shape specification
	injdefs ...*Injection,
) (any, error) {
	var extra map[string]any
	var collecterrs *ListRef[any]
	if len(injdefs) > 0 && injdefs[0] != nil {
		if e, ok := injdefs[0].Extra.(map[string]any); ok {
			extra = e
		}
		collecterrs = injdefs[0].Errs
	}

	// Use the provided error collection or create a new one
	errs := collecterrs
	if nil == errs {
		errs = ListRefCreate[any]()
	}

	// Initialize the validators that call Validate if not already initialized.
	// This avoids a circular reference error.
	if validate_NOF == nil {
		init_validate_count()
	}

	// Initialize validate_EXACT if not already initialized.
	if validate_EXACT == nil {
		init_validate_EXACT()
	}

	// Create the store with validation commands
	store := map[string]any{
		// Remove the transform commands
		"$DELETE": nil,
		"$COPY":   nil,
		"$KEY":    nil,
		"$META":   nil,
		"$MERGE":  nil,
		"$EACH":   nil,
		"$PACK":   nil,

		// Add validation commands
		"$STRING":   validate_STRING,
		"$NUMBER":   validate_TYPE,
		"$INTEGER":  validate_TYPE,
		"$DECIMAL":  validate_TYPE,
		"$BOOLEAN":  validate_TYPE,
		"$NULL":     validate_TYPE,
		"$NIL":      validate_TYPE,
		"$MAP":      validate_TYPE,
		"$LIST":     validate_TYPE,
		"$FUNCTION": validate_TYPE,
		"$INSTANCE": validate_TYPE,
		"$ANY":      validate_ANY,
		"$CHILD":    validate_CHILD,
		"$EXACT":    validate_EXACT,
		"$NOF":      validate_NOF,
		"$ALL":      validate_ALL,
		"$LEN":      validate_LEN,
		"$RANGE":    validate_RANGE,
		"$LIKE":     validate_LIKE,
		"$REST":     validate_REST,
		"$KEYS":     validate_KEYS,
		"$MATCH":    validate_MATCH,
		"$CONTAINS": validate_CONTAINS,
		"$UNIQUE":   validate_UNIQUE,
		"$IF":       validate_IF,
		"$DEFS":     validate_DEFS,
	}

	// Add any extra validation commands
	for k, fn := range extra {
		store[k] = fn
	}

	// A special top level value to collect errors
	store["$ERRS"] = errs

	// Set up meta with exact mode.
	meta := map[string]any{}
	if extra != nil {
		if metaVal, ok := extra["meta"]; ok {
			if metaMap, ok := metaVal.(map[string]any); ok {
				meta = metaMap
			}
			delete(store, "meta")
		}
	}
	if _, ok := meta[S_BEXACT]; !ok {
		meta[S_BEXACT] = false
	}

	// Check if exact mode is requested via meta.
	validationFn := validation
	exactVal, _ := meta[S_BEXACT].(bool)
	if exactVal {
		validationFn = makeValidation(true)
	}

	// A spec that names an unknown checker validates nothing.
	numerrs := len(errs.List)
	_checknames(spec, store, []string{}, errs, false)

	var out any
	if numerrs < len(errs.List) {
		out = Clone(data)
	} else {
		out = TransformModifyHandler(data, spec, store, validationFn, _validatehandler, errs, meta)
	}

	var err error
	generr := 0 < len(errs.List) && collecterrs == nil
	if generr {
		// Join error messages
		errmsgs := make([]string, len(errs.List))
		for i, e := range errs.List {
			if s, ok := e.(string); ok {
				errmsgs[i] = s
			} else {
				errmsgs[i] = fmt.Sprintf("%v", e)
			}
		}
		err = fmt.Errorf("Invalid data: %s", strings.Join(errmsgs, " | "))
	}

	return out, err
}

// Mode names for injection modes.
var MODENAME = map[int]string{
	M_VAL:     "val",
	M_KEYPRE:  "key:pre",
	M_KEYPOST: "key:post",
}

// Placement names for injection modes.
var PLACEMENT = map[int]string{
	M_VAL:     "value",
	M_KEYPRE:  S_key,
	M_KEYPOST: S_key,
}

// Validate that an injector is placed in a valid mode and parent type.
func CheckPlacement(modes int, ijname string, parentTypes int, inj *Injection) bool {
	if 0 == (modes & inj.Mode) {
		allModes := []int{M_KEYPRE, M_KEYPOST, M_VAL}
		expected := []string{}
		for _, m := range allModes {
			if 0 != (modes & m) {
				expected = append(expected, PLACEMENT[m])
			}
		}
		inj.Errs.Append("$" + ijname + ": invalid placement as " + PLACEMENT[inj.Mode] +
			", expected: " + strings.Join(expected, ",") + ".")
		return false
	}
	if !IsEmpty(parentTypes) {
		ptype := Typify(inj.Parent)
		if 0 == (parentTypes & ptype) {
			inj.Errs.Append("$" + ijname + ": invalid placement in parent " + Typename(ptype) +
				", expected: " + Typename(parentTypes) + ".")
			return false
		}
	}
	return true
}

// Validate and extract injector arguments against expected type bitmasks.
// Returns a slice where [0] is nil on success or an error string on failure,
// and [1..N] are the validated arguments.
func InjectorArgs(argTypes []int, args []any) []any {
	numargs := len(argTypes)
	found := make([]any, 1+numargs)
	found[0] = nil
	for argI := 0; argI < numargs; argI++ {
		arg := args[argI]
		argType := Typify(arg)
		if 0 == (argTypes[argI] & argType) {
			found[0] = "invalid argument: " + Stringify(arg, 22) +
				" (" + Typename(argType) + " at position " + strconv.Itoa(1+argI) +
				") is not of type: " + Typename(argTypes[argI]) + "."
			break
		}
		found[1+argI] = arg
	}
	return found
}

// Select helpers - internal injectors for query matching.

var select_AND Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if M_KEYPRE == inj.Mode {
		terms := GetProp(inj.Parent, inj.Key)

		pathList := inj.Path.List
		ppath := pathList[:len(pathList)-1]
		point := GetPath(store, ppath)

		vstore := Merge([]any{map[string]any{}, store})
		SetProp(vstore, S_DTOP, point)

		termList, _ := _asList(terms)
		for _, term := range termList {
			terrs := ListRefCreate[any]()
			vstoreMap, _ := vstore.(map[string]any)
			validateCollectExact(point, term, vstoreMap, terrs, inj.Meta[S_BKEY])
			if 0 != len(terrs.List) {
				inj.Errs.Append("AND:" + Pathify(ppath) + S_VIZ +
					Stringify(point) + " fail:" + Stringify(terms))
			}
		}

		if len(pathList) >= 2 {
			gkey := pathList[len(pathList)-2]
			gp := inj.Nodes.List[len(inj.Nodes.List)-2]
			SetProp(gp, gkey, point)
		}
	}
	return nil
}

var select_OR Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if M_KEYPRE == inj.Mode {
		terms := GetProp(inj.Parent, inj.Key)

		pathList := inj.Path.List
		ppath := pathList[:len(pathList)-1]
		point := GetPath(store, ppath)

		vstore := Merge([]any{map[string]any{}, store})
		SetProp(vstore, S_DTOP, point)

		termList, _ := _asList(terms)
		for _, term := range termList {
			terrs := ListRefCreate[any]()
			vstoreMap, _ := vstore.(map[string]any)
			validateCollectExact(point, term, vstoreMap, terrs, inj.Meta[S_BKEY])
			if 0 == len(terrs.List) {
				if len(pathList) >= 2 {
					gkey := pathList[len(pathList)-2]
					gp := inj.Nodes.List[len(inj.Nodes.List)-2]
					SetProp(gp, gkey, point)
				}
				return nil
			}
		}

		inj.Errs.Append("OR:" + Pathify(ppath) + S_VIZ +
			Stringify(point) + " fail:" + Stringify(terms))
	}
	return nil
}

var select_NOT Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	if M_KEYPRE == inj.Mode {
		term := GetProp(inj.Parent, inj.Key)

		pathList := inj.Path.List
		ppath := pathList[:len(pathList)-1]
		point := GetPath(store, ppath)

		vstore := Merge([]any{map[string]any{}, store})
		SetProp(vstore, S_DTOP, point)

		terrs := ListRefCreate[any]()
		vstoreMap, _ := vstore.(map[string]any)
		validateCollectExact(point, term, vstoreMap, terrs, inj.Meta[S_BKEY])

		if 0 == len(terrs.List) {
			inj.Errs.Append("NOT:" + Pathify(ppath) + S_VIZ +
				Stringify(point) + " fail:" + Stringify(term))
		}

		if len(pathList) >= 2 {
			gkey := pathList[len(pathList)-2]
			gp := inj.Nodes.List[len(inj.Nodes.List)-2]
			SetProp(gp, gkey, point)
		}
	}
	return nil
}

var select_CMP Injector = func(
	inj *Injection,
	val any,
	ref *string,
	store any,
) any {
	// The list form of $LIKE is validate's checker; the key form is this operator.
	if M_VAL == inj.Mode && nil != ref && "$LIKE" == *ref {
		return validate_LIKE(inj, val, ref, store)
	}

	if M_KEYPRE == inj.Mode {
		term := GetProp(inj.Parent, inj.Key)

		pathList := inj.Path.List
		ppath := pathList[:len(pathList)-1]
		point := GetPath(store, ppath)

		pass := false
		refStr := ""
		if ref != nil {
			refStr = *ref
		}

		// Text beside text compares as text, anything else as numbers. A nil
		// bound is 0.
		var left, right float64
		pointText, isText := _plain(point).(string)
		termText, ok := _plain(term).(string)
		if isText && ok {
			left = float64(_jsCompare(pointText, termText))
		} else if 0 < (T_number & Typify(point) & Typify(term)) {
			left = float64(_numcmp(point, term))
		} else {
			left = _jsNumber(point)
			if nil != term {
				right = _jsNumber(term)
			}
		}

		switch refStr {
		case "$GT":
			pass = left > right
		case "$LT":
			pass = left < right
		case "$GTE":
			pass = left >= right
		case "$LTE":
			pass = left <= right
		case "$LIKE":
			if ts, ok := _plain(term).(string); ok {
				re, err := regexp.Compile(ts)
				if err == nil {
					pass = re.MatchString(Stringify(point))
				}
			}
		}

		if pass {
			if len(pathList) >= 2 {
				gkey := pathList[len(pathList)-2]
				gp := inj.Nodes.List[len(inj.Nodes.List)-2]
				SetProp(gp, gkey, point)
			}
		} else {
			inj.Errs.Append("CMP: " + Pathify(ppath) + S_VIZ +
				Stringify(point) + " fail:" + refStr + " " + Stringify(term))
		}
	}
	return nil
}

// Internal exact-mode validation for Select.
// Like Validate but uses exact scalar comparison.
func validateCollectExact(
	data any,
	spec any,
	extra map[string]any,
	collecterrs *ListRef[any],
	record any,
) {
	errs := collecterrs
	if nil == errs {
		errs = ListRefCreate[any]()
	}

	if validate_NOF == nil {
		init_validate_count()
	}
	if validate_EXACT == nil {
		init_validate_EXACT()
	}

	store := map[string]any{
		"$DELETE": nil,
		"$COPY":   nil,
		"$KEY":    nil,
		"$META":   nil,
		"$MERGE":  nil,
		"$EACH":   nil,
		"$PACK":   nil,

		"$STRING":   validate_STRING,
		"$NUMBER":   validate_TYPE,
		"$INTEGER":  validate_TYPE,
		"$DECIMAL":  validate_TYPE,
		"$BOOLEAN":  validate_TYPE,
		"$NULL":     validate_TYPE,
		"$NIL":      validate_TYPE,
		"$MAP":      validate_TYPE,
		"$LIST":     validate_TYPE,
		"$FUNCTION": validate_TYPE,
		"$INSTANCE": validate_TYPE,
		"$ANY":      validate_ANY,
		"$CHILD":    validate_CHILD,
		"$EXACT":    validate_EXACT,
		"$NOF":      validate_NOF,
		"$ALL":      validate_ALL,
		"$LEN":      validate_LEN,
		"$RANGE":    validate_RANGE,
		"$LIKE":     validate_LIKE,
		"$REST":     validate_REST,
		"$KEYS":     validate_KEYS,
		"$MATCH":    validate_MATCH,
		"$CONTAINS": validate_CONTAINS,
		"$UNIQUE":   validate_UNIQUE,
		"$IF":       validate_IF,
		"$DEFS":     validate_DEFS,
	}

	for k, fn := range extra {
		store[k] = fn
	}

	store["$ERRS"] = errs

	// A spec that names an unknown checker validates nothing.
	numerrs := len(errs.List)
	_checknames(spec, store, []string{}, errs, false)
	if numerrs < len(errs.List) {
		return
	}

	meta := map[string]any{S_BEXACT: true, S_BKEY: record}
	TransformModifyHandler(data, spec, store, makeValidation(true), _validatehandler, errs, meta)
}

// Select children from a node that match a query.
// Uses validate internally with query operators ($AND, $OR, $NOT,
// $GT, $LT, $GTE, $LTE, $LIKE).
// For maps, children are values (tagged with $KEY). For lists, children are elements.
func Select(children any, query any) []any {
	if !IsNode(children) {
		return []any{}
	}

	var childList []any

	if IsMap(children) {
		pairs := Items(children)
		childList = make([]any, len(pairs))
		for i, pair := range pairs {
			child := pair[1]
			if IsMap(child) {
				SetProp(child, "$KEY", pair[0])
			}
			childList[i] = child
		}
	} else {
		list, _ := _asList(children)
		if list == nil {
			list = _listify(children)
		}
		childList = make([]any, len(list))
		for i, child := range list {
			if IsMap(child) {
				SetProp(child, "$KEY", i)
			}
			childList[i] = child
		}
	}

	results := []any{}
	extra := map[string]any{
		"$AND":  select_AND,
		"$OR":   select_OR,
		"$NOT":  select_NOT,
		"$GT":   select_CMP,
		"$LT":   select_CMP,
		"$GTE":  select_CMP,
		"$LTE":  select_CMP,
		"$LIKE": select_CMP,
	}

	q := Clone(query)

	_openquery(q)

	for _, child := range childList {
		errs := ListRefCreate[any]()
		// The record whose $KEY is the tag, and no key of its own.
		validateCollectExact(child, Clone(q), extra, errs, child)
		if 0 == len(errs.List) {
			results = append(results, child)
		}
	}

	return results
}

// Open every map in a select query, so a child may hold keys the query does
// not name, but leave a directive's literals as written: what $EXACT
// compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
// maps $MATCH and $DEFS hold are not specs, though their members are.
func _openquery(q any) {
	if m, ok := q.(map[string]any); ok {
		if nil == m[S_BOPEN] {
			m[S_BOPEN] = true
		}
		for _, key := range KeysOf(m) {
			holder, isholder := m[key].(map[string]any)
			if isholder && ("`$MATCH`" == key || "`$DEFS`" == key) {
				for _, hkey := range KeysOf(holder) {
					_openquery(holder[hkey])
				}
			} else {
				_openquery(m[key])
			}
		}
	} else if IsList(q) {
		list := _listify(q)
		head := ""
		if 0 < len(list) {
			head, _ = list[0].(string)
		}
		exact := S_BEXACT == head
		bounded := "`$NOF`" == head || "`$LEN`" == head || "`$RANGE`" == head || "`$CONTAINS`" == head
		for i, v := range list {
			literal := 0 < i && (exact || (bounded && 1 == i))
			if !literal {
				_openquery(v)
			}
		}
	}
}

// Condensed structures
// ====================

const CONDENSE_VERSION = 1

// Node kinds: the first element of every node encoding.
const (
	CONDENSE_MAP = iota
	CONDENSE_LIST
	CONDENSE_STR
	CONDENSE_NUM
	CONDENSE_TRUE
	CONDENSE_FALSE
	CONDENSE_NULL
)

const (
	S_condense = "$condense"
	S_condsym  = "sym"
	S_condnode = "node"
	S_condroot = "root"
)

var errCondensedImmutable = errors.New(
	"struct: condensed structures are immutable - expand() first, then modify the copy")

// The version must match, not merely be numeric: a future profile would
// otherwise be decoded under this one's schema.
func IsCondensed(val any) bool {
	m, ok := val.(map[string]any)
	if !ok {
		return false
	}
	version, verr := _toFloat64(m[S_condense])
	_, rerr := _toFloat64(m[S_condroot])
	return nil == verr && CONDENSE_VERSION == version &&
		IsList(m[S_condsym]) && IsList(m[S_condnode]) && nil == rerr
}

// Condense any JSON-shaped node. Pure: the same input always produces the
// same result, on every port.
func Condense(val any) any {
	// Pass one: every distinct map key and string value, once, sorted. Byte
	// order is code-point order in UTF-8.
	symset := map[string]bool{}
	var collect func(n any)
	collect = func(n any) {
		if m, ok := n.(map[string]any); ok {
			for k, v := range m {
				symset[k] = true
				collect(v)
			}
		} else if IsList(n) {
			for _, v := range _listify(n) {
				collect(v)
			}
		} else if s, ok := _plain(n).(string); ok {
			symset[s] = true
		}
	}
	collect(val)

	syms := make([]string, 0, len(symset))
	for s := range symset {
		syms = append(syms, s)
	}
	sort.Strings(syms)

	sym := make([]any, len(syms))
	symid := make(map[string]int, len(syms))
	for i, s := range syms {
		sym[i] = s
		symid[s] = i
	}

	// Pass two: build post-order, interning on the encoding, so identical
	// subtrees are one node by the time a parent refers to them.
	node := []any{}
	seen := map[string]int{}

	intern := func(enc []any) int {
		enckey := _condenseKey(enc)
		if hit, has := seen[enckey]; has {
			return hit
		}
		idx := len(node)
		node = append(node, enc)
		seen[enckey] = idx
		return idx
	}

	var build func(n any) int
	build = func(n any) int {
		if m, ok := n.(map[string]any); ok {
			enc := []any{CONDENSE_MAP}
			// KeysOf sorts by byte, which is code-point order in UTF-8, so the
			// key ids ascend and lookup can bisect.
			for _, k := range KeysOf(m) {
				enc = append(enc, symid[k], build(m[k]))
			}
			return intern(enc)
		}
		if IsList(n) {
			enc := []any{CONDENSE_LIST}
			for _, v := range _listify(n) {
				enc = append(enc, build(v))
			}
			return intern(enc)
		}
		n = _plain(n)
		if s, ok := n.(string); ok {
			return intern([]any{CONDENSE_STR, symid[s]})
		}
		if _, err := _toFloat64(n); nil == err {
			return intern([]any{CONDENSE_NUM, n})
		}
		if b, ok := n.(bool); ok {
			if b {
				return intern([]any{CONDENSE_TRUE})
			}
			return intern([]any{CONDENSE_FALSE})
		}
		return intern([]any{CONDENSE_NULL})
	}

	root := build(val)

	return map[string]any{
		S_condense: CONDENSE_VERSION,
		S_condsym:  sym,
		S_condnode: node,
		S_condroot: root,
	}
}

// The value a condensed structure stands for. Any other value comes back
// unchanged, so a caller holding either shape can call Expand.
func Expand(cond any) any {
	if !IsCondensed(cond) {
		return cond
	}
	return _condenseMaterialise(cond, _condenseInt(cond.(map[string]any)[S_condroot]))
}

// A cursor into a condensed structure. Reads resolve by integer index and
// touch only the nodes on the path, so the cost of a lookup follows path
// depth and result size, never total structure size.
type CondensedView struct {
	cond  any
	start int
	memo  map[int]any
}

// CondenseView starts at node opts[0] when given, else at the root. Views
// made with At share opts[1], the memo that Ref reads.
func CondenseView(cond any, opts ...any) *CondensedView {
	start := -1
	if 0 < len(opts) && nil != denoval(opts[0]) {
		start = _condenseInt(opts[0])
	} else if IsCondensed(cond) {
		start = _condenseInt(cond.(map[string]any)[S_condroot])
	}

	var memo map[int]any
	if 1 < len(opts) {
		memo, _ = opts[1].(map[int]any)
	}
	if nil == memo {
		memo = map[int]any{}
	}

	return &CondensedView{cond: cond, start: start, memo: memo}
}

// The value at path, materialised: a container comes back as a copy.
func (v *CondensedView) Get(path ...any) any {
	return _condenseMaterialise(v.cond, v.resolve(path))
}

// The key names at path, with no value decoded.
func (v *CondensedView) Keys(path ...any) []string {
	at := v.resolve(path)
	if 0 > at {
		return []string{}
	}
	return _condenseKeys(v.cond, at)
}

func (v *CondensedView) Has(path ...any) bool {
	return 0 <= v.resolve(path)
}

// A cursor at path, sharing this view's memo. Nothing is decoded.
func (v *CondensedView) At(path ...any) *CondensedView {
	return CondenseView(v.cond, v.resolve(path), v.memo)
}

func (v *CondensedView) Value() any {
	return _condenseMaterialise(v.cond, v.start)
}

func (v *CondensedView) Size() int {
	enc, has := _condenseEnc(v.cond, v.start)
	if !has {
		return 0
	}
	switch _condenseKind(enc) {
	case CONDENSE_MAP:
		return (len(enc) - 1) / 2
	case CONDENSE_LIST:
		return len(enc) - 1
	}
	return 0
}

func (v *CondensedView) Exists() bool {
	return 0 <= v.start
}

// Unlike Value and Get, a shared materialisation: the same container for the
// same node from every view on the memo, so a change to it reaches them all.
func (v *CondensedView) Ref() any {
	if out, has := v.memo[v.start]; has {
		return out
	}
	out := _condenseMaterialise(v.cond, v.start)
	v.memo[v.start] = out
	return out
}

func (v *CondensedView) resolve(path []any) int {
	var p any
	if 0 < len(path) {
		p = path[0]
	}
	parts, ok := _condenseParts(p)
	if !ok {
		return -1
	}
	return _condenseResolve(v.cond, v.start, parts)
}

// The interning key of a node encoding. Every element is a number, keyed by
// value, so an integer and a decimal with the same value share a node.
func _condenseKey(enc []any) string {
	parts := make([]string, len(enc))
	for i, e := range enc {
		parts[i] = _numstr(e)
	}
	return strings.Join(parts, ",")
}

// A kind, symbol id or node index from an encoding, or -1 for anything but a
// non-negative integer.
func _condenseInt(v any) int {
	f, err := _toFloat64(v)
	if nil != err || f != math.Trunc(f) || f < 0 || f > math.MaxInt32 {
		return -1
	}
	return int(f)
}

func _condenseTable(cond any, name string) []any {
	m, _ := cond.(map[string]any)
	return _listify(m[name])
}

// The encoding of node idx, and whether there is such a node.
func _condenseEnc(cond any, idx int) ([]any, bool) {
	node := _condenseTable(cond, S_condnode)
	if idx < 0 || idx >= len(node) || nil == node[idx] {
		return nil, false
	}
	return _listify(node[idx]), true
}

func _condenseKind(enc []any) int {
	if 0 == len(enc) {
		return -1
	}
	return _condenseInt(enc[0])
}

func _condenseSymAt(sym []any, v any) (string, bool) {
	i := _condenseInt(v)
	if i < 0 || i >= len(sym) {
		return S_MT, false
	}
	s, ok := sym[i].(string)
	return s, ok
}

// Resolve a symbol to its id by bisecting the sorted symbol table. -1 when
// the string occurs nowhere in the structure, a fast negative for a key.
func _condenseSymId(cond any, key string) int {
	sym := _condenseTable(cond, S_condsym)
	lo, hi := 0, len(sym)-1
	for lo <= hi {
		mid := (lo + hi) >> 1
		s, _ := sym[mid].(string)
		if s == key {
			return mid
		}
		if s < key {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return -1
}

// The node index of key inside node idx, or -1. Touches only this node.
func _condenseChild(cond any, idx int, key string) int {
	enc, has := _condenseEnc(cond, idx)
	if !has {
		return -1
	}

	switch _condenseKind(enc) {
	case CONDENSE_MAP:
		symid := _condenseSymId(cond, key)
		if 0 > symid {
			return -1
		}
		// Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
		lo, hi := 0, (len(enc)-1)/2-1
		for lo <= hi {
			mid := (lo + hi) >> 1
			k := _condenseInt(enc[1+mid*2])
			if k == symid {
				return _condenseInt(enc[2+mid*2])
			}
			if k < symid {
				lo = mid + 1
			} else {
				hi = mid - 1
			}
		}

	case CONDENSE_LIST:
		if i, ok := _listkey(key); ok && 0 <= i && i < len(enc)-1 {
			return _condenseInt(enc[1+i])
		}
	}

	return -1
}

// A path as parts: a list is its parts, a string splits on dots, no path is
// no parts, and any other value is one part, its string form. False when a
// list part is neither a string nor a number, which names no child.
func _condenseParts(path any) ([]string, bool) {
	path = denoval(path)
	if IsList(path) {
		list := _listify(path)
		parts := make([]string, len(list))
		for i, p := range list {
			ps, ok := _keystr(p)
			if !ok {
				return nil, false
			}
			parts[i] = ps
		}
		return parts, true
	}
	if s, ok := _plain(path).(string); ok {
		if S_MT == s {
			return nil, true
		}
		return strings.Split(s, S_DT), true
	}
	if nil == path {
		return nil, true
	}
	return []string{Stringify(path)}, true
}

// Walk path parts from a starting node, returning the node index or -1.
func _condenseResolve(cond any, idx int, parts []string) int {
	at := idx
	for _, part := range parts {
		if 0 > at {
			return -1
		}
		if S_MT == part {
			continue
		}
		at = _condenseChild(cond, at, part)
	}
	return at
}

// The value of node idx as a fresh tree, nil when there is no such node.
// Materialisations never share a container, though the condensed form shares
// nodes.
func _condenseMaterialise(cond any, idx int) any {
	sym := _condenseTable(cond, S_condsym)
	node := _condenseTable(cond, S_condnode)

	var rebuild func(i int) any
	rebuild = func(i int) any {
		if i < 0 || i >= len(node) || nil == node[i] {
			return nil
		}
		enc := _listify(node[i])
		switch _condenseKind(enc) {
		case CONDENSE_MAP:
			out := map[string]any{}
			for j := 1; j+1 < len(enc); j += 2 {
				if k, ok := _condenseSymAt(sym, enc[j]); ok {
					out[k] = rebuild(_condenseInt(enc[j+1]))
				}
			}
			return out
		case CONDENSE_LIST:
			out := make([]any, 0, len(enc)-1)
			for _, e := range enc[1:] {
				out = append(out, rebuild(_condenseInt(e)))
			}
			return out
		case CONDENSE_STR:
			if 1 < len(enc) {
				if s, ok := _condenseSymAt(sym, enc[1]); ok {
					return s
				}
			}
		case CONDENSE_NUM:
			if 1 < len(enc) {
				return enc[1]
			}
		case CONDENSE_TRUE:
			return true
		case CONDENSE_FALSE:
			return false
		}
		return nil
	}

	return rebuild(idx)
}

// The keys of node idx, without materialising any of its values.
func _condenseKeys(cond any, idx int) []string {
	out := []string{}
	enc, has := _condenseEnc(cond, idx)
	if !has {
		return out
	}
	switch _condenseKind(enc) {
	case CONDENSE_MAP:
		sym := _condenseTable(cond, S_condsym)
		for j := 1; j < len(enc); j += 2 {
			if k, ok := _condenseSymAt(sym, enc[j]); ok {
				out = append(out, k)
			}
		}
	case CONDENSE_LIST:
		for j := 1; j < len(enc); j++ {
			out = append(out, strconv.Itoa(j-1))
		}
	}
	return out
}

// Internal utilities
// ==================

type ListRef[T any] struct {
	List []T
}

func ListRefCreate[T any]() *ListRef[T] {
	return &ListRef[T]{
		List: make([]T, 0),
	}
}

func (l *ListRef[T]) Append(elem T) {
	l.List = append(l.List, elem)
}

func (l *ListRef[T]) Prepend(elem T) {
	l.List = append([]T{elem}, l.List...)
}

func _invalidTypeMsg(path []string, needtype string, vt string, v any, whence ...string) string {
	vs := "no value"
	if v != nil {
		vs = Stringify(v)
	}

	fieldPart := ""
	if len(path) > 1 {
		fieldPart = "field " + Pathify(path, 1) + " to be "
	}

	typePart := ""
	if v != nil {
		typePart = vt + ": "
	}

	// Build the main error message
	message := "Expected " + fieldPart + needtype + ", but found " + typePart + vs

	return message + "."
}

// Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
var validateNames = []string{
	"$TOP",
	"$SPEC",
	"$BT",
	"$DS",
	"$WHEN",
	"$ANNO",
	"$REF",
	"$FORMAT",
	"$APPLY",
	"$OPEN",
}

// Report each checker the spec names that validate lacks, and each misplaced
// $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
func _checknames(spec any, store map[string]any, path []string, errs *ListRef[any], last bool) {
	name := _refname(spec)
	if "" != name {
		if _unknownname(name, store) {
			errs.Append("Unknown validator " + name + " at field " + Pathify(path) + ".")
		} else if "$REST" == name {
			errs.Append(_restmsg(path, " must be the last element of an array."))
		}
		return
	}

	head := ""
	if IsList(spec) {
		head = _refname(GetProp(spec, 0))
	}
	if "$EXACT" == head {
		return
	}

	if "$REST" == head {
		if !last {
			errs.Append(_restmsg(path, " must be the last element of an array."))
		} else if 2 != Size(spec) {
			errs.Append(_restmsg(path, " must have exactly one spec."))
		}
		_checknames(GetProp(spec, 1), store, append(append(make([]string, 0, len(path)+1), path...), "1"), errs, false)
		return
	}

	restkey := "`$REST`"
	if IsMap(spec) && NOVAL != _lookup(spec, "`$CHILD`") {
		if NOVAL != _lookup(spec, restkey) {
			errs.Append(_restmsg(path, " cannot be used with $CHILD."))
		}
		if NOVAL != _lookup(spec, "`$MATCH`") {
			errs.Append("The $MATCH validator at field " + Pathify(path) + " cannot be used with $CHILD.")
		}
	}

	lastkey := StrKey(Size(spec) - 1)
	for _, key := range KeysOf(spec) {
		if IsMap(spec) && restkey != key {
			_checknames(key, store, path, errs, false)
		}
		kpath := append(append(make([]string, 0, len(path)+1), path...), key)
		_checknames(GetProp(spec, key), store, kpath, errs, IsList(spec) && lastkey == key)
	}
}

// The name a whole-string reference gives, when it is a checker name in any
// case, else "".
func _refname(val any) string {
	if s, ok := val.(string); ok {
		m := reInjectionFull.FindStringSubmatch(s)
		if nil != m && reCheckerName.MatchString(strings.ToUpper(m[1])) {
			return m[1]
		}
	}
	return ""
}

// Unknown: undefined and upper case, or a defined name in another case. Nil disables a name.
func _unknownname(name string, store map[string]any) bool {
	known := func(n string) bool {
		return slices.Contains(validateNames, n) || nil != store[n]
	}
	upper := strings.ToUpper(name)
	return !known(name) && (upper == name || known(upper))
}

// The value stored at key, nil included, or NOVAL when val holds no such
// key. GetProp reads both as nil.
func _lookup(val any, key any) any {
	return _readprop(val, key)
}

// The data value at a list directive's slot: nil when null, NOVAL when
// absent. The directive's own Dparent was read with GetProp.
func _slotval(inj *Injection) any {
	prior := inj.Prior
	if nil == prior {
		return inj.Dparent
	}
	return _lookup(prior.Dparent, prior.Key)
}

// Replace a list directive's list with its slot value. setval deletes on
// nil, so a null is set directly, and NOVAL deletes.
func _setslot(inj *Injection, cval any) {
	if nil == cval {
		SetProp(GetElem(inj.Nodes.List, -2), GetElem(inj.Path.List, -2), nil)
	} else {
		inj.setval(denoval(cval), 2)
	}
}

// Directive arguments for a message: stringified, with checker names
// lower-cased.
func _valdesc(tvals []any) string {
	descs := make([]string, len(tvals))
	for i, tval := range tvals {
		descs[i] = Stringify(tval)
	}
	return reTransformName.ReplaceAllStringFunc(strings.Join(descs, ", "),
		func(m string) string { return strings.ToLower(m[2 : len(m)-1]) })
}

// -1, 0 or 1 as the number a is below, at or above b. A float64 may hold
// neighbouring integers as one, so those compare by their own digits.
func _numcmp(a any, b any) int {
	af, _ := _toFloat64(a)
	bf, _ := _toFloat64(b)
	if af != bf {
		if af < bf {
			return -1
		}
		return 1
	}

	aref := reflect.ValueOf(_plain(a))
	bref := reflect.ValueOf(_plain(b))
	if aref.CanInt() && bref.CanInt() {
		return cmp.Compare(aref.Int(), bref.Int())
	}

	an, aint := _unsigned(aref)
	bn, bint := _unsigned(bref)
	if !aint || !bint {
		return 0
	}
	return cmp.Compare(an, bn)
}

// The value of an integer type, where it is not negative.
func _unsigned(ref reflect.Value) (uint64, bool) {
	if ref.CanUint() {
		return ref.Uint(), true
	}
	if ref.CanInt() {
		if n := ref.Int(); 0 <= n {
			return uint64(n), true
		}
	}
	return 0, false
}

// JSON equality: numbers by value, lists in order, maps by key in any order.
func _deepequal(a any, b any) bool {
	atype := Typify(a)
	btype := Typify(b)

	if 0 < (T_number & atype & btype) {
		return 0 == _numcmp(a, b)
	}

	if atype != btype {
		return false
	}

	if IsNode(a) || IsNode(b) {
		if !IsNode(a) || !IsNode(b) {
			return false
		}

		akeys := KeysOf(a)
		bkeys := KeysOf(b)
		if len(akeys) != len(bkeys) {
			return false
		}

		for kI, k := range akeys {
			if k != bkeys[kI] || !_deepequal(_lookup(a, k), _lookup(b, k)) {
				return false
			}
		}

		return true
	}

	// A function or instance equals only itself; a value Go cannot compare
	// equals nothing.
	switch reflect.ValueOf(a).Kind() {
	case reflect.Func:
		return reflect.ValueOf(a).Pointer() == reflect.ValueOf(b).Pointer()
	case reflect.Invalid, reflect.Bool, reflect.String, reflect.Pointer:
		return _plain(a) == _plain(b)
	}

	return false
}

// Every member val has is in out, unchanged. A member only out has is a
// default the spec supplied, and is ignored. So is the tag of a tagged
// record, which a closed spec passes over and does not give back.
func _keeps(val any, out any, tagged ...bool) bool {
	if NOVAL == val {
		return true
	}

	if !IsNode(val) || IsList(val) != IsList(out) || !IsNode(out) {
		return _deepequal(val, out)
	}

	skiptag := 0 < len(tagged) && tagged[0]
	for _, k := range KeysOf(val) {
		if (!skiptag || S_DKEY != k) && !_keeps(_lookup(val, k), _lookup(out, k)) {
			return false
		}
	}

	return true
}

// The keys of a data map that are its own. The $KEY that select tags a
// record with is not one of the record's, though a query can still name it.
func _ownkeys(inj *Injection, val any) []string {
	keys := KeysOf(val)
	if _tagged(inj.Meta, val) {
		return slices.DeleteFunc(keys, func(k string) bool { return S_DKEY == k })
	}
	return keys
}

// A value is the record select tagged when it equals the one meta holds.
// No part of a record equals the whole, so a map inside it never is.
func _tagged(meta map[string]any, val any) bool {
	record := meta[S_BKEY]
	return nil != record && HasKey(val, S_DKEY) && _deepequal(val, record)
}

// The types each name takes that a trial can check by itself.
var _NAMEDTYPES = map[string]int{
	"`$STRING`":   T_string,
	"`$NUMBER`":   T_number,
	"`$INTEGER`":  T_integer,
	"`$DECIMAL`":  T_decimal,
	"`$BOOLEAN`":  T_boolean,
	"`$NIL`":      T_noval | T_null,
	"`$MAP`":      T_map,
	"`$LIST`":     T_list,
	"`$FUNCTION`": T_function,
	"`$INSTANCE`": T_instance,
}

const _PLAINTYPES = T_string | T_number | T_boolean | T_noval | T_null

// The types a spec takes when it is one type name, else 0, which is also the
// answer for a name the caller gave a checker.
func _nametype(spec any, store any) int {
	name, _ := spec.(string)
	namet := _NAMEDTYPES[name]
	if 0 == namet {
		return 0
	}

	own := validate_TYPE
	if "`$STRING`" == name {
		own = validate_STRING
	}
	checker, ok := _lookup(store, name[1:len(name)-1]).(Injector)
	if !ok || reflect.ValueOf(own).Pointer() != reflect.ValueOf(checker).Pointer() {
		return 0
	}
	return namet
}

// A spec admits a value when validating the value against it finds no error
// and gives back the value as it is.
func _admits(val any, spec any, inj *Injection, store any, meta ...map[string]any) bool {
	// A type name needs no validation, but for a node, a function and NaN.
	if namet := _nametype(spec, store); 0 < namet {
		valt := Typify(val)
		if 0 == namet&valt {
			return false
		}
		if 0 < _PLAINTYPES&valt && (T_noval != valt || NOVAL == val) {
			return S_MT != _plain(val)
		}
	}

	terrs := ListRefCreate[any]()

	vstore, _ := Merge([]any{map[string]any{}, store}, 1).(map[string]any)
	if nil == vstore {
		vstore = map[string]any{}
	}
	vstore[S_DTOP] = val

	// Validate reads its meta from extra.
	vmeta := inj.Meta
	if 0 < len(meta) && nil != meta[0] {
		vmeta = meta[0]
	}
	if nil != vmeta {
		vstore["meta"] = vmeta
	}

	out, _ := Validate(val, spec, &Injection{Extra: vstore, Errs: terrs})

	return 0 == len(terrs.List) && _keeps(val, out, _tagged(vmeta, val))
}

// A condition admits a value as a select query would: its maps are open and
// its literals are what the value has to equal.
func _admitsquery(val any, cond any, inj *Injection, store any) bool {
	query := Clone(cond)
	_openquery(query)

	meta := map[string]any{}
	for k, v := range inj.Meta {
		meta[k] = v
	}
	meta[S_BEXACT] = true

	return _admits(val, query, inj, store, meta)
}

// The bounds of a $NOF count, and the words for it, which are "" when the
// count is invalid. Without a max, the bound is the number of specs.
func _nofcount(count any, numtvals int) (int, int, string) {
	isnat := func(n any) bool {
		f, err := _toFloat64(n)
		return 0 < (T_integer&Typify(n)) && nil == err && 0 <= f
	}
	nat := func(n any) int {
		f, _ := _toFloat64(n)
		return int(f)
	}

	if isnat(count) {
		n := nat(count)
		if 0 == n {
			return n, n, "none"
		}
		return n, n, "exactly " + strconv.Itoa(n)
	}

	cmin := _lookup(count, "min")
	cmax := _lookup(count, "max")

	numkeys := 0
	if NOVAL != cmin {
		numkeys++
	}
	if NOVAL != cmax {
		numkeys++
	}

	valid := IsMap(count) &&
		0 < Size(count) &&
		Size(count) == numkeys &&
		(NOVAL == cmin || isnat(cmin)) &&
		(NOVAL == cmax || isnat(cmax)) &&
		(NOVAL == cmin || NOVAL == cmax || nat(cmin) <= nat(cmax))

	if !valid {
		return 0, 0, ""
	}

	lo := 0
	if NOVAL != cmin {
		lo = nat(cmin)
	}

	hi := numtvals
	if NOVAL != cmax {
		hi = nat(cmax)
	}

	desc := ""
	if NOVAL == cmax {
		desc = "at least " + strconv.Itoa(lo)
	} else if 0 == hi {
		desc = "none"
	} else if NOVAL == cmin {
		desc = "at most " + strconv.Itoa(hi)
	} else if lo == hi {
		desc = "exactly " + strconv.Itoa(lo)
	} else {
		desc = strconv.Itoa(lo) + " to " + strconv.Itoa(hi)
	}

	return lo, hi, desc
}

// StrKey converts different types of keys to string representation.
// String keys are returned as is.
// Number keys are converted to strings.
// Floats are truncated to integers.
// Booleans, objects, arrays, null, undefined all return empty string.

func StrKey(key any) string {
	if nil == key {
		return S_MT
	}

	switch v := _plain(key).(type) {
	case string:
		return v
	case *string:
		if nil != v {
			return *v
		}
		return S_MT
	case int:
		return strconv.Itoa(v)
	case int64:
		return strconv.FormatInt(v, 10)
	case int8, int16, int32, uint, uint8, uint16, uint32, uint64:
		return fmt.Sprintf("%d", v)
	case float64:
		return _floorstr(v)
	case float32:
		return _floorstr(float64(v))
	default:
		return S_MT
	}
}

// String(Math.floor(f)), and nothing for a NaN, which is no key.
func _floorstr(f float64) string {
	if math.IsNaN(f) {
		return S_MT
	}
	return _numstr(math.Floor(f))
}

// Extract a bare []any from either a []any or a *ListRef[any].
// Recursively unwrap *ListRef[any] to []any for JSON marshaling.
func _unwrapListRefs(val any) any {
	return _unwrapListRefsD(val, 0)
}

func _unwrapListRefsD(val any, depth int) any {
	if IsFunc(val) {
		return S_FUNCVIZ
	}
	if depth > 32 {
		return val
	}
	if lr, ok := val.(*ListRef[any]); ok {
		out := make([]any, len(lr.List))
		for i, v := range lr.List {
			out[i] = _unwrapListRefsD(v, depth+1)
		}
		return out
	}
	if m, ok := val.(map[string]any); ok {
		out := make(map[string]any, len(m))
		for k, v := range m {
			out[k] = _unwrapListRefsD(v, depth+1)
		}
		return out
	}
	if list, ok := val.([]any); ok {
		out := make([]any, len(list))
		for i, v := range list {
			out[i] = _unwrapListRefsD(v, depth+1)
		}
		return out
	}
	return val
}

func _asList(val any) ([]any, bool) {
	if lr, ok := val.(*ListRef[any]); ok {
		return lr.List, true
	}
	if list, ok := val.([]any); ok {
		return list, true
	}
	return nil, false
}

func _listify(src any) []any {
	if lr, ok := src.(*ListRef[any]); ok {
		return lr.List
	}

	if list, ok := src.([]any); ok {
		return list
	}

	if src == nil {
		return nil
	}

	val := reflect.ValueOf(src)
	if val.Kind() == reflect.Slice {
		length := val.Len()
		result := make([]any, length)

		for i := 0; i < length; i++ {
			result[i] = val.Index(i).Interface()
		}
		return result
	}

	return nil
}

// toFloat64 helps unify numeric types for floor conversion.
func _toFloat64(val any) (float64, error) {
	switch n := _plain(val).(type) {
	case float64:
		return n, nil
	case float32:
		return float64(n), nil
	case int:
		return float64(n), nil
	case int8:
		return float64(n), nil
	case int16:
		return float64(n), nil
	case int32:
		return float64(n), nil
	case int64:
		return float64(n), nil
	case uint:
		return float64(n), nil
	case uint8:
		return float64(n), nil
	case uint16:
		return float64(n), nil
	case uint32:
		return float64(n), nil
	case uint64:
		// might overflow if > math.MaxFloat64, but for demonstration that's rare
		return float64(n), nil
	default:
		return 0, fmt.Errorf("not a numeric type")
	}
}

// strings.Compare in the order of UTF-16, as JavaScript compares text: U+E000
// to U+FFFF, which 0xEE or 0xEF leads in UTF-8, come after every other
// character.
func _jsCompare(a, b string) int {
	for i := 0; i < len(a) && i < len(b); i++ {
		x, y := a[i], b[i]
		if x == y {
			continue
		}
		if 0xEE == x&0xFE {
			x += 0x10
		}
		if 0xEE == y&0xFE {
			y += 0x10
		}
		return int(x) - int(y)
	}
	return len(a) - len(b)
}

// Number() over a scalar: NaN where it holds no number.
func _jsNumber(val any) float64 {
	switch v := _plain(val).(type) {
	case bool:
		if v {
			return 1
		}
		return 0
	case string:
		text := strings.TrimSpace(v)
		if "" == text {
			return 0
		}
		if reDecimal.MatchString(text) {
			n, _ := strconv.ParseFloat(text, 64)
			return n
		}
		if !reRadix.MatchString(text) {
			return math.NaN()
		}

		// Rounded once, however many digits there are.
		bits := map[byte]uint{'x': 4, 'o': 3, 'b': 1}[text[1]|0x20]
		n, scale := uint64(0), 1.0
		for _, c := range text[2:] {
			digit, _ := strconv.ParseUint(string(c), 16, 8)
			if n < 1<<56 {
				n = n<<bits | digit
			} else {
				n |= min(digit, 1)
				scale *= float64(uint(1) << bits)
			}
		}
		return float64(n) * scale
	}
	n, err := _toFloat64(val)
	if nil != err {
		return math.NaN()
	}
	return n
}

type ParseIntError struct{ input string }

func (e *ParseIntError) Error() string {
	return "cannot parse int from: " + e.input
}

func _makeArrayType(values []any, target any) any {
	targetElem := reflect.TypeOf(target).Elem()
	out := reflect.MakeSlice(reflect.SliceOf(targetElem), len(values), len(values))

	for i, v := range values {
		elemVal := reflect.ValueOf(v)
		if !elemVal.IsValid() || !elemVal.Type().ConvertibleTo(targetElem) {
			return values
		}

		out.Index(i).Set(elemVal.Convert(targetElem))
	}

	return out.Interface()
}

func _stringifyValue(v any) string {
	switch vv := v.(type) {
	case string:
		return vv
	case float64, int, bool:
		return Stringify(v)
	default:
		return Stringify(v)
	}
}
