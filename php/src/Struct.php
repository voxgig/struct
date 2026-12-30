<?php

declare(strict_types=1);

namespace Voxgig\Struct;

/**
 * Reference-stable wrapper for PHP arrays.
 * PHP arrays are value types (copy-on-write), so storing them in injection
 * state loses reference identity. ListRef wraps the array in an object
 * (reference type) so mutations via setval/delprop propagate through the
 * injection pipeline. Mirrors Go's ListRef[T] strategy.
 */
class ListRef implements \ArrayAccess, \Countable, \IteratorAggregate
{
    public array $list;

    public function __construct(array $list = [])
    {
        $this->list = $list;
    }

    public function offsetExists(mixed $offset): bool
    {
        return isset($this->list[$offset]);
    }

    public function offsetGet(mixed $offset): mixed
    {
        return $this->list[$offset] ?? null;
    }

    public function offsetSet(mixed $offset, mixed $value): void
    {
        if ($offset === null) {
            $this->list[] = $value;
        } else {
            $this->list[$offset] = $value;
        }
    }

    public function offsetUnset(mixed $offset): void
    {
        array_splice($this->list, (int)$offset, 1);
    }

    public function count(): int
    {
        return count($this->list);
    }

    public function getIterator(): \ArrayIterator
    {
        return new \ArrayIterator($this->list);
    }
}

/**
 * Class Struct
 *
 * Utility class for manipulating in-memory JSON-like data structures.
 * These utilities implement functions similar to the TypeScript version,
 * with emphasis on handling nodes, maps, lists, and special "undefined" values.
 */
class Struct
{
    /* =======================
     * String Constants
     * =======================
     */
    private const S_DKEY = '$KEY';
    private const S_DMETA = '`$META`';

    // Match TypeScript constants exactly
    private const S_BKEY = '`$KEY`';
    private const S_BANNO = '`$ANNO`';
    private const S_BVAL = '`$VAL`';
    private const S_BDS = '`$';
    private const S_DTOP = '$TOP';
    private const S_DERRS = '$ERRS';

    private const S_boolean = 'boolean';
    private const S_function = 'function';
    private const S_nil = 'nil';
    private const S_number = 'number';
    private const S_object = 'object';
    private const S_string = 'string';
    private const S_list = 'list';
    private const S_map = 'map';
    private const S_MT = '';
    private const S_BT = '`';
    private const S_DS = '$';
    private const S_DT = '.';
    private const S_CN = ':';
    private const S_KEY = 'KEY';
    public const S_BASE = 'base';

    /**
     * Legacy string marker for undefined. Kept for backward compatibility.
     * Internal code uses the $UNDEF sentinel object via undef().
     */
    public const UNDEF = '__UNDEFINED__';

    /** Sentinel object for undefined — can never collide with real data. */
    private static ?\stdClass $UNDEF = null;

    /** Return the sentinel object for undefined. */
    public static function undef(): \stdClass
    {
        if (self::$UNDEF === null) {
            self::$UNDEF = new \stdClass();
        }
        return self::$UNDEF;
    }

    public const T_any = (1 << 31) - 1;
    public const T_noval = 1 << 30;
    public const T_boolean = 1 << 29;
    public const T_decimal = 1 << 28;
    public const T_integer = 1 << 27;
    public const T_number = 1 << 26;
    public const T_string = 1 << 25;
    public const T_function = 1 << 24;
    public const T_symbol = 1 << 23;
    public const T_null = 1 << 22;
    public const T_list = 1 << 14;
    public const T_map = 1 << 13;
    public const T_instance = 1 << 12;
    public const T_scalar = 1 << 7;
    public const T_node = 1 << 6;

    public const DELETE = ['`$DELETE`' => true];

    private const S_CM = ',';
    private const S_FUNCVIZ = '<function>';

    private const TYPENAME = [
        // Index 1 is canonical's S_nil = 'nil' (StructUtility.ts:83,129).
        // Spelled 'noval' here, `$NIL` resolved to no index at all, so its
        // type mask was 0 and every $NIL check failed - including the one
        // that should accept an absent field.
        'any', 'nil', 'boolean', 'decimal', 'integer', 'number', 'string',
        'function', 'symbol', 'null',
        '', '', '', '', '', '', '',
        'list', 'map', 'instance',
        '', '', '', '',
        'scalar', 'node',
    ];

    public const SKIP = ['`$SKIP`' => true];

    // Mode constants (bitfield) matching TypeScript canonical
    public const M_KEYPRE = 1;
    public const M_KEYPOST = 2;
    public const M_VAL = 4;

    public const MODENAME = [
        self::M_VAL => 'val',
        self::M_KEYPRE => 'key:pre',
        self::M_KEYPOST => 'key:post',
    ];

    private const PLACEMENT = [
        self::M_VAL => 'value',
        self::M_KEYPRE => 'key',
        self::M_KEYPOST => 'key',
    ];

    /* =======================
     * Regular expressions for validation and transformation
     * =======================
     */
    private const R_META_PATH = '/^([^$]+)\$([=~])(.+)$/';
    private const R_TRANSFORM_NAME = '/`\$([A-Z]+)`/';
    private const R_INJECTION_FULL = '/^`(\$[A-Z]+|[^`]*)[0-9]*`$/';
    private const R_CHECKER_NAME = '/^\$[A-Z]+$/';
    private const R_COMMAND_FULL = '/^`\$[A-Z]+[0-9]*`\z/';
    private const R_INTEGER_KEY = '/^(0|-?[1-9][0-9]*)\z/';
    private const R_CLONE_REF = '/^`\$FUNCTION:([0-9]+)`\z/';

    // The integers Number() reads that is_numeric does not.
    private const R_RADIX = '/^0([xX][0-9a-fA-F]+|[oO][0-7]+|[bB][01]+)\z/';

    // Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
    private const VALIDATE_NAMES = ['$TOP', '$SPEC', '$BT', '$DS', '$WHEN', '$ANNO', '$REF', '$FORMAT', '$APPLY', '$OPEN'];

    /* =======================
     * Private Helpers
     * =======================
     */

    /**
     * Determines whether an array has sequential integer keys, i.e. a list.
     *
     * @param array $val
     * @return bool True if the array is a list (i.e. sequential keys starting at 0).
     */
    private static function isListHelper(array $val): bool
    {
        return array_keys($val) === range(0, count($val) - 1);
    }

    /* =======================
     * Type and Existence Checks
     * =======================
     */

    public static function isnode(mixed $val): bool
    {
        if ($val === self::undef() || $val === null) {
            return false;
        }
        if ($val instanceof \Closure) {
            return false;
        }
        if ($val instanceof ListRef) {
            return true;
        }
        return is_object($val) || is_array($val);
    }



    /**
     * Check if a value is a map (associative array or object) rather than a list.
     *
     * @param mixed $val
     * @return bool
     */
    public static function ismap(mixed $val): bool
    {
        if ($val instanceof ListRef) {
            return false;
        }
        if ($val instanceof \Closure) {
            return false;
        }
        if ($val === self::undef()) {
            return false;
        }
        if (is_object($val)) {
            return true;
        }
        // Any PHP array that isn't a list is a map,
        // but treat *empty* arrays as lists (not maps).
        if (is_array($val)) {
            if (count($val) === 0) {
                return false;
            }
            return !self::islist($val);
        }
        return false;
    }



    /**
     * Check if a value is a list (sequential array).
     *
     * @param mixed $val
     * @return bool
     */
    public static function islist(mixed $val): bool
    {
        if ($val instanceof ListRef) {
            return true;
        }
        return is_array($val) && array_is_list($val);
    }

    /**
     * Check if a key is valid (non-empty string or integer/float).
     *
     * @param mixed $key
     * @return bool
     */
    public static function iskey(mixed $key): bool
    {
        if ($key === self::undef()) { // Explicit check for UNDEF
            return false;
        }
        if (is_string($key)) {
            return strlen($key) > 0;
        }
        return is_int($key) || is_float($key);
    }
    /**
     * Check if a value is empty.
     * Considers undefined, null, empty string, empty array, or empty object.
     *
     * @param mixed $val
     * @return bool
     */
    public static function isempty(mixed $val): bool
    {
        if ($val === self::undef() || $val === null || $val === self::S_MT) {
            return true;
        }
        if (is_array($val) && count($val) === 0) {
            return true;
        }
        if (is_object($val) && count(get_object_vars($val)) === 0) {
            return true;
        }
        return false;
    }

    /**
     * Check if a value is callable.
     *
     * @param mixed $val
     * @return bool
     */
    public static function isfunc(mixed $val): bool
    {
        return is_callable($val);
    }

    public static function typify(mixed $value): int
    {
        if ($value === self::undef()) {
            return self::T_noval;
        }
        if ($value === null) {
            return self::T_scalar | self::T_null;
        }
        if (is_bool($value)) {
            return self::T_scalar | self::T_boolean;
        }
        if (is_int($value)) {
            return self::T_scalar | self::T_number | self::T_integer;
        }
        if (is_float($value)) {
            // The JSON reader gives a whole number past an int as a float.
            $whole = 2 ** 63 <= abs($value) && is_finite($value);
            return self::T_scalar | self::T_number | ($whole ? self::T_integer : self::T_decimal);
        }
        if (is_string($value)) {
            return self::T_scalar | self::T_string;
        }
        if ($value instanceof \Closure) {
            return self::T_scalar | self::T_function;
        }
        if (is_callable($value) && !is_array($value) && !is_object($value)) {
            return self::T_scalar | self::T_function;
        }
        if ($value instanceof ListRef) {
            return self::T_node | self::T_list;
        }
        if (is_array($value)) {
            if (self::islist($value)) {
                return self::T_node | self::T_list;
            } else {
                return self::T_node | self::T_map;
            }
        }
        if (is_object($value)) {
            return self::T_node | (self::_isinstance($value) ? self::T_instance : self::T_map);
        }
        return self::T_noval;
    }

    public static function typename(int $type): string
    {
        if ($type <= 0) {
            return self::TYPENAME[0];
        }
        $clz = 31 - (int) floor(log($type, 2));
        return self::TYPENAME[$clz] ?? self::TYPENAME[0];
    }

    /**
     * Get a defined value. Returns alt if val is undefined.
     */
    public static function getdef(mixed $val, mixed $alt): mixed
    {
        if ($val === self::undef() || $val === null) {
            return $alt;
        }
        return $val;
    }

    /**
     * Replace a search string (all), or a regex pattern, in a source string.
     */
    public static function replace(string $s, string|array $from, mixed $to): string
    {
        $rs = $s;
        $ts = self::typify($s);
        if (0 === (self::T_string & $ts)) {
            $rs = self::stringify($s);
        } elseif (0 < ((self::T_noval | self::T_null) & $ts)) {
            $rs = self::S_MT;
        }
        if (is_string($from) && @preg_match($from, '') !== false && $from[0] === '/') {
            return preg_replace($from, (string)$to, $rs);
        }
        return str_replace((string)$from, (string)$to, $rs);
    }

    /**
     * Define a JSON Object using key-value arguments.
     */
    public static function jm(mixed ...$kv): object
    {
        $kvsize = count($kv);
        $o = [];
        for ($i = 0; $i < $kvsize; $i += 2) {
            $k = $kv[$i] ?? ('$KEY' . $i);
            $k = is_string($k) ? $k : self::stringify($k);
            $o[$k] = $kv[$i + 1] ?? null;
        }
        return (object) $o;
    }

    /**
     * Define a JSON Array using arguments.
     */
    public static function jt(mixed ...$v): array
    {
        return array_values($v);
    }

    public static function getprop(mixed $val, mixed $key, mixed $alt = null): mixed
    {
        $altExplicit = func_num_args() >= 3;
        $resolvedAlt = $altExplicit ? $alt : null;
        $out = self::_getprop($val, $key, self::undef());
        // Group A null rule (canonical TS: `if (null == out) return alt`):
        // a stored JSON null (or the undef sentinel) counts as "no value".
        if ($out === self::undef() || $out === null) {
            return $resolvedAlt;
        }
        return $out;
    }


    // Internal getprop returning the UNDEF sentinel for missing keys so the
    // injection/transform machinery can distinguish "missing" from a stored null.
    // External callers should use getprop(), which normalises UNDEF to null (or $alt).
    public static function _getprop(mixed $val, mixed $key, mixed $alt = null): mixed
    {
        if ($alt === null) {
            $alt = self::undef();
        }
        // 1) undefined‐marker or invalid key → alt
        if ($val === self::undef() || $key === self::undef()) {
            return $alt;
        }
        if (!self::iskey($key)) {
            return $alt;
        }
        if ($val === null) {
            return $alt;
        }

        // 2) ListRef branch
        if ($val instanceof ListRef) {
            $ki = self::_listindex($key, count($val->list));
            $out = 0 > $ki ? $alt : $val->list[$ki];
        }
        // 3) array branch: array_key_exists would truncate a float key
        elseif (is_array($val) && is_float($key) && self::islist($val)) {
            $ki = self::_listindex($key, count($val));
            $out = 0 > $ki ? $alt : $val[$ki];
        } elseif (is_array($val)) {
            $mkey = is_string($key) ? $key : self::_mapkey($key);
            $out = array_key_exists($mkey, $val) ? $val[$mkey] : $alt;
        }
        // 4) object branch: the key as a string
        elseif (is_object($val)) {
            $prop = is_string($key) ? $key : self::_mapkey($key);
            if (property_exists($val, $prop)) {
                $out = $val->$prop;
            } elseif (str_starts_with($prop, "\0")) {
                $out = self::_nulfield($val, $prop, $alt);
            } else {
                $out = $alt;
            }
        }
        // 4) fallback
        else {
            $out = $alt;
        }

        // 5) JSON‐null‐marker check
        return ($out === self::undef() ? $alt : $out);
    }

    /**
     * A list key's index, or null: an integral number, or a string as
     * JavaScript's String(n) prints one, so "1" and "-1" but not "01", "+1",
     * " 1", "1.0", "-0" or 1.5.
     */
    private static function _listkey(mixed $key): ?int
    {
        if (is_int($key)) {
            return $key;
        }
        if (is_float($key)) {
            if (!is_finite($key) || floor($key) !== $key) {
                return null;
            }
            // Beyond the int range a key can only fall past an end of the list.
            return abs($key) < 9.2e18 ? (int) $key : (0 < $key ? PHP_INT_MAX : PHP_INT_MIN);
        }
        return is_string($key) && 1 === preg_match(self::R_INTEGER_KEY, $key) ? (int) $key : null;
    }

    /** The index $key reads in a list of $len elements, or -1. */
    private static function _listindex(mixed $key, int $len): int
    {
        $i = self::_listkey($key);
        return null !== $i && 0 <= $i && $i < $len ? $i : -1;
    }

    /** A map key: a number as JavaScript's String(n) prints it. */
    private static function _mapkey(mixed $key): string
    {
        return is_string($key) ? $key : self::_condenseStr($key);
    }

    /**
     * JSON can spell a member name that begins with U+0000. An array takes it
     * as a key and `(object)` makes it a property, but `$obj->$name` raises an
     * Error for it and property_exists answers false.
     */
    private static function _nulname(mixed $name): bool
    {
        return is_string($name) && str_starts_with($name, "\0");
    }

    private static function _nulfield(object $obj, string $name, mixed $alt): mixed
    {
        $fields = get_object_vars($obj);
        return array_key_exists($name, $fields) ? $fields[$name] : $alt;
    }

    /** Sets such a property on the object itself, or removes it when $val is the no-value. */
    private static function _setnulfield(object $obj, string $name, mixed $val): void
    {
        // An ArrayObject over an object writes that object's own properties, and nothing else
        // writes such a name in place. PHP 8.5 deprecates it, which the @ silences.
        $fields = @new \ArrayObject($obj);
        if (self::undef() !== $val) {
            $fields[$name] = $val;
        } elseif ($fields->offsetExists($name)) {
            unset($fields[$name]);
        }
    }

    /**
     * ctype_digit($s) without the ctype extension. Not /^\d+$/ either: its
     * `$` also matches before a trailing newline.
     */
    private static function _isdigits(string $s): bool
    {
        return '' !== $s && strlen($s) === strspn($s, '0123456789');
    }


    public static function strkey(mixed $key = null): string
    {
        if ($key === null || $key === self::undef()) {
            return self::S_MT;
        }
        if (is_string($key)) {
            return $key;
        }
        if (is_bool($key)) {
            return self::S_MT;
        }
        if (is_int($key)) {
            return (string) $key;
        }
        if (is_float($key)) {
            return is_nan($key) ? self::S_MT : self::_condenseStr(floor($key));
        }
        return self::S_MT;
    }

    /**
     * Get a sorted list of keys from a node (map or list).
     *
     * @param mixed $val
     * @return array
     */
    public static function keysof(mixed $val): array
    {
        if (!self::isnode($val)) {
            return [];
        }
        if (self::ismap($val)) {
            $keys = is_array($val) ? array_keys($val) : array_keys(get_object_vars($val));
            sort($keys, SORT_STRING);
            return $keys;
        } elseif ($val instanceof ListRef) {
            return array_map('strval', array_keys($val->list));
        } elseif (self::islist($val)) {
            return array_map('strval', array_keys($val));
        }
        return [];
    }

    /**
     * Determine if a node has a defined property with the given key.
     *
     * @param mixed $val
     * @param mixed $key
     * @return bool
     */
    public static function haskey(mixed $val = null, mixed $key = null): bool
    {
        // Canonical TS: `null != getprop(val, key)`. getprop applies the
        // Group A null rule, so a present-but-null key counts as absent.
        return self::getprop($val, $key) !== null;
    }

    public static function items(mixed $val, ?callable $apply = null): array
    {
        $result = [];
        if (self::islist($val)) {
            foreach ($val as $k => $v) {
                $result[] = [(string) $k, $v];
            }
        } else {
            foreach (self::keysof($val) as $k) {
                $result[] = [$k, self::_getprop($val, $k)];
            }
        }
        if ($apply !== null) {
            $result = array_map($apply, $result);
        }
        return $result;
    }

    public static function escre(?string $s): string
    {
        $s = $s ?? self::S_MT;
        return preg_quote($s, '/');
    }

    // -----------------------------------------------------------------------
    // Regex utility — uniform re_* API (see /REGEX_API.md). PHP's PCRE is a
    // strict superset of RE2.
    // -----------------------------------------------------------------------

    public static function re_compile(string $pattern): string
    {
        // PHP wants a delimited pattern; return one delimited with '/'.
        $delimited = strlen($pattern) > 0 && $pattern[0] === '/'
            ? $pattern
            : '/' . str_replace('/', '\\/', $pattern) . '/';
        // PCRE returns false from preg_match on invalid patterns; surface that
        // to the caller (matching the throw behaviour of JS/Python/Java/.NET).
        if (@preg_match($delimited, '') === false) {
            throw new \InvalidArgumentException("Invalid regex pattern: $pattern");
        }
        return $delimited;
    }

    public static function re_test(string $pattern, string $input): bool
    {
        return preg_match(self::re_compile($pattern), $input) === 1;
    }

    public static function re_find(string $pattern, string $input): ?array
    {
        if (preg_match(self::re_compile($pattern), $input, $m) === 1) {
            return $m;
        }
        return null;
    }

    public static function re_find_all(string $pattern, string $input): array
    {
        $out = [];
        if (preg_match_all(self::re_compile($pattern), $input, $m, PREG_SET_ORDER) !== false) {
            $out = $m;
        }
        return $out;
    }

    public static function re_replace(string $pattern, string $input, $replacement): string
    {
        if (is_callable($replacement)) {
            return preg_replace_callback(self::re_compile($pattern), function ($m) use ($replacement) {
                return $replacement($m);
            }, $input);
        }
        // Translate JS-style $& / $1 to PCRE \0 / \1 (which preg_replace supports as ${0} etc.).
        $php_repl = preg_replace_callback('/\$([&0-9])/', function ($m) {
            return '\\' . ($m[1] === '&' ? '0' : $m[1]);
        }, $replacement);
        return preg_replace(self::re_compile($pattern), $php_repl, $input);
    }

    public static function re_escape(string $s): string
    {
        return self::escre($s);
    }

    // Keeps what encodeURIComponent keeps.
    public static function escurl(?string $s): string
    {
        $s = $s ?? self::S_MT;
        return strtr(rawurlencode($s), [
            '%21' => '!', '%2A' => '*', '%27' => "'", '%28' => '(', '%29' => ')',
        ]);
    }

    public static function joinurl(array $sarr): string
    {
        return self::join($sarr, '/', true);
    }

    public static function filter(mixed $val, callable $check): array
    {
        $all = self::items($val);
        $numall = self::size($all);
        $out = [];
        for ($i = 0; $i < $numall; $i++) {
            if ($check($all[$i])) {
                $out[] = $all[$i][1];
            }
        }
        return $out;
    }

    public static function join(mixed $arr, ?string $sep = null, ?bool $url = false): string
    {
        $sarr = self::size($arr);
        $sepdef = $sep ?? self::S_CM;
        $sepre = (1 === strlen($sepdef)) ? self::escre($sepdef) : '';

        $filtered = self::filter($arr, function ($n) {
            return (0 < (self::T_string & self::typify($n[1]))) && self::S_MT !== $n[1];
        });

        $mapped = self::filter(
            self::items($filtered, function ($n) use ($sepre, $url, $sarr) {
                $i = (int) $n[0];
                $s = $n[1];

                if (self::S_MT !== $sepre) {
                    if ($url && 0 === $i) {
                        $s = preg_replace('/' . $sepre . '+$/', self::S_MT, $s);
                        return $s;
                    }

                    if (0 < $i) {
                        $s = preg_replace('/^' . $sepre . '+/', self::S_MT, $s);
                    }

                    if ($i < $sarr - 1 || !$url) {
                        $s = preg_replace('/' . $sepre . '+$/', self::S_MT, $s);
                    }

                    // A match uses up the character after its run, which hides a run right
                    // behind that character, so the pattern runs twice.
                    $runre = '/([^' . $sepre . ']' . $sepre . ')' . $sepre . '+([^' . $sepre . '])/';
                    $s = preg_replace($runre, '$1$2', $s);
                    $s = preg_replace($runre, '$1$2', $s);
                }

                return $s;
            }),
            function ($n) {
                return self::S_MT !== $n[1];
            }
        );

        return implode($sepdef, $mapped);
    }

    public static function jsonify(mixed $val, mixed $flags = null): string
    {
        $str = 'null';

        if ($val !== null && $val !== self::undef() && !($val instanceof \Closure)) {
            if ($val instanceof ListRef) {
                $val = self::cloneUnwrap($val);
            }
            $val = self::jsonFinite($val);
            $indent = self::_getprop($flags, 'indent', 2);
            try {
                if ($indent > 0) {
                    $encoded = json_encode($val, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES);
                    if ($encoded === false) {
                        return '__JSONIFY_FAILED__';
                    }
                    // PHP's JSON_PRETTY_PRINT uses 4-space indents; convert to requested indent
                    $encoded = preg_replace_callback('/^(    +)/m', function ($matches) use ($indent) {
                        $level = (int)(strlen($matches[1]) / 4);
                        return str_repeat(' ', $level * $indent);
                    }, $encoded);
                } else {
                    // indent=0: compact single-line, matching C/Rust/Java/Kotlin printers.
                    $encoded = json_encode($val, JSON_UNESCAPED_SLASHES);
                    if ($encoded === false) {
                        return '__JSONIFY_FAILED__';
                    }
                }

                $str = $encoded;

                $offset = self::_getprop($flags, 'offset', 0);
                if (0 < $offset) {
                    $lines = explode("\n", $str);
                    $rest = array_slice($lines, 1);
                    $padded = self::filter(
                        self::items($rest, function ($n) use ($offset) {
                            return self::pad($n[1], 0 - $offset - self::size($n[1]));
                        }),
                        function ($n) {
                            return true;
                        }
                    );
                    $str = "{\n" . implode("\n", $padded);
                }
            } catch (\Exception $e) {
                $str = '__JSONIFY_FAILED__';
            }
        }

        return $str;
    }

    // json_encode fails on NaN and the infinities, which JSON.stringify writes as null.
    private static function jsonFinite(mixed $val, int $depth = 0): mixed
    {
        if (is_float($val)) {
            return is_finite($val) ? $val : null;
        }
        // Deeper than json_encode's own limit, the value fails to encode anyway.
        if (512 < $depth) {
            return $val;
        }
        if (is_array($val)) {
            return array_map(fn ($v) => self::jsonFinite($v, $depth + 1), $val);
        }
        if ($val instanceof \stdClass && self::undef() !== $val) {
            $out = [];
            $nulnamed = false;
            foreach (get_object_vars($val) as $k => $v) {
                $nulnamed = $nulnamed || (is_string($k) && str_starts_with($k, "\0"));
                $out[$k] = self::jsonFinite($v, $depth + 1);
            }
            // json_encode leaves such a property out of an object, and writes it from an array.
            return $nulnamed ? $out : (object) $out;
        }
        return $val;
    }

    /**
     * The integer size of the value. For arrays and strings, the length,
     * for numbers, the integer part, for boolean, true is 1 and false is 0, for all other values, 0.
     */
    public static function size(mixed $val): int
    {
        if ($val === null || $val === self::undef()) {
            return 0;
        }

        if (self::islist($val)) {
            return count($val);
        } elseif (self::ismap($val)) {
            // A map is a stdClass OR an associative array; `get_object_vars`
            // takes only the former, and raises a TypeError on the latter.
            return count(is_array($val) ? $val : get_object_vars($val));
        }

        if (is_string($val)) {
            return strlen($val);
        } elseif (is_int($val)) {
            return $val;
        } elseif (is_float($val)) {
            if (is_nan($val)) {
                return 0;
            }
            return abs($val) < 2 ** 63 ? (int) floor($val) : (0 < $val ? PHP_INT_MAX : PHP_INT_MIN);
        } elseif (is_bool($val)) {
            return $val ? 1 : 0;
        } else {
            return 0;
        }
    }

    /**
     * Extract part of an array or string into a new value, from the start point to the end point.
     * If no end is specified, extract to the full length of the value. Negative arguments count
     * from the end of the value. When $mutate is true and $val is a reference-stable list
     * (ListRef), the slice is applied in place (mirroring the canonical implementation).
     */
    public static function slice(mixed $val, ?int $start = null, ?int $end = null, ?bool $mutate = null): mixed
    {
        if (is_int($val) || is_float($val)) {
            $low = $start === null ? $val : max($val, $start);
            return $end === null ? $low : min($low, $end - 1);
        }

        $vlen = self::size($val);

        if ($end !== null && $start === null) {
            $start = 0;
        }

        if ($start !== null) {
            if ($start < 0) {
                $end = $vlen + $start;
                if ($end < 0) {
                    $end = 0;
                }
                $start = 0;
            } elseif ($end !== null) {
                if ($end < 0) {
                    $end = $vlen + $end;
                    if ($end < 0) {
                        $end = 0;
                    }
                } elseif ($vlen < $end) {
                    $end = $vlen;
                }
            } else {
                $end = $vlen;
            }

            if ($vlen < $start) {
                $start = $vlen;
            }

            if (-1 < $start && $start <= $end && $end <= $vlen) {
                if ($val instanceof ListRef) {
                    if ($mutate) {
                        $val->list = array_slice($val->list, $start, $end - $start);
                    } else {
                        $val = new ListRef(array_slice($val->list, $start, $end - $start));
                    }
                } elseif (self::islist($val)) {
                    $val = array_slice($val, $start, $end - $start);
                } elseif (is_string($val)) {
                    $val = substr($val, $start, $end - $start);
                }
            } else {
                if ($val instanceof ListRef) {
                    if ($mutate) {
                        $val->list = [];
                    } else {
                        $val = new ListRef([]);
                    }
                } elseif (self::islist($val)) {
                    $val = [];
                } elseif (is_string($val)) {
                    $val = self::S_MT;
                }
            }
        }

        return $val;
    }

    /**
     * Pad a string with a character to a specified length.
     */
    public static function pad(mixed $str, ?int $padding = null, ?string $padchar = null): string
    {
        $str = self::stringify($str);
        $padding = $padding ?? 44;
        $padchar = $padchar ?? ' ';
        $padchar = ($padchar . ' ')[0]; // Get first character or space as fallback

        if ($padding >= 0) {
            return str_pad($str, $padding, $padchar, STR_PAD_RIGHT);
        } else {
            return str_pad($str, abs($padding), $padchar, STR_PAD_LEFT);
        }
    }

    /* =======================
     * Stringification and Cloning
     * =======================
     */

    /**
     * Recursively sorts a node (array or object) to ensure consistent stringification.
     *
     * @param mixed $val
     * @return mixed
     */
    private static function sort_obj(mixed $val): mixed
    {
        if ($val instanceof \Closure) {
            return self::S_FUNCVIZ;
        }
        if (is_array($val)) {
            if (self::islist($val)) {
                return array_map([self::class, 'sort_obj'], $val);
            } else {
                ksort($val);
                foreach ($val as $k => $v) {
                    $val[$k] = self::sort_obj($v);
                }
                return $val;
            }
        } elseif (is_object($val)) {
            $arr = get_object_vars($val);
            ksort($arr);
            foreach ($arr as $k => $v) {
                $arr[$k] = self::sort_obj($v);
            }
            return $arr;
        }
        return $val;
    }

    public static function stringify(mixed $val, ?int $maxlen = null, mixed $pretty = null): string
    {
        if ($val === self::undef()) {
            return $pretty ? '<>' : self::S_MT;
        }

        $valstr = self::S_MT;

        if (is_string($val)) {
            $valstr = $val;
        } else {
            $original = $val;
            // Unwrap ListRefs before JSON encoding - at ANY depth, not just at
            // the top. A ListRef nested inside a map was encoded as the object
            // it is, leaking its backing field:
            //   {x:{list:[3]}}   instead of   {x:[3]}
            // `cloneUnwrap` recurses and passes non-ListRef values through, so
            // it is safe to call unconditionally.
            $val = self::cloneUnwrap($val);
            try {
                $sorted = self::sort_obj($val);
                $str = json_encode($sorted);
                if ($str === false) {
                    $str = '__STRINGIFY_FAILED__';
                }
                $valstr = str_replace('"', '', $str);

                // An empty map must print `{}`, not `[]`. But `is_object` is
                // too broad: a ListRef is an object standing for a LIST, so an
                // empty one was printing `{}` too. `ismap` is the right test -
                // it is true for stdClass and false for ListRef.
                if (self::ismap($original) && $valstr === '[]') {
                    $valstr = '{}';
                }
            } catch (\Exception $e) {
                $valstr = '__STRINGIFY_FAILED__';
            }
        }

        if ($maxlen !== null && $maxlen > -1) {
            $js = substr($valstr, 0, $maxlen);
            $valstr = $maxlen < strlen($valstr)
                ? (substr($js, 0, $maxlen - 3) . '...')
                : $valstr;
        }

        return $valstr;
    }

    public static function pathify(mixed $val, ?int $startin = null, ?int $endin = null): string
    {
        $UNDEF = self::undef();
        $S_MT = self::S_MT;
        $S_CN = self::S_CN;
        $S_DT = self::S_DT;

        if (is_array($val) && (self::islist($val) || count($val) === 0)) {
            $path = $val;
        } elseif (is_string($val) || is_int($val) || is_float($val)) {
            $path = [$val];
        } else {
            $path = $UNDEF;
        }

        $start = ($startin === null || $startin < 0) ? 0 : $startin;
        $end = ($endin === null || $endin < 0) ? 0 : $endin;

        $pathstr = $UNDEF;

        if ($path !== $UNDEF) {
            $len = count($path);
            $length = max(0, $len - $end - $start);
            $slice = array_slice($path, $start, $length);

            if (count($slice) === 0) {
                $pathstr = '<root>';
            } else {
                $parts = [];
                foreach ($slice as $p) {
                    if (!self::iskey($p)) {
                        continue;
                    }
                    if (is_int($p) || is_float($p)) {
                        $parts[] = self::strkey($p);
                    } else {
                        $parts[] = str_replace('.', $S_MT, (string) $p);
                    }
                }
                $pathstr = implode($S_DT, $parts);
            }
        }

        if ($pathstr === $UNDEF) {
            // Canonical TS: only NONE/undefined omits the ":value" suffix.
            // A JSON null renders stringify(null)="null" → <unknown-path:null>.
            if ($val === $UNDEF) {
                $pathstr = '<unknown-path>';
            } else {
                $pathstr = '<unknown-path' . $S_CN . self::stringify($val, 47) . '>';
            }
        }

        return $pathstr;
    }


    public static function flatten(mixed $list, ?int $depth = null): mixed
    {
        if (!self::islist($list)) {
            return $list;
        }
        $depth = $depth ?? 1;
        $result = [];
        foreach ($list as $item) {
            if (self::islist($item) && $depth > 0) {
                $sub = self::flatten($item, $depth - 1);
                foreach ($sub as $v) {
                    $result[] = $v;
                }
            } else {
                $result[] = $item;
            }
        }
        return $result;
    }

    public static function clone(mixed $val): mixed
    {
        if ($val === self::undef()) {
            return self::undef();
        }
        $refs = [];
        $keep = function (mixed $v) use (&$refs): string {
            $refs[] = $v;
            return '`$FUNCTION:' . (count($refs) - 1) . '`';
        };
        $replacer = function (mixed $v) use ($keep, &$replacer): mixed {
            if (is_string($v)) {
                // A text that reads like a placeholder has to come back as itself.
                return str_starts_with($v, '`$FUNCTION:') && 1 === preg_match(self::R_CLONE_REF, $v) ? $keep($v) : $v;
            } elseif ($v instanceof \Closure || (is_object($v) && !($v instanceof \stdClass) && !($v instanceof ListRef) && method_exists($v, '__invoke'))) {
                return $keep($v);
            } elseif ($v instanceof ListRef) {
                $newList = [];
                foreach ($v->list as $item) {
                    $newList[] = $replacer($item);
                }
                return new ListRef($newList);
            } elseif (is_array($v)) {
                $result = [];
                foreach ($v as $k => $item) {
                    $result[$k] = $replacer($item);
                }
                return $result;
            } elseif (is_object($v)) {
                $result = [];
                foreach (get_object_vars($v) as $k => $item) {
                    $result[$k] = $replacer($item);
                }
                return (object) $result;
            } else {
                return $v;
            }
        };
        $temp = $replacer($val);
        // The first pass already copied everything; only the kept values need restoring.
        if (0 === count($refs)) {
            return $temp;
        }
        $reviver = function (mixed $v) use (&$refs, &$reviver): mixed {
            if (is_string($v)) {
                if (preg_match(self::R_CLONE_REF, $v, $matches)) {
                    $idx = (int) $matches[1];
                    if (isset($refs[$idx])) {
                        return $refs[$idx];
                    }
                }
                return $v;
            } elseif ($v instanceof ListRef) {
                $newList = [];
                foreach ($v->list as $item) {
                    $newList[] = $reviver($item);
                }
                return new ListRef($newList);
            } elseif (is_array($v)) {
                $result = [];
                foreach ($v as $k => $item) {
                    $result[$k] = $reviver($item);
                }
                return $result;
            } elseif (is_object($v)) {
                $result = [];
                foreach (get_object_vars($v) as $k => $item) {
                    $result[$k] = $reviver($item);
                }
                return (object) $result;
            } else {
                return $v;
            }
        };
        return $reviver($temp);
    }

    /**
     * Clone a value, wrapping all sequential arrays in ListRef for reference stability.
     * Mirrors Go's CloneFlags(val, {wrap: true}).
     */
    public static function cloneWrap(mixed $val): mixed
    {
        if ($val === null || $val === self::undef()) {
            return $val;
        }
        if ($val instanceof \Closure) {
            return $val;
        }
        if ($val instanceof ListRef) {
            $newList = [];
            foreach ($val->list as $item) {
                $newList[] = self::cloneWrap($item);
            }
            return new ListRef($newList);
        }
        if (is_array($val)) {
            if (self::isListHelper($val) || empty($val)) {
                $newList = [];
                foreach ($val as $item) {
                    $newList[] = self::cloneWrap($item);
                }
                return new ListRef($newList);
            }
            // Assoc array (map-array) - clone as stdClass
            $result = [];
            foreach ($val as $k => $v) {
                $result[$k] = self::cloneWrap($v);
            }
            return (object) $result;
        }
        if ($val instanceof \stdClass) {
            $result = [];
            foreach (get_object_vars($val) as $k => $v) {
                $result[$k] = self::cloneWrap($v);
            }
            return (object) $result;
        }
        // Class instances and scalars returned as-is
        return $val;
    }

    /**
     * Clone a value, unwrapping all ListRef back to plain arrays.
     * Mirrors Go's CloneFlags(val, {unwrap: true}).
     */
    public static function cloneUnwrap(mixed $val, int $depth = 0): mixed
    {
        if ($depth > 32) {
            return $val;
        }
        // The no-value is a singleton and must survive cloning as the SAME
        // object - `undef() === $x` is how the whole port tests for it. The
        // sentinel is an empty stdClass, so without this it was cloned into a
        // fresh empty stdClass, every identity test downstream quietly became
        // false, and `transform`/`validate` returned `[]` where canonical
        // returns undefined. `clone` and `cloneWrap` both already guard it.
        if (self::undef() === $val) {
            return $val;
        }
        if ($val instanceof ListRef) {
            $result = [];
            foreach ($val->list as $item) {
                $result[] = self::cloneUnwrap($item, $depth + 1);
            }
            return $result;
        }
        if ($val instanceof \stdClass) {
            $result = [];
            foreach (get_object_vars($val) as $k => $v) {
                $result[$k] = self::cloneUnwrap($v, $depth + 1);
            }
            return (object) $result;
        }
        if (is_array($val)) {
            $result = [];
            foreach ($val as $k => $v) {
                $result[$k] = self::cloneUnwrap($v, $depth + 1);
            }
            return $result;
        }
        return $val;
    }

    /**
     * @internal
     * Set a property or list‐index on a "node" (stdClass or PHP array).
     * Respects undef‐marker removals, numeric vs string keys, and
     * list‐vs‐map semantics.
     */
    public static function setprop(mixed &$parent, mixed $key, mixed $val): mixed
    {
        // only valid keys make sense
        if (!self::iskey($key)) {
            return $parent;
        }

        // UNDEF is one shared object: a write here would reach every absent read.
        if ($parent === self::undef()) {
            return $parent;
        }

        if (self::iscondensed($parent)) {
            throw new \Exception(self::S_CONDENSE_IMMUTABLE);
        }

        // ─── LISTREF ────────────────────────────────────────────────
        if ($parent instanceof ListRef) {
            $keyI = self::_listkey($key);
            if (null === $keyI) {
                return $parent;
            }
            if ($val === self::undef()) {
                if ($keyI >= 0 && $keyI < count($parent->list)) {
                    array_splice($parent->list, $keyI, 1);
                }
            } elseif ($keyI >= 0) {
                if ($keyI >= count($parent->list)) {
                    $parent->list[] = $val;
                } else {
                    $parent->list[$keyI] = $val;
                }
            } else {
                array_unshift($parent->list, $val);
            }
            return $parent;
        }

        // ─── OBJECT (map) ───────────────────────────────────────────
        if (is_object($parent)) {
            $keyStr = self::_mapkey($key);
            if (str_starts_with($keyStr, "\0")) {
                self::_setnulfield($parent, $keyStr, $val);
            } elseif ($val === self::undef()) {
                unset($parent->$keyStr);
            } else {
                $parent->$keyStr = $val;
            }
            return $parent;
        }

        // ─── ARRAY ──────────────────────────────────────────────────
        if (is_array($parent)) {
            if (!self::islist($parent)) {
                // map‐array
                $keyStr = self::_mapkey($key);
                if ($val === self::undef()) {
                    unset($parent[$keyStr]);
                } elseif (self::_isdigits((string) $key)) {
                    // numeric string key: unshift (TS always merges maps by overwriting)
                    $parent = [$keyStr => $val] + $parent;
                } else {
                    $parent[$keyStr] = $val;
                }
            } else {
                // list‐array
                $keyI = self::_listkey($key);
                if (null === $keyI) {
                    return $parent;
                }
                if ($val === self::undef()) {
                    if ($keyI >= 0 && $keyI < count($parent)) {
                        array_splice($parent, $keyI, 1);
                    }
                } elseif ($keyI >= 0) {
                    if (count($parent) < $keyI) {
                        $parent[] = $val;
                    } else {
                        $parent[$keyI] = $val;
                    }
                } else {
                    array_unshift($parent, $val);
                }
            }
        }

        return $parent;
    }


    private const MAXDEPTH = 32;

    /**
     * Walk a data structure depth first, applying callbacks to each value.
     *
     * The `$path` argument passed to the before/after callbacks is backed
     * by a per-depth slot in a shared pool that lives for the duration of
     * the top-level walk call. Read-only consumers (count/size, implode,
     * iteration) see the current path contents without triggering a copy
     * under PHP's copy-on-write semantics. Callbacks that need to retain
     * the path MUST clone it (e.g. via `array_values($path)`); otherwise
     * its contents will be overwritten by subsequent visits.
     */
    public static function walk(
        mixed $val,
        ?callable $before = null,
        ?callable $after = null,
        ?int $maxdepth = null,
        mixed $key = null,
        mixed $parent = null,
        ?array $path = null
    ): mixed {
        $pool = [[]];
        return self::_walk($val, $before, $after, $maxdepth, $key, $parent, $path ?? $pool[0], $pool);
    }

    /**
     * Recursive walk helper. The pool is passed by reference so each depth
     * reuses the same path buffer across sibling iterations, eliminating
     * the per-node path allocation the original implementation incurred.
     *
     * @param array<int, string>             $path
     * @param array<int, array<int, string>> $pool
     */
    private static function _walk(
        mixed $val,
        ?callable $before,
        ?callable $after,
        ?int $maxdepth,
        mixed $key,
        mixed $parent,
        array $path,
        array &$pool
    ): mixed {
        $depth = count($path);

        $out = ($before !== null) ? $before($key, $val, $parent, $path) : $val;

        $md = ($maxdepth !== null && $maxdepth >= 0) ? $maxdepth : self::MAXDEPTH;
        if (0 === $md || ($depth > 0 && $md <= $depth)) {
            return $out;
        }

        if (self::isnode($out)) {
            $childDepth = $depth + 1;
            if (!array_key_exists($childDepth, $pool)) {
                $pool[$childDepth] = [];
            }
            // Sync prefix [0..depth-1] into the child slot. Siblings at the
            // same level share this prefix; only slot [$depth] differs
            // between iterations.
            for ($i = 0; $i < $depth; $i++) {
                $pool[$childDepth][$i] = $path[$i];
            }

            foreach (self::items($out) as [$childKey, $childVal]) {
                $pool[$childDepth][$depth] = self::S_MT . $childKey;
                $result = self::_walk(
                    $childVal,
                    $before,
                    $after,
                    $md,
                    $childKey,
                    $out,
                    $pool[$childDepth],
                    $pool
                );
                if (self::ismap($out)) {
                    if (is_object($out)) {
                        $outKey = self::strkey($childKey);
                        if (str_starts_with($outKey, "\0")) {
                            self::_setnulfield($out, $outKey, $result);
                        } else {
                            $out->$outKey = $result;
                        }
                    } else {
                        $out[self::strkey($childKey)] = $result;
                    }
                } else {
                    $out[(int) $childKey] = $result;
                }
            }
        }

        $out = ($after !== null) ? $after($key, $out, $parent, $path) : $out;

        return $out;
    }

    public static function merge(mixed $val, ?int $maxdepth = null): mixed
    {
        $md = self::slice($maxdepth ?? self::MAXDEPTH, 0);

        if (!self::islist($val)) {
            return $val;
        }

        $list = $val;
        $lenlist = count($list);

        if (0 === $lenlist) {
            return self::undef();
        } elseif (1 === $lenlist) {
            return $list[0];
        }

        $out = self::_getprop($list, 0, new \stdClass());

        for ($oI = 1; $oI < $lenlist; $oI++) {
            $obj = $list[$oI];

            if (!self::isnode($obj)) {
                $out = $obj;
            } else {
                $cur = [&$out];
                $dst = [&$out];

                $before = function ($key, $val, $_parent, $path) use (&$cur, &$dst, $md) {
                    $pI = self::size($path);

                    if ($md <= $pI) {
                        self::setprop($cur[$pI - 1], $key, $val);
                    } elseif (!self::isnode($val)) {
                        $cur[$pI] = $val;
                    } else {
                        $dst[$pI] = 0 < $pI ? self::_getprop($dst[$pI - 1], $key) : $dst[$pI];
                        $tval = $dst[$pI];

                        if (self::typify($val) === self::typify($tval)) {
                            $cur[$pI] = $tval;
                        } elseif (0 === (self::T_instance & self::typify($val))) {
                            // Otherwise the override wins: a plain node is copied, taking
                            // nothing from the destination, so no later merge writes into it.
                            $cur[$pI] = self::islist($val) ? [] : new \stdClass();
                            // At the root $dst[0] is $cur[0], the new node, by reference.
                            if (0 < $pI) {
                                $dst[$pI] = self::undef();
                            }
                        } else {
                            // A class instance is kept as is, so there is nothing to descend.
                            $cur[$pI] = $val;
                            $val = self::undef();
                        }
                    }

                    return $val;
                };

                $after = function ($key, $_val, $parent, $path) use (&$cur) {
                    $cI = self::size($path);
                    $value = $cur[$cI] ?? null;
                    if (0 === $cI) {
                        return $value;
                    }
                    self::setprop($cur[$cI - 1], $key, $value);

                    // walk writes this back into the override, so it is the
                    // override's own child, read raw so a null stays null.
                    return self::_getprop($parent, $key);
                };

                $out = self::walk($obj, $before, $after, $md);
            }
        }

        if (0 === $md) {
            $out = self::getelem($list, -1);
            $out = self::islist($out) ? [] : (self::ismap($out) ? new \stdClass() : $out);
        }

        return $out;
    }

    /**
     * An injdef may arrive as a map rather than an object.
     *
     * Every injdef test in this port is spelled `is_object($injdef) &&
     * property_exists(...)`, which is right for an injdef built in PHP but
     * wrong for one that came from JSON: `json_decode($json, true)` yields an
     * array, so a perfectly good `{ meta, extra, handler }` failed every test
     * and fell through to the backward-compat branch, where it was treated as
     * plain store data. The corpus supplies injdefs exactly that way, in
     * `validate/special` and `getpath/special`.
     *
     * A map carrying any injdef key is therefore promoted to an object here.
     * A map carrying none of them is left alone - that is the backward-compat
     * "extra data passed directly" case, and it must keep working.
     */
    private static function _injdef(mixed $injdef): mixed
    {
        if (!is_array($injdef)) {
            return $injdef;
        }

        foreach (['extra', 'modify', 'errs', 'meta', 'handler'] as $key) {
            if (array_key_exists($key, $injdef)) {
                return self::_injdefmeta((object) $injdef);
            }
        }

        return $injdef;
    }

    /**
     * `Injection::$meta` is declared `object`, so a `meta` that came from JSON
     * cannot be assigned to it:
     *
     *     TypeError: Cannot assign array to property
     *     Voxgig\Struct\Injection::$meta of type object
     *
     * Only the meta container itself is promoted - its contents stay as they
     * are, since they are caller data read through `getprop`, which handles
     * both shapes.
     */
    private static function _injdefmeta(object $injdef): object
    {
        if (property_exists($injdef, 'meta') && is_array($injdef->meta)) {
            $injdef->meta = (object) $injdef->meta;
        }

        return $injdef;
    }

    public static function getpath(
        mixed $store,
        mixed $path,
        mixed $injdef = null
    ): mixed {
        $injdef = self::_injdef($injdef);

        // A number part reads as its string form; any other non-string part misses.
        if (self::islist($path)) {
            $parts = [];
            foreach (($path instanceof ListRef ? $path->list : $path) as $part) {
                if (is_int($part) || is_float($part)) {
                    $parts[] = self::_mapkey($part);
                } elseif (is_string($part)) {
                    $parts[] = $part;
                } else {
                    return self::undef();
                }
            }
        } elseif (is_string($path)) {
            $parts = explode('.', $path);
        } elseif (is_int($path) || is_float($path)) {
            $parts = [self::_mapkey($path)];
        } else {
            return self::undef();
        }

        // A condensed store answers a path as the node it was built from does,
        // touching only the nodes on the path. A base changes what the path
        // resolves against, so then it is expanded instead.
        if (self::iscondensed($store)) {
            if (null === $injdef || null === self::getprop($injdef, self::S_BASE)) {
                $at = self::_condenseResolve($store, self::_getprop($store, self::S_condroot), $parts);
                $found = 0 > $at ? self::undef() : self::_condenseMaterialise($store, $at);
                // Group A: a stored null reads as absent, as getprop has it.
                return null === $found ? self::undef() : $found;
            }
            $store = self::expand($store);
        }

        $val = $store;
        $base = self::_getprop($injdef, 'base');
        $src = self::_getprop($store, $base, $store);
        $numparts = count($parts);
        $dparent = self::_getprop($injdef, 'dparent');

        // An empty path (incl empty string) just finds the src (base data)
        if ($path === null || $store === null || ($numparts === 1 && $parts[0] === '')) {
            $val = $src;
        } elseif ($numparts > 0) {
            // Check for $ACTIONs
            if ($numparts === 1) {
                $val = self::_getprop($store, $parts[0]);
            }

            if (!self::isfunc($val)) {
                $val = $src;

                // Check for meta path in first part
                if (preg_match('/^([^$]+)\$([=~])(.+)$/', $parts[0], $m) && $injdef && isset($injdef->meta)) {
                    $val = self::_getprop($injdef->meta, $m[1]);
                    $parts[0] = $m[3];
                }

                $dpath = self::_getprop($injdef, 'dpath');

                for ($pI = 0; $val !== self::undef() && $pI < count($parts); $pI++) {
                    $part = $parts[$pI];

                    if ($injdef && $part === self::S_DKEY) {
                        $part = self::_getprop($injdef, 'key');
                    } elseif ($injdef && str_starts_with($part, '$GET:')) {
                        // $GET:path$ -> get store value, use as path part (string)
                        $getpath = substr($part, 5, -1);
                        $getval = self::getpath($src, $getpath);
                        $part = self::stringify($getval);
                    } elseif ($injdef && str_starts_with($part, '$REF:')) {
                        // $REF:refpath$ -> get spec value, use as path part (string)
                        $refpath = substr($part, 5, -1);
                        $part = self::stringify(self::getpath(self::_getprop($store, '$SPEC'), self::slice($part, 5, -1)));
                    } elseif ($injdef && str_starts_with($part, '$META:')) {
                        // $META:metapath$ -> get meta value, use as path part (string)
                        $part = self::stringify(self::getpath(self::_getprop($injdef, 'meta'), substr($part, 6, -1)));
                    }

                    // $$ escapes $ (skip str_replace for the common no-`$$` part)
                    if (strpos($part, '$$') !== false) {
                        $part = str_replace('$$', '$', $part);
                    }

                    if ($part === '') {
                        $ascends = 0;
                        while ($pI + 1 < count($parts) && $parts[$pI + 1] === '') {
                            $ascends++;
                            $pI++;
                        }

                        if ($injdef && $ascends > 0) {
                            if ($pI === count($parts) - 1) {
                                $ascends--;
                            }

                            if ($ascends === 0) {
                                $val = $dparent;
                            } else {
                                $fullpath = self::flatten([self::slice($dpath, 0 - $ascends), array_slice($parts, $pI + 1)]);

                                if (is_array($dpath) && $ascends <= count($dpath)) {
                                    $val = self::getpath($store, $fullpath);
                                } else {
                                    $val = self::undef();
                                }
                                break;
                            }
                        } else {
                            // Canonical assigns unconditionally here
                            // (StructUtility.ts:1360: `else { val = dparent }`).
                            // Falling back to $src returned the whole store when
                            // there was no dparent - and an unresolved `$GET:`/
                            // `$REF:`/`$META:` key stringifies to '', which lands
                            // in exactly this branch. So a missing dynamic key
                            // produced the entire store instead of the no-value.
                            $val = $dparent;
                        }
                    } else {
                        $val = self::_getprop($val, $part);
                    }
                }
            }
        }

        // Inj may provide a custom handler to modify found value
        $handler = self::_getprop($injdef, 'handler');
        if ($injdef !== null && self::isfunc($handler)) {
            $ref = self::pathify($path);
            $val = call_user_func($handler, $injdef, $val, $ref, $store);
        }

        return $val;
    }


    public static function inject(
        mixed $val,
        mixed $store,
        mixed $injdef = null
    ): mixed {
        $injdef = self::_injdef($injdef);

        $valtype = gettype($val);

        /** @var Injection $inj */
        $inj = $injdef;

        // Create state if at root of injection. The input value is placed
        // inside a virtual parent holder to simplify edge cases.
        if (self::undef() === $injdef || null === $injdef || !($injdef instanceof Injection)) {
            $inj = new Injection($val, (object) [self::S_DTOP => $val]);
            $inj->dparent = $store;
            $inj->errs = self::_getprop($store, self::S_DERRS, []);
            if (!isset($inj->meta->__d)) {
                $inj->meta->__d = 0;
            }

            if (self::undef() !== $injdef && null !== $injdef) {
                $inj->modify = (is_object($injdef) && property_exists($injdef, 'modify') && null !== $injdef->modify) ? $injdef->modify : $inj->modify;
                $inj->extra = (is_object($injdef) && property_exists($injdef, 'extra') && null !== $injdef->extra) ? $injdef->extra : ($inj->extra ?? null);
                $inj->meta = (is_object($injdef) && property_exists($injdef, 'meta') && null !== $injdef->meta) ? $injdef->meta : $inj->meta;
                $inj->handler = (is_object($injdef) && property_exists($injdef, 'handler') && null !== $injdef->handler) ? $injdef->handler : $inj->handler;
            }
        }

        $inj->descend();

        $inj->named = false;

        // Descend into node.
        if (self::isnode($val)) {
            $nodekeys = self::keysof($val);

            if (self::ismap($val)) {
                $nonDollar = [];
                $dollar = [];
                foreach ($nodekeys as $nk) {
                    if (str_contains((string) $nk, self::S_BDS)) {
                        $dollar[] = $nk;
                    } else {
                        $nonDollar[] = $nk;
                    }
                }
                $nodekeys = array_merge($nonDollar, $dollar);
                $inj->named = 0 < count($nonDollar);
            } else {
                $nodekeys = self::keysof($val);
            }

            for ($nkI = 0; $nkI < count($nodekeys); $nkI++) {
                $childinj = $inj->child($nkI, $nodekeys);
                $nodekey = $childinj->key;
                $childinj->mode = self::M_KEYPRE;

                // Perform the key:pre mode injection on the child key.
                $prekey = self::_injectstr($nodekey, $store, $childinj);

                // The injection may modify child processing.
                $nkI = $childinj->keyI;
                $nodekeys = $childinj->keys;

                // Prevent further processing by returning an undefined prekey
                if (self::undef() !== $prekey) {
                    $childinj->val = self::_getprop($val, $prekey);
                    $childinj->mode = self::M_VAL;

                    // Perform the val mode injection on the child value.
                    // NOTE: return value is not used.
                    self::inject($childinj->val, $store, $childinj);

                    // The injection may modify child processing.
                    $nkI = $childinj->keyI;
                    $nodekeys = $childinj->keys;

                    // Perform the key:post mode injection on the child key.
                    $childinj->mode = self::M_KEYPOST;
                    self::_injectstr($nodekey, $store, $childinj);

                    // The injection may modify child processing.
                    $nkI = $childinj->keyI;
                    $nodekeys = $childinj->keys;
                }

                // PHP: arrays are value types; propagate child mutations back to val & parent.
                // Skip sync if a transform modified an ancestor (checked via prior chain).
                if (is_array($val) && is_array($childinj->parent)) {
                    // Check that the grandparent (inj->parent) still references our list.
                    // If a transform like $REF replaced/deleted it, the stored value will differ.
                    $storedVal = self::_getprop($inj->parent, $inj->key);
                    if (is_array($storedVal)) {
                        $val = $childinj->parent;
                        $inj->val = $val;
                        self::setprop($inj->parent, $inj->key, $val);
                    }
                }
            }

            $nohole = fn($v) => self::SKIP !== $v;
            if ($val instanceof ListRef) {
                $val->list = array_values(array_filter($val->list, $nohole));
            } elseif (is_array($val) && self::islist($val)) {
                $val = array_values(array_filter($val, $nohole));
                if (is_array(self::_getprop($inj->parent, $inj->key))) {
                    $inj->val = $val;
                    self::setprop($inj->parent, $inj->key, $val);
                }
            }
        }
        // Inject paths into string scalars.
        elseif ($valtype === 'string') {
            $inj->mode = self::M_VAL;
            $val = self::_injectstr($val, $store, $inj);
            if (self::SKIP !== $val) {
                $inj->setval($val);
            }
        }

        // Custom modification.
        if ($inj->modify && self::SKIP !== $val) {
            $mkey = $inj->key;
            $mparent = $inj->parent;
            $mval = self::_getprop($mparent, $mkey);

            call_user_func(
                $inj->modify,
                self::SKIP === $mval ? self::undef() : $mval,
                $mkey,
                $mparent,
                $inj,
                $store
            );
        }

        $inj->val = $val;

        // Original val reference may no longer be correct.
        // This return value is only used as the top level result.
        return self::_getprop($inj->parent, self::S_DTOP);
    }


    private static function _injectstr(
        string $val,
        mixed $store,
        ?object $inj = null
    ): mixed {
        // Can't inject into non-strings
        if ($val === self::S_MT) {
            return self::S_MT;
        }

        $out = $val;

        // Pattern examples: "`a.b.c`", "`$NAME`", "`$NAME1`", "``"
        $matches = self::_injectfull($val);

        // Full string of the val is an injection.
        if (null !== $matches) {
            if ($inj !== null) {
                $inj->full = true;
            }
            $pathref = $matches[1];

            // Special escapes inside injection.
            if (strlen($pathref) > 3) {
                $pathref = str_replace('\\.', '.', $pathref);
                $pathref = str_replace('$BT', self::S_BT, $pathref);
                $pathref = str_replace('$DS', self::S_DS, $pathref);
            }

            // Get the extracted path reference.
            $out = self::getpath($store, $pathref, $inj);
        } else {
            // Check for injections within the string.
            $out = preg_replace_callback('/`([^`]+)`/', function ($matches) use ($store, $inj) {
                $ref = $matches[1];

                if (strlen($ref) > 3) {
                    $ref = str_replace('\\.', '.', $ref);
                    $ref = str_replace('$BT', self::S_BT, $ref);
                    $ref = str_replace('$DS', self::S_DS, $ref);
                }
                if ($inj !== null) {
                    $inj->full = false;
                }

                $found = self::getpath($store, $ref, $inj);

                // Ensure inject value is a string.
                if ($found === self::undef()) {
                    return self::S_MT;
                }
                if (is_string($found)) {
                    return $found;
                }
                return json_encode($found instanceof ListRef ? self::cloneUnwrap($found) : $found);
            }, $val);

            // Also call the inj handler on the entire string, providing the
            // option for custom injection.
            if ($inj !== null && is_callable($inj->handler)) {
                $inj->full = true;
                $out = call_user_func($inj->handler, $inj, $out, $val, $store);
            }
        }

        return $out;
    }


    public static function _injecthandler(
        object $inj,
        mixed $val,
        string $ref,
        mixed $store
    ): mixed {
        $out = $val;

        // Check if val is a function (command transforms).
        // The "undef() === $ref" guard mirrors the reference source, where the
        // ref argument may be the absent-value sentinel; with PHP's string type
        // hint that branch is unreachable here, hence the analyser hint.
        // @phpstan-ignore-next-line identical.alwaysFalse
        $iscmd = self::isfunc($val) && (self::undef() === $ref || str_starts_with($ref, self::S_DS));

        // Only call val function if it is a special command ($NAME format).
        if ($iscmd) {
            $out = call_user_func($val, $inj, $val, $ref, $store);
        }
        // Update parent with value. Ensures references remain in node tree.
        elseif (self::M_VAL === $inj->mode && $inj->full) {
            $inj->setval($val);
        }
        return $out;
    }

    /**
     * @internal
     * Delete a key from a map or list.
     */
    public static function transform_DELETE(
        object $state,
        mixed $val,
        mixed $ref,
        mixed $store
    ): mixed {
        // _setparentprop(state, UNDEF)
        $state->setval(self::undef());
        return self::undef();
    }

    /**
     * @internal
     * Copy value from source data.
     */
    public static function transform_COPY(
        object $state,
        mixed $val,
        mixed $ref,
        mixed $store
    ): mixed {
        if (!self::checkPlacement(self::M_VAL, 'COPY', self::T_any, $state)) {
            return self::undef();
        }

        $out = self::_getprop($state->dparent, $state->key);
        $state->setval($out);

        return $out;
    }

    /**
     * @internal
     * As a value, inject the key of the parent node.
     * As a key, defines the name of the key property in the source object.
     */
    public static function transform_KEY(
        object $state,
        mixed $val,
        mixed $ref,
        mixed $store
    ): mixed {
        // only in "val" mode do anything
        if (self::M_VAL !== $state->mode) {
            return self::undef();
        }

        // if parent has a "$KEY" override, use that
        $keyspec = self::_getprop($state->parent, self::S_BKEY);
        if ($keyspec !== self::undef()) {
            // remove the marker
            self::setprop($state->parent, self::S_BKEY, self::undef());
            return self::_getprop($state->dparent, $keyspec);
        }

        // otherwise pull from $ANNO.KEY or fallback to the path index
        $meta = self::_getprop($state->parent, self::S_BANNO);
        $idx = count($state->path) - 2;
        return self::_getprop(
            $meta,
            self::S_KEY,
            self::_getprop($state->path, $idx)
        );
    }

    /**
     * @internal
     * Store meta data about a node.  Does nothing itself, just used by other transforms.
     */
    public static function transform_META(
        object $state,
        mixed $val,
        mixed $ref,
        mixed $store
    ): mixed {
        // remove the $META marker
        self::setprop($state->parent, self::S_DMETA, self::undef());
        return self::undef();
    }

    /**
     * @internal
     * Store annotation data about a node. Does nothing itself, just used by other transforms.
     */
    public static function transform_ANNO(
        object $state,
        mixed $val,
        mixed $ref,
        mixed $store
    ): mixed {
        // remove the $ANNO marker
        self::setprop($state->parent, self::S_BANNO, self::undef());
        return self::undef();
    }

    /**
     * @internal
     * Merge a list of objects into the current object.
     */
    public static function transform_MERGE(
        object $state,
        mixed $val,
        mixed $ref,
        mixed $store
    ): mixed {
        $mode = $state->mode;
        $key = $state->key;
        $parent = $state->parent;

        // Ensures $MERGE is removed from parent list (val mode).
        $out = self::undef();

        if (self::M_KEYPRE === $mode) {
            $out = $key;
        }
        // Operate after child values have been transformed.
        elseif (self::M_KEYPOST === $mode) {
            $out = $key;

            $args = self::_getprop($parent, $key);
            $args = self::islist($args) ? (($args instanceof ListRef) ? $args->list : $args) : [$args];

            // Remove the $MERGE command from a parent map.
            $state->setval(self::undef());

            // Literals in the parent have precedence, but we still merge onto
            // the parent object, so that node tree references are not changed.
            $mergelist = self::flatten([[$parent], $args, [clone $parent]]);

            self::merge($mergelist);
        }

        return $out;
    }


    public static function transform_EACH(
        object $state,
        mixed $_val,
        string $_ref,
        mixed $store
    ): mixed {
        if (!self::checkPlacement(self::M_VAL, 'EACH', self::T_list, $state)) {
            return self::undef();
        }

        // Remove remaining keys to avoid spurious processing.
        $state->keys = array_slice($state->keys, 0, 1);

        // Get arguments: ['`$EACH`', 'source-path', child-template]
        [$err, $srcpath, $child] =
            self::injectorArgs([self::T_string, self::T_any], self::_argList(self::slice($state->parent, 1)));
        if (self::undef() !== $err) {
            $state->errs[] = '$EACH: ' . $err;
            return self::undef();
        }

        // Source data.
        $srcstore = self::_getprop($store, $state->base, $store);
        $src = self::getpath($srcstore, $srcpath, $state);

        // Create parallel data structures: source entries :: child templates
        $tcur = [];
        $tval = [];

        $tkey = self::getelem($state->path, -2);
        $target = self::getelem($state->nodes, -2) ?? self::getelem($state->nodes, -1);

        // Create clones of the child template for each value of the current source.
        if (self::islist($src)) {
            $srcArr = ($src instanceof ListRef) ? $src->list : (array) $src;
            $tval = array_map(function ($_) use ($child) {
                return self::clone($child);
            }, $srcArr);
        } elseif (self::ismap($src)) {
            $tval = [];
            foreach (self::items($src) as $item) {
                $template = self::merge([
                    self::clone($child),
                    (object) [self::S_BANNO => (object) [self::S_KEY => $item[0]]]
                ], 1);
                $tval[] = $template;
            }
        }

        $rval = [];

        // Wrap the generated list the way `cloneWrap` wraps the spec: a plain
        // PHP array is a VALUE, so an injector writing back through
        // `$inj->nodes` would land on a copy and its result would be lost.
        // `$tval` is initialised to `[]` above and only ever reassigned to an
        // array, so no guard is needed - phpstan rejected one as dead.
        $tval = new ListRef($tval);

        if (0 < self::size($tval)) {
            $tcur = (null == $src) ? self::undef() : ($src instanceof ListRef ? $src->list : array_values((array) $src));

            $ckey = self::getelem($state->path, -2);

            $tpath = self::slice($state->path, -1);
            $dpath = self::flatten([self::S_DTOP, explode(self::S_DT, $srcpath), '$:' . $ckey]);

            // Parent structure.
            $tcur = (object) [$ckey => $tcur];

            if (1 < self::size($tpath)) {
                $pkey = self::getelem($state->path, -3, self::S_DTOP);
                $tcur = (object) [$pkey => $tcur];
                $dpath[] = '$:' . $pkey;
            }

            $tinj = $state->child(0, [$ckey]);
            $tinj->path = $tpath;
            $tinj->nodes = self::slice($state->nodes, -1);

            $tinj->parent = self::getelem($tinj->nodes, -1);
            self::setprop($tinj->parent, $ckey, $tval);

            $tinj->val = $tval;
            $tinj->dpath = $dpath;
            $tinj->dparent = $tcur;

            self::inject($tval, $store, $tinj);
            $rval = $tinj->val;
        }

        // Update ancestors.
        self::setprop($target, $tkey, $rval);

        // Prevent callee from damaging first list entry (since we are in `val` mode).
        return $rval[0] ?? self::undef();
    }




    /** @internal */
    public static function transform_PACK(
        object $state,
        mixed $_val,
        mixed $_ref,
        mixed $store
    ): mixed {
        if (!self::checkPlacement(self::M_KEYPRE, 'PACK', self::T_map, $state)) {
            return self::undef();
        }

        $path = $state->path;
        $nodes = $state->nodes;

        [$err, $srcpath, $origchildspec] = self::injectorArgs(
            [self::T_string, self::T_any],
            self::_argList(self::_getprop($state->parent, $state->key))
        );
        if (self::undef() !== $err) {
            $state->errs[] = '$PACK: ' . $err;
            return self::undef();
        }
        $origchildspec = self::clone($origchildspec);

        // Find key and target node.
        $tkey = self::getelem($path, -2);
        $pathsize = self::size($path);
        $target = self::getelem($nodes, $pathsize - 2) ?? self::getelem($nodes, $pathsize - 1);

        // Source data
        $srcstore = self::_getprop($store, $state->base, $store);
        $src = self::getpath($srcstore, $srcpath, $state);

        // Prepare source as a list.
        if (!self::islist($src)) {
            if (self::ismap($src)) {
                $newSrc = [];
                foreach (self::items($src) as $item) {
                    self::setprop($item[1], self::S_BANNO, (object) [self::S_KEY => $item[0]]);
                    $newSrc[] = $item[1];
                }
                $src = $newSrc;
            } else {
                return self::undef();
            }
        }

        if (null == $src) {
            return self::undef();
        }

        // Get keypath.
        $keypath = self::_getprop($origchildspec, self::S_BKEY);
        $childspec = self::delprop($origchildspec, self::S_BKEY);

        // Canonical: `const child = getprop(childspec, S_BVAL, childspec)`
        // (StructUtility.ts, transform_PACK). A child spec may name its value
        // under `$VAL`; without this lookup the literal key survived into the
        // output and the value was never transformed.
        $child = self::_getprop($childspec, self::S_BVAL, $childspec);

        // Build parallel target object.
        $tval = new \stdClass();

        foreach (self::items($src) as $item) {
            $srckey = $item[0];
            $srcnode = $item[1];

            $nkey = $srckey;
            if (self::undef() !== $keypath) {
                if (is_string($keypath) && str_starts_with($keypath, '`')) {
                    $nkey = self::inject($keypath, self::merge([new \stdClass(), $store, (object) ['$TOP' => $srcnode]], 1));
                } else {
                    $nkey = self::getpath($srcnode, $keypath, $state);
                }
            }

            $tchild = self::clone($child);
            self::setprop($tval, $nkey, $tchild);

            $anno = self::_getprop($srcnode, self::S_BANNO);
            if (self::undef() === $anno) {
                self::delprop($tchild, self::S_BANNO);
            } else {
                self::setprop($tchild, self::S_BANNO, $anno);
            }
        }

        $rval = new \stdClass();

        if (!self::isempty($tval)) {
            // Build parallel source object.
            $tsrc = new \stdClass();
            foreach ($src as $i => $n) {
                $kn = null;
                if (self::undef() === $keypath) {
                    $kn = $i;
                } elseif (is_string($keypath) && str_starts_with($keypath, '`')) {
                    $kn = self::inject($keypath, self::merge([new \stdClass(), $store, (object) ['$TOP' => $n]], 1));
                } else {
                    $kn = self::getpath($n, $keypath, $state);
                }
                self::setprop($tsrc, $kn, $n);
            }

            $tpath = self::slice($state->path, -1);

            $ckey = self::getelem($state->path, -2);
            $dpath = self::flatten([self::S_DTOP, explode(self::S_DT, $srcpath), '$:' . $ckey]);

            $tcur = (object) [$ckey => $tsrc];

            if (1 < self::size($tpath)) {
                $pkey = self::getelem($state->path, -3, self::S_DTOP);
                $tcur = (object) [$pkey => $tcur];
                $dpath[] = '$:' . $pkey;
            }

            $tinj = $state->child(0, [$ckey]);
            $tinj->path = $tpath;
            $tinj->nodes = self::slice($state->nodes, -1);

            $tinj->parent = self::getelem($tinj->nodes, -1);
            $tinj->val = $tval;

            $tinj->dpath = $dpath;
            $tinj->dparent = $tcur;

            self::inject($tval, $store, $tinj);
            $rval = $tinj->val;
        }

        // Update ancestors.
        self::setprop($target, $tkey, $rval);

        // Drop transform key.
        return self::undef();
    }


    /** @internal */
    public static function transform_REF(object $state, mixed $_val, string $_ref, mixed $store): mixed
    {
        if (self::M_VAL !== $state->mode) {
            return self::undef();
        }

        // ['`$REF`', 'ref-path']: a relative path starts where this slot is, so .x is a sibling.
        $refpath = self::_getprop($state->parent, 1);
        $state->keyI = self::size($state->keys);

        // Spec reference.
        $specFn = self::_getprop($store, '$SPEC');
        $spec = is_callable($specFn) ? $specFn() : self::undef();

        $dpath = self::slice($state->path, 1, -2);
        $refinj = (object) [
            'dpath' => $dpath,
            'dparent' => self::getpath($spec, $dpath),
        ];
        $ref = self::getpath($spec, $refpath, $refinj);

        // A chain of references that comes back to a path it has named names nothing.
        $seen = [$refpath];
        for ($next = $ref; self::islist($next) && '`$REF`' === self::_getprop($next, 0);) {
            $nextpath = self::_getprop($next, 1);
            if (in_array($nextpath, $seen, true)) {
                $ref = self::undef();
                break;
            }
            $seen[] = $nextpath;
            $next = self::getpath($spec, $nextpath, $refinj);
        }

        $hasSubRef = false;
        if (self::isnode($ref)) {
            self::walk($ref, function ($_k, $v) use (&$hasSubRef) {
                if ($v === '`$REF`') {
                    $hasSubRef = true;
                }
                return $v;
            });
        }

        // A recursive reference stops where the data does.
        $tval = self::getpath($store, self::slice($state->path, -1));
        $rval = !$hasSubRef || self::undef() !== $tval ? self::cloneWrap($ref) : self::undef();

        // The enclosing loop injects the referenced spec in this list's place, so
        // neither this pass nor this element leaves a value for modify to check.
        $grandparent = $state->setval($rval, 2);

        $prior = $state->prior;
        if ($prior) {
            // PHP: arrays in nodes are copies, so ancestor setval on arrays doesn't propagate.
            if (is_array($prior->parent)) {
                $akey = self::getelem($state->path, -2);
                if (self::undef() === $rval) {
                    $prior->parent = self::delprop($prior->parent, $akey);
                } else {
                    self::setprop($prior->parent, $akey, $rval);
                }
            }

            $prior->modify = null;
            if (self::islist($grandparent) || self::undef() !== $rval) {
                $prior->keyI--;
            }
        }

        return self::SKIP;
    }


    private static array $FORMATTER = [];

    /**
     * Coerce a scalar to a string the way canonical does.
     *
     * The formatters are written `('' + v)` in canonical TypeScript, which is
     * JavaScript coercion. PHP's `('' . $v)` agrees for strings and numbers
     * and disagrees for exactly the values the corpus exercises:
     *
     *              JS         PHP
     *     true     "true"     "1"
     *     false    "false"    ""
     *     null     "null"     ""
     *
     * so `$FORMAT upper` on `true` produced "1" here and "TRUE" everywhere
     * else.
     */
    private static function _jsstr(mixed $val): string
    {
        if (true === $val) {
            return 'true';
        }
        if (false === $val) {
            return 'false';
        }
        if (null === $val) {
            return 'null';
        }
        return '' . $val;
    }

    /**
     * strcmp in the order of UTF-16 code units, as JavaScript compares text: U+E000 to U+FFFF,
     * which 0xEE or 0xEF leads in UTF-8, come after every other character.
     */
    private static function _jscompare(string $a, string $b): int
    {
        return strcmp(strtr($a, "\xEE\xEF", "\xFE\xFF"), strtr($b, "\xEE\xEF", "\xFE\xFF"));
    }

    /**
     * Number() over a scalar: NaN where it holds no number.
     */
    private static function _jsnumber(mixed $val): int|float
    {
        if (is_int($val) || is_float($val)) {
            return $val;
        }
        if (is_bool($val)) {
            return $val ? 1 : 0;
        }
        if (!is_string($val)) {
            return NAN;
        }

        $text = trim($val, " \t\n\r\v\f");
        if (is_numeric($text)) {
            return $text + 0;
        }
        if (preg_match(self::R_RADIX, $text)) {
            $digits = substr($text, 2);
            return match (strtolower($text[1])) {
                'x' => hexdec($digits),
                'o' => octdec($digits),
                default => bindec($digits),
            };
        }
        return match ($text) {
            '' => 0,
            'Infinity', '+Infinity' => INF,
            '-Infinity' => -INF,
            default => NAN,
        };
    }

    private static function _getFormatters(): array
    {
        if (empty(self::$FORMATTER)) {
            self::$FORMATTER = [
                'identity' => fn($_k, $v) => $v,
                'upper' => fn($_k, $v) => self::isnode($v) ? $v : strtoupper(self::_jsstr($v)),
                'lower' => fn($_k, $v) => self::isnode($v) ? $v : strtolower(self::_jsstr($v)),
                'string' => fn($_k, $v) => self::isnode($v) ? $v : self::_jsstr($v),
                'number' => function ($_k, $v) {
                    if (self::isnode($v)) {
                        return $v;
                    }
                    $n = self::_jsnumber($v);
                    return is_nan($n) ? 0 : $n;
                },
                'integer' => function ($_k, $v) {
                    if (self::isnode($v)) {
                        return $v;
                    }
                    $n = self::_jsnumber($v);
                    return is_finite($n) ? (int)$n : 0;
                },
                'concat' => function ($k, $v) {
                    if (null === $k && self::islist($v)) {
                        $parts = self::items($v, fn($n) => self::isnode($n[1]) ? '' : self::_jsstr($n[1]));
                        return self::join($parts, '');
                    }
                    return $v;
                },
            ];
        }
        return self::$FORMATTER;
    }


    /** @internal */
    public static function transform_FORMAT(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        // Remove remaining keys to avoid spurious processing.
        self::slice($inj->keys, 0, 1, true);

        if (self::M_VAL !== $inj->mode) {
            return self::undef();
        }

        // Get arguments: ['`$FORMAT`', 'name', child].
        $name = self::_getprop($inj->parent, 1);
        $child = self::_getprop($inj->parent, 2);

        // Source data.
        $tkey = self::getelem($inj->path, -2);
        $target = self::getelem($inj->nodes, -2, fn() => self::getelem($inj->nodes, -1));

        $cinj = self::injectChild($child, $store, $inj);
        $resolved = $cinj->val;

        $formatters = self::_getFormatters();
        if (0 < (self::T_function & self::typify($name))) {
            $formatter = $name;
        } else {
            $formatter = is_string($name) ? ($formatters[$name] ?? self::undef()) : self::undef();
        }

        if (self::undef() === $formatter) {
            $inj->errs[] = '$FORMAT: unknown format: ' . self::stringify($name) . '.';
            return self::undef();
        }

        $out = self::walk($resolved, $formatter);

        self::setprop($target, $tkey, $out);

        return $out;
    }


    /** @internal */
    public static function transform_APPLY(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        $ijname = 'APPLY';

        if (!self::checkPlacement(self::M_VAL, $ijname, self::T_list, $inj)) {
            return self::undef();
        }

        [$err, $apply, $child] =
            self::injectorArgs([self::T_function, self::T_any], self::_argList(self::slice($inj->parent, 1)));
        if (self::undef() !== $err) {
            $inj->errs[] = '$' . $ijname . ': ' . $err;
            return self::undef();
        }

        $tkey = self::getelem($inj->path, -2);
        $target = self::getelem($inj->nodes, -2, fn() => self::getelem($inj->nodes, -1));

        $cinj = self::injectChild($child, $store, $inj);
        $resolved = $cinj->val;

        $out = call_user_func($apply, $resolved, $store, $cinj);

        self::setprop($target, $tkey, $out);

        return $out;
    }


    /**
     * Transform data using a spec.
     *
     * @param mixed $data   Source data (not mutated)
     * @param mixed $spec   Transform spec (JSON-like)
     * @param mixed $injdef Either an injdef object ({ extra, modify, errs, meta, handler })
     *                      or, for backward compatibility, extra transforms/data directly.
     */
    public static function transform(
        mixed $data,
        mixed $spec,
        mixed $injdef = null
    ): mixed {
        $injdef = self::_injdef($injdef);

        // Support injdef object pattern or backward compat (extra data passed directly)
        $extra = null;
        $modify = null;
        $errs = null;
        if (
            is_object($injdef) && (
            property_exists($injdef, 'extra') ||
            property_exists($injdef, 'modify') ||
            property_exists($injdef, 'errs') ||
            property_exists($injdef, 'meta') ||
            property_exists($injdef, 'handler')
            )
        ) {
            // New injdef pattern: { extra, modify, errs, meta, handler }
            $extra = property_exists($injdef, 'extra') ? $injdef->extra : null;
            $modify = property_exists($injdef, 'modify') ? $injdef->modify : null;
            $errs = property_exists($injdef, 'errs') ? $injdef->errs : null;
        } else {
            // Backward compat: treat 3rd arg as extra data/store directly
            $extra = $injdef;
        }

        // A caller that supplied `errs` is collecting; anyone else expects the
        // errors to be raised. Either way they have to be COLLECTED first, and
        // by reference - a plain PHP array on the store would be copied before
        // the injectors deep inside ever reached it.
        $collect = null !== $errs;
        if (is_array($errs) || null === $errs) {
            $errs = new \ArrayObject(null === $errs ? [] : $errs);
        }
        if ($collect && is_object($injdef)) {
            $injdef->errs = $errs;
        }

        // 1) clone spec, wrapping arrays in ListRef for reference stability (Go pattern)
        $specClone = self::cloneWrap($spec);

        // 2) split extra into data vs transforms
        $extraTransforms = [];
        $extraData = [];

        foreach ((array) ($extra ?? []) as $k => $v) {
            if (str_starts_with((string) $k, self::S_DS)) {
                $extraTransforms[$k] = $v;
            } else {
                $extraData[$k] = $v;
            }
        }

        // 3) build the combined store; without extra data the clone is
        //    already a private copy, so no merge.
        $dataClone = empty($extraData)
            ? self::cloneWrap($data)
            : self::merge([
                self::cloneWrap($extraData),
                self::cloneWrap($data),
            ]);

        $store = (object) array_merge(
            [
                self::S_DTOP => $dataClone,
                '$BT' => fn() => self::S_BT,
                '$DS' => fn() => self::S_DS,
                '$WHEN' => fn() => (new \DateTime())->format(\DateTime::ATOM),
                '$DELETE' => [self::class, 'transform_DELETE'],
                '$COPY' => [self::class, 'transform_COPY'],
                '$KEY' => [self::class, 'transform_KEY'],
                '$META' => [self::class, 'transform_META'],
                '$ANNO' => [self::class, 'transform_ANNO'],
                '$MERGE' => [self::class, 'transform_MERGE'],
                '$EACH' => [self::class, 'transform_EACH'],
                '$PACK' => [self::class, 'transform_PACK'],
                '$SPEC' => fn() => $spec,
                '$REF' => [self::class, 'transform_REF'],
                '$FORMAT' => [self::class, 'transform_FORMAT'],
                '$APPLY' => [self::class, 'transform_APPLY'],
            ],
            $extraTransforms,
            // Last, so an `extra` carrying its own `$ERRS` cannot displace it -
            // the same ordering `validate` relies on.
            [self::S_DERRS => $errs]
        );

        // 4) run inject to do the transform
        $injectOpts = new \stdClass();
        if ($modify !== null) {
            $injectOpts->modify = $modify;
        }
        if (is_object($injdef) && property_exists($injdef, 'handler') && $injdef->handler !== null) {
            $injectOpts->handler = $injdef->handler;
        }
        if (is_object($injdef) && property_exists($injdef, 'meta') && $injdef->meta !== null) {
            $injectOpts->meta = $injdef->meta;
        }
        if (is_object($injdef) && property_exists($injdef, 'errs') && $injdef->errs !== null) {
            $injectOpts->errs = $injdef->errs;
        }
        $result = self::inject($specClone, $store, $injectOpts);

        // Canonical: `const generr = 0 < size(errs) && !collect` - a transform
        // that collected errors and was given no collector RAISES them
        // (StructUtility.ts:2048). Without this the errors were recorded and
        // then dropped: an unknown `$APPLY` argument produced no value and no
        // error at all.
        if (!$collect && 0 < count($errs)) {
            throw new \Exception(implode(' | ', (array) $errs));
        }

        // When a child transform (e.g. $REF) deletes the key, inject returns SKIP; return mutated spec
        if ($result === self::SKIP) {
            return self::_stdClassToArray(self::cloneUnwrap($specClone));
        }

        // Return maps as PHP associative arrays (the native map type) so callers
        // can use is_array()/array access directly. Internal processing may use
        // stdClass; the conversion here happens only at the public boundary.
        return self::_stdClassToArray(self::cloneUnwrap($result));
    }


    // Deeply convert stdClass map nodes to associative arrays, leaving lists
    // (sequential arrays) and scalar values untouched. Used at the transform()
    // public boundary so consumers receive PHP-idiomatic arrays.
    private static function _stdClassToArray(mixed $val, int $depth = 0): mixed
    {
        if ($depth > 64) {
            return $val;
        }
        // The no-value sentinel is itself an empty stdClass, so it would
        // otherwise flatten to `[]` - turning `transform`'s and `validate`'s
        // "no result" into an empty map at the public boundary. Canonical
        // returns undefined there.
        if (self::undef() === $val) {
            return $val;
        }
        if ($val instanceof \stdClass) {
            $out = [];
            foreach (get_object_vars($val) as $k => $v) {
                $out[$k] = self::_stdClassToArray($v, $depth + 1);
            }
            return $out;
        }
        if (is_array($val)) {
            $out = [];
            foreach ($val as $k => $v) {
                $out[$k] = self::_stdClassToArray($v, $depth + 1);
            }
            return $out;
        }
        return $val;
    }

    /** @internal */
    private static function _invalidTypeMsg(array $path, string $needtype, int $vt, mixed $v): string
    {
        $missing = ($v === null || $v === self::undef());
        $vs = $missing ? 'no value' : self::stringify($v);
        return 'Expected ' .
            (1 < self::size($path) ? ('field ' . self::pathify($path, 1) . ' to be ') : '') .
            $needtype . ', but found ' .
            ($missing ? '' : self::typename($vt) . ': ') . $vs . '.';
    }

    /**
     * Report each checker the spec names that validate lacks, and each misplaced
     * $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
     */
    private static function _checknames(
        mixed $spec,
        mixed $store,
        array $path,
        \ArrayObject $errs,
        bool $last = false
    ): void {
        $name = self::_refname($spec);
        if (null !== $name) {
            if (self::_unknownname($name, $store)) {
                $errs[] = 'Unknown validator ' . $name . ' at field ' . self::pathify($path) . '.';
            } elseif ('$REST' === $name) {
                $errs[] = self::_restmsg($path, ' must be the last element of an array.');
            }
            return;
        }

        $head = self::islist($spec) ? self::_refname(self::_getprop($spec, 0)) : null;
        if ('$EXACT' === $head) {
            return;
        }

        if ('$REST' === $head) {
            if (true !== $last) {
                $errs[] = self::_restmsg($path, ' must be the last element of an array.');
            } elseif (2 !== self::size($spec)) {
                $errs[] = self::_restmsg($path, ' must have exactly one spec.');
            }
            self::_checknames(self::_getprop($spec, 1), $store, [...$path, 1], $errs);
            return;
        }

        $restkey = '`$REST`';
        if (self::ismap($spec) && self::undef() !== self::_getprop($spec, '`$CHILD`')) {
            if (self::undef() !== self::_getprop($spec, $restkey)) {
                $errs[] = self::_restmsg($path, ' cannot be used with $CHILD.');
            }
            if (self::undef() !== self::_getprop($spec, '`$MATCH`')) {
                $errs[] = 'The $MATCH validator at field ' . self::pathify($path) . ' cannot be used with $CHILD.';
            }
        }

        $lastkey = self::islist($spec) ? self::strkey(self::size($spec) - 1) : null;
        foreach (self::keysof($spec) as $key) {
            if (self::ismap($spec) && $restkey !== $key) {
                self::_checknames($key, $store, $path, $errs);
            }
            self::_checknames(self::_getprop($spec, $key), $store, [...$path, $key], $errs, $lastkey === $key);
        }
    }

    /**
     * The name a whole-string reference gives, when it is a checker name in any case.
     */
    private static function _refname(mixed $val): ?string
    {
        $m = is_string($val) ? self::_injectfull($val) : null;
        if (null !== $m && 1 === preg_match(self::R_CHECKER_NAME, strtoupper($m[1]))) {
            return $m[1];
        }
        return null;
    }

    /**
     * R_INJECTION_FULL backtracks quadratically on an unclosed string, so it runs
     * only where it matches: the second backtick is the last character.
     *
     * @return array<int, string>|null
     */
    private static function _injectfull(string $val): ?array
    {
        $n = strlen($val);
        if (
            1 < $n
            && self::S_BT === $val[0]
            && $n - 1 === strpos($val, self::S_BT, 1)
            && 1 === preg_match(self::R_INJECTION_FULL, $val, $m)
        ) {
            return $m;
        }
        return null;
    }

    /**
     * Unknown: undefined and upper case, or a defined name in another case. Null disables a name.
     */
    private static function _unknownname(string $name, mixed $store): bool
    {
        $known = fn(string $n): bool => in_array($n, self::VALIDATE_NAMES, true) || null !== self::getprop($store, $n);
        $upper = strtoupper($name);
        return !$known($name) && ($upper === $name || $known($upper));
    }

    /**
     * The data value at a list directive's slot, read literally so that a
     * stored null is a value.
     */
    private static function _slotval(object $inj): mixed
    {
        $prior = $inj->prior;
        return null === $prior ? $inj->dparent : self::_getprop($prior->dparent, $prior->key);
    }

    /**
     * JSON equality: numbers by value, lists in order, maps by key in any order.
     */
    private static function _deepequal(mixed $a, mixed $b): bool
    {
        if ($a === $b) {
            return true;
        }

        $atype = self::typify($a);
        $btype = self::typify($b);
        if (0 < (self::T_number & $atype) && 0 < (self::T_number & $btype)) {
            return $a == $b;
        }

        if ($atype !== $btype || 0 === ((self::T_list | self::T_map) & $atype)) {
            return false;
        }

        $akeys = self::keysof($a);
        $bkeys = self::keysof($b);
        if (count($akeys) !== count($bkeys)) {
            return false;
        }

        foreach ($akeys as $kI => $k) {
            if ($k !== $bkeys[$kI] || !self::_deepequal(self::_getprop($a, $k), self::_getprop($b, $k))) {
                return false;
            }
        }

        return true;
    }

    /**
     * A class instance: an object that is not a map (stdClass), a list
     * (ListRef) or a function (Closure).
     */
    private static function _isinstance(mixed $val): bool
    {
        return is_object($val) && !($val instanceof \stdClass) && !($val instanceof ListRef)
            && !($val instanceof \Closure);
    }

    /**
     * Every member val has is in out, unchanged. A member only out has is a
     * default the spec supplied, and is ignored. So is the tag of a tagged
     * record, which a closed spec passes over and does not give back.
     */
    private static function _keeps(mixed $val, mixed $out, bool $tagged = false): bool
    {
        if (self::undef() === $val) {
            return true;
        }

        // out comes from validate as plain arrays, where an empty map is [] too.
        $samekind = self::islist($val) === self::islist($out) || [] === $out;

        if (0 === ((self::T_list | self::T_map) & self::typify($val)) || !$samekind || !self::isnode($out)) {
            return self::_deepequal($val, $out);
        }

        foreach (self::keysof($val) as $k) {
            if (!($tagged && self::S_DKEY === $k) && !self::_keeps(self::_getprop($val, $k), self::_getprop($out, $k))) {
                return false;
            }
        }

        return true;
    }

    /** The types each name takes that a trial can check by itself. */
    private const NAMEDTYPES = [
        '`$STRING`' => self::T_string,
        '`$NUMBER`' => self::T_number,
        '`$INTEGER`' => self::T_integer,
        '`$DECIMAL`' => self::T_decimal,
        '`$BOOLEAN`' => self::T_boolean,
        '`$NIL`' => self::T_noval | self::T_null,
        '`$MAP`' => self::T_map,
        '`$LIST`' => self::T_list,
        '`$FUNCTION`' => self::T_function,
        '`$INSTANCE`' => self::T_instance,
    ];
    private const PLAINTYPES = self::T_string | self::T_number | self::T_boolean | self::T_noval | self::T_null;

    /**
     * The types a spec takes when it is one type name, else 0, which is also the
     * answer for a name the caller gave a checker.
     */
    private static function _nametype(mixed $spec, mixed $store): int
    {
        $namet = is_string($spec) ? (self::NAMEDTYPES[$spec] ?? 0) : 0;
        $own = [self::class, '`$STRING`' === $spec ? 'validate_STRING' : 'validate_TYPE'];

        return 0 < $namet && $own === self::_getprop($store, substr($spec, 1, -1)) ? $namet : 0;
    }

    /**
     * A spec admits a value when validating the value against it finds no error
     * and gives back the value as it is.
     */
    private static function _admits(mixed $val, mixed $spec, object $inj, mixed $store, ?object $meta = null): bool
    {
        // A type name needs no validation, but for a node, a function and NaN.
        $namet = self::_nametype($spec, $store);
        if (0 < $namet) {
            $valt = self::typify($val);
            if (0 === ($namet & $valt)) {
                return false;
            }
            if (0 < (self::PLAINTYPES & $valt) && !(is_float($val) && is_nan($val))) {
                return self::S_MT !== $val;
            }
        }

        $vstore = array_merge((array) $store, [self::S_DTOP => $val]);

        $vmeta = $meta ?? $inj->meta;
        $tinj = (object) [
            'extra' => $vstore,
            'errs' => [],
            'meta' => $vmeta,
        ];
        $out = self::validate($val, $spec, $tinj);

        return 0 === count($tinj->errs) && self::_keeps($val, $out, self::_tagged($vmeta, $val));
    }

    /**
     * A condition admits a value as a select query would: its maps are open and
     * its literals are what the value has to equal.
     */
    private static function _admitsquery(mixed $val, mixed $cond, object $inj, mixed $store): bool
    {
        $query = self::_openquery(self::clone($cond));

        $meta = clone $inj->meta;
        $meta->{'`$EXACT`'} = true;

        return self::_admits($val, $query, $inj, $store, $meta);
    }

    /**
     * The keys of a data map that are its own. The $KEY that select tags a
     * record with is not one of the record's, though a query can still name it.
     */
    private static function _ownkeys(object $inj, mixed $val): array
    {
        $keys = self::keysof($val);
        return self::_tagged($inj->meta, $val)
            ? array_values(array_filter($keys, fn($k) => self::S_DKEY !== $k))
            : $keys;
    }

    /**
     * A value is the record select tagged when it equals the one meta holds.
     * No part of a record equals the whole, so a map inside it never is.
     */
    private static function _tagged(mixed $meta, mixed $val): bool
    {
        $record = self::getprop($meta, self::S_BKEY);
        return null !== $record && self::haskey($val, self::S_DKEY) && self::_deepequal($val, $record);
    }

    /**
     * The bounds of a $NOF count, and the words for it, which are absent when
     * the count is invalid. Without a max, the bound is the number of specs.
     */
    private static function _nofcount(mixed $count, int $numtvals): array
    {
        $isnat = fn(mixed $n): bool => 0 < (self::T_integer & self::typify($n)) && 0 <= $n;

        // JavaScript has one number type, so 2.0 counts as 2.
        $asint = fn(mixed $n): mixed => is_float($n) && floor($n) === $n && abs($n) < 9.2e18 ? (int) $n : $n;

        $count = $asint($count);
        if ($isnat($count)) {
            return [$count, $count, 0 === $count ? 'none' : 'exactly ' . $count];
        }

        $min = $asint(self::_getprop($count, 'min'));
        $max = $asint(self::_getprop($count, 'max'));
        $nomin = self::undef() === $min;
        $nomax = self::undef() === $max;

        $valid = self::ismap($count)
            && 0 < self::size($count)
            && self::size($count) === ($nomin ? 0 : 1) + ($nomax ? 0 : 1)
            && ($nomin || $isnat($min))
            && ($nomax || $isnat($max))
            && ($nomin || $nomax || $min <= $max);

        if (!$valid) {
            return [0, 0, self::undef()];
        }

        $lo = $nomin ? 0 : $min;
        $hi = $nomax ? $numtvals : $max;

        $desc = $nomax
            ? 'at least ' . $lo
            : (0 === $hi
                ? 'none'
                : ($nomin
                    ? 'at most ' . $hi
                    : ($lo === $hi ? 'exactly ' . $lo : $lo . ' to ' . $hi)));

        return [$lo, $hi, $desc];
    }

    /* =======================
     * Validation Functions
     * =======================

    /**
     * A required string value.
     */
    public static function validate_STRING(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === (self::T_string & $t)) {
            $msg = self::_invalidTypeMsg($inj->path, self::S_string, $t, $out);
            $inj->errs[] = $msg;
            return $out;
        }

        if (self::S_MT === $out) {
            $msg = 'Empty string at ' . self::pathify($inj->path, 1);
            $inj->errs[] = $msg;
            return $out;
        }

        return $out;
    }

    /**
     * A required number value (int or float).
     */
    public static function validate_NUMBER(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === (self::T_number & $t)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, self::S_number, $t, $out);
            return self::undef();
        }

        return $out;
    }

    /**
     * A required boolean value.
     */
    public static function validate_BOOLEAN(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === (self::T_boolean & $t)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, self::S_boolean, $t, $out);
            return self::undef();
        }

        return $out;
    }

    /**
     * A required object (map) value (contents not validated).
     */
    public static function validate_OBJECT(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === (self::T_map & $t)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, self::S_object, $t, $out);
            return self::undef();
        }

        return $out;
    }

    /**
     * A required array (list) value (contents not validated).
     */
    public static function validate_ARRAY(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === (self::T_list & $t)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, 'list', $t, $out);
            return self::undef();
        }

        return $out;
    }

    /**
     * A required function value.
     */
    public static function validate_FUNCTION(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === (self::T_function & $t)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, self::S_function, $t, $out);
            return self::undef();
        }

        return $out;
    }

    /**
     * Generic type validator. Validates against any type name via TYPENAME lookup.
     */
    public static function validate_TYPE(object $inj, mixed $_val = null, ?string $ref = null): mixed
    {
        $tname = strtolower(substr($ref ?? '', 1));
        $idx = array_search($tname, self::TYPENAME);

        // $NIL is absent or null.
        $typev = (($idx !== false) ? (1 << (31 - $idx)) : 0) | (self::S_nil === $tname ? self::T_null : 0);
        $out = self::_getprop($inj->dparent, $inj->key);

        $t = self::typify($out);
        if (0 === ($t & $typev)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, $tname, $t, $out);
            return $out;
        }

        return $out;
    }

    /**
     * Allow any value.
     */
    public static function validate_ANY(object $inj): mixed
    {
        $out = self::_getprop($inj->dparent, $inj->key);
        return $out;
    }

    /**
     * Specify child values for map or list.
     * Map syntax: {'`$CHILD`': child-template }
     * List syntax: ['`$CHILD`', child-template ]
     */
    public static function validate_CHILD(object $inj): mixed
    {
        $mode = $inj->mode;
        $key = $inj->key;
        $parent = $inj->parent;
        $keys = $inj->keys ?? [];
        $path = $inj->path;

        // Map syntax.
        if (self::M_KEYPRE === $mode) {
            $childtm = self::_getprop($parent, $key);

            // Get corresponding current object.
            $pkey = self::_getprop($path, count($path) - 2);
            $tval = self::getprop($inj->dparent, $pkey);

            if (null === $tval) {
                $tval = new \stdClass();
            } elseif (!self::ismap($tval)) {
                // _validation reports the mismatch, once.
                return self::undef();
            }

            $ckeys = self::_ownkeys($inj, $tval);
            foreach ($ckeys as $ckey) {
                self::setprop($parent, $ckey, self::clone($childtm));
                // NOTE: modifying inj! This extends the child value loop in inject.
                $keys[] = $ckey;
            }
            $inj->keys = $keys;

            // Remove $CHILD to cleanup output.
            $inj->setval(self::undef());
            return self::undef();
        }

        // List syntax.
        if (self::M_VAL === $mode) {
            if (!self::islist($parent)) {
                // $CHILD was not inside a list.
                $inj->errs[] = 'Invalid $CHILD as value';
                return self::undef();
            }

            $childtm = self::_getprop($parent, 1);

            // Group A: a stored null is no data.
            if (self::undef() === $inj->dparent || null === $inj->dparent) {
                // Empty list as default. `$parent` may be a ListRef - see the
                // note on the other array_pop below.
                if ($parent instanceof ListRef) {
                    $parent->list = [];
                } else {
                    while (count($parent) > 0) {
                        array_pop($parent);
                    }
                }
                return self::undef();
            }

            if (!self::islist($inj->dparent)) {
                $inj->keyI = count($parent);
                return $inj->dparent;
            }

            // Clone children and reset inj key index.
            foreach ($inj->dparent as $i => $n) {
                $parent[$i] = self::clone($childtm);
            }
            // Adjust array length. `$parent` may be a ListRef, which is
            // ArrayAccess and Countable but not an array - `array_pop` takes
            // an array by reference, so it has to reach the backing list.
            // (`delprop` already spells its ListRef branch this way.)
            while (count($parent) > count($inj->dparent)) {
                if ($parent instanceof ListRef) {
                    array_pop($parent->list);
                } else {
                    array_pop($parent);
                }
            }
            // NOTE: modifying inj! This extends the child value loop in inject
            // to cover every cloned child.
            for ($ckeyI = count($keys); $ckeyI < count($parent); $ckeyI++) {
                $keys[] = self::strkey($ckeyI);
            }
            $inj->keys = $keys;

            // Restart the child value loop at the first element (the loop
            // increments keyI on resume) so that the first element is also
            // validated against the child template.
            $inj->keyI = -1;

            // SKIP leaves the cloned child template in place at the first
            // element so the resumed loop can validate it.
            return self::SKIP;
        }

        return self::undef();
    }

    /**
     * The members a spec does not name: the map form is a key, the list form a
     * tuple's last item. Each places clones of its spec for the loop to check.
     */
    public static function validate_REST(object $inj): mixed
    {
        $mode = $inj->mode;
        $key = $inj->key;
        $parent = $inj->parent;
        $keys = $inj->keys ?? [];
        $path = $inj->path;

        if (self::M_KEYPRE === $mode) {
            $resttm = self::_getprop($parent, $key);
            $tval = self::getprop($inj->dparent, self::getelem($path, -2));

            if (self::ismap($tval)) {
                foreach (self::_ownkeys($inj, $tval) as $ckey) {
                    if (!in_array($ckey, $keys, true)) {
                        self::setprop($parent, $ckey, self::clone($resttm));
                        $keys[] = $ckey;
                    }
                }
                $inj->keys = $keys;
            }

            $inj->setval(self::undef());
            return self::undef();
        }

        $prior = $inj->prior;
        if (self::M_VAL !== $mode || null === $prior || !self::islist($prior->parent) || 0 !== $inj->keyI) {
            $inj->errs[] = self::_restmsg(self::slice($path, 1), ' must be the last element of an array.');
            return self::undef();
        }

        $inj->keyI = self::size($keys);
        $prior->modify = null;

        $tuple = $prior->parent;
        $slot = self::_listkey($prior->key);
        $dlist = $prior->dparent;
        $numitems = self::islist($dlist) ? self::size($dlist) : 0;

        if ($numitems <= $slot) {
            $inj->setval(self::undef(), 2);
            return self::SKIP;
        }

        $resttm = self::_getprop($parent, 1);
        for ($i = $slot; $i < $numitems; $i++) {
            self::setprop($tuple, $i, self::clone($resttm));
        }
        for ($i = self::size($prior->keys); $i < $numitems; $i++) {
            $prior->keys[] = self::strkey($i);
        }

        $prior->keyI--;
        return self::SKIP;
    }

    private static function _restmsg(mixed $path, string $problem): string
    {
        return 'The $REST validator at field ' . self::pathify($path) . $problem;
    }

    /**
     * Match exactly one of the specified values.
     */
    public static function validate_EXACT(object $inj): mixed
    {
        $mode = $inj->mode;
        $parent = $inj->parent;
        $key = $inj->key;
        $keyI = $inj->keyI;

        // Only operate in val mode, since parent is a list.
        if (self::M_VAL === $mode) {
            if (!self::islist($parent) || 0 !== $keyI) {
                $inj->errs[] = 'The $EXACT validator at field ' .
                    self::pathify($inj->path, 1, 1) .
                    ' must be the first element of an array.';
                return self::undef();
            }

            $cval = self::_slotval($inj);

            $inj->keyI = count($inj->keys ?? []);

            // Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
            $inj->setval($cval, 2);

            $inj->path = self::slice($inj->path, 0, count($inj->path) - 1);

            $tvals = self::slice($parent, 1);
            if (0 === count($tvals)) {
                $inj->errs[] = 'The $EXACT validator at field ' .
                    self::pathify($inj->path, 1, 1) .
                    ' must have at least one argument.';
                return self::SKIP;
            }

            foreach ($tvals as $tval) {
                if (self::_deepequal($tval, $cval)) {
                    return self::SKIP;
                }
            }

            $tvArr = ($tvals instanceof ListRef) ? $tvals->list : (is_array($tvals) ? $tvals : []);
            $valdesc = implode(', ', array_map(fn($v) => self::stringify($v), $tvArr));
            // Lowercase the NAME, not the whole string. R_TRANSFORM_NAME matches
            // `$([A-Z]+)`, so lowercasing first made it stop matching and left
            // the raw `$string` spelling in the message.
            $valdesc = preg_replace_callback(
                self::R_TRANSFORM_NAME,
                fn(array $m): string => strtolower($m[1]),
                $valdesc
            );

            $inj->errs[] = self::_invalidTypeMsg(
                $inj->path,
                (1 < count($inj->path) ? '' : 'value ') .
                'exactly equal to ' . (1 === count($tvals) ? '' : 'one of ') . $valdesc,
                self::typify($cval),
                $cval
            );

            return self::SKIP;
        } else {
            self::delprop($parent, $key);
        }

        return self::undef();
    }

    /**
     * Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
     * count is an integer, or a map holding min, max or both.
     */
    public static function validate_NOF(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validatecount($inj, $store, '$NOF', true);
    }

    /**
     * Every spec admits the value: ['`$ALL`', spec, ...].
     */
    public static function validate_ALL(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validatecount($inj, $store, '$ALL', false);
    }

    /**
     * The counting list directives. Without a count, every spec has to admit.
     */
    private static function _validatecount(object $inj, mixed $store, string $name, bool $counted): mixed
    {
        $mode = $inj->mode;
        $parent = $inj->parent;
        $keyI = $inj->keyI;

        if (self::M_VAL !== $mode) {
            return self::undef();
        }

        if (!self::islist($parent) || 0 !== $keyI) {
            $inj->errs[] = 'The ' . $name . ' validator at field ' .
                self::pathify($inj->path, 1, 1) .
                ' must be the first element of an array.';
            return self::undef();
        }

        $cval = self::_slotval($inj);

        $inj->keyI = count($inj->keys ?? []);

        // Replace the directive's list with the data value. Each return is SKIP, so
        // that inject leaves the detached list alone and validates nothing in it.
        $inj->setval($cval, 2);

        $inj->path = self::slice($inj->path, -1);

        $count = $counted ? self::_getprop($parent, 1) : self::undef();
        $tvals = self::slice($parent, $counted ? 2 : 1);
        $tvArr = ($tvals instanceof ListRef) ? $tvals->list : (is_array($tvals) ? $tvals : []);
        $numtvals = count($tvArr);
        $field = 'The ' . $name . ' validator at field ' . self::pathify($inj->path, 1);

        if (0 === $numtvals) {
            $inj->errs[] = $field . ($counted ? ' must have a count and' : ' must have') . ' at least one argument.';
            return self::SKIP;
        }

        [$lo, $hi, $countdesc] = $counted ? self::_nofcount($count, $numtvals) : [$numtvals, $numtvals, 'all'];

        if (self::undef() === $countdesc) {
            $inj->errs[] = $field . ' has an invalid count: ' . self::stringify($count) . '.';
            return self::SKIP;
        }

        $admitted = 0;
        for ($tI = 0; $tI < $numtvals; $tI++) {
            $left = $numtvals - $tI;

            // Stop once the specs left cannot change the verdict.
            if ($hi < $admitted || $admitted + $left < $lo || ($lo <= $admitted && $admitted + $left <= $hi)) {
                break;
            }

            if (self::_admits($cval, $tvArr[$tI], $inj, $store)) {
                $admitted++;
            }
        }

        if ($admitted < $lo || $hi < $admitted) {
            $valdesc = implode(', ', array_map(fn($v) => self::stringify($v), $tvArr));
            $valdesc = preg_replace_callback(
                self::R_TRANSFORM_NAME,
                fn(array $m): string => strtolower($m[1]),
                $valdesc
            );

            $inj->errs[] = self::_invalidTypeMsg(
                $inj->path,
                $countdesc . ' of ' . $valdesc,
                self::typify($cval),
                $cval
            );
        }

        return self::SKIP;
    }

    /**
     * The value's length is within a bound: ['`$LEN`', bound, spec?], where the
     * bound is as for a $NOF count. A string's length is in code points.
     */
    public static function validate_LEN(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validatebound($inj, $store, '$LEN');
    }

    /**
     * The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
     * bound holds min or gt, max or lt, or one of each.
     */
    public static function validate_RANGE(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validatebound($inj, $store, '$RANGE');
    }

    public static function validate_LIKE(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validatebound($inj, $store, '$LIKE');
    }

    /**
     * The bounding list directives: a bound or pattern, then at most one spec that also admits.
     */
    private static function _validatebound(object $inj, mixed $store, string $name): mixed
    {
        $mode = $inj->mode;
        $parent = $inj->parent;
        $keyI = $inj->keyI;

        if (self::M_VAL !== $mode) {
            return self::undef();
        }

        if (!self::islist($parent) || 0 !== $keyI) {
            $inj->errs[] = 'The ' . $name . ' validator at field ' .
                self::pathify($inj->path, 1, 1) .
                ' must be the first element of an array.';
            return self::undef();
        }

        $cval = self::_slotval($inj);

        $inj->keyI = count($inj->keys ?? []);

        // As for the counting directives: SKIP keeps inject off the detached list.
        $inj->setval($cval, 2);

        $inj->path = self::slice($inj->path, -1);

        $field = 'The ' . $name . ' validator at field ' . self::pathify($inj->path, 1);
        $nargs = self::size($parent) - 1;
        $islen = '$LEN' === $name;
        $islike = '$LIKE' === $name;
        $argname = $islike ? 'pattern' : 'bound';

        if ($nargs < 1 || 2 < $nargs) {
            $inj->errs[] = $field . ' must have a ' . $argname . ' and at most one spec.';
            return self::SKIP;
        }

        $bound = self::_getprop($parent, 1);
        $like = $islike ? self::_likere($bound) : self::undef();
        [$lo, $hi, $desc] = $islen
            ? self::_lenbound($bound)
            : [0, 0, $islike ? (self::undef() === $like ? self::undef() : 'like /' . $bound . '/') : self::_rangedesc($bound)];

        if (self::undef() === $desc) {
            $inj->errs[] = $field . ' has an invalid ' . $argname . ': ' . self::stringify($bound) . '.';
            return self::SKIP;
        }

        $ctype = self::typify($cval);

        if (2 === $nargs && !self::_admits($cval, self::_getprop($parent, 2), $inj, $store)) {
            $specdesc = preg_replace_callback(
                self::R_TRANSFORM_NAME,
                fn(array $m): string => strtolower($m[1]),
                self::stringify(self::_getprop($parent, 2))
            );
            $inj->errs[] = self::_invalidTypeMsg($inj->path, $specdesc, $ctype, $cval);
            return self::SKIP;
        }

        if (0 === (($islen ? self::T_string | self::T_list | self::T_map : ($islike ? self::T_string : self::T_number)) & $ctype)) {
            $needtype = $islen ? 'string, list or map' : ($islike ? self::S_string : self::S_number);
            $inj->errs[] = self::_invalidTypeMsg($inj->path, $needtype, $ctype, $cval);
            return self::SKIP;
        }

        $len = $islen
            ? (is_string($cval)
                ? self::_codepoints($cval)
                : (self::ismap($cval) ? count(self::_ownkeys($inj, $cval)) : self::size($cval)))
            : 0;
        $inbound = $islen
            ? $lo <= $len && (-1 === $hi || $len <= $hi)
            : ($islike ? self::re_test($like, $cval) : self::_inrange($bound, $cval));

        if (!$inbound) {
            $needtype = (1 < count($inj->path) ? '' : 'value ') . $desc;
            $inj->errs[] = self::_invalidTypeMsg($inj->path, $needtype, $ctype, $cval);
        }

        return self::SKIP;
    }

    /**
     * The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
     * which are absent when the bound is invalid.
     */
    private static function _lenbound(mixed $bound): array
    {
        [$lo, $hi, $countdesc] = self::_nofcount($bound, -1);

        if (self::undef() === $countdesc) {
            return [0, 0, self::undef()];
        }

        $desc = 'of length ' .
            ($lo === $hi
                ? $lo
                : (-1 === $hi
                    ? 'at least ' . $lo
                    : (0 === $lo ? 'at most ' . $hi : $lo . ' to ' . $hi)));

        return [$lo, $hi, $desc];
    }

    /**
     * A $LIKE pattern compiled by re_compile, which is PCRE here; absent unless it compiles.
     */
    private static function _likere(mixed $pattern): mixed
    {
        if (!is_string($pattern)) {
            return self::undef();
        }
        try {
            return self::re_compile($pattern);
        } catch (\InvalidArgumentException) {
            return self::undef();
        }
    }

    /**
     * The words for a $RANGE bound, which are absent when the bound is invalid.
     */
    private static function _rangedesc(mixed $bound): mixed
    {
        $none = self::undef();

        if (!self::ismap($bound)) {
            return $none;
        }

        $min = self::_getprop($bound, 'min');
        $max = self::_getprop($bound, 'max');
        $gt = self::_getprop($bound, 'gt');
        $lt = self::_getprop($bound, 'lt');
        $lower = $none === $min ? $gt : $min;
        $upper = $none === $max ? $lt : $max;
        $isnum = fn(mixed $n): bool => $none === $n || 0 < (self::T_number & self::typify($n));

        $valid = 0 < self::size($bound)
            && self::size($bound) === count(array_filter([$min, $max, $gt, $lt], fn($n) => $none !== $n))
            && ($none === $min || $none === $gt)
            && ($none === $max || $none === $lt)
            && $isnum($min)
            && $isnum($max)
            && $isnum($gt)
            && $isnum($lt)
            && ($none === $lower || $none === $upper || $lower <= $upper);

        if (!$valid) {
            return $none;
        }

        $parts = [];
        if ($none !== $min) {
            $parts[] = 'at least ' . self::stringify($min);
        } elseif ($none !== $gt) {
            $parts[] = 'greater than ' . self::stringify($gt);
        }
        if ($none !== $max) {
            $parts[] = 'at most ' . self::stringify($max);
        } elseif ($none !== $lt) {
            $parts[] = 'less than ' . self::stringify($lt);
        }

        return implode(' and ', $parts);
    }

    /**
     * A number within a valid $RANGE bound.
     */
    private static function _inrange(mixed $bound, mixed $val): bool
    {
        $none = self::undef();
        $min = self::_getprop($bound, 'min');
        $max = self::_getprop($bound, 'max');
        $gt = self::_getprop($bound, 'gt');
        $lt = self::_getprop($bound, 'lt');

        return ($none === $min || $min <= $val)
            && ($none === $max || $val <= $max)
            && ($none === $gt || $gt < $val)
            && ($none === $lt || $val < $lt);
    }

    /**
     * A string's length in code points, without mbstring. A string that is not
     * UTF-8 counts its bytes.
     */
    private static function _codepoints(string $s): int
    {
        $n = preg_match_all('/./su', $s);
        return false === $n ? strlen($s) : $n;
    }

    /**
     * Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
     */
    public static function validate_KEYS(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        $path = $inj->path;

        if (self::M_KEYPRE !== $inj->mode) {
            $inj->errs[] = self::_keyonlymsg('$KEYS', $path);
            return self::undef();
        }

        $keyspec = self::_getprop($inj->parent, $inj->key);
        $tval = self::getprop($inj->dparent, self::getelem($path, -2));

        if (self::ismap($tval)) {
            foreach (self::_ownkeys($inj, $tval) as $ckey) {
                // PHP stores a numeric string key as an integer.
                if (!self::_admits((string) $ckey, $keyspec, $inj, $store)) {
                    $inj->errs[] = 'Expected key ' . $ckey .
                        ' at field ' . self::pathify($path, 1, 1) .
                        ' to match ' . self::_specdesc($keyspec) . '.';
                }
            }
        }

        $inj->setval(self::undef());
        return self::undef();
    }

    /**
     * The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
     * Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
     */
    public static function validate_MATCH(object $inj): mixed
    {
        $key = $inj->key;
        $parent = $inj->parent;
        $keys = $inj->keys ?? [];
        $path = $inj->path;

        if (self::M_KEYPRE !== $inj->mode) {
            $inj->errs[] = self::_keyonlymsg('$MATCH', $path);
            return self::undef();
        }

        $matchtm = self::_getprop($parent, $key);
        $tval = self::getprop($inj->dparent, self::getelem($path, -2));
        $field = 'The $MATCH validator at field ' . self::pathify($path, 1, 1);

        $inj->setval(self::undef());

        // Patterns name keys, so the map is closed even when they find none.
        $inj->prior->named = true;

        if (!self::ismap($matchtm)) {
            $inj->errs[] = $field . ' must be a map of patterns.';
            return self::undef();
        }

        $pats = self::keysof($matchtm);
        $likes = [];
        foreach ($pats as $pat) {
            // PHP stores a numeric string key as an integer.
            $like = self::_likere((string) $pat);
            if (self::undef() === $like) {
                $inj->errs[] = $field . ' has an invalid pattern: ' . $pat . '.';
                return self::undef();
            }
            $likes[] = $like;
        }

        if (self::ismap($tval)) {
            foreach (self::_ownkeys($inj, $tval) as $ckey) {
                if (in_array($ckey, $keys, true)) {
                    continue;
                }

                $found = [];
                foreach ($pats as $pI => $pat) {
                    if (self::re_test($likes[$pI], (string) $ckey)) {
                        $found[] = self::clone(self::_getprop($matchtm, $pat));
                    }
                }

                if (0 < count($found)) {
                    self::setprop($parent, $ckey, 1 === count($found) ? $found[0] : self::flatten([['`$ALL`'], $found]));
                    $keys[] = $ckey;
                }
            }
            $inj->keys = $keys;
        }

        return self::undef();
    }

    /**
     * Definitions a $REF can name, which the data is never matched against:
     * { '`$DEFS`': { name: spec, ... } }.
     */
    public static function validate_DEFS(object $inj): mixed
    {
        if (self::M_KEYPRE !== $inj->mode) {
            $inj->errs[] = self::_keyonlymsg('$DEFS', $inj->path);
            return self::undef();
        }

        $inj->setval(self::undef());
        return self::undef();
    }

    private static function _keyonlymsg(string $name, mixed $path): string
    {
        return 'The ' . $name . ' validator at field ' . self::pathify($path, 1) . ' must be a key of a map.';
    }

    /**
     * A spec as an error message shows it.
     */
    private static function _specdesc(mixed $spec): string
    {
        return preg_replace_callback(
            self::R_TRANSFORM_NAME,
            fn(array $m): string => strtolower($m[1]),
            self::stringify($spec)
        );
    }

    /**
     * The number of a list's items that a spec admits is within a count:
     * ['`$CONTAINS`', count, spec], where the count is as for $NOF.
     */
    public static function validate_CONTAINS(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validateitems($inj, $store, '$CONTAINS');
    }

    /**
     * No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
     * its map items hold equal values there: ['`$UNIQUE`', key].
     */
    public static function validate_UNIQUE(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        return self::_validateitems($inj, $store, '$UNIQUE');
    }

    /**
     * The list directives that read a list's items.
     */
    private static function _validateitems(object $inj, mixed $store, string $name): mixed
    {
        $parent = $inj->parent;

        if (self::M_VAL !== $inj->mode) {
            return self::undef();
        }

        if (!self::islist($parent) || 0 !== $inj->keyI) {
            $inj->errs[] = 'The ' . $name . ' validator at field ' .
                self::pathify($inj->path, 1, 1) .
                ' must be the first element of an array.';
            return self::undef();
        }

        $cval = self::_slotval($inj);

        $inj->keyI = count($inj->keys ?? []);

        // As for the counting directives: SKIP keeps inject off the detached list.
        $inj->setval($cval, 2);

        $inj->path = self::slice($inj->path, -1);

        $field = 'The ' . $name . ' validator at field ' . self::pathify($inj->path, 1);
        $nargs = self::size($parent) - 1;
        $contains = '$CONTAINS' === $name;

        if ($contains ? 2 !== $nargs : 1 < $nargs) {
            $inj->errs[] = $field . ($contains ? ' must have a count and one spec.' : ' must have at most one key.');
            return self::SKIP;
        }

        $arg = self::_getprop($parent, 1);
        $numitems = self::islist($cval) ? self::size($cval) : 0;
        [$lo, $hi, $countdesc] = $contains ? self::_nofcount($arg, $numitems) : [0, 0, self::S_MT];
        $validarg = $contains
            ? self::undef() !== $countdesc
            : 0 === $nargs || (is_string($arg) && self::S_MT !== $arg);

        if (!$validarg) {
            $inj->errs[] = $field . ' has an invalid ' . ($contains ? 'count' : 'key') . ': ' .
                self::stringify($arg) . '.';
            return self::SKIP;
        }

        if (!self::islist($cval)) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, self::S_list, self::typify($cval), $cval);
            return self::SKIP;
        }

        if ($contains) {
            $tval = self::_getprop($parent, 2);

            $admitted = 0;
            for ($iI = 0; $iI < $numitems; $iI++) {
                $left = $numitems - $iI;

                // Stop once the items left cannot change the verdict.
                if ($hi < $admitted || $admitted + $left < $lo || ($lo <= $admitted && $admitted + $left <= $hi)) {
                    break;
                }

                if (self::_admits(self::_getprop($cval, $iI), $tval, $inj, $store)) {
                    $admitted++;
                }
            }

            if ($admitted < $lo || $hi < $admitted) {
                $needtype = 'a list containing ' . $countdesc . ' of ' . self::_specdesc($tval);
                $inj->errs[] = self::_invalidTypeMsg($inj->path, $needtype, self::typify($cval), $cval);
            }

            return self::SKIP;
        }

        // The values to compare, and the item each came from. With a key, an item
        // that lacks it is not compared.
        $ukey = 0 === $nargs ? self::undef() : $arg;
        $uvals = [];
        $uitems = [];
        for ($iI = 0; $iI < $numitems; $iI++) {
            $item = self::_getprop($cval, $iI);
            if (self::undef() === $ukey) {
                $uvals[] = $item;
                $uitems[] = $iI;
            } elseif (!self::ismap($item)) {
                $ipath = [...$inj->path, self::strkey($iI)];
                $inj->errs[] = self::_invalidTypeMsg($ipath, self::S_map, self::typify($item), $item);
            } elseif (self::undef() !== self::_getprop($item, $ukey)) {
                $uvals[] = self::_getprop($item, $ukey);
                $uitems[] = $iI;
            }
        }

        for ($bI = 1; $bI < count($uvals); $bI++) {
            for ($aI = 0; $aI < $bI; $aI++) {
                if (self::_deepequal($uvals[$aI], $uvals[$bI])) {
                    $inj->errs[] = 'Expected unique ' .
                        (self::undef() === $ukey ? 'items' : $ukey) .
                        ' at field ' . self::pathify($inj->path, 1) .
                        ', but ' . $uitems[$aI] . ' and ' . $uitems[$bI] .
                        ' are both: ' . self::stringify($uvals[$bI]) . '.';
                    return self::SKIP;
                }
            }
        }

        return self::SKIP;
    }

    /**
     * The spec a condition picks: ['`$IF`', cond, then, else?], then when the
     * condition admits the value. The condition is read as a select query is.
     */
    public static function validate_IF(object $inj, mixed $_val, string $_ref, mixed $store): mixed
    {
        $parent = $inj->parent;

        if (self::M_VAL !== $inj->mode) {
            return self::undef();
        }

        if (!self::islist($parent) || 0 !== $inj->keyI) {
            $inj->errs[] = 'The $IF validator at field ' .
                self::pathify($inj->path, 1, 1) .
                ' must be the first element of an array.';
            return self::undef();
        }

        $cval = self::_slotval($inj);
        $prior = $inj->prior;
        $nargs = self::size($parent) - 1;

        $inj->keyI = count($inj->keys ?? []);

        if ($nargs < 2 || 3 < $nargs) {
            $inj->setval($cval, 2);
            $inj->errs[] = 'The $IF validator at field ' .
                self::pathify($inj->path, 1, 1) .
                ' must have a condition, a spec, and at most one other spec.';
            return self::SKIP;
        }

        $admitted = self::_admitsquery($cval, self::_getprop($parent, 1), $inj, $store);

        // Without an else, a value the condition refuses stands as it is.
        if (!$admitted && 2 === $nargs) {
            $inj->setval($cval, 2);
            return self::SKIP;
        }

        $branch = self::clone(self::_getprop($parent, $admitted ? 2 : 3));

        // The branch takes this list's place and is validated there. Neither this
        // pass nor this element leaves a value for modify to check.
        $prior->modify = null;

        if (null === $prior->prior) {
            // A root has no enclosing loop to inject the branch, so validate it here.
            $vstore = array_merge((array) $store, [self::S_DTOP => $cval]);
            $out = self::validate($cval, $branch, (object) [
                'extra' => $vstore,
                'errs' => $inj->errs,
                'meta' => $inj->meta,
            ]);
            $inj->setval($out, 2);
        } else {
            $inj->setval($branch, 2);

            // PHP: arrays in nodes are copies, so ancestor setval on arrays doesn't propagate.
            if (is_array($prior->parent)) {
                self::setprop($prior->parent, self::getelem($inj->path, -2), $branch);
            }

            $prior->keyI--;
        }

        return self::SKIP;
    }

    /**
     * This is the "modify" argument to inject. Use this to perform
     * generic validation. Runs *after* any special commands.
     */
    private static function _validation(
        mixed $pval,
        mixed $key = null,
        mixed $parent = null,
        ?object $inj = null,
        mixed $store = null
    ): void {
        if (self::undef() === $inj) {
            return;
        }

        if ($pval === self::SKIP) {
            return;
        }

        // A null on either side reads as no value, as canonical getprop has it.
        if (null === $pval) {
            $pval = self::undef();
        }

        // select needs exact matches
        $exact = self::_getprop($inj->meta, '`$EXACT`', false);

        // Current val to verify.
        $cval = self::getprop($inj->dparent, $key, self::undef());

        if (self::undef() === $inj || (!$exact && self::undef() === $cval)) {
            return;
        }

        $ptype = self::typify($pval);

        // Skip only a whole command: any other text that holds a $ is compared.
        if (0 < (self::T_string & $ptype) && 1 === preg_match(self::R_COMMAND_FULL, $pval)) {
            return;
        }

        $ctype = self::typify($cval);

        // Type mismatch.
        if ($ptype !== $ctype && self::undef() !== $pval) {
            $inj->errs[] = self::_invalidTypeMsg($inj->path, self::typename($ptype), $ctype, $cval);
            return;
        }

        if (self::ismap($cval)) {
            if (!self::ismap($pval)) {
                $inj->errs[] = self::_invalidTypeMsg($inj->path, self::typename($ptype), $ctype, $cval);
                return;
            }

            $ckeys = self::_ownkeys($inj, $cval);
            $pkeys = self::keysof($pval);

            // Only a spec written as {} is open, even if named keys resolved away.
            if ((0 < count($pkeys) || $inj->named) && true !== self::_getprop($pval, '`$OPEN`')) {
                // Literal presence: the shape DECLARES $ckey even when its value
                // is null. Canonical uses `NONE === _lookup`; `haskey` is Group A
                // (value-based) and would drop records with a null field from an
                // open ($AND) select. Test key presence, mirroring getprop's
                // array + object handling (a php map is either).
                $badkeys = [];
                foreach ($ckeys as $ckey) {
                    $k = (string) $ckey;
                    $present = (is_array($pval) && array_key_exists($k, $pval))
                        || (is_object($pval) && (property_exists($pval, $k)
                            || (self::_nulname($k) && array_key_exists($k, get_object_vars($pval)))));
                    if (!$present) {
                        $badkeys[] = $ckey;
                    }
                }

                // Closed object, so reject extra keys not in shape.
                if (0 < count($badkeys)) {
                    $msg = 'Unexpected keys at field ' . self::pathify($inj->path, 1) . ': ' . implode(', ', $badkeys);
                    $inj->errs[] = $msg;
                }
            } else {
                // Object is open, so merge in extra keys.
                self::merge([$pval, $cval]);
                if (self::isnode($pval)) {
                    self::delprop($pval, '`$OPEN`');
                }
            }
        } elseif (self::islist($cval)) {
            if (!self::islist($pval)) {
                $inj->errs[] = self::_invalidTypeMsg($inj->path, self::typename($ptype), $ctype, $cval);
            } elseif (0 < self::size($pval)) {
                // Closed list, so reject items past the end of the shape.
                $badkeys = [];
                for ($i = self::size($pval); $i < self::size($cval); $i++) {
                    $badkeys[] = self::strkey($i);
                }
                if (0 < count($badkeys)) {
                    $msg = 'Unexpected keys at field ' . self::pathify($inj->path, 1) . ': ' . implode(', ', $badkeys);
                    $inj->errs[] = $msg;
                }
            } else {
                // Empty spec list [] means list can be open (any items).
                self::merge([$pval, $cval]);
            }
        } elseif ($exact) {
            if ($cval !== $pval) {
                $pathmsg = 1 < self::size($inj->path) ? 'at field ' . self::pathify($inj->path, 1) . ': ' : '';
                $inj->errs[] = 'Value ' . $pathmsg . self::stringify($cval) . ' should equal ' . self::stringify($pval) . '.';
            }
        } else {
            // Spec value was a default, copy over data
            self::setprop($parent, $key, $cval);
        }
    }

    /**
     * Validation handler for injection.
     */
    private static function _validatehandler(
        object $inj,
        mixed $val,
        string $ref,
        mixed $store
    ): mixed {
        $out = $val;

        // Only a value's reference in backticks leads to metadata: a plain text is its own ref.
        $ismetapath = self::M_VAL === $inj->mode && $ref !== $inj->val
            && 1 === preg_match(self::R_META_PATH, $ref, $matches);

        if ($ismetapath) {
            if ('=' === $matches[2]) {
                $inj->setval(['`$EXACT`', $val]);
            } else {
                $inj->setval($val);
            }
            $inj->keyI = -1;

            $out = self::SKIP;
        } else {
            $out = self::_injecthandler($inj, $val, $ref, $store);
        }

        return $out;
    }

    /**
     * Validate a data structure against a shape specification.
     * The shape specification follows the "by example" principle.
     *
     * @param mixed $data Source data to validate
     * @param mixed $spec Validation specification
     * @param mixed $injdef Optional injection definition with extra validators, etc.
     * @return mixed Validated data
     */
    public static function validate(mixed $data, mixed $spec, mixed $injdef = null): mixed
    {
        $injdef = self::_injdef($injdef);

        $extra = is_object($injdef) && property_exists($injdef, 'extra') ? $injdef->extra : null;

        // `property_exists` raises a TypeError on an array, and every other
        // test here guards with `is_object` first. This one did not.
        $collect = is_object($injdef) && property_exists($injdef, 'errs');

        // PHP arrays are value-copied, so a plain array on $injdef->errs would be
        // detached from $inj->errs deep inside inject. Wrap in ArrayObject so the
        // same storage is shared through the whole transform/inject chain.
        $errs = (is_object($injdef) && property_exists($injdef, 'errs')) ? $injdef->errs : [];
        if (is_array($errs)) {
            $errs = new \ArrayObject($errs);
        }
        if ($collect) {
            $injdef->errs = $errs;
        }

        $store = array_merge(
            [
                // Remove the transform commands.
                '$DELETE' => null,
                '$COPY' => null,
                '$KEY' => null,
                '$META' => null,
                '$MERGE' => null,
                '$EACH' => null,
                '$PACK' => null,

                '$STRING' => [self::class, 'validate_STRING'],
                '$NUMBER' => [self::class, 'validate_TYPE'],
                '$INTEGER' => [self::class, 'validate_TYPE'],
                '$DECIMAL' => [self::class, 'validate_TYPE'],
                '$BOOLEAN' => [self::class, 'validate_TYPE'],
                '$NULL' => [self::class, 'validate_TYPE'],
                '$NIL' => [self::class, 'validate_TYPE'],
                '$MAP' => [self::class, 'validate_TYPE'],
                '$LIST' => [self::class, 'validate_TYPE'],
                '$FUNCTION' => [self::class, 'validate_TYPE'],
                '$INSTANCE' => [self::class, 'validate_TYPE'],
                '$ANY' => [self::class, 'validate_ANY'],
                '$CHILD' => [self::class, 'validate_CHILD'],
                '$EXACT' => [self::class, 'validate_EXACT'],
                '$NOF' => [self::class, 'validate_NOF'],
                '$ALL' => [self::class, 'validate_ALL'],
                '$LEN' => [self::class, 'validate_LEN'],
                '$RANGE' => [self::class, 'validate_RANGE'],
                '$LIKE' => [self::class, 'validate_LIKE'],
                '$REST' => [self::class, 'validate_REST'],
                '$KEYS' => [self::class, 'validate_KEYS'],
                '$MATCH' => [self::class, 'validate_MATCH'],
                '$CONTAINS' => [self::class, 'validate_CONTAINS'],
                '$UNIQUE' => [self::class, 'validate_UNIQUE'],
                '$IF' => [self::class, 'validate_IF'],
                '$DEFS' => [self::class, 'validate_DEFS'],
            ],
            (array) ($extra ?? []),
            [
                // A special top level value to collect errors.
                // NOTE: the errs parameter always wins, so this merges LAST.
                // An `extra` copied from an enclosing store carries that store's
                // own `$ERRS`; merging it after would hand this validation the
                // caller's error list and leak every trial failure into it.
                '$ERRS' => $errs,
            ]
        );

        $meta = is_object($injdef) && property_exists($injdef, 'meta') ? $injdef->meta : null;

        $transformOpts = new \stdClass();
        $transformOpts->extra = $store;
        $transformOpts->modify = [self::class, '_validation'];
        $transformOpts->handler = [self::class, '_validatehandler'];
        if ($meta !== null) {
            $transformOpts->meta = $meta;
        }
        $transformOpts->errs = $errs;

        // A spec that names an unknown checker validates nothing.
        $numerrs = count($errs);
        self::_checknames($spec, $store, [], $errs);

        $out = $numerrs < count($errs)
            ? self::_stdClassToArray(self::cloneUnwrap($data))
            : self::transform($data, $spec, $transformOpts);

        // Unwrap shared ArrayObject back to a plain array on the caller's injdef
        // so count()/foreach work as callers (including select) expect.
        if ($collect && $injdef->errs instanceof \ArrayObject) {
            $injdef->errs = $injdef->errs->getArrayCopy();
        }

        $generr = (0 < count($errs) && !$collect);
        if ($generr) {
            throw new \Exception('Invalid data: ' . implode(' | ', (array) $errs));
        }

        return $out;
    }

    /**
     * Select children from a top-level object that match a MongoDB-style query.
     * Supports $and, $or, and equality comparisons.
     * For arrays, children are elements; for objects, children are values.
     *
     * @param mixed $query The query specification
     * @param mixed $children The object or array to search in
     * @return array Array of matching children
     */
    public static function select(mixed $children, mixed $query): array
    {
        if (!self::isnode($children)) {
            return [];
        }

        if (self::ismap($children)) {
            $children = array_map(function ($n) {
                self::setprop($n[1], self::S_DKEY, $n[0]);
                return $n[1];
            }, self::items($children));
        } else {
            $children = array_map(function ($n, $i) {
                if (self::ismap($n)) {
                    self::setprop($n, self::S_DKEY, $i);
                }
                return $n;
            }, $children, array_keys($children));
        }

        $results = [];
        $injdef = (object) [
            'errs' => [],
            'meta' => (object) ['`$EXACT`' => true],
            'extra' => [
                '$AND' => [self::class, 'select_AND'],
                '$OR' => [self::class, 'select_OR'],
                '$NOT' => [self::class, 'select_NOT'],
                '$GT' => [self::class, 'select_CMP'],
                '$LT' => [self::class, 'select_CMP'],
                '$GTE' => [self::class, 'select_CMP'],
                '$LTE' => [self::class, 'select_CMP'],
                '$LIKE' => [self::class, 'select_CMP'],
            ]
        ];

        $q = self::clone($query);
        $q = self::_openquery($q);

        foreach ($children as $child) {
            $injdef->errs = [];

            // The record whose $KEY is the tag, and no key of its own.
            $injdef->meta->{self::S_BKEY} = $child;

            self::validate($child, self::clone($q), $injdef);

            if (count($injdef->errs) === 0) {
                $results[] = $child;
            }
        }

        return $results;
    }

    // Open every map in a select query, so a child may hold keys the query does
    // not name, but leave a directive's literals as written: what $EXACT
    // compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
    // maps $MATCH and $DEFS hold are not specs, though their members are.
    // PHP arrays are value types, so the opened query is returned.
    private static function _openquery(mixed $q): mixed
    {
        if (is_array($q) && self::ismap($q)) {
            $q['`$OPEN`'] = self::getprop($q, '`$OPEN`', true);
            foreach ($q as $key => $val) {
                $q[$key] = self::_openholder($key, $val);
            }
        } elseif ($q instanceof \stdClass && $q !== self::undef()) {
            $q->{'`$OPEN`'} = self::getprop($q, '`$OPEN`', true);
            foreach (get_object_vars($q) as $key => $val) {
                if (self::_nulname($key)) {
                    self::_setnulfield($q, $key, self::_openholder($key, $val));
                } else {
                    $q->$key = self::_openholder($key, $val);
                }
            }
        } elseif (self::islist($q)) {
            $head = $q[0] ?? null;
            $exact = '`$EXACT`' === $head;
            $bounded = '`$NOF`' === $head || '`$LEN`' === $head || '`$RANGE`' === $head
                || '`$CONTAINS`' === $head;
            foreach ($q as $i => $val) {
                if (0 === $i || !($exact || ($bounded && 1 === $i))) {
                    $q[$i] = self::_openquery($val);
                }
            }
        }
        return $q;
    }

    /**
     * A member of a query map, opened; a map $MATCH or $DEFS holds has its members opened instead.
     */
    private static function _openholder(mixed $key, mixed $val): mixed
    {
        $holder = ('`$MATCH`' === $key || '`$DEFS`' === $key) && self::ismap($val);
        if (!$holder) {
            return self::_openquery($val);
        }
        foreach (self::keysof($val) as $hkey) {
            self::setprop($val, $hkey, self::_openquery(self::_getprop($val, $hkey)));
        }
        return $val;
    }

    /**
     * Helper method for $AND operator in select queries
     */
    private static function select_AND(object $state, mixed $_val, mixed $_ref, mixed $store): mixed
    {
        if (self::M_KEYPRE === $state->mode) {
            $terms = self::_getprop($state->parent, $state->key);

            $ppath = self::slice($state->path, -1);
            $point = self::getpath($store, $ppath);

            $vstore = self::merge([(object) [], $store], 1);
            $vstore->{'$TOP'} = $point;

            foreach ($terms as $term) {
                $tinj = (object) [
                    'extra' => $vstore,
                    'errs' => [],
                    'meta' => $state->meta,
                ];
                self::validate($point, $term, $tinj);

                if (count($tinj->errs) !== 0) {
                    $state->errs[] = 'AND:' . self::pathify($ppath) . ': ' . self::stringify($point) . ' fail:' . self::stringify($terms);
                }
            }

            $gkey = self::getelem($state->path, -2);
            $gp = self::getelem($state->nodes, -2);
            self::setprop($gp, $gkey, $point);
        }
        return self::undef();
    }

    /**
     * Helper method for $OR operator in select queries
     */
    private static function select_OR(object $state, mixed $_val, mixed $_ref, mixed $store): mixed
    {
        if (self::M_KEYPRE === $state->mode) {
            $terms = self::_getprop($state->parent, $state->key);

            $ppath = self::slice($state->path, -1);
            $point = self::getpath($store, $ppath);

            $vstore = self::merge([(object) [], $store], 1);
            $vstore->{'$TOP'} = $point;

            foreach ($terms as $term) {
                $tinj = (object) [
                    'extra' => $vstore,
                    'errs' => [],
                    'meta' => $state->meta,
                ];
                self::validate($point, $term, $tinj);

                if (count($tinj->errs) === 0) {
                    $gkey = self::getelem($state->path, -2);
                    $gp = self::getelem($state->nodes, -2);
                    self::setprop($gp, $gkey, $point);

                    return self::undef();
                }
            }

            $state->errs[] = 'OR:' . self::pathify($ppath) . ': ' . self::stringify($point) . ' fail:' . self::stringify($terms);
        }
        return self::undef();
    }

    /**
     * Helper method for $NOT operator in select queries
     */
    private static function select_NOT(object $state, mixed $_val, mixed $_ref, mixed $store): mixed
    {
        if (self::M_KEYPRE === $state->mode) {
            $term = self::_getprop($state->parent, $state->key);

            $ppath = self::slice($state->path, -1);
            $point = self::getpath($store, $ppath);

            $vstore = self::merge([(object) [], $store], 1);
            $vstore->{'$TOP'} = $point;

            $tinj = (object) [
                'extra' => $vstore,
                'errs' => [],
                'meta' => $state->meta,
            ];
            self::validate($point, $term, $tinj);

            if (count($tinj->errs) === 0) {
                $state->errs[] = 'NOT:' . self::pathify($ppath) . ': ' . self::stringify($point) . ' fail:' . self::stringify($term);
            }

            $gkey = self::getelem($state->path, -2);
            $gp = self::getelem($state->nodes, -2);
            self::setprop($gp, $gkey, $point);
        }
        return self::undef();
    }

    /**
     * Helper method for comparison operators in select queries
     */
    private static function select_CMP(object $state, mixed $_val, mixed $ref, mixed $store): mixed
    {
        // The list form of $LIKE is validate's checker; the key form is this operator.
        if (self::M_VAL === $state->mode && '$LIKE' === $ref) {
            return self::validate_LIKE($state, $_val, $ref, $store);
        }

        if (self::M_KEYPRE === $state->mode) {
            $term = self::_getprop($state->parent, $state->key);
            $gkey = self::getelem($state->path, -2);

            $ppath = self::slice($state->path, -1);
            $point = self::getpath($store, $ppath);

            $pass = false;

            // Text beside text compares as text, anything else as numbers. PHP's own operators
            // compare two numeric strings as numbers. A null bound is 0.
            $right = 0;
            if (is_string($point) && is_string($term)) {
                $left = self::_jscompare($point, $term);
            } else {
                $left = self::_jsnumber($point);
                if (null !== $term) {
                    $right = self::_jsnumber($term);
                }
            }

            if ('$GT' === $ref && $left > $right) {
                $pass = true;
            } elseif ('$LT' === $ref && $left < $right) {
                $pass = true;
            } elseif ('$GTE' === $ref && $left >= $right) {
                $pass = true;
            } elseif ('$LTE' === $ref && $left <= $right) {
                $pass = true;
            } elseif ('$LIKE' === $ref && preg_match('/' . $term . '/', self::stringify($point))) {
                $pass = true;
            }

            if ($pass) {
                // Update spec to match found value so that _validate does not complain
                $gp = self::getelem($state->nodes, -2);
                self::setprop($gp, $gkey, $point);
            } else {
                $state->errs[] = 'CMP: ' . self::pathify($ppath) . ': ' . self::stringify($point) .
                    ' fail:' . $ref . ' ' . self::stringify($term);
            }
        }
        return self::undef();
    }

    /**
     * Get element from array by index, supporting negative indices
     * The key should be an integer, or a string that can parse to an integer only.
     * Negative integers count from the end of the list.
     */
    public static function getelem(mixed $val, mixed $key, mixed $alt = null): mixed
    {
        $altIsDefault = (func_num_args() < 3);
        $out = self::undef();

        if ($val === null || $val === self::undef() || $key === null || $key === self::undef()) {
            return $altIsDefault ? null : (is_callable($alt) ? $alt() : $alt);
        }

        if (self::islist($val)) {
            $listArr = ($val instanceof ListRef) ? $val->list : $val;
            $listLen = count($listArr);
            $nkey = self::_listkey($key);
            if (null !== $nkey && 0 > $nkey) {
                $nkey += $listLen;
            }
            if (null !== $nkey && 0 <= $nkey && $nkey < $listLen) {
                $out = $listArr[$nkey];
            }
        }

        // Group A null rule (canonical TS: `if (null == out) return ... alt`):
        // a null (or absent/undef) slot value counts as "no value".
        if ($out === self::undef() || $out === null) {
            if ($altIsDefault) {
                return null;
            }
            return is_callable($alt) ? $alt() : $alt;
        }

        return $out;
    }

    /**
     * Safely delete a property from an object or array element.
     * Undefined arguments and invalid keys are ignored.
     * Returns the (possibly modified) parent.
     * For objects, the property is deleted using unset.
     * For arrays, the element at the index is removed and remaining elements are shifted down.
     */
    public static function delprop(mixed $parent, mixed $key): mixed
    {
        if (!self::iskey($key)) {
            return $parent;
        }

        if (self::iscondensed($parent)) {
            throw new \Exception(self::S_CONDENSE_IMMUTABLE);
        }

        if ($parent instanceof ListRef) {
            $keyI = self::_listindex($key, count($parent->list));
            if (0 <= $keyI) {
                array_splice($parent->list, $keyI, 1);
            }
            return $parent;
        }

        if (self::ismap($parent)) {
            $key = self::strkey($key);
            // A map is a stdClass OR an associative array here - `ismap`
            // accepts both - so the object spelling alone silently did
            // nothing for the array case, and `delprop` returned its
            // argument untouched.
            if (is_array($parent)) {
                unset($parent[$key]);
            } elseif (self::_nulname($key)) {
                self::_setnulfield($parent, $key, self::undef());
            } else {
                unset($parent->$key);
            }
        } elseif (self::islist($parent)) {
            $keyI = self::_listindex($key, count($parent));

            // Delete list element at position keyI, shifting later elements down
            if (0 <= $keyI) {
                for ($pI = $keyI; $pI < count($parent) - 1; $pI++) {
                    $parent[$pI] = $parent[$pI + 1];
                }
                array_pop($parent);
            }
        }

        return $parent;
    }


    public static function setpath(
        mixed $store,
        mixed $path,
        mixed $val,
        mixed $injdef = null
    ): mixed {
        if (self::iscondensed($store)) {
            throw new \Exception(self::S_CONDENSE_IMMUTABLE);
        }

        $pathType = self::typify($path);

        $parts = (0 < (self::T_list & $pathType)) ? $path :
            ((0 < (self::T_string & $pathType)) ? explode('.', $path) :
                ((0 < (self::T_number & $pathType)) ? [$path] : self::undef()));

        if (self::undef() === $parts) {
            return self::undef();
        }

        $base = self::_getprop($injdef, self::S_BASE);
        $numparts = self::size($parts);

        // Descend by reference, so a write under a plain array lands in the store.
        $parent = &$store;
        if (null !== self::getprop($store, $base)) {
            $parent = &self::_childslot($store, $base, null);
        }

        for ($pI = 0; $pI < $numparts - 1; $pI++) {
            $partKey = self::getelem($parts, $pI);
            $nextParent = self::_getprop($parent, $partKey);
            if (!self::isnode($nextParent)) {
                $nextParent = (0 < (self::T_number & self::typify(self::getelem($parts, $pI + 1))))
                    ? [] : new \stdClass();
                self::setprop($parent, $partKey, $nextParent);
            }
            $parent = &self::_childslot($parent, $partKey, $nextParent);
        }

        if ($val === self::DELETE) {
            self::delprop($parent, self::getelem($parts, -1));
        } else {
            self::setprop($parent, self::getelem($parts, -1), $val);
        }

        return $parent;
    }


    /**
     * A reference to the slot setprop($parent, $key, ...) writes, or to
     * $fallback when $parent holds no such slot.
     */
    private static function &_childslot(mixed &$parent, mixed $key, mixed $fallback): mixed
    {
        if ($parent instanceof ListRef) {
            $last = count($parent->list) - 1;
            if (0 <= $last && is_numeric($key)) {
                return $parent->list[max(0, min((int) floor((float) $key), $last))];
            }
        } elseif (is_object($parent)) {
            $prop = self::strkey($key);
            if (property_exists($parent, $prop)) {
                return $parent->$prop;
            }
            if (self::_nulname($prop)) {
                // The slots of an object come in the order get_object_vars gives their names.
                $at = array_search($prop, array_keys(get_object_vars($parent)), true);
                if (false !== $at) {
                    foreach ($parent as &$slot) {
                        if (0 === $at--) {
                            return $slot;
                        }
                    }
                }
            }
        } elseif (is_array($parent)) {
            if (self::islist($parent)) {
                $last = count($parent) - 1;
                if (0 <= $last && is_numeric($key)) {
                    return $parent[max(0, min((int) floor((float) $key), $last))];
                }
            } else {
                $prop = self::strkey($key);
                if (array_key_exists($prop, $parent)) {
                    return $parent[$prop];
                }
            }
        }
        return $fallback;
    }


    /* =======================
     * Condense
     * =======================
     */

    private const CONDENSE_VERSION = 1;

    private const CONDENSE_MAP = 0;
    private const CONDENSE_LIST = 1;
    private const CONDENSE_STR = 2;
    private const CONDENSE_NUM = 3;
    private const CONDENSE_TRUE = 4;
    private const CONDENSE_FALSE = 5;
    private const CONDENSE_NULL = 6;

    private const S_condense = '$condense';
    private const S_condsym = 'sym';
    private const S_condnode = 'node';
    private const S_condroot = 'root';

    private const S_CONDENSE_IMMUTABLE =
        'struct: condensed structures are immutable - expand() first, then modify the copy';

    public static function iscondensed(mixed $val = null): bool
    {
        // The version must MATCH, not merely be numeric: a future profile would
        // otherwise be decoded under this one's schema.
        $version = self::_getprop($val, self::S_condense);
        if (!(is_int($version) || is_float($version)) || self::CONDENSE_VERSION != $version) {
            return false;
        }
        $root = self::_getprop($val, self::S_condroot);
        return self::ismap($val)
            && self::islist(self::_getprop($val, self::S_condsym))
            && self::islist(self::_getprop($val, self::S_condnode))
            && (is_int($root) || is_float($root));
    }

    /**
     * Condense any JSON-shaped node. Pure: the same input always produces a
     * byte-identical result, on every port.
     */
    public static function condense(mixed $val = null): object
    {
        $symset = [];

        $collect = function (mixed $n) use (&$collect, &$symset): void {
            if (self::ismap($n)) {
                foreach (self::keysof($n) as $k) {
                    $symset[$k] = true;
                    $collect(self::_getprop($n, $k));
                }
            } elseif (self::islist($n)) {
                foreach ($n as $item) {
                    $collect($item);
                }
            } elseif (is_string($n)) {
                $symset[$n] = true;
            }
        };
        $collect($val);

        // Array keys turn integer-like strings into integers; strval undoes it.
        $sym = array_map('strval', array_keys($symset));
        sort($sym, SORT_STRING);
        $symid = array_flip($sym);

        $node = [];
        $seen = [];

        $intern = function (array $enc) use (&$node, &$seen): int {
            $enckey = self::CONDENSE_NUM === $enc[0]
                ? self::CONDENSE_NUM . ',' . self::_condenseNumKey($enc[1])
                : implode(',', $enc);
            if (isset($seen[$enckey])) {
                return $seen[$enckey];
            }
            $idx = count($node);
            $node[] = $enc;
            $seen[$enckey] = $idx;
            return $idx;
        };

        // Post-order, so identical subtrees are interned before a parent refers to them.
        $build = function (mixed $n) use (&$build, $intern, $symid): int {
            if (self::ismap($n)) {
                $enc = [self::CONDENSE_MAP];
                // keysof sorts bytewise, which is code-point order, so the key ids ascend for bisection.
                foreach (self::keysof($n) as $k) {
                    $enc[] = $symid[$k];
                    $enc[] = $build(self::_getprop($n, $k));
                }
                return $intern($enc);
            }
            if (self::islist($n)) {
                $enc = [self::CONDENSE_LIST];
                foreach ($n as $item) {
                    $enc[] = $build($item);
                }
                return $intern($enc);
            }
            if (is_string($n)) {
                return $intern([self::CONDENSE_STR, $symid[$n]]);
            }
            if (is_int($n) || is_float($n)) {
                return $intern([self::CONDENSE_NUM, $n]);
            }
            if (true === $n) {
                return $intern([self::CONDENSE_TRUE]);
            }
            if (false === $n) {
                return $intern([self::CONDENSE_FALSE]);
            }
            return $intern([self::CONDENSE_NULL]);
        };

        $root = $build($val);

        $out = new \stdClass();
        $out->{self::S_condense} = self::CONDENSE_VERSION;
        $out->{self::S_condsym} = $sym;
        $out->{self::S_condnode} = $node;
        $out->{self::S_condroot} = $root;
        return $out;
    }

    /**
     * Fully materialise a condensed structure. A value that is not condensed
     * comes back unchanged.
     */
    public static function expand(mixed $cond = null): mixed
    {
        if (!self::iscondensed($cond)) {
            return $cond;
        }
        return self::_condenseMaterialise($cond, self::_getprop($cond, self::S_condroot));
    }

    /**
     * A cursor into a condensed structure. Its reads touch only the nodes on
     * the path; a memo passed in is shared with every view it reaches.
     */
    public static function condenseview(mixed $cond = null, mixed $idx = null, mixed $memo = null): CondenseView
    {
        $start = (null === $idx || self::undef() === $idx)
            ? (self::iscondensed($cond) ? self::_getprop($cond, self::S_condroot) : -1)
            : $idx;
        return new CondenseView($cond, $start, $memo instanceof \ArrayObject ? $memo : new \ArrayObject());
    }

    /**
     * One key per number value, as joining a JS number gives: 1 and 1.0 share
     * a node, and -0 is 0.
     */
    private static function _condenseNumKey(int|float $n): string
    {
        if (is_float($n) && floor($n) == $n && abs($n) < 9.0e18) {
            $n = (int) $n;
        }
        return is_int($n) ? (string) $n : sprintf('%.17g', $n);
    }

    /** A path part as JavaScript's String() spells it. */
    private static function _condenseStr(mixed $v): string
    {
        if (is_string($v)) {
            return $v;
        }
        if (is_int($v)) {
            return (string) $v;
        }
        if (is_float($v)) {
            if (is_finite($v) && floor($v) == $v && abs($v) < 1e21) {
                return 0.0 == $v ? '0' : sprintf('%.0F', $v);
            }
            return (string) json_encode($v);
        }
        if (is_bool($v)) {
            return $v ? 'true' : 'false';
        }
        if (null === $v) {
            return 'null';
        }
        return self::stringify($v);
    }

    /** @return array<mixed> */
    private static function _condenseList(mixed $v): array
    {
        return $v instanceof ListRef ? $v->list : (is_array($v) ? $v : []);
    }

    /**
     * The encoding of node $idx, or null when there is none.
     *
     * @internal
     * @return array<mixed>|null
     */
    public static function _condenseEnc(mixed $cond, mixed $idx): ?array
    {
        $node = self::_condenseList(self::_getprop($cond, self::S_condnode));
        if (is_float($idx) && floor($idx) == $idx) {
            $idx = (int) $idx;
        }
        if (!is_int($idx) || 0 > $idx || $idx >= count($node)) {
            return null;
        }
        $enc = $node[$idx];
        return self::islist($enc) ? self::_condenseList($enc) : null;
    }

    /** The kind leading an encoding, or -1. */
    private static function _condenseKind(array $enc): int
    {
        $kind = $enc[0] ?? null;
        return (is_int($kind) || (is_float($kind) && floor($kind) == $kind)) ? (int) $kind : -1;
    }

    /** Symbol $id, or absent when the table has none. */
    private static function _condenseSym(array $sym, mixed $id): mixed
    {
        if (is_float($id) && floor($id) == $id) {
            $id = (int) $id;
        }
        return (is_int($id) && array_key_exists($id, $sym)) ? $sym[$id] : self::undef();
    }

    /**
     * The id of a symbol by bisecting the sorted symbol table, or -1 when the
     * string does not occur anywhere in the structure.
     */
    private static function _condenseSymId(mixed $cond, string $key): int
    {
        $sym = self::_condenseList(self::_getprop($cond, self::S_condsym));
        $lo = 0;
        $hi = count($sym) - 1;
        while ($lo <= $hi) {
            $mid = ($lo + $hi) >> 1;
            $cmp = strcmp(self::_condenseStr($sym[$mid]), $key);
            if (0 === $cmp) {
                return $mid;
            }
            if (0 > $cmp) {
                $lo = $mid + 1;
            } else {
                $hi = $mid - 1;
            }
        }
        return -1;
    }

    /** The node index of $key inside node $idx, or -1. Touches only this node. */
    private static function _condenseChild(mixed $cond, mixed $idx, mixed $key): mixed
    {
        $enc = self::_condenseEnc($cond, $idx);
        if (null === $enc || !(is_string($key) || is_int($key) || is_float($key))) {
            return -1;
        }

        $kind = self::_condenseKind($enc);
        $k = self::_condenseStr($key);

        if (self::CONDENSE_MAP === $kind) {
            $symid = self::_condenseSymId($cond, $k);
            if (0 > $symid) {
                return -1;
            }
            // Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
            $lo = 0;
            $hi = intdiv(count($enc) - 1, 2) - 1;
            while ($lo <= $hi) {
                $mid = ($lo + $hi) >> 1;
                $pk = $enc[1 + $mid * 2] ?? -1;
                if ($pk == $symid) {
                    return $enc[2 + $mid * 2] ?? -1;
                }
                if ($pk < $symid) {
                    $lo = $mid + 1;
                } else {
                    $hi = $mid - 1;
                }
            }
            return -1;
        }

        if (self::CONDENSE_LIST === $kind) {
            $i = self::_listindex($k, count($enc) - 1);
            return 0 > $i ? -1 : $enc[1 + $i];
        }

        return -1;
    }

    /**
     * Walk a path from node $idx, returning the node index or -1.
     *
     * @internal
     */
    public static function _condenseResolve(mixed $cond, mixed $idx, mixed $path): mixed
    {
        if (self::islist($path)) {
            $parts = self::_condenseList($path);
        } elseif (is_string($path)) {
            $parts = self::S_MT === $path ? [] : explode(self::S_DT, $path);
        } elseif (null === $path || self::undef() === $path) {
            $parts = [];
        } else {
            $parts = [self::_condenseStr($path)];
        }

        $at = $idx;
        foreach ($parts as $part) {
            if (0 > $at) {
                return -1;
            }
            if (self::S_MT === $part) {
                continue;
            }
            $at = self::_condenseChild($cond, $at, $part);
        }
        return $at;
    }

    /**
     * Node $idx as a fresh, independent tree; absent when there is no such node.
     *
     * @internal
     */
    public static function _condenseMaterialise(mixed $cond, mixed $idx): mixed
    {
        if (!(is_int($idx) || is_float($idx)) || 0 > $idx) {
            return self::undef();
        }

        $sym = self::_condenseList(self::_getprop($cond, self::S_condsym));

        $rebuild = function (mixed $i) use (&$rebuild, $cond, $sym): mixed {
            $enc = self::_condenseEnc($cond, $i);
            if (null === $enc) {
                return self::undef();
            }
            $kind = self::_condenseKind($enc);
            if (self::CONDENSE_MAP === $kind) {
                $out = [];
                for ($j = 1; $j + 1 < count($enc); $j += 2) {
                    $key = self::_condenseSym($sym, $enc[$j]);
                    $child = $rebuild($enc[$j + 1]);
                    if (self::undef() !== $key && self::undef() !== $child) {
                        $out[self::_condenseStr($key)] = $child;
                    }
                }
                return (object) $out;
            }
            if (self::CONDENSE_LIST === $kind) {
                $out = [];
                for ($j = 1; $j < count($enc); $j++) {
                    $child = $rebuild($enc[$j]);
                    $out[] = self::undef() === $child ? null : $child;
                }
                return $out;
            }
            if (self::CONDENSE_STR === $kind) {
                return self::_condenseSym($sym, $enc[1] ?? null);
            }
            if (self::CONDENSE_NUM === $kind) {
                return $enc[1] ?? null;
            }
            if (self::CONDENSE_TRUE === $kind) {
                return true;
            }
            if (self::CONDENSE_FALSE === $kind) {
                return false;
            }
            return null;
        };

        return $rebuild($idx);
    }

    /**
     * The keys of node $idx, without materialising any of its values.
     *
     * @internal
     * @return array<string>
     */
    public static function _condenseKeys(mixed $cond, mixed $idx): array
    {
        $enc = self::_condenseEnc($cond, $idx);
        if (null === $enc) {
            return [];
        }
        $out = [];
        $kind = self::_condenseKind($enc);
        if (self::CONDENSE_MAP === $kind) {
            $sym = self::_condenseList(self::_getprop($cond, self::S_condsym));
            for ($j = 1; $j < count($enc); $j += 2) {
                $key = self::_condenseSym($sym, $enc[$j]);
                if (self::undef() !== $key) {
                    $out[] = self::_condenseStr($key);
                }
            }
        } elseif (self::CONDENSE_LIST === $kind) {
            for ($j = 1; $j < count($enc); $j++) {
                $out[] = (string) ($j - 1);
            }
        }
        return $out;
    }

    /**
     * Map pair count, list length, else 0.
     *
     * @internal
     */
    public static function _condenseSize(mixed $cond, mixed $idx): int
    {
        $enc = self::_condenseEnc($cond, $idx);
        if (null === $enc) {
            return 0;
        }
        $kind = self::_condenseKind($enc);
        if (self::CONDENSE_MAP === $kind) {
            return intdiv(count($enc) - 1, 2);
        }
        if (self::CONDENSE_LIST === $kind) {
            return count($enc) - 1;
        }
        return 0;
    }


    public static function checkPlacement(
        int $modes,
        string $ijname,
        int $parentTypes,
        object $inj
    ): bool {
        if (0 === ($modes & $inj->mode)) {
            $modeItems = array_filter(
                [self::M_KEYPRE, self::M_KEYPOST, self::M_VAL],
                fn($m) => 0 !== ($modes & $m)
            );
            $placementNames = array_map(fn($m) => self::PLACEMENT[$m], $modeItems);
            $inj->errs[] = '$' . $ijname . ': invalid placement as ' . (self::PLACEMENT[$inj->mode] ?? '') .
                ', expected: ' . implode(',', $placementNames) . '.';
            return false;
        }
        if (!self::isempty($parentTypes)) {
            $ptype = self::typify($inj->parent);
            if (0 === ($parentTypes & $ptype)) {
                $inj->errs[] = '$' . $ijname . ': invalid placement in parent ' . self::typename($ptype) .
                    ', expected: ' . self::typename($parentTypes) . '.';
                return false;
            }
        }
        return true;
    }


    // The arguments of a command as a plain array: a spec's lists are wrapped in a ListRef.
    private static function _argList(mixed $args): array
    {
        if ($args instanceof ListRef) {
            return $args->list;
        }
        return self::islist($args) ? $args : [];
    }


    public static function injectorArgs(array $argTypes, array $args): array
    {
        $numargs = self::size($argTypes);
        $found = array_fill(0, 1 + $numargs, self::undef());
        $found[0] = self::undef();
        for ($argI = 0; $argI < $numargs; $argI++) {
            $arg = array_key_exists($argI, $args) ? $args[$argI] : self::undef();
            $argType = self::typify($arg);
            if (0 === ($argTypes[$argI] & $argType)) {
                $found[0] = 'invalid argument: ' . self::stringify($arg, 22) .
                    ' (' . self::typename($argType) . ' at position ' . (1 + $argI) .
                    ') is not of type: ' . self::typename($argTypes[$argI]) . '.';
                break;
            }
            $found[1 + $argI] = $arg;
        }
        return $found;
    }


    public static function injectChild(mixed $child, mixed $store, object $inj): object
    {
        $cinj = $inj;

        // Replace ['`$FORMAT`',...] with child
        if (null !== $inj->prior) {
            if (null !== $inj->prior->prior) {
                $cinj = $inj->prior->prior->child($inj->prior->keyI, $inj->prior->keys);
                $cinj->val = $child;
                self::setprop($cinj->parent, $inj->prior->key, $child);
            } else {
                $cinj = $inj->prior->child($inj->keyI, $inj->keys);
                $cinj->val = $child;
                self::setprop($cinj->parent, $inj->key, $child);
            }
        }

        self::inject($child, $store, $cinj);

        return $cinj;
    }
}


class Injection
{
    public int $mode;
    public bool $full;
    public int $keyI;
    public array $keys;
    public string $key;
    public mixed $val;
    public mixed $parent;
    public array $path;
    public array $nodes;
    /** @var callable */
    public mixed $handler;
    // Accepts plain array or ArrayObject. ArrayObject is used by validate/select
    // so that mutations propagate back through the inject/transform call chain.
    public array|\ArrayObject $errs;
    public object $meta;
    public mixed $dparent;
    public array $dpath;
    public string $base;
    /** @var callable|null */
    public mixed $modify;
    public ?Injection $prior;
    public mixed $extra;
    public bool $named; // Current map node names keys of its own (not $ commands).

    public function __construct(mixed $val, mixed $parent)
    {
        $this->val = $val;
        $this->parent = $parent;
        $this->errs = [];
        $this->named = false;

        $this->dparent = Struct::UNDEF;
        $this->dpath = ['$TOP'];

        $this->mode = Struct::M_VAL;
        $this->full = false;
        $this->keyI = 0;
        $this->keys = ['$TOP'];
        $this->key = '$TOP';
        $this->path = ['$TOP'];
        $this->nodes = [$parent];
        $this->handler = [Struct::class, '_injecthandler'];
        $this->base = '$TOP';
        $this->meta = (object) [];
        $this->modify = null;
        $this->prior = null;
        $this->extra = null;
    }


    public function __toString(): string
    {
        return $this->toString();
    }

    public function toString(?string $prefix = null): string
    {
        return 'INJ' . (null === $prefix ? '' : '/' . $prefix) . ':' .
            Struct::pad(Struct::pathify($this->path, 1)) .
            (Struct::MODENAME[$this->mode] ?? '') . ($this->full ? '/full' : '') . ':' .
            'key=' . $this->keyI . '/' . $this->key . '/' . '[' . implode(',', $this->keys) . ']' .
            '  p=' . Struct::stringify($this->parent, -1, 1) .
            '  m=' . Struct::stringify($this->meta, -1, 1) .
            '  d/' . Struct::pathify($this->dpath, 1) . '=' . Struct::stringify($this->dparent, -1, 1) .
            '  r=' . Struct::stringify(Struct::_getprop($this->nodes[0] ?? null, '$TOP'), -1, 1);
    }


    public function descend(): mixed
    {
        if (!isset($this->meta->__d)) {
            $this->meta->__d = 0;
        }
        $this->meta->__d++;
        $parentkey = Struct::getelem($this->path, -2);

        // Resolve current node in store for local paths.
        if (Struct::UNDEF === $this->dparent) {
            // Even if there's no data, dpath should continue to match path, so that
            // relative paths work properly.
            if (1 < Struct::size($this->dpath)) {
                $this->dpath = Struct::flatten([$this->dpath, $parentkey]);
            }
        } else {
            // this->dparent is the containing node of the current store value.
            if (null !== $parentkey && Struct::UNDEF !== $parentkey) {
                $this->dparent = Struct::_getprop($this->dparent, $parentkey);

                $lastpart = Struct::getelem($this->dpath, -1);
                if ($lastpart === '$:' . $parentkey) {
                    $this->dpath = Struct::slice($this->dpath, -1);
                } else {
                    $this->dpath = Struct::flatten([$this->dpath, $parentkey]);
                }
            }
        }

        return $this->dparent;
    }


    public function child(int $keyI, array $keys): Injection
    {
        $key = Struct::strkey($keys[$keyI] ?? null);
        $val = $this->val;

        $cinj = new Injection(Struct::_getprop($val, $key), $val);
        $cinj->keyI = $keyI;
        $cinj->keys = $keys;
        $cinj->key = $key;

        $cinj->path = Struct::flatten([Struct::getdef($this->path, []), $key]);
        $cinj->nodes = Struct::flatten([Struct::getdef($this->nodes, []), [$val]]);

        $cinj->mode = $this->mode;
        $cinj->handler = $this->handler;
        $cinj->modify = $this->modify;
        $cinj->base = $this->base;
        $cinj->meta = $this->meta;
        $cinj->errs = &$this->errs;
        $cinj->prior = $this;

        $cinj->dpath = Struct::flatten([$this->dpath]);
        $cinj->dparent = $this->dparent;

        return $cinj;
    }


    public function setval(mixed $val, ?int $ancestor = null): mixed
    {
        $parent = Struct::UNDEF;
        if (null === $ancestor || $ancestor < 2) {
            $none = Struct::UNDEF === $val || Struct::undef() === $val;
            if ($none && Struct::islist($this->parent)) {
                // A list keeps the removed slot as a hole until inject's loop ends.
                $parent = Struct::setprop($this->parent, $this->key, Struct::SKIP);
            } elseif (Struct::UNDEF === $val) {
                $this->parent = Struct::delprop($this->parent, $this->key);
                $parent = $this->parent;
            } else {
                $parent = Struct::setprop($this->parent, $this->key, $val);
            }
        } else {
            $aval = Struct::getelem($this->nodes, 0 - $ancestor);
            $akey = Struct::getelem($this->path, 0 - $ancestor);
            if (Struct::UNDEF === $val) {
                $parent = Struct::delprop($aval, $akey);
            } else {
                $parent = Struct::setprop($aval, $akey, $val);
            }
        }

        return $parent;
    }
}


/**
 * A cursor into a condensed structure. Reads resolve by node index and touch
 * only the nodes on the path; nothing is decoded until a value is asked for.
 */
final class CondenseView
{
    public function __construct(
        private mixed $cond,
        private mixed $start,
        private \ArrayObject $memo
    ) {
    }

    /** The value at $path, materialised: a container comes back as a fresh copy. */
    public function get(mixed $path = null): mixed
    {
        return Struct::_condenseMaterialise($this->cond, Struct::_condenseResolve($this->cond, $this->start, $path));
    }

    /** @return array<string> */
    public function keys(mixed $path = null): array
    {
        $at = Struct::_condenseResolve($this->cond, $this->start, $path);
        return 0 > $at ? [] : Struct::_condenseKeys($this->cond, $at);
    }

    public function has(mixed $path = null): bool
    {
        return 0 <= Struct::_condenseResolve($this->cond, $this->start, $path);
    }

    /** A view at $path, sharing this view's memo. */
    public function at(mixed $path = null): CondenseView
    {
        return new CondenseView($this->cond, Struct::_condenseResolve($this->cond, $this->start, $path), $this->memo);
    }

    public function value(): mixed
    {
        return Struct::_condenseMaterialise($this->cond, $this->start);
    }

    public function size(): int
    {
        return 0 > $this->start ? 0 : Struct::_condenseSize($this->cond, $this->start);
    }

    public function exists(): bool
    {
        return 0 <= $this->start;
    }

    /**
     * A SHARED materialisation: the same object for the same node, in every
     * view sharing the memo. Mutating it changes what every one of them reads.
     */
    public function ref(): mixed
    {
        $k = (string) $this->start;
        $found = $this->memo->offsetExists($k) ? $this->memo[$k] : Struct::undef();
        if (Struct::undef() === $found) {
            $found = Struct::_condenseMaterialise($this->cond, $this->start);
            $this->memo[$k] = $found;
        }
        return $found;
    }
}
