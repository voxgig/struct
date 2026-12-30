# Copyright (c) 2025 Voxgig Ltd. MIT LICENSE.
#
# Voxgig Struct
# =============
#
# Utility functions to manipulate in-memory JSON-like data structures.
# This Python version follows the same design and logic as the original
# TypeScript version, using "by-example" transformation of data.
#
# Main utilities
# - getpath: get the value at a key path deep inside an object.
# - merge: merge multiple nodes, overriding values in earlier nodes.
# - walk: walk a node tree, applying a function at each node and leaf.
# - inject: inject values from a data store into a new data structure.
# - transform: transform a data structure to an example structure.
# - validate: validate a data structure against a shape specification.
#
# Minor utilities
# - isnode, islist, ismap, iskey, isfunc: identify value kinds.
# - isempty: undefined values, or empty nodes.
# - keysof: sorted list of node keys (ascending).
# - haskey: true if key value is defined.
# - clone: create a copy of a JSON-like data structure.
# - items: list entries of a map or list as [key, value] pairs.
# - getprop: safely get a property value by key.
# - getelem: safely get a list element value by key/index.
# - setprop: safely set a property value by key.
# - size: get the size of a value (length for lists, strings; count for maps).
# - slice: return a part of a list or other value.
# - pad: pad a string to a specified length.
# - stringify: human-friendly string version of a value.
# - escre: escape a regular expresion string.
# - escurl: escape a url.
# - joinurl: join parts of a url, merging forward slashes.


from __future__ import annotations

import inspect
import json
import math
import re
import urllib.parse
from datetime import datetime
from typing import Any

# Regex patterns for path processing
R_META_PATH = re.compile(r'^([^$]+)\$([=~])(.+)$')  # Meta path syntax.
R_DOUBLE_DOLLAR = re.compile(r'\$\$')  # Double dollar escape sequence.
R_INJECTION_FULL = re.compile(r'^`(\$[A-Z]+|[^`]*)[0-9]*`$')  # Full string injection pattern.
R_CHECKER_NAME = re.compile(r'^\$[A-Z]+$')  # Validate checker name.
R_COMMAND_FULL = re.compile(r'`\$[A-Z]+[0-9]*`')  # Full string command name, for fullmatch.
R_LIST_KEY = re.compile(r'0|-?[1-9][0-9]*')  # Integer key as String(n) prints it, for fullmatch.
R_CLONE_REF = re.compile(r'`\$FUNCTION:([0-9]+)`')  # Copy reference in cloning, for fullmatch.

# Text that Number() reads as a number, for fullmatch.
R_DECIMAL = re.compile(r'[+-]?(Infinity|([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?)')
R_RADIX = re.compile(r'0([xX][0-9a-fA-F]+|[oO][0-7]+|[bB][01]+)')

# Mode value for inject step.
S_MKEYPRE = 'key:pre'
S_MKEYPOST = 'key:post'
S_MVAL = 'val'
S_MKEY = 'key'

M_KEYPRE = 1
M_KEYPOST = 2
M_VAL = 4
_MODE_TO_NUM = {S_MKEYPRE: M_KEYPRE, S_MKEYPOST: M_KEYPOST, S_MVAL: M_VAL}
_PLACEMENT = {M_VAL: 'value', M_KEYPRE: S_MKEY, M_KEYPOST: S_MKEY}
MODENAME = {M_VAL: 'val', M_KEYPRE: 'key:pre', M_KEYPOST: 'key:post'}

# Special keys.
S_DKEY = '$KEY'
S_BANNO = '`$ANNO`'
S_DTOP = '$TOP'
S_DERRS = '$ERRS'
S_DSPEC = '$SPEC'
S_BMETA = 'meta'
S_BEXACT = '`$EXACT`'
S_BVAL = '`$VAL`'
S_BDS = '`$'
S_BKEY = '`$KEY`'

# General strings.
S_array = 'array'
S_integer = 'integer'
S_decimal = 'decimal'
S_map = 'map'
S_list = 'list'
S_nil = 'nil'
S_instance = 'instance'
S_node = 'node'
S_scalar = 'scalar'
S_any = 'any'
S_base = 'base'
S_boolean = 'boolean'
S_function = 'function'
S_number = 'number'
S_object = 'object'
S_string = 'string'
S_null = 'null'
S_key = 'key'
S_parent = 'parent'
S_MT = ''
S_BT = '`'
S_DS = '$'
S_DT = '.'
S_CM = ','
S_CN = ':'
S_FS = '/'
S_KEY = 'KEY'


# Type bit flags (mirroring TypeScript)
_t = 31
T_any = (1 << _t) - 1
T_noval = 1 << (_t := _t - 1)
T_boolean = 1 << (_t := _t - 1)
T_decimal = 1 << (_t := _t - 1)
T_integer = 1 << (_t := _t - 1)
T_number = 1 << (_t := _t - 1)
T_string = 1 << (_t := _t - 1)
T_function = 1 << (_t := _t - 1)
T_symbol = 1 << (_t := _t - 1)
T_null = 1 << (_t := _t - 1)
_t -= 7
T_list = 1 << (_t := _t - 1)
T_map = 1 << (_t := _t - 1)
T_instance = 1 << (_t := _t - 1)
_t -= 4
T_scalar = 1 << (_t := _t - 1)
T_node = 1 << (_t := _t - 1)

TYPENAME = [
    S_any,
    S_nil,
    S_boolean,
    S_decimal,
    S_integer,
    S_number,
    S_string,
    S_function,
    'symbol',
    S_null,
    '',
    '',
    '',
    '',
    '',
    '',
    '',
    S_list,
    S_map,
    S_instance,
    '',
    '',
    '',
    '',
    S_scalar,
    S_node,
]

S_VIZ = ': '
S_FUNCVIZ = '<function>'

# The standard undefined value for this language.
UNDEF: Any = None
SKIP = {'`$SKIP`': True}
DELETE = {'`$DELETE`': True}


# Python collapses the canonical "undefined" (TS `undefined`) and JSON `null`
# both onto None, which loses a distinction the corpus depends on (e.g.
# stringify(null) is "null" but stringify(undefined) is ""). _ABSENT is a
# private sentinel: a default argument value that tells "no argument supplied"
# (undefined) from an explicit None, and the $TOP of a trial on a missing value.
class _Absent:
    __slots__ = ()

    def __repr__(self):
        return '<absent>'


_ABSENT = _Absent()


class Injection:
    """
    Injection state used for recursive injection into JSON-like data structures.
    """

    def __init__(
        self,
        mode: str,  # Injection mode: key:pre, val, key:post.
        full: bool,  # Transform escape was full key name.
        keyI: int,  # Index of parent key in list of parent keys.
        keys: list[str],  # List of parent keys.
        key: str,  # Current parent key.
        val: Any,  # Current child value.
        parent: Any,  # Current parent (in transform specification).
        path: list[str],  # Path to current node.
        nodes: list[Any],  # Stack of ancestor nodes
        handler: Any,  # Custom handler for injections.
        errs: list[Any] = UNDEF,  # Error collector.
        meta: dict[str, Any] = UNDEF,  # Custom meta data.
        base: str | None = None,  # Base key for data in store, if any.
        modify: Any | None = None,  # Modify injection output.
        extra: Any | None = None,  # Extra data for injection.
    ) -> None:
        self.mode = mode
        self.full = full
        self.keyI = keyI
        self.keys = keys
        self.key = key
        self.val = val
        self.parent = parent
        self.path = path
        self.nodes = nodes
        self.handler = handler
        self.errs = errs
        self.meta = meta or {}
        self.base = base
        self.modify = modify
        self.extra = extra
        self.prior: Injection | None = None
        self.named = False  # Current map node names keys of its own (not $ commands).
        self.dparent = UNDEF
        self.dpath = [S_DTOP]
        self.root = (
            None  # Virtual root parent; set at top level so we can return it after transforms
        )

    def descend(self):
        if '__d' not in self.meta:
            self.meta['__d'] = 0
        self.meta['__d'] += 1

        parentkey = getelem(self.path, -2)

        if self.dparent is UNDEF:
            if size(self.dpath) > 1:
                self.dpath = [*self.dpath, parentkey]
        else:
            if parentkey is not None:
                self.dparent = getprop(self.dparent, parentkey)

                lastpart = getelem(self.dpath, -1)
                if lastpart == '$:' + str(parentkey):
                    self.dpath = slice(self.dpath, -1)
                else:
                    self.dpath = [*self.dpath, parentkey]

        return self.dparent

    def child(self, keyI: int, keys: list[str]) -> Injection:
        """Create a child state object with the given key index and keys."""
        key = strkey(keys[keyI])
        val = self.val

        cinj = Injection(
            mode=self.mode,
            full=self.full,
            keyI=keyI,
            keys=keys,
            key=key,
            val=getprop(val, key),
            parent=val,
            path=[*self.path, key],
            nodes=[*self.nodes, val],
            handler=self.handler,
            errs=self.errs,
            meta=self.meta,
            base=self.base,
            modify=self.modify,
        )
        cinj.prior = self
        cinj.dpath = self.dpath[:]
        cinj.dparent = self.dparent
        cinj.extra = self.extra  # Preserve extra (contains transform functions)
        cinj.root = getattr(self, 'root', None)

        return cinj

    def setval(self, val: Any, ancestor: int | None = None) -> Any:
        """Inject-state setter. Mirrors the canonical TS Injection.setval:
        val of UNDEF (= None in Python — distinguishability is impossible
        in any of the dynamic-typed ports anyway) deletes the slot (in a
        list, a SKIP hole that inject compacts after its loop), any
        other value sets it. setprop itself remains a pure assignment per
        the Group B rule — this delete-on-undef shortcut lives only here
        so transform/validate injectors can signal "no value at this slot"
        through their return value.
        """
        if ancestor is None or ancestor < 2:
            target = self.parent
            key = self.key
        else:
            target = getelem(self.nodes, 0 - ancestor)
            key = getelem(self.path, 0 - ancestor)
        if val is None:
            if (ancestor is None or ancestor < 2) and islist(target):
                return setprop(target, key, SKIP)
            return delprop(target, key)
        return setprop(target, key, val)


def getdef(val, alt):
    "Get a defined value. Returns alt if val is undefined."
    if val is UNDEF or val is None:
        return alt
    return val


def isnode(val: Any = UNDEF) -> bool:
    "Value is a node - defined, and a map (hash) or list (array)."
    return isinstance(val, (dict, list))


def ismap(val: Any = UNDEF) -> bool:
    "Value is a defined map (hash) with string keys."
    return isinstance(val, dict)


def islist(val: Any = UNDEF) -> bool:
    "Value is a defined list (array) with integer keys (indexes)."
    return isinstance(val, list)


def iskey(key: Any = UNDEF) -> bool:
    "Value is a defined string (non-empty) or integer key."
    if isinstance(key, str):
        return len(key) > 0
    # Exclude bool (which is a subclass of int)
    if isinstance(key, bool):
        return False
    if isinstance(key, int):
        return True
    return isinstance(key, float)


def size(val: Any = UNDEF) -> int:
    """Determine the size of a value (length for lists/strings, count for maps)"""
    if val is UNDEF:
        return 0
    if islist(val):
        return len(val)
    elif ismap(val):
        return len(val.keys())

    if isinstance(val, str):
        return len(val)
    elif isinstance(val, (int, float)):
        return math.floor(val)
    elif isinstance(val, bool):
        return 1 if val else 0
    elif isinstance(val, tuple):
        return len(val)
    else:
        return 0


def slice(val: Any, start: int = UNDEF, end: int = UNDEF, mutate: bool = False) -> Any:
    """Return a part of a list, string, or clamp a number"""
    # Handle numbers - acts like clamp function.
    # bool is a subclass of int in python, but `typeof true` is not
    # "number" in the canonical TypeScript, so a boolean must fall through
    # to the container path and be returned unchanged.
    if isinstance(val, (int, float)) and not isinstance(val, bool):
        low = val if start is None else max(val, start)
        # TypeScript uses exclusive end, so subtract 1 when bounded.
        return low if end is None else min(low, end - 1)

    if islist(val) or isinstance(val, str):
        vlen = size(val)
        if end is not None and start is None:
            start = 0
        if start is not None:
            if start < 0:
                end = vlen + start
                if end < 0:
                    end = 0
                start = 0
            elif end is not None:
                if end < 0:
                    end = vlen + end
                    if end < 0:
                        end = 0
                elif vlen < end:
                    end = len(val)
            else:
                end = len(val)

            if vlen < start:
                start = vlen

            if start > -1 and start <= end and end <= vlen:
                if islist(val) and mutate:
                    j = start
                    for i in range(end - start):
                        val[i] = val[j]
                        j += 1
                    del val[end - start :]
                    return val
                return val[start:end]
            else:
                if islist(val):
                    if mutate:
                        del val[:]
                    return val if mutate else []
                return ''

    # No slice performed; return original value unchanged
    return val


def pad(s: Any, padding: int = UNDEF, padchar: str = UNDEF) -> str:
    """Pad a string to a specified length"""
    # Mirror TS canonical: stringify(null) is "null", distinct from
    # stringify(undefined) which is "". Python's UNDEF=None conflates the
    # two; explicitly coerce JSON-null to the literal string "null" first.
    s = 'null' if s is None else stringify(s)
    padding = 44 if padding is UNDEF else padding
    padchar = ' ' if padchar is UNDEF else (padchar + ' ')[0]

    if padding > -1:
        return s.ljust(padding, padchar)
    else:
        return s.rjust(-padding, padchar)


def strkey(key: Any = UNDEF) -> str:
    if key == UNDEF:
        return S_MT

    if isinstance(key, str):
        return key

    if isinstance(key, bool):
        return S_MT

    if isinstance(key, int):
        return str(key)

    if isinstance(key, float):
        if math.isfinite(key):
            return str(math.floor(key))
        return S_MT if math.isnan(key) else 'Infinity' if key > 0 else '-Infinity'

    return S_MT


def isempty(val: Any = UNDEF) -> bool:
    "Check for an 'empty' value - None, empty string, array, object."
    if val == UNDEF:
        return True

    if val == S_MT:
        return True

    if islist(val) and len(val) == 0:
        return True

    return ismap(val) and len(val) == 0


def isfunc(val: Any = UNDEF) -> bool:
    "Value is a function."
    return callable(val)


def _clz32(n):
    if n <= 0:
        return 32
    return 31 - n.bit_length() + 1


def typename(t):
    return getelem(TYPENAME, _clz32(t), TYPENAME[0])


_TYPIFY_NO_ARG = object()


def typify(value: Any = _TYPIFY_NO_ARG) -> int:
    if value is _TYPIFY_NO_ARG:
        return T_noval
    if value is None:
        return T_scalar | T_null
    if isinstance(value, bool):
        return T_scalar | T_boolean
    if isinstance(value, int):
        return T_scalar | T_number | T_integer
    if isinstance(value, float):
        import math

        if math.isnan(value):
            return T_noval
        return T_scalar | T_number | T_decimal
    if isinstance(value, str):
        return T_scalar | T_string
    if callable(value):
        return T_scalar | T_function
    if isinstance(value, list):
        return T_node | T_list
    if isinstance(value, dict):
        return T_node | T_map
    return T_node | T_instance


# A list key's index, or None. As JavaScript reads list[key], that is an integral
# number or the string String(n) prints for one: "1" and "-1", not "01", "+1" or "-0".
def _listkey(key):
    if isinstance(key, float) and key.is_integer():
        return int(key)
    if isinstance(key, str) and R_LIST_KEY.fullmatch(key):
        return int(key)
    if isinstance(key, int) and not isinstance(key, bool):
        return key
    return None


# The index key reads in a list of size items, or -1. With fromend, as getelem
# reads it, a negative key counts back from the end.
def _listindex(key, size, fromend=False):
    index = _listkey(key)
    if index is None:
        return -1
    if index < 0 and fromend:
        index += size
    return index if 0 <= index < size else -1


# As in JavaScript, only a string or a number names a map entry: True and [1] do not.
def _ismapkey(key):
    return isinstance(key, str) or _isnumber(key)


def getelem(val: Any, key: Any, alt: Any = UNDEF) -> Any:
    """
    Get a list element. Group A semantics: a stored None at the slot
    returns alt, just like an out-of-range index.
    """
    out = UNDEF

    if val is UNDEF or key is UNDEF:
        return alt

    if islist(val):
        nkey = _listindex(key, len(val), True)
        if nkey >= 0:
            out = val[nkey]

    if out is UNDEF or out is None:
        return alt() if (T_function & typify(alt)) > 0 else alt

    return out


def getprop(val: Any = UNDEF, key: Any = UNDEF, alt: Any = UNDEF) -> Any:
    """
    Safely get a property of a node. Group A semantics (per design/UNDEF_SPEC.md):
    a stored None is treated as "no value" and returns alt. Internal callers
    that need to inspect the raw stored value at a slot (preserving null)
    use _lookup.
    """
    if val is UNDEF or key is UNDEF:
        return alt

    out = alt

    if ismap(val):
        skey = str(key)
        if _ismapkey(key) and skey in val:
            out = val[skey]

    elif islist(val):
        ki = _listindex(key, len(val))
        if ki >= 0:
            out = val[ki]

    if out is None:
        return alt

    return out


def _lookup(val: Any, key: Any) -> Any:
    """Internal raw lookup: returns the literally-stored value (including
    None for JSON null), or UNDEF when the slot doesn't exist. Used by
    Group B callers that must distinguish a null slot from an absent one
    while still using a unified test runner."""
    if val is UNDEF or key is UNDEF:
        return UNDEF
    if ismap(val):
        return val.get(str(key), UNDEF) if _ismapkey(key) else UNDEF
    if islist(val):
        ki = _listindex(key, len(val))
        return val[ki] if ki >= 0 else UNDEF
    return UNDEF


def keysof(val: Any = UNDEF) -> list[str]:
    "Sorted keys of a map, or indexes of a list."
    if not isnode(val):
        return []
    elif ismap(val):
        return sorted(val.keys())
    else:
        return [str(x) for x in list(range(len(val)))]


def haskey(val: Any = UNDEF, key: Any = UNDEF) -> bool:
    "Value of property with name key in node val is defined (and not None)."
    out = getprop(val, key)
    return out is not UNDEF and out is not None


def items(val: Any = UNDEF, apply=None):
    "List the keys of a map or list as an array of [key, value] tuples."
    if not isnode(val):
        return []
    keys = keysof(val)
    out = [[k, val[k] if ismap(val) else val[int(k)]] for k in keys]
    if apply is not None:
        out = [apply(item) for item in out]
    return out


def flatten(lst, depth=None):
    if depth is None:
        depth = 1
    if not islist(lst):
        return lst
    out = []
    for item in lst:
        if islist(item) and depth > 0:
            out.extend(flatten(item, depth - 1))
        else:
            out.append(item)
    return out


def filter(val, check):
    all_items = items(val)
    numall = size(all_items)
    out = []
    for i in range(numall):
        if check(all_items[i]):
            out.append(all_items[i][1])
    return out


def escre(s: Any):
    "Escape regular expression."
    if s == UNDEF:
        s = ''
    pattern = r'([.*+?^${}()|\[\]\\])'
    return re.sub(pattern, r'\\\1', s)


# ---------------------------------------------------------------------------
# Regex utility — uniform re_* API (see /design/REGEX_API.md). The Python port
# wraps the stdlib `re` module; the dialect is the RE2 subset.
# ---------------------------------------------------------------------------


def re_compile(pattern, flags=0):
    "Compile a regex (or return as-is if already a compiled pattern)."
    if hasattr(pattern, 'pattern'):
        return pattern
    return re.compile(pattern, flags)


def re_find(pattern, input):
    "First match. Returns [whole, capture1, ...] or None."
    rx = pattern if hasattr(pattern, 'search') else re.compile(pattern)
    m = rx.search(input)
    if not m:
        return None
    return [m.group(0)] + [g if g is not None else '' for g in m.groups()]


def re_find_all(pattern, input):
    "All non-overlapping matches."
    rx = pattern if hasattr(pattern, 'finditer') else re.compile(pattern)
    out = []
    for m in rx.finditer(input):
        out.append([m.group(0)] + [g if g is not None else '' for g in m.groups()])
    return out


def re_replace(pattern, input, replacement):
    "Replace every match. `replacement` may be a string with $&/$1 or a callable."
    rx = pattern if hasattr(pattern, 'sub') else re.compile(pattern)
    if callable(replacement):

        def _cb(m):
            return replacement([m.group(0)] + [g if g is not None else '' for g in m.groups()])

        return rx.sub(_cb, input)
    # Translate $& and $1..$9 to Python's \g<0>/\1..\9
    py_repl = []
    i = 0
    while i < len(replacement):
        c = replacement[i]
        if c == '$' and i + 1 < len(replacement):
            nxt = replacement[i + 1]
            if nxt == '&':
                py_repl.append('\\g<0>')
                i += 2
                continue
            if nxt.isdigit():
                py_repl.append('\\' + nxt)
                i += 2
                continue
            if nxt == '$':
                py_repl.append('$')
                i += 2
                continue
        if c == '\\':
            py_repl.append('\\\\')
        else:
            py_repl.append(c)
        i += 1
    return rx.sub(''.join(py_repl), input)


def re_test(pattern, input):
    "Boolean test."
    rx = pattern if hasattr(pattern, 'search') else re.compile(pattern)
    return rx.search(input) is not None


def re_escape(s):
    "Alias of escre."
    return escre(s)


def escurl(s: Any):
    "Escape URLs, keeping what encodeURIComponent keeps."
    if s == UNDEF:
        s = S_MT
    return urllib.parse.quote(s, safe="!~*'()")


def replace(s, from_pat, to_str):
    "Replace a search string (all), or a regexp, in a source string."
    rs = s
    ts = typify(s)
    if (T_string & ts) == 0:
        rs = stringify(s)
    elif ((T_noval | T_null) & ts) > 0:
        rs = S_MT
    else:
        rs = stringify(s)
    if isinstance(from_pat, str):
        return rs.replace(from_pat, str(to_str))
    else:
        return re.sub(from_pat, str(to_str), rs)


def join(arr, sep=UNDEF, url=UNDEF):
    if not islist(arr):
        return S_MT
    sepdef = S_CM if sep is UNDEF or sep is None else sep
    sepre = escre(sepdef) if size(sepdef) == 1 else UNDEF

    sarr = size(arr)
    filtered = [s for s in arr if isinstance(s, str) and s != S_MT]

    result = []
    for idx, s in enumerate(filtered):
        if sepre is not UNDEF and sepre != S_MT:
            if url and idx == 0:
                s = re.sub(sepre + '+$', S_MT, s)
            else:
                if idx > 0:
                    s = re.sub('^' + sepre + '+', S_MT, s)
                if idx < sarr - 1 or not url:
                    s = re.sub(sepre + '+$', S_MT, s)
                # A match uses up the character after its run, which hides a run right
                # behind that character, so the pattern runs twice.
                runre = re.compile(
                    '([^' + sepre + ']' + sepre + ')' + sepre + '+([^' + sepre + '])'
                )
                s = runre.sub(r'\1\2', s)
                s = runre.sub(r'\1\2', s)

        if s != S_MT:
            result.append(s)

    return sepdef.join(result)


def joinurl(sarr):
    "Concatenate url part strings, merging forward slashes as needed."
    return join(sarr, '/', True)


def delprop(parent: Any, key: Any):
    """
    Delete a property from a dictionary or list.
    For arrays, the element at the index is removed and remaining elements are shifted down.
    """
    if not iskey(key):
        return parent

    if iscondensed(parent):
        raise ValueError(S_CONDENSED_IMMUTABLE)

    if ismap(parent):
        key = strkey(key)
        if key in parent:
            del parent[key]

    elif islist(parent):
        key_i = _listkey(key)
        if key_i is None:
            return parent

        # Delete list element at position key_i, shifting later elements down
        if 0 <= key_i < len(parent):
            for pI in range(key_i, len(parent) - 1):
                parent[pI] = parent[pI + 1]
            parent.pop()

    return parent


def jsonify(val: Any = UNDEF, flags: dict[str, Any] = UNDEF) -> str:
    """
    Convert a value to a formatted JSON string.
    In general, the behavior of JavaScript's JSON.stringify(val, null, 2) is followed.
    """
    flags = flags or {}

    if val is UNDEF:
        return S_null

    indent = getprop(flags, 'indent', 2)

    try:
        val = _json_finite(val)
        if indent and indent > 0:
            # JS-style pretty print: newlines, spaces, ": " between key/value.
            json_str = json.dumps(val, indent=indent, separators=(',', ': '))
        else:
            # indent=0 = compact single-line, matching the C/Rust/Lua printers.
            json_str = json.dumps(val, separators=(',', ':'))
    except Exception:
        return S_null

    if json_str is None:
        return S_null

    offset = getprop(flags, 'offset', 0)
    if offset > 0:
        lines = json_str.split('\n')
        padded = [pad(n[1], 0 - offset - size(n[1])) for n in items(lines[1:])]
        json_str = '{\n' + '\n'.join(padded)

    return json_str


def _json_finite(val: Any) -> Any:
    # json.dumps writes NaN and Infinity, where JSON.stringify writes null.
    if isinstance(val, float):
        return val if math.isfinite(val) else None
    if isinstance(val, dict):
        return {k: _json_finite(v) for k, v in val.items()}
    if isinstance(val, (list, tuple)):
        return [_json_finite(v) for v in val]
    return val


def jm(*kv: Any) -> dict[str, Any]:
    """
    Define a JSON Object using function arguments.
    Arguments are treated as key-value pairs.
    """
    kvsize = len(kv)
    o = {}

    for i in range(0, kvsize, 2):
        k = kv[i] if i < kvsize else f'$KEY{i}'
        # Handle None specially to become "null" for keys
        if k is None:
            k = 'null'
        elif isinstance(k, str):
            k = k
        else:
            k = stringify(k)
        o[k] = kv[i + 1] if i + 1 < kvsize else None

    return o


def jt(*v: Any) -> list[Any]:
    """
    Define a JSON Array using function arguments.
    """
    vsize = len(v)
    a = [None] * vsize

    for i in range(vsize):
        a[i] = v[i] if i < vsize else None

    return a


def select_AND(state, _val, _ref, store):
    if state.mode == S_MKEYPRE:
        terms = getprop(state.parent, state.key)
        ppath = slice(state.path, -1)
        point = getpath(store, ppath)

        vstore = merge([{}, store], 1)
        vstore['$TOP'] = point

        for term in terms:
            terrs = []
            validate(
                point,
                term,
                {
                    'extra': vstore,
                    'errs': terrs,
                    'meta': state.meta,
                },
            )
            if len(terrs) != 0:
                state.errs.append(
                    'AND:'
                    + pathify(ppath)
                    + '\u2a2f'
                    + stringify(point)
                    + ' fail:'
                    + stringify(terms)
                )

        gkey = getelem(state.path, -2)
        gp = getelem(state.nodes, -2)
        setprop(gp, gkey, point)

    return UNDEF


def select_OR(state, _val, _ref, store):
    if state.mode == S_MKEYPRE:
        terms = getprop(state.parent, state.key)
        ppath = slice(state.path, -1)
        point = getpath(store, ppath)

        vstore = merge([{}, store], 1)
        vstore['$TOP'] = point

        for term in terms:
            terrs = []
            validate(
                point,
                term,
                {
                    'extra': vstore,
                    'errs': terrs,
                    'meta': state.meta,
                },
            )
            if len(terrs) == 0:
                gkey = getelem(state.path, -2)
                gp = getelem(state.nodes, -2)
                setprop(gp, gkey, point)
                return UNDEF

        state.errs.append(
            'OR:' + pathify(ppath) + '\u2a2f' + stringify(point) + ' fail:' + stringify(terms)
        )

    return UNDEF


def select_NOT(state, _val, _ref, store):
    if state.mode == S_MKEYPRE:
        term = getprop(state.parent, state.key)
        ppath = slice(state.path, -1)
        point = getpath(store, ppath)

        vstore = merge([{}, store], 1)
        vstore['$TOP'] = point

        terrs = []
        validate(
            point,
            term,
            {
                'extra': vstore,
                'errs': terrs,
                'meta': state.meta,
            },
        )

        if len(terrs) == 0:
            state.errs.append(
                'NOT:' + pathify(ppath) + '\u2a2f' + stringify(point) + ' fail:' + stringify(term)
            )

        gkey = getelem(state.path, -2)
        gp = getelem(state.nodes, -2)
        setprop(gp, gkey, point)

    return UNDEF


def select_CMP(state, _val, ref, store):
    # The list form of $LIKE is validate's checker; the key form is this operator.
    if state.mode == S_MVAL and ref == '$LIKE':
        return validate_LIKE(state, _val, ref, store)

    if state.mode == S_MKEYPRE:
        term = getprop(state.parent, state.key)
        gkey = getelem(state.path, -2)
        ppath = slice(state.path, -1)
        point = getpath(store, ppath)

        pass_test = False

        # Text beside text compares as text, by its UTF-16 code units, and anything
        # else as numbers. A None bound is 0.
        if isinstance(point, str) and isinstance(term, str):
            left, right = (s.encode('utf-16-be', 'surrogatepass') for s in (point, term))
        else:
            left, right = _jsnumber(point), 0 if term is None else _jsnumber(term)

        if (
            (ref == '$GT' and left > right)
            or (ref == '$LT' and left < right)
            or (ref == '$GTE' and left >= right)
            or (ref == '$LTE' and left <= right)
        ):
            pass_test = True
        elif ref == '$LIKE':
            import re as re_mod

            if re_mod.search(term, stringify(point)):
                pass_test = True

        if pass_test:
            gp = getelem(state.nodes, -2)
            setprop(gp, gkey, point)
        else:
            state.errs.append(
                'CMP: '
                + pathify(ppath)
                + '\u2a2f'
                + stringify(point)
                + ' fail:'
                + ref
                + ' '
                + stringify(term)
            )

    return UNDEF


def select(children: Any, query: Any) -> list[Any]:
    """
    Select children from a top-level object that match a MongoDB-style query.
    Supports $and, $or, and equality comparisons.
    For arrays, children are elements; for objects, children are values.
    """
    if not isnode(children):
        return []

    if ismap(children):
        children = [setprop(v, S_DKEY, k) or v for k, v in items(children)]
    else:
        children = [setprop(n, S_DKEY, i) or n if ismap(n) else n for i, n in enumerate(children)]

    results = []
    meta = {S_BEXACT: True}
    injdef = {
        'errs': [],
        'meta': meta,
        'extra': {
            '$AND': select_AND,
            '$OR': select_OR,
            '$NOT': select_NOT,
            '$GT': select_CMP,
            '$LT': select_CMP,
            '$GTE': select_CMP,
            '$LTE': select_CMP,
            '$LIKE': select_CMP,
        },
    }

    q = clone(query)

    _openquery(q)

    for child in children:
        injdef['errs'] = []

        # The record whose $KEY is the tag, and no key of its own.
        setprop(meta, S_BKEY, child)

        validate(child, clone(q), injdef)

        if size(injdef['errs']) == 0:
            results.append(child)

    return results


# Open every map in a select query, so a child may hold keys the query does
# not name, but leave a directive's literals as written: what $EXACT
# compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
# maps $MATCH and $DEFS hold are not specs, though their members are.
def _openquery(q: Any) -> None:
    if ismap(q):
        setprop(q, '`$OPEN`', getprop(q, '`$OPEN`', True))
        for key in keysof(q):
            holder = key in ('`$MATCH`', '`$DEFS`') and ismap(q[key])
            if holder:
                for hkey in keysof(q[key]):
                    _openquery(q[key][hkey])
            else:
                _openquery(q[key])
    elif islist(q):
        head = q[0] if q else UNDEF
        exact = head == '`$EXACT`'
        bounded = head in ('`$NOF`', '`$LEN`', '`$RANGE`', '`$CONTAINS`')
        for i, item in enumerate(q):
            if i == 0 or not (exact or (bounded and i == 1)):
                _openquery(item)


def _stringify_default(val: Any) -> str:
    if callable(val):
        return S_FUNCVIZ
    raise TypeError('not JSON serializable')


def stringify(val: Any = _ABSENT, maxlen: int = UNDEF, pretty: Any = None):
    "Safely stringify a value for printing (NOT JSON!)."

    pretty = bool(pretty)
    valstr = S_MT

    # Canonical: stringify(undefined) is "" (or "<>" pretty), while
    # stringify(null) is "null". Python conflates both onto None, so we use the
    # _ABSENT sentinel to mean "no value supplied" (undefined). An explicit None
    # is JSON null and falls through to json.dumps below, which yields "null".
    if val is _ABSENT:
        return '<>' if pretty else valstr

    if isinstance(val, str):
        valstr = val
    else:
        try:
            valstr = json.dumps(
                val, sort_keys=True, separators=(',', ':'), default=_stringify_default
            )
            valstr = valstr.replace('"', '')
        except Exception:
            valstr = '__STRINGIFY_FAILED__'

    if maxlen is not UNDEF and maxlen is not None and maxlen > -1:
        js = valstr[:maxlen]
        valstr = (js[: maxlen - 3] + '...') if maxlen < len(valstr) else valstr

    if pretty:
        colors = [81, 118, 213, 39, 208, 201, 45, 190, 129, 51, 160, 121, 226, 33, 207, 69]
        c = ['\x1b[38;5;' + str(n) + 'm' for n in colors]
        r = '\x1b[0m'
        d = 0
        o = c[0]
        t = o
        for ch in valstr:
            if ch in ('{', '['):
                d += 1
                o = c[d % len(c)]
                t += o + ch
            elif ch in ('}', ']'):
                t += o + ch
                d -= 1
                o = c[d % len(c)]
            else:
                t += o + ch
        valstr = t + r

    return valstr


def pathify(val: Any = _ABSENT, startin: int = UNDEF, endin: int = UNDEF) -> str:
    pathstr = UNDEF

    # Convert input to a path array
    path = val if islist(val) else [val] if iskey(val) else UNDEF

    # [val] if isinstance(val, str) else \
    # [val] if isinstance(val, (int, float)) else \

    # Determine starting index and ending index
    start = 0 if startin is UNDEF else startin if startin > -1 else 0
    end = 0 if endin is UNDEF else endin if endin > -1 else 0

    if path != UNDEF and start >= 0:
        path = path[start : len(path) - end]

        if len(path) == 0:
            pathstr = '<root>'
        else:
            # Filter path parts to include only valid keys
            filtered_path = [p for p in path if iskey(p)]

            # Map path parts: convert numbers to strings and remove any dots
            mapped_path = []
            for p in filtered_path:
                if isinstance(p, (int, float)):
                    mapped_path.append(strkey(p))
                else:
                    mapped_path.append(str(p).replace('.', S_MT))

            pathstr = S_DT.join(mapped_path)

    # Handle the case where we couldn't create a path.
    # Canonical: an absent (undefined) value renders "<unknown-path>", while an
    # explicit JSON null renders "<unknown-path:null>". _ABSENT distinguishes
    # the two (Python conflates both onto None otherwise).
    if pathstr is UNDEF:
        pathstr = f'<unknown-path{S_MT if val is _ABSENT else S_CN + stringify(val, 47)}>'

    return pathstr


def clone(val: Any = UNDEF):
    """
    Clone a JSON-like data structure.
    NOTE: function value references are copied, *not* cloned.
    """
    if val == UNDEF:
        return UNDEF

    try:
        # Fast path: plain JSON data round-trips directly, avoiding the two full
        # recursive passes (replacer + reviver) the ref-capturing path below
        # needs. Non-serialisable values (functions / instances) raise TypeError
        # and fall through to that path.
        return json.loads(json.dumps(val, separators=(',', ':')))
    except TypeError:
        pass

    refs = []

    def plain(item):
        return json.loads(json.dumps(item))

    def replacer(item):
        # A text that reads like a placeholder has to come back as itself.
        if callable(item) or (
            isinstance(item, str) and item[:1] == S_BT and R_CLONE_REF.fullmatch(item)
        ):
            refs.append(item)
            return f'`$FUNCTION:{len(refs) - 1}`'
        elif isinstance(item, dict):
            return {k: replacer(v) for k, v in item.items()}
        elif isinstance(item, (list, tuple)):
            return [replacer(elem) for elem in item]
        elif hasattr(item, 'to_json'):
            return replacer(plain(item.to_json()))
        elif hasattr(item, '__dict__'):
            return replacer(plain(item.__dict__))
        else:
            return item

    transformed = replacer(val)

    json_str = json.dumps(transformed, separators=(',', ':'))

    def reviver(item):
        if isinstance(item, str):
            match = R_CLONE_REF.fullmatch(item)
            if match:
                index = int(match.group(1))
                return refs[index]
            else:
                return item
        elif isinstance(item, list):
            return [reviver(elem) for elem in item]
        elif isinstance(item, dict):
            return {k: reviver(v) for k, v in item.items()}
        else:
            return item

    parsed = json.loads(json_str)

    return reviver(parsed)


def setprop(parent: Any, key: Any, val: Any):
    """
    Safely set a property on a dictionary or list.

    Mirrors TS canonical: setprop SETS, including JSON null. Callers wanting
    to delete must use delprop. (Python's UNDEF==None previously conflated
    "absent" and "JSON null"; the delete-on-None behaviour silently dropped
    null values, breaking $ANY validation. See Injection.setval for the
    delete-on-undef logic.)

    - For lists, negative key -> prepend.
    - For lists, key > len(list) -> append.
    """
    if not iskey(key):
        return parent

    if iscondensed(parent):
        raise ValueError(S_CONDENSED_IMMUTABLE)

    if ismap(parent):
        key = str(key)
        parent[key] = val

    elif islist(parent):
        key_i = _listkey(key)
        if key_i is None:
            return parent

        if key_i >= 0:
            key_i = min(key_i, len(parent))
            if key_i >= len(parent):
                parent.append(val)
            else:
                parent[key_i] = val
        else:
            parent.insert(0, val)

    return parent


MAXDEPTH = 32


def walk(
    val: Any,
    apply: Any = None,
    key: Any = UNDEF,
    parent: Any = UNDEF,
    path: Any = UNDEF,
    *,
    before: Any = None,
    after: Any = None,
    maxdepth: Any = None,
    pool: Any = UNDEF,
):
    """
    Walk a data structure depth-first.
    Supports before (pre-descent) and after (post-descent) callbacks.
    For backward compat, `apply` is treated as the after callback.

    The `path` argument passed to the before/after callbacks is a single
    mutable list per depth, shared across all callback invocations for
    the lifetime of this top-level walk call. Callbacks that need to
    store the path MUST clone it (e.g. ``path[:]`` or ``list(path)``);
    the contents will otherwise be overwritten by subsequent visits.
    """
    if pool is UNDEF:
        pool = [[]]
    if path is UNDEF:
        path = pool[0]

    _before = before
    _after = after if after is not None else apply

    depth = len(path)

    out = val if _before is None else _before(key, val, parent, path)

    md = maxdepth if maxdepth is not None and maxdepth >= 0 else MAXDEPTH
    if md == 0 or (md > 0 and md <= depth):
        return out

    if isnode(out):
        child_depth = depth + 1
        # Grow pool on demand: pool[n] is a reusable path list of length n.
        # Appending at index i creates a list of length i, matching index.
        while len(pool) <= child_depth:
            pool.append([None] * len(pool))
        child_path = pool[child_depth]
        # Sync prefix [0..depth-1] from the current path. Only needed once
        # per parent: siblings share the same prefix and will each
        # overwrite slot [depth] below.
        for i in range(depth):
            child_path[i] = path[i]

        for ckey, child in items(out):
            child_path[depth] = str(ckey)
            result = walk(
                child,
                key=ckey,
                parent=out,
                path=child_path,
                before=_before,
                after=_after,
                maxdepth=md,
                pool=pool,
            )
            if ismap(out):
                out[str(ckey)] = result
            elif islist(out):
                out[int(ckey)] = result

    if _after is not None:
        out = _after(key, out, parent, path)

    return out


def merge(objs: list[Any] = UNDEF, maxdepth: Any = None) -> Any:
    """
    Merge a list of values into each other. Later values have
    precedence.  Nodes override scalars. Node kinds (list or map)
    override each other, and do *not* merge.  The first element is
    modified.
    """

    md = MAXDEPTH if maxdepth is None else max(maxdepth, 0)

    if not islist(objs):
        return objs

    lenlist = len(objs)

    if lenlist == 0:
        return UNDEF
    if lenlist == 1:
        return objs[0]

    out = getprop(objs, 0, {})

    for oI in range(1, lenlist):
        obj = objs[oI]

        if not isnode(obj):
            out = obj
        else:
            cur = [out]
            dst = [out]

            def before(key, val, _parent, path, cur=cur, dst=dst):
                pI = size(path)

                if md <= pI:
                    cur_len = len(cur)
                    if pI >= cur_len:
                        cur.extend([UNDEF] * (pI + 1 - cur_len))
                    cur[pI] = val
                    if pI > 0 and pI - 1 < len(cur):
                        setprop(cur[pI - 1], key, val)
                    return UNDEF

                elif not isnode(val):
                    cur_len = len(cur)
                    if pI >= cur_len:
                        cur.extend([UNDEF] * (pI + 1 - cur_len))
                    cur[pI] = val

                else:
                    dst_len = len(dst)
                    if pI >= dst_len:
                        dst.extend([UNDEF] * (pI + 1 - dst_len))
                    cur_len = len(cur)
                    if pI >= cur_len:
                        cur.extend([UNDEF] * (pI + 1 - cur_len))

                    dst[pI] = getprop(dst[pI - 1], key) if pI > 0 else dst[pI]
                    tval = dst[pI]

                    if (islist(val) and islist(tval)) or (ismap(val) and ismap(tval)):
                        cur[pI] = tval
                    else:
                        # Otherwise the override wins: it is copied, taking nothing
                        # from the destination, so no later merge writes into it.
                        cur[pI] = [] if islist(val) else {}
                        dst[pI] = UNDEF

                return val

            def after(key, _val, parent, path, cur=cur):
                cI = size(path)
                if cI < 1:
                    return cur[0] if len(cur) > 0 else _val

                target = cur[cI - 1] if cI - 1 < len(cur) else UNDEF
                value = cur[cI] if cI < len(cur) else UNDEF

                setprop(target, key, value)

                # walk writes this back into the override, so it is the
                # override's own child, read raw so a None stays None.
                return _lookup(parent, key)

            out = walk(obj, before=before, after=after)

    if md == 0:
        out = getprop(objs, lenlist - 1, UNDEF)
        out = [] if islist(out) else {} if ismap(out) else out

    return out


def getpath(store, path, injdef=UNDEF):
    """
    Get a value from the store using a path.
    Supports relative paths (..), escaping ($$), and special syntax.
    """
    # Operate on a string array.
    if islist(path):
        parts = []
        for part in path:
            if _isnumber(part):
                parts.append(_condensestr(part))
            elif isinstance(part, str):
                parts.append(part)
            else:
                return UNDEF
    elif isinstance(path, str):
        parts = path.split(S_DT)
    elif _isnumber(path):
        parts = [_condensestr(path)]
    else:
        return UNDEF

    # A condensed store answers a path as the node it was built from does,
    # touching only the nodes on the path. A base needs the whole node.
    if iscondensed(store):
        base = injdef.base if isinstance(injdef, Injection) else getprop(injdef, S_base)
        if base is None:
            # A stored null reads as absent, as through getprop.
            return condenseMaterialise(store, condenseResolve(store, store[S_condroot], parts))
        store = expand(store)

    val = store
    # Support both dict-style injdef and Injection instance
    if isinstance(injdef, Injection):
        base = injdef.base
        dparent = injdef.dparent
        inj_meta = injdef.meta
        inj_key = injdef.key
        dpath = injdef.dpath
    else:
        base = getprop(injdef, S_base) if injdef else UNDEF
        dparent = getprop(injdef, 'dparent') if injdef else UNDEF
        inj_meta = getprop(injdef, 'meta') if injdef else UNDEF
        inj_key = getprop(injdef, 'key') if injdef else UNDEF
        dpath = getprop(injdef, 'dpath') if injdef else UNDEF

    src = getprop(store, base, store) if base else store
    numparts = size(parts)

    # An empty path (incl empty string) just finds the store.
    if path is UNDEF or store is UNDEF or (numparts == 1 and parts[0] == S_MT) or numparts == 0:
        val = src
        return val
    elif numparts > 0:
        # Check for $ACTIONs
        if numparts == 1:
            val = getprop(store, parts[0])

        if not isfunc(val):
            val = src

            # Check for meta path syntax
            m = R_META_PATH.match(parts[0]) if parts[0] else None
            if m and inj_meta:
                val = getprop(inj_meta, m.group(1))
                parts[0] = m.group(3)

            for pI in range(numparts):
                if val is UNDEF:
                    break

                part = parts[pI]

                # Handle special path components
                if injdef and part == S_DKEY:
                    part = inj_key if inj_key is not UNDEF else part
                elif isinstance(part, str) and part.startswith('$GET:'):
                    # $GET:path$ -> get store value, use as path part (string)
                    part = stringify(getpath(src, part[5:-1]))
                elif isinstance(part, str) and part.startswith('$REF:'):
                    # $REF:refpath$ -> get spec value, use as path part (string)
                    part = stringify(getpath(getprop(store, S_DSPEC), part[5:-1]))
                elif injdef and isinstance(part, str) and part.startswith('$META:'):
                    # $META:metapath$ -> get meta value, use as path part (string)
                    part = stringify(getpath(inj_meta, part[6:-1]))

                # $$ escapes $ (path parts can be int e.g. list indices).
                # Skip the regex for the common segment with no '$$'.
                if not isinstance(part, str):
                    part = strkey(part)
                elif '$$' in part:
                    part = R_DOUBLE_DOLLAR.sub('$', part)

                if part == S_MT:
                    ascends = 0
                    while pI + 1 < len(parts) and parts[pI + 1] == S_MT:
                        ascends += 1
                        pI += 1

                    if injdef and ascends > 0:
                        if pI == len(parts) - 1:
                            ascends -= 1

                        if ascends == 0:
                            val = dparent
                        else:
                            fullpath = flatten([slice(dpath, 0 - ascends), parts[pI + 1 :]])
                            val = getpath(store, fullpath) if ascends <= size(dpath) else UNDEF
                            break
                    else:
                        val = dparent
                else:
                    val = getprop(val, part)

    # Injdef may provide a custom handler to modify found value.
    handler = (
        injdef.handler
        if isinstance(injdef, Injection)
        else (getprop(injdef, 'handler') if injdef else UNDEF)
    )
    if handler and isfunc(handler):
        ref = pathify(path)
        val = handler(injdef, val, ref, store)

    return val


def setpath(store, path, val, injdef=UNDEF):
    # Same contract as setprop/delprop: a condensed store is immutable.
    if iscondensed(store):
        raise ValueError(S_CONDENSED_IMMUTABLE)

    pathType = typify(path)

    if (T_list & pathType) > 0:
        parts = path
    elif (T_string & pathType) > 0:
        parts = path.split(S_DT)
    elif (T_number & pathType) > 0:
        parts = [path]
    else:
        return UNDEF

    base = getprop(injdef, S_base) if injdef else UNDEF
    numparts = size(parts)
    parent = getprop(store, base, store)

    for pI in range(numparts - 1):
        partKey = getelem(parts, pI)
        nextParent = getprop(parent, partKey)
        if not isnode(nextParent):
            nextPart = getelem(parts, pI + 1)
            nextParent = [] if (T_number & typify(nextPart)) > 0 else {}
            setprop(parent, partKey, nextParent)
        parent = nextParent

    if DELETE is val:
        delprop(parent, getelem(parts, -1))
    else:
        setprop(parent, getelem(parts, -1), val)

    return parent


def inject(val, store, injdef=UNDEF):
    """
    Inject values from `store` into `val` recursively, respecting backtick syntax.
    """
    # Reuse existing injection state during recursion; otherwise create a new one.
    if isinstance(injdef, Injection):
        inj = injdef
    else:
        inj = injdef  # may be dict/UNDEF; used below via getprop
        # Create state if at root of injection. The input value is placed
        # inside a virtual parent holder to simplify edge cases.
        parent = {S_DTOP: val}
        inj = Injection(
            mode=S_MVAL,
            full=False,
            keyI=0,
            keys=[S_DTOP],
            key=S_DTOP,
            val=val,
            parent=parent,
            path=[S_DTOP],
            nodes=[parent],
            handler=_injecthandler,
            base=S_DTOP,
            modify=getprop(injdef, 'modify') if injdef else None,
            meta=getprop(injdef, 'meta', {}),
            errs=getprop(store, S_DERRS, []),
        )
        inj.dparent = store
        inj.dpath = [S_DTOP]
        inj.root = parent  # Virtual root so we can return it after $EACH etc. replace it

        if injdef is not UNDEF:
            if getprop(injdef, 'extra'):
                inj.extra = getprop(injdef, 'extra')
            if getprop(injdef, 'handler'):
                inj.handler = getprop(injdef, 'handler')
            if getprop(injdef, 'dparent'):
                inj.dparent = getprop(injdef, 'dparent')
            if getprop(injdef, 'dpath'):
                inj.dpath = getprop(injdef, 'dpath')

    inj.descend()

    inj.named = False

    # Descend into node.
    if isnode(val):
        # Keys are sorted alphanumerically to ensure determinism.
        # Injection transforms (`$FOO`) are processed *after* other keys.
        if ismap(val):
            normal_keys = [k for k in val if S_BDS not in k]
            normal_keys.sort()
            transform_keys = [k for k in val if S_BDS in k]
            transform_keys.sort()
            nodekeys = normal_keys + transform_keys
            inj.named = len(normal_keys) > 0
        else:
            nodekeys = list(range(len(val)))

        # Each child key-value pair is processed in three injection phases:
        # 1. inj.mode='key:pre' - Key string is injected, returning a possibly altered key.
        # 2. inj.mode='val' - The child value is injected.
        # 3. inj.mode='key:post' - Key string is injected again, allowing child mutation.
        nkI = 0
        while nkI < len(nodekeys):
            childinj = inj.child(nkI, nodekeys)
            nodekey = childinj.key
            childinj.mode = S_MKEYPRE

            # Perform the key:pre mode injection on the child key.
            prekey = _injectstr(nodekey, store, childinj)

            # The injection may modify child processing.
            nkI = childinj.keyI
            nodekeys = childinj.keys

            # Prevent further processing by returning an undefined prekey
            if prekey is not UNDEF:
                childinj.val = getprop(val, prekey)
                childinj.mode = S_MVAL

                # Perform the val mode injection on the child value.
                inject(childinj.val, store, childinj)

                # The injection may modify child processing.
                nkI = childinj.keyI
                nodekeys = childinj.keys

                # Perform the key:post mode injection on the child key.
                childinj.mode = S_MKEYPOST
                _injectstr(nodekey, store, childinj)

                # The injection may modify child processing.
                nkI = childinj.keyI
                nodekeys = childinj.keys

            nkI += 1

        if islist(val):
            val[:] = [v for v in val if v is not SKIP]

    # Inject paths into string scalars.
    elif isinstance(val, str):
        inj.mode = S_MVAL
        val = _injectstr(val, store, inj)
        if val is not SKIP:
            inj.setval(val)

    # Custom modification.
    if inj.modify and val is not SKIP:
        mkey = inj.key
        mparent = inj.parent
        mval = getprop(mparent, mkey)

        inj.modify(UNDEF if mval is SKIP else mval, mkey, mparent, inj)

    inj.val = val

    # Return the (possibly transform-replaced) root only at top level (prior is None).
    # A transform that removed the root, such as a $REF that names nothing, leaves no
    # value: UNDEF, or the injdef's _noval for a caller that must tell it from a null.
    if getattr(inj, 'prior', None) is None and getattr(inj, 'root', None) is not None:
        if _present(inj.root, S_DTOP):
            return _lookup(inj.root, S_DTOP)
        return getprop(injdef, '_noval')
    if inj.key == S_DTOP and inj.parent is not UNDEF and haskey(inj.parent, S_DTOP):
        return getprop(inj.parent, S_DTOP)
    return val


# Default inject handler for transforms. If the path resolves to a function,
# call the function passing the injection state. This is how transforms operate.
def _injecthandler(inj, val, ref, store):
    out = val
    iscmd = isfunc(val) and (ref == UNDEF or (isinstance(ref, str) and ref.startswith(S_DS)))

    # Only call val function if it is a special command ($NAME format).
    if iscmd:
        try:
            num_params = len(inspect.signature(val).parameters)
        except (ValueError, TypeError):
            num_params = 4
        if num_params >= 5:
            out = val(inj, val, inj.dparent, ref, store)
        else:
            out = val(inj, val, ref, store)

    # Update parent with value. Ensures references remain in node tree.
    else:
        if inj.mode == S_MVAL and inj.full:
            inj.setval(val)

    return out


# -----------------------------------------------------------------------------
# Transform helper functions (these are injection handlers).


def transform_DELETE(inj, val, ref, store):
    """
    Injection handler to delete a key from a map/list.
    """
    inj.setval(UNDEF)
    return UNDEF


def transform_COPY(inj, val, ref, store):
    """
    Injection handler to copy a value from source data under the same key.
    """
    mode = inj.mode
    key = inj.key

    out = UNDEF
    if mode.startswith('key'):
        out = key
    else:
        # If dparent is a scalar (not a node): at root (path length 1) use whole data; when nested
        # (path length > 2) use dparent; at first level (path length 2): if key is a list index
        # we're at a list item (dparent already indexed) -> use dparent; else omit key (UNDEF).
        if not isnode(inj.dparent):
            if len(inj.path) != 2:
                out = inj.dparent
            else:
                try:
                    int(key)  # list index -> we're at the list item value
                    out = inj.dparent
                except (ValueError, TypeError):
                    out = UNDEF
        else:
            out = getprop(inj.dparent, key)
        inj.setval(out)

    return out


def transform_KEY(inj, val, ref, store):
    """
    Injection handler to inject the parent's key (or a specified key).
    """
    mode = inj.mode
    path = inj.path
    parent = inj.parent

    if mode == S_MKEYPRE:
        # Preserve the key during pre phase so value phase runs
        return inj.key
    if mode != S_MVAL:
        return UNDEF

    keyspec = getprop(parent, S_BKEY)
    if keyspec is not UNDEF:
        # Explicitly delete the marker key.
        delprop(parent, S_BKEY)
        return getprop(inj.dparent, keyspec)

    # If no explicit keyspec, and current data has a field matching this key,
    # use that value (common case: { k: '`$KEY`' } to pull dparent['k']).
    if ismap(inj.dparent) and inj.key is not UNDEF and haskey(inj.dparent, inj.key):
        return getprop(inj.dparent, inj.key)

    meta = getprop(parent, S_BANNO)
    return getprop(meta, S_KEY, getprop(path, len(path) - 2))


def transform_ANNO(inj, val, ref, store):
    """
    Annotate node. Does nothing itself, just used by other injectors, and is removed when called.
    """
    parent = inj.parent
    delprop(parent, S_BANNO)
    return UNDEF


def transform_MERGE(inj, val, ref, store):
    """
    Injection handler to merge a list of objects onto the parent object.
    If the transform data is an empty string, merge the top-level store.
    """
    mode = inj.mode
    key = inj.key
    parent = inj.parent

    out = UNDEF

    if mode == S_MKEYPRE:
        out = key

    # Operate after child values have been transformed.
    elif mode == S_MKEYPOST:
        out = key

        args = getprop(parent, key)
        args = args if islist(args) else [args]

        # Remove the $MERGE command from a parent map.
        delprop(inj.parent, inj.key)

        # Literals in the parent have precedence, but we still merge onto
        # the parent object, so that node tree references are not changed.
        mergelist = [parent, *args, clone(parent)]

        merge(mergelist)

    # List syntax: parent is an array like ['`$MERGE`', ...]
    elif mode == S_MVAL and islist(parent):
        # Only act on the transform element at index 0
        if strkey(inj.key) == '0' and size(parent) > 0:
            # Drop the command element so remaining args become the list content
            del parent[0]
            # Return the new first element as the injected scalar
            out = getprop(parent, 0)
        else:
            out = getprop(parent, inj.key)

    return out


def transform_EACH(inj, val, ref, store):
    """
    Injection handler to convert the current node into a list by iterating over
    a source node. Format: ['`$EACH`','`source-path`', child-template]
    """
    mode = inj.mode
    keys_ = inj.keys
    path = inj.path
    parent = inj.parent
    nodes_ = inj.nodes

    if keys_ is not UNDEF:
        # Only keep the transform item (first). Avoid further spurious keys.
        keys_[:] = keys_[:1]

    if mode != S_MVAL or path is UNDEF or nodes_ is UNDEF:
        return UNDEF

    # parent here is the array [ '$EACH', 'source-path', {... child ...} ]
    srcpath = parent[1] if len(parent) > 1 else UNDEF
    child_template = clone(parent[2]) if len(parent) > 2 else UNDEF

    # Source data
    srcstore = getprop(store, inj.base, store)
    src = getpath(srcstore, srcpath, inj)

    # Create parallel data structures:
    # source entries :: child templates
    tcurrent = []
    tval = []

    tkey = path[-2] if len(path) >= 2 else UNDEF
    target = nodes_[-2] if len(nodes_) >= 2 else nodes_[-1]

    rval = []

    if isnode(src):
        if islist(src):
            tval = [clone(child_template) for _ in src]
        else:
            # Convert dict to a list of child templates
            tval = []
            for k in src:
                # Keep key in meta for usage by `$KEY`
                copy_child = clone(child_template)
                if ismap(copy_child):
                    setprop(copy_child, S_BANNO, {S_KEY: k})
                tval.append(copy_child)
        tcurrent = list(src.values()) if ismap(src) else src

        if size(tval) > 0:
            # Build tcurrent structure matching TypeScript approach
            ckey = getelem(path, -2) if len(path) >= 2 else UNDEF
            tpath = path[:-1] if len(path) > 0 else []

            # Build dpath: [S_DTOP, ...srcpath parts, '$:' + ckey]
            dpath = [S_DTOP]
            if isinstance(srcpath, str) and srcpath:
                for part in srcpath.split(S_DT):
                    if part != S_MT:
                        dpath.append(part)
            if ckey is not UNDEF:
                dpath.append('$:' + str(ckey))

            tcur = {ckey: tcurrent}

            if size(tpath) > 1:
                pkey = getelem(path, -3, S_DTOP)
                tcur = {pkey: tcur}
                dpath.append('$:' + str(pkey))

            # Create child injection state
            tinj = inj.child(0, [ckey] if ckey is not UNDEF else [])
            tinj.path = tpath
            tinj.nodes = nodes_[:-1] if len(nodes_) > 0 else []
            tinj.parent = getelem(tinj.nodes, -1) if len(tinj.nodes) > 0 else UNDEF

            if ckey is not UNDEF and tinj.parent is not UNDEF:
                setprop(tinj.parent, ckey, tval)

            tinj.val = tval
            tinj.dpath = dpath
            tinj.dparent = tcur

            # Inject the entire list at once
            inject(tval, store, tinj)
            rval = tinj.val

    setprop(target, tkey, rval)

    return rval[0] if islist(rval) and size(rval) > 0 else UNDEF


def transform_PACK(inj, val, ref, store):
    mode = inj.mode
    key = inj.key
    path = inj.path
    parent = inj.parent
    nodes_ = inj.nodes

    if mode != S_MKEYPRE or not isinstance(key, str) or path is UNDEF or nodes_ is UNDEF:
        return UNDEF

    args_val = getprop(parent, key)
    if not islist(args_val) or size(args_val) < 2:
        return UNDEF

    srcpath = args_val[0]
    origchildspec = args_val[1]

    tkey = getelem(path, -2)
    pathsize = size(path)
    target = getelem(nodes_, pathsize - 2, lambda: getelem(nodes_, pathsize - 1))

    srcstore = getprop(store, inj.base, store)
    src = getpath(srcstore, srcpath, inj)

    if not islist(src):
        if ismap(src):
            src_items = items(src)
            new_src = []
            for item in src_items:
                setprop(item[1], S_BANNO, {S_KEY: item[0]})
                new_src.append(item[1])
            src = new_src
        else:
            src = UNDEF

    if src is UNDEF:
        return UNDEF

    keypath = getprop(origchildspec, S_BKEY)
    childspec = delprop(origchildspec, S_BKEY)

    child = getprop(childspec, S_BVAL, childspec)

    tval = {}
    for item in items(src):
        srckey = item[0]
        srcnode = item[1]

        k = srckey
        if keypath is not UNDEF:
            if isinstance(keypath, str) and keypath.startswith(S_BT):
                k = inject(keypath, merge([{}, store, {S_DTOP: srcnode}], 1))
            else:
                k = getpath(srcnode, keypath, inj)

        tchild = clone(child)
        setprop(tval, k, tchild)

        anno = getprop(srcnode, S_BANNO)
        if anno is UNDEF:
            delprop(tchild, S_BANNO)
        else:
            setprop(tchild, S_BANNO, anno)

    rval = {}

    if not isempty(tval):
        tsrc = {}
        for i, n in enumerate(src):
            if keypath is UNDEF:
                kn = i
            elif isinstance(keypath, str) and keypath.startswith(S_BT):
                kn = inject(keypath, merge([{}, store, {S_DTOP: n}], 1))
            else:
                kn = getpath(n, keypath, inj)
            setprop(tsrc, kn, n)

        tpath = slice(inj.path, -1)
        ckey = getelem(inj.path, -2)
        dpath = flatten([S_DTOP, srcpath.split(S_DT), '$:' + str(ckey)])

        tcur = {ckey: tsrc}

        if size(tpath) > 1:
            pkey = getelem(inj.path, -3, S_DTOP)
            tcur = {pkey: tcur}
            dpath.append('$:' + str(pkey))

        tinj = inj.child(0, [ckey])
        tinj.path = tpath
        tinj.nodes = slice(inj.nodes, -1)
        tinj.parent = getelem(tinj.nodes, -1)
        tinj.val = tval
        tinj.dpath = dpath
        tinj.dparent = tcur

        inject(tval, store, tinj)
        rval = tinj.val

    setprop(target, tkey, rval)

    return UNDEF


def transform_REF(inj, _val, _ref, store):
    """
    Reference original spec (enables recursive transformations)
    Format: ['`$REF`', '`spec-path`']
    """
    if inj.mode != S_MVAL:
        return UNDEF

    # ['`$REF`', 'ref-path']: a relative path starts where this slot is, so .x is a sibling.
    refpath = getprop(inj.parent, 1)
    inj.keyI = len(inj.keys)

    # Spec reference
    spec_func = getprop(store, S_DSPEC)
    if not callable(spec_func):
        return UNDEF
    spec = spec_func()
    dpath = slice(inj.path, 1, -2)
    refinj = {'dpath': dpath, 'dparent': getpath(spec, dpath)}
    ref = getpath(spec, refpath, refinj)

    # A chain of references that comes back to a path it has named names nothing.
    seen = [refpath]
    nxt = ref
    while islist(nxt) and _lookup(nxt, 0) == '`$REF`':
        if _lookup(nxt, 1) in seen:
            ref = UNDEF
            break
        seen.append(_lookup(nxt, 1))
        nxt = getpath(spec, _lookup(nxt, 1), refinj)

    # Check if ref has another $REF inside
    hasSubRef = False
    if isnode(ref):

        def check_subref(k, v, parent, path):
            nonlocal hasSubRef
            if v == '`$REF`':
                hasSubRef = True
            return v

        walk(ref, check_subref)

    # A recursive reference stops where the data does.
    tval = getpath(store, slice(inj.path, 0, len(inj.path) - 1))
    rval = clone(ref) if not hasSubRef or tval is not UNDEF else UNDEF

    # The enclosing loop injects the referenced spec in this list's place, so
    # neither this pass nor this element leaves a value for modify to check.
    grandparent = inj.setval(rval, 2)

    prior = inj.prior
    if prior is not None:
        prior.modify = None
        if islist(grandparent) or rval is not UNDEF:
            prior.keyI -= 1

    return SKIP


def _jsnumber(v):
    """Number() over a scalar: NaN where it holds no number."""
    if isinstance(v, str):
        v = v.strip()
        if R_RADIX.fullmatch(v):
            return int(v, 0)
        if R_DECIMAL.fullmatch(v):
            return float(v)
        return math.nan if v else 0
    return v if isinstance(v, (int, float)) else math.nan


def _fmt_number(_k, v, *_args):
    if isnode(v):
        return v
    n = _jsnumber(v)
    if abs(n) < math.inf and n == int(n):
        return int(n)
    return 0 if n != n else n


def _fmt_integer(_k, v, *_args):
    if isnode(v):
        return v
    n = _jsnumber(v)
    return int(n) if abs(n) < math.inf else 0


def _jsstr(v):
    if v is None:
        return 'null'
    if isinstance(v, bool):
        return 'true' if v else 'false'
    return str(v)


FORMATTER = {
    'identity': lambda _k, v, *_a: v,
    'upper': lambda _k, v, *_a: v if isnode(v) else _jsstr(v).upper(),
    'lower': lambda _k, v, *_a: v if isnode(v) else _jsstr(v).lower(),
    'string': lambda _k, v, *_a: v if isnode(v) else _jsstr(v),
    'number': _fmt_number,
    'integer': _fmt_integer,
    'concat': lambda k, v, *_a: (
        join(items(v, lambda n: '' if isnode(n[1]) else _jsstr(n[1])), '')
        if k is None and islist(v)
        else v
    ),
}


def checkPlacement(modes, ijname, parentTypes, inj):
    mode_num = _MODE_TO_NUM.get(inj.mode, 0)
    if (modes & mode_num) == 0:
        allowed = [m for m in [M_KEYPRE, M_KEYPOST, M_VAL] if modes & m]
        placements = join(items(allowed, lambda n: _PLACEMENT.get(n[1], '')), ',')
        inj.errs.append(
            '$'
            + ijname
            + ': invalid placement as '
            + _PLACEMENT.get(mode_num, '')
            + ', expected: '
            + placements
            + '.'
        )
        return False
    if not isempty(parentTypes):
        ptype = typify(inj.parent)
        if (parentTypes & ptype) == 0:
            inj.errs.append(
                '$'
                + ijname
                + ': invalid placement in parent '
                + typename(ptype)
                + ', expected: '
                + typename(parentTypes)
                + '.'
            )
            return False
    return True


def injectorArgs(argTypes, args):
    numargs = size(argTypes)
    found = [UNDEF] * (1 + numargs)
    found[0] = UNDEF
    for argI in range(numargs):
        arg = getelem(args, argI)
        argType = typify(arg)
        if (argTypes[argI] & argType) == 0:
            found[0] = (
                'invalid argument: '
                + stringify(arg, 22)
                + ' ('
                + typename(argType)
                + ' at position '
                + str(1 + argI)
                + ') is not of type: '
                + typename(argTypes[argI])
                + '.'
            )
            break
        found[1 + argI] = arg
    return found


def injectChild(child, store, inj):
    cinj = inj
    if inj.prior is not UNDEF and inj.prior is not None:
        if inj.prior.prior is not UNDEF and inj.prior.prior is not None:
            cinj = inj.prior.prior.child(inj.prior.keyI, inj.prior.keys)
            cinj.val = child
            setprop(cinj.parent, inj.prior.key, child)
        else:
            cinj = inj.prior.child(inj.keyI, inj.keys)
            cinj.val = child
            setprop(cinj.parent, inj.key, child)
    inject(child, store, cinj)
    return cinj


def transform_FORMAT(inj, _val, _ref, store):
    slice(inj.keys, 0, 1, True)

    if inj.mode != S_MVAL:
        return UNDEF

    name = getprop(inj.parent, 1)
    child = getprop(inj.parent, 2)

    tkey = getelem(inj.path, -2)
    target = getelem(inj.nodes, -2, lambda: getelem(inj.nodes, -1))

    cinj = injectChild(child, store, inj)
    resolved = cinj.val

    formatter = name if (T_function & typify(name)) > 0 else getprop(FORMATTER, name)

    if formatter is UNDEF:
        inj.errs.append('$FORMAT: unknown format: ' + str(name) + '.')
        return UNDEF

    out = walk(resolved, formatter)

    setprop(target, tkey, out)

    return out


def transform_APPLY(inj, _val, _ref, store):
    ijname = 'APPLY'

    if not checkPlacement(M_VAL, ijname, T_list, inj):
        return UNDEF

    err_apply_child = injectorArgs([T_function, T_any], slice(inj.parent, 1))
    err = err_apply_child[0]
    apply_fn = err_apply_child[1]
    child = err_apply_child[2] if len(err_apply_child) > 2 else UNDEF

    if err != UNDEF:
        inj.errs.append('$' + ijname + ': ' + err)
        return UNDEF

    tkey = getelem(inj.path, -2)
    target = getelem(inj.nodes, -2, lambda: getelem(inj.nodes, -1))

    cinj = injectChild(child, store, inj)
    resolved = cinj.val

    try:
        out = apply_fn(resolved, store, cinj)
    except TypeError:
        try:
            out = apply_fn(resolved, store)
        except TypeError:
            out = apply_fn(resolved)

    setprop(target, tkey, out)

    return out


# Transform data using spec.
# Only operates on static JSON-like data.
# Arrays are treated as if they are objects with indices as keys.
def transform(data, spec, injdef=UNDEF):
    # Clone the spec so that the clone can be modified in place as the transform result.
    origspec = spec
    spec = clone(spec)

    extra = getprop(injdef, 'extra') if injdef else UNDEF

    collect = (
        getprop(injdef, 'errs') is not None and getprop(injdef, 'errs') is not UNDEF
        if injdef
        else False
    )
    errs = getprop(injdef, 'errs') if collect else []

    extraTransforms = {}
    extraData = {}

    if extra:
        for k, v in items(extra):
            if isinstance(k, str) and k.startswith(S_DS):
                extraTransforms[k] = v
            else:
                extraData[k] = v

    # Without extra data the clone is already a private copy, so no merge.
    data_clone = clone(data) if isempty(extraData) else merge([clone(extraData), clone(data)])

    # Top-level store used by inject
    store = {
        # The inject function recognises this special location for the root of the source data.
        # NOTE: to escape data that contains "`$FOO`" keys at the top level,
        # place that data inside a holding map: { myholder: mydata }.
        S_DTOP: data_clone,
        # Original spec (before clone) for $REF to resolve refpath.
        S_DSPEC: lambda: origspec,
        # Escape backtick (this also works inside backticks).
        '$BT': lambda *args, **kwargs: S_BT,
        # Escape dollar sign (this also works inside backticks).
        '$DS': lambda *args, **kwargs: S_DS,
        # Insert current date and time as an ISO string.
        '$WHEN': lambda *args, **kwargs: datetime.utcnow().isoformat(),
        '$DELETE': transform_DELETE,
        '$COPY': transform_COPY,
        '$KEY': transform_KEY,
        '$ANNO': transform_ANNO,
        '$MERGE': transform_MERGE,
        '$EACH': transform_EACH,
        '$PACK': transform_PACK,
        '$REF': transform_REF,
        '$FORMAT': transform_FORMAT,
        '$APPLY': transform_APPLY,
        # Custom extra transforms, if any.
        **extraTransforms,
        S_DERRS: errs,
    }

    # Absent data has no $TOP, so that presence tells it from a null.
    if store[S_DTOP] is _ABSENT:
        del store[S_DTOP]

    if injdef is UNDEF or injdef is None:
        injdef = {}
    if not isinstance(injdef, dict):
        injdef = {}
    injdef = {**injdef, 'errs': errs}

    out = inject(spec, store, injdef)

    generr = size(errs) > 0 and not collect
    if generr:
        raise ValueError(join(errs, ' | '))

    return out


def validate_STRING(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    out = getprop(inj.dparent, inj.key)
    t = typify(out)

    if (T_string & t) == 0:
        inj.errs.append(_invalidTypeMsg(inj.path, S_string, t, out, 'V1010'))
        return _keepnull(inj, out)

    if out == S_MT:
        inj.errs.append('Empty string at ' + pathify(inj.path, 1))
        return out

    return out


TYPE_CHECKS = {
    S_number: lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
    S_integer: lambda v: isinstance(v, int) and not isinstance(v, bool),
    S_decimal: lambda v: isinstance(v, float),
    S_boolean: lambda v: isinstance(v, bool),
    S_null: lambda v: v is None,
    S_nil: lambda v: v is UNDEF,
    S_map: lambda v: isinstance(v, dict),
    S_list: lambda v: isinstance(v, list),
    S_function: lambda v: callable(v) and not isinstance(v, type),
    S_instance: lambda v: (
        not isinstance(v, (dict, list, str, int, float, bool)) and v is not None and v is not UNDEF
    ),
}


def validate_TYPE(inj, _val=UNDEF, ref=UNDEF, _store=UNDEF):
    tname = slice(ref, 1).lower() if isinstance(ref, str) and len(ref) > 1 else S_any
    typev = 1 << (31 - TYPENAME.index(tname)) if tname in TYPENAME else 0
    if tname == S_nil:
        typev = typev | T_null
    out = getprop(inj.dparent, inj.key)
    # A missing field, or a trial's missing $TOP, is no value, not null.
    t = typify(out) if _present(inj.dparent, inj.key) else T_noval

    if (t & typev) == 0:
        inj.errs.append(_invalidTypeMsg(inj.path, tname, t, out, 'V1001'))
        return _keepnull(inj, out)

    return _keepnull(inj, out)


def validate_ANY(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    return _keepnull(inj, getprop(inj.dparent, inj.key))


# A checker's accepted value, where a null the data holds stays in the output:
# returned as None, inject's setval would delete the slot instead.
def _keepnull(inj, out):
    if out is None and inj.mode == S_MVAL and _present(inj.dparent, inj.key):
        setprop(inj.parent, inj.key, out)
        return SKIP
    return out


def validate_CHILD(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    mode = inj.mode
    key = inj.key
    parent = inj.parent
    path = inj.path
    keys = inj.keys

    # Map syntax.
    if mode == S_MKEYPRE:
        childtm = getprop(parent, key)

        pkey = getelem(path, -2)
        tval = getprop(inj.dparent, pkey)

        if tval == UNDEF:
            tval = {}
        elif not ismap(tval):
            # _validation reports the mismatch, once.
            return UNDEF

        ckeys = _ownkeys(inj, tval)
        for ckey in ckeys:
            setprop(parent, ckey, clone(childtm))
            keys.append(ckey)

        delprop(inj.parent, inj.key)
        return UNDEF

    # List syntax.
    if mode == S_MVAL:
        if not islist(parent):
            inj.errs.append('Invalid $CHILD as value')
            return UNDEF

        childtm = getprop(parent, 1)

        if inj.dparent == UNDEF:
            del parent[:]
            return UNDEF

        if not islist(inj.dparent):
            inj.keyI = size(parent)
            return inj.dparent

        for n in items(inj.dparent):
            setprop(parent, n[0], clone(childtm))
        del parent[len(inj.dparent) :]

        # NOTE: modifying inj! This extends the child value loop in inject
        # to cover every cloned child.
        for ckeyI in range(size(keys), size(parent)):
            keys.append(strkey(ckeyI))

        # Restart the child value loop at the first element (the loop
        # increments keyI on resume) so that the first element is also
        # validated against the child template.
        inj.keyI = -1

        # SKIP leaves the cloned child template in place at the first
        # element so the resumed loop can validate it.
        return SKIP

    return UNDEF


# The members a spec does not name: the map form is a key, the list form a
# tuple's last item. Each places clones of its spec for the loop to check.
def validate_REST(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    mode = inj.mode
    key = inj.key
    parent = inj.parent
    keys = inj.keys
    path = inj.path

    if mode == S_MKEYPRE:
        resttm = _lookup(parent, key)
        tval = getprop(inj.dparent, getelem(path, -2))

        if ismap(tval):
            for ckey in _ownkeys(inj, tval):
                if ckey not in keys:
                    setprop(parent, ckey, clone(resttm))
                    keys.append(ckey)

        inj.setval(UNDEF)
        return UNDEF

    prior = inj.prior
    if mode != S_MVAL or prior is None or not islist(prior.parent) or inj.keyI != 0:
        inj.errs.append(_restmsg(slice(path, 1), ' must be the last element of an array.'))
        return UNDEF

    inj.keyI = size(keys)
    prior.modify = None

    tuple_ = prior.parent
    slot = _listkey(prior.key)
    dlist = prior.dparent
    numitems = size(dlist) if islist(dlist) else 0

    if numitems <= slot:
        inj.setval(UNDEF, 2)
        return SKIP

    resttm = _lookup(parent, 1)
    for i in range(slot, numitems):
        setprop(tuple_, i, clone(resttm))
    for i in range(size(prior.keys), numitems):
        prior.keys.append(strkey(i))

    prior.keyI -= 1
    return SKIP


def _restmsg(path, problem):
    return 'The $REST validator at field ' + pathify(path) + problem


def validate_EXACT(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    mode = inj.mode
    parent = inj.parent
    key = inj.key
    keyI = inj.keyI

    if mode == S_MVAL:
        if not islist(parent) or keyI != 0:
            inj.errs.append(
                'The $EXACT validator at field '
                + pathify(inj.path, 1, 1)
                + ' must be the first element of an array.'
            )
            return None

        cval, present = _slotval(inj)

        inj.keyI = size(inj.keys)

        # Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
        _setslot(inj, cval, present)

        inj.path = inj.path[:-1]

        tvals = parent[1:]
        if size(tvals) == 0:
            inj.errs.append(
                'The $EXACT validator at field '
                + pathify(inj.path, 1, 1)
                + ' must have at least one argument.'
            )
            return SKIP

        # An absent value equals no literal, not even null.
        for tval in tvals:
            if present and _deepequal(tval, cval):
                return SKIP

        valdesc = ', '.join(stringify(n[1]) for n in items(tvals))
        valdesc = re.sub(r'`\$([A-Z]+)`', lambda m: m.group(1).lower(), valdesc)

        inj.errs.append(
            _invalidTypeMsg(
                inj.path,
                ('' if size(inj.path) > 1 else 'value ')
                + 'exactly equal to '
                + ('' if size(tvals) == 1 else 'one of ')
                + valdesc,
                typify(cval),
                cval,
                'V0110',
            )
        )

        return SKIP
    else:
        delprop(parent, key)


# Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
# count is an integer, or a map holding min, max or both.
def validate_NOF(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validatecount(inj, store, '$NOF', True)


# Every spec admits the value: ['`$ALL`', spec, ...].
def validate_ALL(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validatecount(inj, store, '$ALL', False)


# The counting list directives. Without a count, every spec has to admit.
def _validatecount(inj, store, name, counted):
    mode = inj.mode
    parent = inj.parent
    keyI = inj.keyI

    if mode != S_MVAL:
        return UNDEF

    if not islist(parent) or keyI != 0:
        inj.errs.append(
            'The '
            + name
            + ' validator at field '
            + pathify(inj.path, 1, 1)
            + ' must be the first element of an array.'
        )
        return UNDEF

    cval, present = _slotval(inj)

    inj.keyI = size(inj.keys)

    # Replace the directive's list with the data value. Each return is SKIP, so
    # that inject leaves the detached list alone and validates nothing in it.
    _setslot(inj, cval, present)

    inj.path = inj.path[:-1]

    count = _lookup(parent, 1) if counted else UNDEF
    tvals = parent[2:] if counted else parent[1:]
    numtvals = size(tvals)
    field = 'The ' + name + ' validator at field ' + pathify(inj.path, 1)

    if numtvals == 0:
        inj.errs.append(
            field
            + (' must have a count and' if counted else ' must have')
            + ' at least one argument.'
        )
        return SKIP

    lo, hi, countdesc = _nofcount(count, numtvals) if counted else (numtvals, numtvals, 'all')

    if countdesc is UNDEF:
        inj.errs.append(field + ' has an invalid count: ' + stringify(count) + '.')
        return SKIP

    admitted = 0
    for tI in range(numtvals):
        left = numtvals - tI

        # Stop once the specs left cannot change the verdict.
        if hi < admitted or admitted + left < lo or (lo <= admitted and admitted + left <= hi):
            break

        if _admits(cval, present, tvals[tI], inj, store):
            admitted += 1

    if admitted < lo or hi < admitted:
        valdesc = ', '.join(stringify(n[1]) for n in items(tvals))
        valdesc = re.sub(r'`\$([A-Z]+)`', lambda m: m.group(1).lower(), valdesc)

        inj.errs.append(
            _invalidTypeMsg(inj.path, countdesc + ' of ' + valdesc, typify(cval), cval, 'V0310')
        )

    return SKIP


# The value's length is within a bound: ['`$LEN`', bound, spec?], where the
# bound is as for a $NOF count. A string's length is in code points.
def validate_LEN(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validatebound(inj, store, '$LEN')


# The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
# bound holds min or gt, max or lt, or one of each.
def validate_RANGE(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validatebound(inj, store, '$RANGE')


def validate_LIKE(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validatebound(inj, store, '$LIKE')


# The bounding list directives: a bound or pattern, then at most one spec that also admits.
def _validatebound(inj, store, name):
    mode = inj.mode
    parent = inj.parent
    keyI = inj.keyI

    if mode != S_MVAL:
        return UNDEF

    if not islist(parent) or keyI != 0:
        inj.errs.append(
            'The '
            + name
            + ' validator at field '
            + pathify(inj.path, 1, 1)
            + ' must be the first element of an array.'
        )
        return UNDEF

    cval, present = _slotval(inj)

    inj.keyI = size(inj.keys)

    # As for the counting directives: SKIP keeps inject off the detached list.
    _setslot(inj, cval, present)

    inj.path = inj.path[:-1]

    field = 'The ' + name + ' validator at field ' + pathify(inj.path, 1)
    nargs = size(parent) - 1
    islen = name == '$LEN'
    islike = name == '$LIKE'
    argname = 'pattern' if islike else 'bound'

    if nargs < 1 or nargs > 2:
        inj.errs.append(field + ' must have a ' + argname + ' and at most one spec.')
        return SKIP

    bound = _lookup(parent, 1)
    like = _likere(bound) if islike else UNDEF

    if islen:
        lo, hi, desc = _lenbound(bound)
    elif islike:
        lo, hi, desc = 0, 0, UNDEF if like is UNDEF else 'like /' + bound + '/'
    else:
        lo, hi, desc = 0, 0, _rangedesc(bound)

    if desc is UNDEF:
        inj.errs.append(field + ' has an invalid ' + argname + ': ' + stringify(bound) + '.')
        return SKIP

    ctype = typify(cval)

    if nargs == 2 and not _admits(cval, present, _lookup(parent, 2), inj, store):
        specdesc = re.sub(
            r'`\$([A-Z]+)`', lambda m: m.group(1).lower(), stringify(_lookup(parent, 2))
        )
        inj.errs.append(_invalidTypeMsg(inj.path, specdesc, ctype, cval, 'V0410'))
        return SKIP

    if ((T_string | T_list | T_map if islen else T_string if islike else T_number) & ctype) == 0:
        needtype = 'string, list or map' if islen else S_string if islike else S_number
        inj.errs.append(_invalidTypeMsg(inj.path, needtype, ctype, cval, 'V0420'))
        return SKIP

    length = size(_ownkeys(inj, cval) if ismap(cval) else cval) if islen else 0

    if islen:
        inbound = lo <= length and (hi == -1 or length <= hi)
    elif islike:
        inbound = re_test(like, cval)
    else:
        inbound = _inrange(bound, cval)

    if not inbound:
        needtype = ('' if size(inj.path) > 1 else 'value ') + desc
        inj.errs.append(_invalidTypeMsg(inj.path, needtype, ctype, cval, 'V0430'))

    return SKIP


# The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
# which are absent when the bound is invalid.
def _lenbound(bound):
    lo, hi, countdesc = _nofcount(bound, -1)

    if countdesc is UNDEF:
        return 0, 0, UNDEF

    if lo == hi:
        desc = str(lo)
    elif hi == -1:
        desc = 'at least ' + str(lo)
    elif lo == 0:
        desc = 'at most ' + str(hi)
    else:
        desc = str(lo) + ' to ' + str(hi)

    return lo, hi, 'of length ' + desc


# A $LIKE pattern compiled by the port's own regex engine; absent unless it compiles.
def _likere(pattern):
    if not isinstance(pattern, str):
        return UNDEF
    try:
        return re_compile(pattern)
    except Exception:
        return UNDEF


# The words for a $RANGE bound, which are absent when the bound is invalid.
def _rangedesc(bound):
    if not ismap(bound):
        return UNDEF

    # Every value must be a number, so below a None is a side the bound lacks.
    valid = size(bound) > 0 and all(
        k in ('min', 'max', 'gt', 'lt') and (T_number & typify(v)) > 0 for k, v in bound.items()
    )

    mn = _lookup(bound, 'min')
    mx = _lookup(bound, 'max')
    gt = _lookup(bound, 'gt')
    lt = _lookup(bound, 'lt')
    lower = gt if mn is UNDEF else mn
    upper = lt if mx is UNDEF else mx

    valid = (
        valid
        and (mn is UNDEF or gt is UNDEF)
        and (mx is UNDEF or lt is UNDEF)
        and (lower is UNDEF or upper is UNDEF or lower <= upper)
    )

    if not valid:
        return UNDEF

    parts = []

    if mn is not UNDEF:
        parts.append('at least ' + stringify(mn))
    elif gt is not UNDEF:
        parts.append('greater than ' + stringify(gt))

    if mx is not UNDEF:
        parts.append('at most ' + stringify(mx))
    elif lt is not UNDEF:
        parts.append('less than ' + stringify(lt))

    return ' and '.join(parts)


# A number within a valid $RANGE bound.
def _inrange(bound, val):
    mn = _lookup(bound, 'min')
    mx = _lookup(bound, 'max')
    gt = _lookup(bound, 'gt')
    lt = _lookup(bound, 'lt')

    return (
        (mn is UNDEF or mn <= val)
        and (mx is UNDEF or val <= mx)
        and (gt is UNDEF or gt < val)
        and (lt is UNDEF or val < lt)
    )


# Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
def validate_KEYS(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    key = inj.key
    parent = inj.parent
    path = inj.path

    if inj.mode != S_MKEYPRE:
        inj.errs.append(_keyonlymsg('$KEYS', path))
        return UNDEF

    keyspec = _lookup(parent, key)
    tval = getprop(inj.dparent, getelem(path, -2))

    if ismap(tval):
        for ckey in _ownkeys(inj, tval):
            if not _admits(ckey, True, keyspec, inj, store):
                inj.errs.append(
                    'Expected key '
                    + ckey
                    + ' at field '
                    + pathify(path, 1, 1)
                    + ' to match '
                    + _specdesc(keyspec)
                    + '.'
                )

    inj.setval(UNDEF)
    return UNDEF


# The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
# Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
def validate_MATCH(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    key = inj.key
    parent = inj.parent
    keys = inj.keys
    path = inj.path

    if inj.mode != S_MKEYPRE:
        inj.errs.append(_keyonlymsg('$MATCH', path))
        return UNDEF

    matchtm = _lookup(parent, key)
    tval = getprop(inj.dparent, getelem(path, -2))
    field = 'The $MATCH validator at field ' + pathify(path, 1, 1)

    inj.setval(UNDEF)

    # Patterns name keys, so the map is closed even when they find none.
    inj.prior.named = True

    if not ismap(matchtm):
        inj.errs.append(field + ' must be a map of patterns.')
        return UNDEF

    pats = keysof(matchtm)
    likes = []
    for pat in pats:
        like = _likere(pat)
        if like is UNDEF:
            inj.errs.append(field + ' has an invalid pattern: ' + pat + '.')
            return UNDEF
        likes.append(like)

    if ismap(tval):
        for ckey in _ownkeys(inj, tval):
            if ckey in keys:
                continue

            found = []
            for pI in range(size(pats)):
                if re_test(likes[pI], ckey):
                    found.append(clone(_lookup(matchtm, pats[pI])))

            if size(found) > 0:
                setprop(parent, ckey, found[0] if size(found) == 1 else ['`$ALL`', *found])
                keys.append(ckey)

    return UNDEF


# Definitions a $REF can name, which the data is never matched against:
# { '`$DEFS`': { name: spec, ... } }.
def validate_DEFS(inj, _val=UNDEF, _ref=UNDEF, _store=UNDEF):
    if inj.mode != S_MKEYPRE:
        inj.errs.append(_keyonlymsg('$DEFS', inj.path))
        return UNDEF

    inj.setval(UNDEF)
    return UNDEF


def _keyonlymsg(name, path):
    return 'The ' + name + ' validator at field ' + pathify(path, 1) + ' must be a key of a map.'


# A spec as an error message shows it.
def _specdesc(spec):
    return re.sub(r'`\$([A-Z]+)`', lambda m: m.group(1).lower(), stringify(spec))


# The number of a list's items that a spec admits is within a count:
# ['`$CONTAINS`', count, spec], where the count is as for $NOF.
def validate_CONTAINS(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validateitems(inj, store, '$CONTAINS')


# No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
# its map items hold equal values there: ['`$UNIQUE`', key].
def validate_UNIQUE(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    return _validateitems(inj, store, '$UNIQUE')


# The list directives that read a list's items.
def _validateitems(inj, store, name):
    parent = inj.parent

    if inj.mode != S_MVAL:
        return UNDEF

    if not islist(parent) or inj.keyI != 0:
        inj.errs.append(
            'The '
            + name
            + ' validator at field '
            + pathify(inj.path, 1, 1)
            + ' must be the first element of an array.'
        )
        return UNDEF

    cval, present = _slotval(inj)

    inj.keyI = size(inj.keys)

    # As for the counting directives: SKIP keeps inject off the detached list.
    _setslot(inj, cval, present)

    inj.path = inj.path[:-1]

    field = 'The ' + name + ' validator at field ' + pathify(inj.path, 1)
    nargs = size(parent) - 1
    contains = name == '$CONTAINS'

    if (nargs != 2) if contains else (nargs > 1):
        inj.errs.append(
            field
            + (' must have a count and one spec.' if contains else ' must have at most one key.')
        )
        return SKIP

    arg = _lookup(parent, 1)
    numitems = size(cval) if islist(cval) else 0
    lo, hi, countdesc = _nofcount(arg, numitems) if contains else (0, 0, S_MT)
    if contains:
        validarg = countdesc is not UNDEF
    else:
        validarg = nargs == 0 or (isinstance(arg, str) and arg != S_MT)

    if not validarg:
        inj.errs.append(
            field
            + ' has an invalid '
            + ('count' if contains else 'key')
            + ': '
            + stringify(arg)
            + '.'
        )
        return SKIP

    if not islist(cval):
        inj.errs.append(_invalidTypeMsg(inj.path, S_list, typify(cval), cval, 'V0510'))
        return SKIP

    if contains:
        tval = _lookup(parent, 2)

        admitted = 0
        for iI in range(numitems):
            left = numitems - iI

            # Stop once the items left cannot change the verdict.
            if hi < admitted or admitted + left < lo or (lo <= admitted and admitted + left <= hi):
                break

            if _admits(cval[iI], True, tval, inj, store):
                admitted += 1

        if admitted < lo or hi < admitted:
            needtype = 'a list containing ' + countdesc + ' of ' + _specdesc(tval)
            inj.errs.append(_invalidTypeMsg(inj.path, needtype, typify(cval), cval, 'V0520'))

        return SKIP

    # The values to compare, and the item each came from. With a key, an item
    # that lacks it is not compared.
    ukey = UNDEF if nargs == 0 else arg
    uvals = []
    uitems = []
    for iI in range(numitems):
        item = cval[iI]
        if ukey is UNDEF:
            uvals.append(item)
            uitems.append(iI)
        elif not ismap(item):
            ipath = [*inj.path, strkey(iI)]
            inj.errs.append(_invalidTypeMsg(ipath, S_map, typify(item), item, 'V0610'))
        elif _present(item, ukey):
            uvals.append(_lookup(item, ukey))
            uitems.append(iI)

    for bI in range(1, size(uvals)):
        for aI in range(bI):
            if _deepequal(uvals[aI], uvals[bI]):
                inj.errs.append(
                    'Expected unique '
                    + ('items' if ukey is UNDEF else ukey)
                    + ' at field '
                    + pathify(inj.path, 1)
                    + ', but '
                    + str(uitems[aI])
                    + ' and '
                    + str(uitems[bI])
                    + ' are both: '
                    + stringify(uvals[bI])
                    + '.'
                )
                return SKIP

    return SKIP


# The spec a condition picks: ['`$IF`', cond, then, else?], then when the
# condition admits the value. The condition is read as a select query is.
def validate_IF(inj, _val=UNDEF, _ref=UNDEF, store=UNDEF):
    parent = inj.parent

    if inj.mode != S_MVAL:
        return UNDEF

    if not islist(parent) or inj.keyI != 0:
        inj.errs.append(
            'The $IF validator at field '
            + pathify(inj.path, 1, 1)
            + ' must be the first element of an array.'
        )
        return UNDEF

    cval, present = _slotval(inj)
    prior = inj.prior
    nargs = size(parent) - 1

    inj.keyI = size(inj.keys)

    if nargs < 2 or nargs > 3:
        _setslot(inj, cval, present)
        inj.errs.append(
            'The $IF validator at field '
            + pathify(inj.path, 1, 1)
            + ' must have a condition, a spec, and at most one other spec.'
        )
        return SKIP

    admitted = _admitsquery(cval, present, _lookup(parent, 1), inj, store)

    # Without an else, a value the condition refuses stands as it is.
    if not admitted and nargs == 2:
        _setslot(inj, cval, present)
        return SKIP

    branch = clone(_lookup(parent, 2 if admitted else 3))

    # The branch takes this list's place and is validated there. Neither this
    # pass nor this element leaves a value for modify to check.
    prior.modify = None

    if prior.prior is None:
        # A root has no enclosing loop to inject the branch, so validate it here.
        vstore = merge([{}, store], 1)
        vstore[S_DTOP] = cval if present else _ABSENT
        out = validate(
            cval,
            branch,
            {'extra': vstore, 'errs': inj.errs, 'meta': inj.meta, '_noval': _ABSENT},
        )
        _setslot(inj, UNDEF if out is _ABSENT else out, out is not _ABSENT)
    else:
        _setslot(inj, branch, True)
        prior.keyI -= 1

    return SKIP


def _validation(pval, key, parent, inj):
    if inj == UNDEF:
        return

    if pval == SKIP:
        return

    # select needs exact matches
    exact = getprop(inj.meta, S_BEXACT, False)

    # Current val to verify.
    cval = getprop(inj.dparent, key)

    if inj == UNDEF or (not exact and cval == UNDEF):
        return

    ptype = typify(pval)

    # Skip only a whole command: any other text that holds a $ is compared.
    if (T_string & ptype) > 0 and R_COMMAND_FULL.fullmatch(pval):
        return

    ctype = typify(cval)

    if ptype != ctype and pval != UNDEF:
        inj.errs.append(_invalidTypeMsg(inj.path, typename(ptype), ctype, cval, 'V0010'))
        return

    if ismap(cval):
        if not ismap(pval):
            inj.errs.append(_invalidTypeMsg(inj.path, typename(ptype), ctype, cval, 'V0020'))
            return

        ckeys = _ownkeys(inj, cval)
        pkeys = keysof(pval)

        # Only a spec written as {} is open, even if named keys resolved away.
        if (len(pkeys) > 0 or inj.named) and getprop(pval, '`$OPEN`') is not True:
            badkeys = []
            for ckey in ckeys:
                # Literal presence: the shape DECLARES ckey even when its value
                # is null. Canonical uses `NONE === _lookup(pval, ckey)`; here
                # `haskey` is Group A (value-based) and would wrongly flag a
                # null-valued shape slot as unexpected — dropping records with a
                # null field from an open ($AND) select. Test map presence.
                if str(ckey) not in pval:
                    badkeys.append(ckey)
            if size(badkeys) > 0:
                msg = (
                    'Unexpected keys at field ' + pathify(inj.path, 1) + S_VIZ + join(badkeys, ', ')
                )
                inj.errs.append(msg)
        else:
            # Object is open, so merge in extra keys.
            merge([pval, cval])
            if isnode(pval):
                delprop(pval, '`$OPEN`')

    elif islist(cval):
        if not islist(pval):
            inj.errs.append(_invalidTypeMsg(inj.path, typename(ptype), ctype, cval, 'V0030'))
        elif size(pval) > 0:
            # Closed list, so reject items past the end of the shape.
            badkeys = [strkey(i) for i in range(size(pval), size(cval))]
            if size(badkeys) > 0:
                msg = (
                    'Unexpected keys at field ' + pathify(inj.path, 1) + S_VIZ + join(badkeys, ', ')
                )
                inj.errs.append(msg)
        else:
            # Empty spec list [] means list can be open (any items).
            merge([pval, cval])

    elif exact:
        if cval != pval:
            pathmsg = 'at field ' + pathify(inj.path, 1) + ': ' if size(inj.path) > 1 else ''
            inj.errs.append('Value ' + pathmsg + str(cval) + ' should equal ' + str(pval) + '.')

    else:
        # Spec value was a default, copy over data
        setprop(parent, key, cval)

    return


# Validate a data structure against a shape specification.  The shape
# specification follows the "by example" principle.  Plain data in
# teh shape is treated as default values that also specify the
# required type.  Thus shape {a:1} validates {a:2}, since the types
# (number) match, but not {a:'A'}.  Shape {a;1} against data {}
# returns {a:1} as a=1 is the default value of the a key.  Special
# validation commands (in the same syntax as transform ) are also
# provided to specify required values.  Thus shape {a:'`$STRING`'}
# validates {a:'A'} but not {a:1}. Empty map or list means the node
# is open, and if missing an empty default is inserted.
def validate(data, spec, injdef=UNDEF):
    extra = getprop(injdef, 'extra')

    collect = getprop(injdef, 'errs') is not None and getprop(injdef, 'errs') is not UNDEF
    errs = getprop(injdef, 'errs') if collect else []

    store = merge(
        [
            {
                '$DELETE': None,
                '$COPY': None,
                '$KEY': None,
                '$META': None,
                '$MERGE': None,
                '$EACH': None,
                '$PACK': None,
                '$STRING': validate_STRING,
                '$NUMBER': validate_TYPE,
                '$INTEGER': validate_TYPE,
                '$DECIMAL': validate_TYPE,
                '$BOOLEAN': validate_TYPE,
                '$NULL': validate_TYPE,
                '$NIL': validate_TYPE,
                '$MAP': validate_TYPE,
                '$LIST': validate_TYPE,
                '$FUNCTION': validate_TYPE,
                '$INSTANCE': validate_TYPE,
                '$ANY': validate_ANY,
                '$CHILD': validate_CHILD,
                '$EXACT': validate_EXACT,
                '$NOF': validate_NOF,
                '$ALL': validate_ALL,
                '$LEN': validate_LEN,
                '$RANGE': validate_RANGE,
                '$LIKE': validate_LIKE,
                '$REST': validate_REST,
                '$KEYS': validate_KEYS,
                '$MATCH': validate_MATCH,
                '$CONTAINS': validate_CONTAINS,
                '$UNIQUE': validate_UNIQUE,
                '$IF': validate_IF,
                '$DEFS': validate_DEFS,
            },
            ({} if extra is UNDEF or extra is None else extra),
            {
                '$ERRS': errs,
            },
        ],
        1,
    )

    meta = getprop(injdef, 'meta', {})
    setprop(meta, S_BEXACT, getprop(meta, S_BEXACT, False))

    # A spec that names an unknown checker validates nothing.
    numerrs = size(errs)
    _checknames(spec, store, [], errs)

    if numerrs < size(errs):
        out = clone(data)
    else:
        out = transform(
            data,
            spec,
            {
                'meta': meta,
                'extra': store,
                'modify': _validation,
                'handler': _validatehandler,
                'errs': errs,
                '_noval': getprop(injdef, '_noval'),
            },
        )

    generr = len(errs) > 0 and not collect
    if generr:
        raise ValueError(' | '.join(errs))

    return out


# Internal utilities
# ==================


def _validatehandler(inj, val, ref, store):
    out = val

    # Only a value's reference in backticks leads to metadata: a plain text is its own ref.
    m = R_META_PATH.match(ref) if ref and inj.mode == S_MVAL and ref != inj.val else None
    ismetapath = m is not None

    if ismetapath:
        if m.group(2) == '=':
            inj.setval([S_BEXACT, val])
        else:
            inj.setval(val)
        inj.keyI = -1

        out = SKIP
    else:
        out = _injecthandler(inj, val, ref, store)

    return out


# Set state.key property of state.parent node, ensuring reference consistency
# when needed by implementation language.
def _setparentprop(state, val):
    setprop(state.parent, state.key, val)


# Update all references to target in state.nodes.
def _updateAncestors(_state, target, tkey, tval):
    # SetProp is sufficient in Python as target reference remains consistent even for lists.
    setprop(target, tkey, tval)


# Inject values from a data store into a string. Not a public utility - used by
# `inject`.  Inject are marked with `path` where path is resolved
# with getpath against the store or current (if defined)
# arguments. See `getpath`.  Custom injection handling can be
# provided by state.handler (this is used for transform functions).
# The path can also have the special syntax $NAME999 where NAME is
# upper case letters only, and 999 is any digits, which are
# discarded. This syntax specifies the name of a transform, and
# optionally allows transforms to be ordered by alphanumeric sorting.
def _injectstr(val, store, inj=UNDEF):
    # Can't inject into non-strings
    part_re = re.compile(r'`([^`]*)`')

    if not isinstance(val, str) or val == S_MT:
        return S_MT

    out = val

    # Pattern examples: "`a.b.c`", "`$NAME`", "`$NAME1`"
    m = _injectfull(val)

    # Full string of the val is an injection.
    if m:
        if inj != UNDEF:
            inj.full = True

        pathref = m.group(1)

        # Special escapes inside injection.
        if len(pathref) > 3:
            pathref = pathref.replace(r'$BT', S_BT).replace(r'$DS', S_DS)

        # Get the extracted path reference.
        out = getpath(store, pathref, inj)

    else:
        # Check for injections within the string.
        def partial(mobj):
            ref = mobj.group(1)

            # Special escapes inside injection.
            if len(ref) > 3:
                ref = ref.replace(r'$BT', S_BT).replace(r'$DS', S_DS)

            if inj != UNDEF:
                inj.full = False

            found = getpath(store, ref, inj)

            # Ensure inject value is a string.
            if found == UNDEF:
                return S_MT

            if isinstance(found, str):
                # Convert test NULL marker to JSON 'null' when injecting into strings
                if found == '__NULL__':
                    return 'null'
                return found

            if isfunc(found):
                return found

            try:
                return json.dumps(found, separators=(',', ':'))
            except (TypeError, ValueError):
                return stringify(found)

        out = part_re.sub(partial, val)

        # Also call the inj handler on the entire string, providing the
        # option for custom injection.
        if inj != UNDEF and isfunc(inj.handler):
            inj.full = True
            out = inj.handler(inj, out, val, store)

    return out


def _invalidTypeMsg(path, needtype, vt, v, _whence=None):
    vs = 'no value' if v is None or v is UNDEF else stringify(v)
    return (
        'Expected '
        + ('field ' + pathify(path, 1) + ' to be ' if size(path) > 1 else '')
        + str(needtype)
        + ', but found '
        + (typename(vt) + S_VIZ if v is not None and v is not UNDEF else '')
        + vs
        + '.'
    )


# Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
VALIDATE_NAMES = [
    '$TOP',
    '$SPEC',
    '$BT',
    '$DS',
    '$WHEN',
    '$ANNO',
    '$REF',
    '$FORMAT',
    '$APPLY',
    '$OPEN',
]


# Report each checker the spec names that validate lacks, and each misplaced
# $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
def _checknames(spec, store, path, errs, last=False):
    name = _refname(spec)
    if name is not UNDEF:
        if _unknownname(name, store):
            errs.append('Unknown validator ' + name + ' at field ' + pathify(path) + '.')
        elif name == '$REST':
            errs.append(_restmsg(path, ' must be the last element of an array.'))
        return

    head = _refname(_lookup(spec, 0)) if islist(spec) else UNDEF
    if head == '$EXACT':
        return

    if head == '$REST':
        if not last:
            errs.append(_restmsg(path, ' must be the last element of an array.'))
        elif size(spec) != 2:
            errs.append(_restmsg(path, ' must have exactly one spec.'))
        _checknames(_lookup(spec, 1), store, [*path, 1], errs)
        return

    restkey = '`$REST`'
    if ismap(spec) and _present(spec, '`$CHILD`'):
        if _present(spec, restkey):
            errs.append(_restmsg(path, ' cannot be used with $CHILD.'))
        if _present(spec, '`$MATCH`'):
            errs.append(
                'The $MATCH validator at field ' + pathify(path) + ' cannot be used with $CHILD.'
            )

    lastkey = strkey(size(spec) - 1) if islist(spec) else UNDEF
    for key in keysof(spec):
        if ismap(spec) and key != restkey:
            _checknames(key, store, path, errs)
        _checknames(_lookup(spec, key), store, [*path, key], errs, key == lastkey)


# The name a whole-string reference gives, when it is a checker name in any case.
def _refname(val):
    m = _injectfull(val) if isinstance(val, str) else None
    return m[1] if m is not None and re_test(R_CHECKER_NAME, m[1].upper()) else UNDEF


# R_INJECTION_FULL backtracks quadratically on an unclosed string, so it runs
# only where it matches: the second backtick is the last character.
def _injectfull(val):
    if len(val) > 1 and val[0] == S_BT and val.find(S_BT, 1) == len(val) - 1:
        return R_INJECTION_FULL.match(val)
    return None


# Unknown: undefined and upper case, or a defined name in another case. None disables a name.
def _unknownname(name, store):
    def known(n):
        return n in VALIDATE_NAMES or _lookup(store, n) is not None

    upper = name.upper()
    return not known(name) and (upper == name or known(upper))


# Whether a node holds a key or index at all, even with a None value.
def _present(val, key):
    if ismap(val):
        return _ismapkey(key) and str(key) in val
    if islist(val):
        return _listindex(key, len(val)) >= 0
    return False


# The data value at a list directive's slot, and whether the slot holds one:
# a stored null and an absent value are both None, so presence tells them apart.
def _slotval(inj):
    prior = inj.prior
    if prior is None:
        return inj.dparent, inj.dparent is not None
    return _lookup(prior.dparent, prior.key), _present(prior.dparent, prior.key)


# Put the slot's value in place of the directive's list. Injection.setval
# deletes on None, which would drop a null the data holds.
def _setslot(inj, cval, present):
    if cval is None and present:
        setprop(getelem(inj.nodes, -2), getelem(inj.path, -2), cval)
    else:
        inj.setval(cval, 2)


# JSON equality: numbers by value, lists in order, maps by key in any order.
def _deepequal(a, b):
    atype = typify(a)
    btype = typify(b)

    # An integer equals a decimal of the same value; typify keeps bool apart.
    if (T_number & atype) > 0 and (T_number & btype) > 0:
        return a == b

    if atype != btype:
        return False

    # Functions and instances equal only themselves.
    if ((T_list | T_map) & atype) == 0:
        return a == b if ((T_string | T_boolean | T_null) & atype) > 0 else a is b

    akeys = keysof(a)
    bkeys = keysof(b)
    if size(akeys) != size(bkeys):
        return False

    for kI in range(size(akeys)):
        k = akeys[kI]
        if k != bkeys[kI] or not _deepequal(_lookup(a, k), _lookup(b, k)):
            return False

    return True


# Every member val has is in out, unchanged. A member only out has is a
# default the spec supplied, and is ignored. So is the tag of a tagged
# record, which a closed spec passes over and does not give back.
def _keeps(val, out, tagged=False):
    if ((T_list | T_map) & typify(val)) == 0 or islist(val) != islist(out) or not isnode(out):
        return _deepequal(val, out)

    for k in keysof(val):
        if tagged and k == S_DKEY:
            continue
        if not _present(out, k) or not _keeps(_lookup(val, k), _lookup(out, k)):
            return False

    return True


# The keys of a data map that are its own. The $KEY that select tags a
# record with is not one of the record's, though a query can still name it.
def _ownkeys(inj, val):
    keys = keysof(val)
    return [k for k in keys if k != S_DKEY] if _tagged(inj.meta, val) else keys


# A value is the record select tagged when it equals the one meta holds.
# No part of a record equals the whole, so a map inside it never is.
def _tagged(meta, val):
    record = getprop(meta, S_BKEY)
    return record is not UNDEF and haskey(val, S_DKEY) and _deepequal(val, record)


# The types each name takes that a trial can check by itself.
NAMEDTYPES = {
    '`$STRING`': T_string,
    '`$NUMBER`': T_number,
    '`$INTEGER`': T_integer,
    '`$DECIMAL`': T_decimal,
    '`$BOOLEAN`': T_boolean,
    '`$NIL`': T_noval | T_null,
    '`$MAP`': T_map,
    '`$LIST`': T_list,
    '`$FUNCTION`': T_function,
    '`$INSTANCE`': T_instance,
}
PLAINTYPES = T_string | T_number | T_boolean | T_noval | T_null


# The types a spec takes when it is one type name, else 0, which is also the
# answer for a name the caller gave a checker.
def _nametype(spec, store):
    namet = NAMEDTYPES.get(spec) if isinstance(spec, str) else None
    own = validate_STRING if spec == '`$STRING`' else validate_TYPE
    return namet if namet and own is store.get(spec[1:-1]) else 0


# A spec admits a value when validating the value against it finds no error
# and gives back the value as it is. An absent value has nothing to give back.
def _admits(val, present, spec, inj, store, meta=UNDEF):
    # A type name needs no validation, but for a node, a function and NaN.
    namet = _nametype(spec, store)
    if namet:
        valt = typify(val) if present else T_noval
        if (namet & valt) == 0:
            return False
        if PLAINTYPES & valt and val == val:
            return val != S_MT

    terrs = []

    vstore = merge([{}, store], 1)
    vstore[S_DTOP] = val if present else _ABSENT

    vmeta = getdef(meta, inj.meta)
    out = validate(
        val,
        spec,
        {
            'extra': vstore,
            'errs': terrs,
            'meta': vmeta,
            '_noval': _ABSENT,
        },
    )

    return size(terrs) == 0 and (not present or _keeps(val, out, _tagged(vmeta, val)))


# A condition admits a value as a select query would: its maps are open and
# its literals are what the value has to equal.
def _admitsquery(val, present, cond, inj, store):
    query = clone(cond)
    _openquery(query)

    meta = merge([{}, inj.meta], 1)
    setprop(meta, S_BEXACT, True)

    return _admits(val, present, query, inj, store, meta)


# The bounds of a $NOF count, and the words for it, which are absent when
# the count is invalid. Without a max, the bound is the number of specs.
def _nofcount(count, numtvals):
    def isnat(n):
        return (T_integer & typify(n)) > 0 and n >= 0

    # JavaScript has one number type, so 2.0 is the count 2.
    def whole(n):
        return int(n) if isinstance(n, float) and n.is_integer() else n

    count = whole(count)
    if isnat(count):
        return count, count, 'none' if count == 0 else 'exactly ' + str(count)

    hasmin = _present(count, 'min')
    hasmax = _present(count, 'max')
    mn = whole(_lookup(count, 'min'))
    mx = whole(_lookup(count, 'max'))

    valid = (
        ismap(count)
        and size(count) > 0
        and size(count) == (1 if hasmin else 0) + (1 if hasmax else 0)
        and (not hasmin or isnat(mn))
        and (not hasmax or isnat(mx))
        and (not hasmin or not hasmax or mn <= mx)
    )

    if not valid:
        return 0, 0, UNDEF

    lo = mn if hasmin else 0
    hi = mx if hasmax else numtvals

    if not hasmax:
        desc = 'at least ' + str(lo)
    elif hi == 0:
        desc = 'none'
    elif not hasmin:
        desc = 'at most ' + str(hi)
    elif lo == hi:
        desc = 'exactly ' + str(lo)
    else:
        desc = str(lo) + ' to ' + str(hi)

    return lo, hi, desc


# Create a StructUtils class with all utility functions as attributes
class StructUtility:
    def __init__(self):
        self.clone = clone
        self.condense = condense
        self.condenseview = condenseview
        self.delprop = delprop
        self.escre = escre
        self.escurl = escurl
        self.expand = expand
        self.filter = filter
        self.flatten = flatten
        self.getdef = getdef
        self.getelem = getelem
        self.getpath = getpath
        self.getprop = getprop
        self.haskey = haskey
        self.inject = inject
        self.isempty = isempty
        self.iscondensed = iscondensed
        self.isfunc = isfunc
        self.iskey = iskey
        self.islist = islist
        self.ismap = ismap
        self.isnode = isnode
        self.items = items
        self.jm = jm
        self.jt = jt
        self.join = join
        self.joinurl = joinurl
        self.jsonify = jsonify
        self.keysof = keysof
        self.merge = merge
        self.pad = pad
        self.pathify = pathify
        self.replace = replace
        self.select = select
        self.setpath = setpath
        self.setprop = setprop
        self.size = size
        self.slice = slice
        self.stringify = stringify
        self.strkey = strkey
        self.transform = transform
        self.typify = typify
        self.typename = typename
        self.validate = validate
        self.walk = walk

        self.SKIP = SKIP
        self.DELETE = DELETE
        self.tn = typename

        self.T_any = T_any
        self.T_noval = T_noval
        self.T_boolean = T_boolean
        self.T_decimal = T_decimal
        self.T_integer = T_integer
        self.T_number = T_number
        self.T_string = T_string
        self.T_function = T_function
        self.T_symbol = T_symbol
        self.T_null = T_null
        self.T_list = T_list
        self.T_map = T_map
        self.T_instance = T_instance
        self.T_scalar = T_scalar
        self.T_node = T_node

        self.checkPlacement = checkPlacement
        self.injectorArgs = injectorArgs
        self.injectChild = injectChild


CONDENSE_VERSION = 1

CONDENSE_MAP = 0
CONDENSE_LIST = 1
CONDENSE_STR = 2
CONDENSE_NUM = 3
CONDENSE_TRUE = 4
CONDENSE_FALSE = 5
CONDENSE_NULL = 6

S_condense = '$condense'
S_condsym = 'sym'
S_condnode = 'node'
S_condroot = 'root'

S_CONDENSED_IMMUTABLE = (
    'struct: condensed structures are immutable - expand() first, then modify the copy'
)


def _isnumber(val):
    return isinstance(val, (int, float)) and not isinstance(val, bool)


# The item at index i, or None. A negative or fractional i is no item, as in JavaScript.
def _condenseat(lst, i):
    if isinstance(i, float) and i.is_integer():
        i = int(i)
    if islist(lst) and isinstance(i, int) and not isinstance(i, bool) and 0 <= i < len(lst):
        return lst[i]
    return None


# An encoding's kind tag, or None. A boolean is no kind: JavaScript compares kinds strictly.
def _condensekind(enc):
    kind = _condenseat(enc, 0)
    return None if isinstance(kind, bool) else kind


# A path part's string form, as JavaScript writes it: True is 'true', 1.0 is '1'.
def _condensestr(key):
    if isinstance(key, float) and key.is_integer():
        return str(int(key))
    return key if isinstance(key, str) else _jsstr(key)


def iscondensed(val: Any = UNDEF) -> bool:
    # The version must MATCH, not merely be numeric: a future profile would
    # otherwise be decoded under this one's schema.
    return (
        ismap(val)
        and _isnumber(val.get(S_condense))
        and val.get(S_condense) == CONDENSE_VERSION
        and islist(val.get(S_condsym))
        and islist(val.get(S_condnode))
        and _isnumber(val.get(S_condroot))
    )


# Condense any JSON-shaped node. Pure: the same input always produces a
# byte-identical result, on every port.
def condense(val: Any = UNDEF) -> dict[str, Any]:
    # Pass one: every distinct map key and string value, once, sorted.
    symset: set[str] = set()

    def collect(n):
        if ismap(n):
            for k in keysof(n):
                symset.add(k)
                collect(n[k])
        elif islist(n):
            for item in n:
                collect(item)
        elif isinstance(n, str):
            symset.add(n)

    collect(val)

    # Python orders strings by code point.
    sym = sorted(symset)
    symid = {s: i for i, s in enumerate(sym)}

    # Pass two: build post-order, interning on the encoding. Because children
    # are built first, identical subtrees have already been interned by the
    # time a parent references them, so sharing costs nothing extra.
    node: list[list[Any]] = []
    seen: dict[tuple[Any, ...], int] = {}

    def intern(enc):
        # A tuple compares numbers by value, so 1 and 1.0 share a node.
        enckey = tuple(enc)
        hit = seen.get(enckey)
        if hit is not None:
            return hit
        idx = len(node)
        node.append(enc)
        seen[enckey] = idx
        return idx

    def build(n):
        if ismap(n):
            enc = [CONDENSE_MAP]
            # keysof sorts, so the key ids ascend and lookup can bisect.
            for k in keysof(n):
                enc.append(symid[k])
                enc.append(build(n[k]))
            return intern(enc)
        if islist(n):
            enc = [CONDENSE_LIST]
            for item in n:
                enc.append(build(item))
            return intern(enc)
        if isinstance(n, str):
            return intern([CONDENSE_STR, symid[n]])
        if n is True:
            return intern([CONDENSE_TRUE])
        if n is False:
            return intern([CONDENSE_FALSE])
        if _isnumber(n):
            return intern([CONDENSE_NUM, n])
        return intern([CONDENSE_NULL])

    root = build(val)

    out: dict[str, Any] = {}
    out[S_condense] = CONDENSE_VERSION
    out[S_condsym] = sym
    out[S_condnode] = node
    out[S_condroot] = root
    return out


# Resolve a symbol to its id by bisecting the sorted symbol table. -1 when
# the string does not occur anywhere in the structure, which is itself a fast
# negative answer for a key lookup.
def condenseSymId(cond, key):
    sym = _lookup(cond, S_condsym)
    lo = 0
    hi = len(sym) - 1 if islist(sym) else -1
    while lo <= hi:
        mid = (lo + hi) >> 1
        s = sym[mid]
        if s == key:
            return mid
        if isinstance(s, str) and s < key:
            lo = mid + 1
        else:
            hi = mid - 1
    return -1


# The node index of `key` inside node `idx`, or -1. Touches only this node.
def condenseChild(cond, idx, key):
    enc = _condenseat(_lookup(cond, S_condnode), idx)
    kind = _condensekind(enc)

    if kind == CONDENSE_MAP:
        symid = condenseSymId(cond, _condensestr(key)) if _ismapkey(key) else -1
        if symid < 0:
            return -1
        # Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
        lo = 0
        hi = (len(enc) - 1) // 2 - 1
        while lo <= hi:
            mid = (lo + hi) >> 1
            k = enc[1 + mid * 2]
            if k == symid:
                return enc[2 + mid * 2]
            if _isnumber(k) and k < symid:
                lo = mid + 1
            else:
                hi = mid - 1
        return -1

    if kind == CONDENSE_LIST:
        # Read as an ordinary list is, so condensing never changes which value a path selects.
        i = _listindex(key, len(enc) - 1)
        return -1 if i < 0 else enc[1 + i]

    return -1


# Walk a path from a starting node, returning the node index or -1.
def condenseResolve(cond, idx, path):
    if islist(path):
        parts = path
    elif isinstance(path, str):
        parts = [] if path == S_MT else path.split(S_DT)
    elif path is None:
        parts = []
    else:
        parts = [_condensestr(path)]

    at = idx
    for part in parts:
        if not _isnumber(at) or at < 0:
            return -1
        if part == S_MT:
            continue
        at = condenseChild(cond, at, part)
    # A child index that is not a number names no node.
    return at if _isnumber(at) else -1


def condenseMaterialise(cond, idx):
    sym = _lookup(cond, S_condsym)
    node = _lookup(cond, S_condnode)

    def rebuild(i):
        enc = _condenseat(node, i)
        if enc is None:
            return UNDEF
        kind = _condensekind(enc)
        if kind == CONDENSE_MAP:
            out = {}
            for j in range(1, len(enc), 2):
                out[_condenseat(sym, enc[j])] = rebuild(_condenseat(enc, j + 1))
            return out
        if kind == CONDENSE_LIST:
            return [rebuild(enc[j]) for j in range(1, len(enc))]
        if kind == CONDENSE_STR:
            return _condenseat(sym, _condenseat(enc, 1))
        if kind == CONDENSE_NUM:
            return _condenseat(enc, 1)
        if kind == CONDENSE_TRUE:
            return True
        if kind == CONDENSE_FALSE:
            return False
        return None

    return rebuild(idx)


# Fully materialise a condensed structure. The escape hatch: correct for any
# caller, but it gives up every benefit of condensing, so prefer a view or a
# path read.
def expand(cond: Any = UNDEF) -> Any:
    if not iscondensed(cond):
        return cond
    return condenseMaterialise(cond, cond[S_condroot])


# The keys of node `idx`, WITHOUT materialising any of its values. This is
# the point of the whole exercise for enumeration: listing the names in a
# large collection should cost a symbol-table read, not a full decode.
def condenseKeys(cond, idx):
    enc = _condenseat(_lookup(cond, S_condnode), idx)
    kind = _condensekind(enc)
    if kind == CONDENSE_MAP:
        sym = _lookup(cond, S_condsym)
        return [_condenseat(sym, enc[j]) for j in range(1, len(enc), 2)]
    if kind == CONDENSE_LIST:
        return [str(j - 1) for j in range(1, len(enc))]
    return []


class CondenseView:
    """
    A cursor into a condensed structure. Reads resolve by integer index and
    touch only the nodes on the path, so the cost of a lookup is proportional
    to path depth and result size, never to total structure size.
    """

    def __init__(self, cond: Any, start: Any, refmemo: dict[Any, Any]) -> None:
        self.cond = cond
        self.start = start
        # Shared materialisations, handed out ONLY by ref(). Threaded through
        # at() so every cursor into the same structure shares one memo.
        self.refmemo = refmemo

    # The value at path, materialised. Scalars come back directly; a
    # container comes back as an independent copy.
    def get(self, path: Any = UNDEF) -> Any:
        return condenseMaterialise(self.cond, condenseResolve(self.cond, self.start, path))

    # Key names at path, with no value decoding at all.
    def keys(self, path: Any = UNDEF) -> list[Any]:
        at = condenseResolve(self.cond, self.start, path)
        return [] if at < 0 else condenseKeys(self.cond, at)

    def has(self, path: Any = UNDEF) -> bool:
        return condenseResolve(self.cond, self.start, path) >= 0

    # Chainable cursor. Cheap: no decoding happens here.
    def at(self, path: Any = UNDEF) -> CondenseView:
        return condenseview(self.cond, condenseResolve(self.cond, self.start, path), self.refmemo)

    def value(self) -> Any:
        return condenseMaterialise(self.cond, self.start)

    def size(self) -> int:
        enc = _condenseat(_lookup(self.cond, S_condnode), self.start)
        kind = _condensekind(enc)
        if kind == CONDENSE_MAP:
            return (len(enc) - 1) // 2
        if kind == CONDENSE_LIST:
            return len(enc) - 1
        return 0

    def exists(self) -> bool:
        return self.start >= 0

    # DANGER, and named to say so. Returns a SHARED materialisation: the same
    # object for the same node, every time. Mutating it corrupts every other
    # reader of that node, including ones reached by a different path,
    # because the structure is a DAG. Use value() unless a profile says this
    # matters.
    def ref(self) -> Any:
        if self.start not in self.refmemo:
            self.refmemo[self.start] = condenseMaterialise(self.cond, self.start)
        return self.refmemo[self.start]


def condenseview(cond: Any = UNDEF, idx: Any = UNDEF, memo: Any = UNDEF) -> CondenseView:
    start = (cond[S_condroot] if iscondensed(cond) else -1) if idx is None else idx
    # A start that is not a number reads as no node, as it does in JavaScript.
    return CondenseView(cond, start if _isnumber(start) else -1, {} if memo is None else memo)


__all__ = [
    'DELETE',
    'MODENAME',
    'M_KEYPOST',
    'M_KEYPRE',
    'M_VAL',
    'SKIP',
    'Injection',
    'StructUtility',
    'T_any',
    'T_boolean',
    'T_decimal',
    'T_function',
    'T_instance',
    'T_integer',
    'T_list',
    'T_map',
    'T_node',
    'T_noval',
    'T_null',
    'T_number',
    'T_scalar',
    'T_string',
    'T_symbol',
    'checkPlacement',
    'clone',
    'condense',
    'condenseview',
    'delprop',
    'escre',
    'escurl',
    'expand',
    'filter',
    'flatten',
    'getdef',
    'getelem',
    'getpath',
    'getprop',
    'haskey',
    'inject',
    'injectChild',
    'injectorArgs',
    'iscondensed',
    'isempty',
    'isfunc',
    'iskey',
    'islist',
    'ismap',
    'isnode',
    'items',
    'jm',
    'join',
    'joinurl',
    'jsonify',
    'jt',
    'keysof',
    'merge',
    'pad',
    'pathify',
    'replace',
    'select',
    'setpath',
    'setprop',
    'size',
    'slice',
    'stringify',
    'strkey',
    'transform',
    'typename',
    'typify',
    'validate',
    'walk',
]
