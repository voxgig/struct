# Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
# Perl port of the canonical TypeScript implementation (ts/src/StructUtility.ts).
# See ../REPORT.md for cross-language parity.
package Voxgig::Struct;

use 5.018;
use strict;
use warnings;
use utf8;

our $VERSION = '0.2.0';

use Scalar::Util qw(blessed reftype looks_like_number refaddr);
use List::Util qw();
use B qw();

# ============================================================================
# Voxgig::Struct::OrderedHash — minimal insertion-ordered tied hash.
#
# Perl hashes randomise key order; the canonical contract requires that
# JSON object key order survive every operation. Other ports either get
# this for free (Python 3.7+ dict, Ruby Hash, PHP array, JS object) or
# hand-roll an OrderedMap (C / C++ / Zig). This is the Perl equivalent —
# keeps the port dependency-free. Implements the standard `Tie::Hash`
# protocol plus a `Keys()` direct accessor for fast iteration.
# ============================================================================

package Voxgig::Struct::OrderedHash;

sub TIEHASH {
    my ($class) = @_;
    return bless { _keys => [], _data => {} }, $class;
}

sub STORE {
    my ($self, $key, $value) = @_;
    if (!exists $self->{_data}{$key}) {
        push @{ $self->{_keys} }, $key;
    }
    $self->{_data}{$key} = $value;
    return $value;
}

sub FETCH {
    my ($self, $key) = @_;
    return $self->{_data}{$key};
}

sub EXISTS {
    my ($self, $key) = @_;
    return exists $self->{_data}{$key} ? 1 : 0;
}

sub DELETE {
    my ($self, $key) = @_;
    return unless exists $self->{_data}{$key};
    my $v = delete $self->{_data}{$key};
    @{ $self->{_keys} } = grep { $_ ne $key } @{ $self->{_keys} };
    return $v;
}

sub CLEAR {
    my ($self) = @_;
    @{ $self->{_keys} } = ();
    %{ $self->{_data} } = ();
}

sub FIRSTKEY {
    my ($self) = @_;
    $self->{_iter} = 0;
    return unless @{ $self->{_keys} };
    return $self->{_keys}[0];
}

sub NEXTKEY {
    my ($self, $lastkey) = @_;
    $self->{_iter}++;
    my $i = $self->{_iter};
    return if $i >= scalar @{ $self->{_keys} };
    return $self->{_keys}[$i];
}

sub SCALAR {
    my ($self) = @_;
    return scalar @{ $self->{_keys} };
}

# Direct ordered-keys accessor (matches Tie::IxHash's `Keys` so the
# rest of Voxgig::Struct's hot path can skip iterator overhead).
sub Keys { @{ $_[0]{_keys} } }

package Voxgig::Struct;

# Distinguish numbers from strings at the SV level. JSON numbers come in with
# IOK / NOK flags set (because our parser does `0+$n`); JSON strings stay
# pure POK. Used in getpath / typify to keep TS's typeof(path) === 'number'
# branch reachable.
sub _is_number_sv {
    my ($val) = @_;
    return 0 unless defined $val;
    return 0 if ref $val;
    my $flags = B::svref_2object(\$val)->FLAGS;
    return 0 unless $flags & (B::SVf_NOK() | B::SVf_IOK());
    return !($flags & B::SVf_POK()) || _is_own_text($val) ? 1 : 0;
}

sub _is_string_sv {
    my ($val) = @_;
    return 0 unless defined $val;
    return 0 if ref $val;
    my $flags = B::svref_2object(\$val)->FLAGS;
    return 0 unless $flags & B::SVf_POK();
    return !($flags & (B::SVf_NOK() | B::SVf_IOK())) || !_is_own_text($val) ? 1 : 0;
}

# A scalar that a program uses both ways gets the flags of both. It is a number where it holds
# the number's own text, as '12' does; '007' or '1.50' stays the text it is.
sub _is_own_text {
    my ($val) = @_;
    no warnings 'numeric';
    return $val eq 0 + $val;
}

# ============================================================================
# Constants
# ============================================================================

# Injection modes (a key is injected three times: pre / val / post).
use constant M_KEYPRE  => 1;
use constant M_KEYPOST => 2;
use constant M_VAL     => 4;

# Backtick-quoted command names.
use constant S_BKEY   => '`$KEY`';
use constant S_BANNO  => '`$ANNO`';
use constant S_BEXACT => '`$EXACT`';
use constant S_BVAL   => '`$VAL`';
use constant S_BOPEN  => '`$OPEN`';

# Annotation keys.
use constant S_DKEY  => '$KEY';
use constant S_DTOP  => '$TOP';
use constant S_DERRS => '$ERRS';
use constant S_DSPEC => '$SPEC';
use constant S_DMETA => '$META';

# Type names.
use constant S_list     => 'list';
use constant S_base     => 'base';
use constant S_boolean  => 'boolean';
use constant S_function => 'function';
use constant S_symbol   => 'symbol';
use constant S_instance => 'instance';
use constant S_key      => 'key';
use constant S_any      => 'any';
use constant S_nil      => 'nil';
use constant S_null     => 'null';
use constant S_number   => 'number';
use constant S_object   => 'object';
use constant S_string   => 'string';
use constant S_decimal  => 'decimal';
use constant S_integer  => 'integer';
use constant S_map      => 'map';
use constant S_scalar   => 'scalar';
use constant S_node     => 'node';

# Common single-character strings.
use constant S_BT  => '`';
use constant S_CN  => ':';
use constant S_CS  => ']';
use constant S_DS  => '$';
use constant S_DT  => '.';
use constant S_FS  => '/';
use constant S_KEY => 'KEY';
use constant S_MT  => '';
use constant S_OS  => '[';
use constant S_SP  => ' ';
use constant S_CM  => ',';
use constant S_VIZ => ': ';

# Type bit flags. Same numeric layout as the canonical TS:
# T_any is all-bits-below set; the others are distinct bits decreasing
# down the list. The order matches TYPENAME below for table-driven lookup.
# Type bit-flags. Values match the canonical TypeScript scheme exactly so that
# typify()/typename() return the same numbers the shared corpus pins.
use constant T_any      => (1 << 31) - 1;
use constant T_noval    => 1 << 30;
use constant T_boolean  => 1 << 29;
use constant T_decimal  => 1 << 28;
use constant T_integer  => 1 << 27;
use constant T_number   => 1 << 26;
use constant T_string   => 1 << 25;
use constant T_function => 1 << 24;
use constant T_symbol   => 1 << 23;
use constant T_null     => 1 << 22;
use constant T_list     => 1 << 14;
use constant T_map      => 1 << 13;
use constant T_instance => 1 << 12;
use constant T_scalar   => 1 << 7;
use constant T_node     => 1 << 6;

our %TYPENAME = (
    T_noval()    => S_nil,
    T_boolean()  => S_boolean,
    T_decimal()  => S_decimal,
    T_integer()  => S_integer,
    T_number()   => S_number,
    T_string()   => S_string,
    T_function() => S_function,
    T_symbol()   => S_symbol,
    T_null()     => S_null,
    T_list()     => S_list,
    T_map()      => S_map,
    T_instance() => S_instance,
    T_scalar()   => S_scalar,
    T_node()     => S_node,
);

# Mode → human-readable name (mirrors TS MODENAME).
our %MODENAME = (
    M_KEYPRE()  => 'key:pre',
    M_KEYPOST() => 'key:post',
    M_VAL()     => 'val',
);

# Sentinel for "absent" (corresponds to TS undefined / Python NULLMARK).
# Use a unique blessed reference — refaddr identifies it.
our $NONE = do { my $x = \"$$"; bless $x, 'Voxgig::Struct::None' };
sub NONE { return $NONE }
sub is_none { return defined $_[0] && blessed($_[0]) && blessed($_[0]) eq 'Voxgig::Struct::None' }

# JSON null sentinel — distinct from Perl undef (which is "absent").
our $JNULL = bless \(my $jn_dummy = 'null'), 'Voxgig::Struct::Null';
sub JNULL { return $JNULL }
sub is_jnull { return defined $_[0] && blessed($_[0]) && blessed($_[0]) eq 'Voxgig::Struct::Null' }

# Booleans (JSON true/false).
our $JTRUE  = bless \(my $jt_dummy = 1), 'Voxgig::Struct::Bool';
our $JFALSE = bless \(my $jf_dummy = 0), 'Voxgig::Struct::Bool';
sub JTRUE  { return $JTRUE }
sub JFALSE { return $JFALSE }
sub jbool { return $_[0] ? $JTRUE : $JFALSE }

# The classes that JSON::PP, Cpanel::JSON::XS and JSON::XS give their booleans, and this port's.
our %BOOL_CLASS = map { $_ => 1 } qw(Voxgig::Struct::Bool JSON::PP::Boolean Types::Serialiser::Boolean);
sub is_jbool { return defined $_[0] && blessed($_[0]) && exists $BOOL_CLASS{ blessed($_[0]) } }

# Bool overloading so $JTRUE/$JFALSE evaluate sanely in boolean context.
package Voxgig::Struct::Bool;
use overload
    'bool'  => sub { ${ $_[0] } ? 1 : 0 },
    '0+'    => sub { ${ $_[0] } ? 1 : 0 },
    '""'    => sub { ${ $_[0] } ? 'true' : 'false' },
    fallback => 1;
sub TO_JSON { return ${ $_[0] } ? \1 : \0 }

# Stringify the JSON-null singleton as 'null' rather than the blessed
# scalar's address (matches TS / JS toString of null).
package Voxgig::Struct::Null;
use overload
    'bool' => sub { 0 },
    '0+'   => sub { 0 },
    '""'   => sub { 'null' },
    fallback => 1;

package Voxgig::Struct;

# Sentinels (immutable singletons). SKIP omits the slot, DELETE removes it.
our $SKIP = _make_sentinel('`$SKIP`');
our $DELETE = _make_sentinel('`$DELETE`');
sub SKIP   { return $SKIP }
sub DELETE { return $DELETE }
sub is_sentinel {
    my ($val) = @_;
    return 0 unless defined $val && blessed($val) && blessed($val) eq 'Voxgig::Struct::Sentinel';
    return 1;
}

sub _make_sentinel {
    my ($mark) = @_;
    my %h;
    tie %h, 'Voxgig::Struct::OrderedHash';
    $h{$mark} = $JTRUE;
    return bless \%h, 'Voxgig::Struct::Sentinel';
}

# Common regex patterns (precompiled).
our $R_INTEGER_KEY     = qr/^(?:0|-?[1-9][0-9]*)\z/;
our $R_ESCAPE_REGEXP   = qr/[.*+?^\${}()|\[\]\\]/;
our $R_QUOTES          = qr/"/;
our $R_DOT             = qr/\./;
our $R_CLONE_REF       = qr/^`\$REF:([0-9]+)`$/;
our $R_META_PATH       = qr/^([^\$]+)\$([=~])(.+)$/;
our $R_DOUBLE_DOLLAR   = qr/\$\$/;
our $R_TRANSFORM_NAME  = qr/`\$([A-Z]+)`/;
our $R_INJECTION_FULL  = qr/^`(\$[A-Z]+|[^`]*)[0-9]*`$/;
our $R_CHECKER_NAME    = qr/^\$[A-Z]+$/;
our $R_COMMAND_FULL    = qr/^`\$[A-Z]+[0-9]*`\z/;
our $R_BT_ESCAPE       = qr/\$BT/;
our $R_DS_ESCAPE       = qr/\$DS/;
our $R_INJECTION_PARTIAL = qr/`([^`]+)`/;

use constant MAXDEPTH => 32;

# Condensed structures: the format version, and the kind leading each node.
use constant CONDENSE_VERSION => 1;
use constant CONDENSE_MAP     => 0;
use constant CONDENSE_LIST    => 1;
use constant CONDENSE_STR     => 2;
use constant CONDENSE_NUM     => 3;
use constant CONDENSE_TRUE    => 4;
use constant CONDENSE_FALSE   => 5;
use constant CONDENSE_NULL    => 6;

use constant S_condense => '$condense';
use constant S_condsym  => 'sym';
use constant S_condnode => 'node';
use constant S_condroot => 'root';

use constant S_CONDENSE_IMMUTABLE =>
  'struct: condensed structures are immutable - expand() first, then modify the copy';

use constant S_CIRCULAR => "struct: cannot serialise a structure that contains itself\n";

# ============================================================================
# Map helpers (insertion-ordered hashes via Tie::IxHash).
# ============================================================================

# Build a new empty insertion-ordered map.
sub _mkmap {
    my %h;
    tie %h, 'Voxgig::Struct::OrderedHash';
    return \%h;
}

# Build a new empty list.
sub _mklist { return [] }

# Detect whether a hash reference is tied to Tie::IxHash (i.e. our map type).
sub _is_tied_hash {
    my ($ref) = @_;
    return 0 unless defined $ref;
    my $rt = reftype($ref) // '';
    return 0 unless $rt eq 'HASH';
    return defined tied(%$ref) ? 1 : 0;
}

# Get the in-order keys of a map (or sorted-as-strings for plain hashes).
# Works on plain HASH refs AND blessed hash-backed objects (e.g. sentinels).
sub _map_keys {
    my ($ref) = @_;
    return () unless defined $ref;
    my $rt = reftype($ref) // '';
    return () unless $rt eq 'HASH';
    my @keys;
    if (my $tied = tied(%$ref)) {
        @keys = $tied->Keys;
    }
    else {
        # A plain Perl hash has no insertion order at all — `keys` is
        # randomised per process. Sorting is what makes an untied map render
        # the same way twice, which `jsonify` needs: canonical emits map keys
        # in insertion order, and where there is none, sorted is the only
        # stable answer. Go's port reaches the same place through
        # `json.Marshal`, which also sorts. A map built with `jm()` is tied,
        # and keeps its own order.
        @keys = sort keys %$ref;
    }
    return @keys;
}

# How many keys a map has. Separate from `_map_keys` because that returns a
# LIST, and a list in scalar context is its last element, not its length -
# `scalar _map_keys($m)` silently answered the wrong thing.
sub _map_count {
    my ($ref) = @_;
    my @keys = _map_keys($ref);
    return scalar @keys;
}

# Ensure a hash is tied to Tie::IxHash (preserving current keys/values in
# their existing order). No-op if already tied.
sub _ensure_ordered {
    my ($ref) = @_;
    return $ref unless ref $ref eq 'HASH';
    return $ref if _is_tied_hash($ref);
    my @pairs;
    push @pairs, $_, $ref->{$_} for keys %$ref;
    %$ref = ();
    tie %$ref, 'Voxgig::Struct::OrderedHash';
    for (my $i = 0; $i < @pairs; $i += 2) {
        $ref->{ $pairs[$i] } = $pairs[ $i + 1 ];
    }
    return $ref;
}

# ============================================================================
# Type predicates
# ============================================================================

# TYPENAME indexed by clz32(typebit): the human name of a type bit-field is the
# name of its highest set bit (matches canonical getelem(TYPENAME, clz32(t))).
our @TYPENAME = (
    S_any, S_nil, S_boolean, S_decimal, S_integer, S_number, S_string,
    S_function, S_symbol, S_null,
    '', '', '', '', '', '', '',
    S_list, S_map, S_instance,
    '', '', '', '',
    S_scalar, S_node,
);

sub typename {
    my ($t) = @_;
    $t = 0 unless defined $t;
    $t = int($t) & 0xFFFFFFFF;
    return $TYPENAME[0] if $t == 0;
    # clz32: index of the highest set bit, counted from the top of 32 bits.
    my $hb = 0;
    my $v = $t;
    while ($v > 1) { $v >>= 1; $hb++ }
    my $clz = 31 - $hb;
    my $name = $TYPENAME[$clz];
    return (defined $name && $name ne '') ? $name : $TYPENAME[0];
}

sub getdef {
    my ($val, $alt) = @_;
    return is_none($val) ? $alt : (defined $val ? $val : $alt);
}

sub isnode {
    my ($val) = @_;
    return 0 unless defined $val;
    return 0 if is_none($val) || is_jnull($val) || is_sentinel($val) || is_jbool($val);
    return 0 unless ref $val;
    my $r = reftype($val) // ref($val);
    return 1 if $r eq 'HASH' || $r eq 'ARRAY';
    return 0;
}

sub ismap {
    my ($val) = @_;
    return 0 unless defined $val;
    return 0 if is_none($val) || is_jnull($val) || is_sentinel($val) || is_jbool($val);
    return 0 unless ref $val;
    my $r = reftype($val) // ref($val);
    return $r eq 'HASH' ? 1 : 0;
}

sub islist {
    my ($val) = @_;
    return 0 unless defined $val;
    return 0 if is_none($val) || is_jnull($val) || is_sentinel($val) || is_jbool($val);
    return 0 unless ref $val;
    my $r = reftype($val) // ref($val);
    return $r eq 'ARRAY' ? 1 : 0;
}

sub iskey {
    my ($k) = @_;
    return 0 unless defined $k;
    return 0 if is_none($k) || is_jnull($k);
    if (!ref $k) {
        return 0 if $k eq '';
        # Either a non-empty string, or a number.
        return 1;
    }
    return 0;
}

sub isempty {
    my ($val) = @_;
    return 1 if !defined $val || is_none($val) || is_jnull($val);
    if (!ref $val) {
        return $val eq '' ? 1 : 0;
    }
    if (islist($val)) { return @$val == 0 ? 1 : 0 }
    if (ismap($val))  { return 0 == _map_count($val) ? 1 : 0 }
    return 0;
}

sub isfunc {
    my ($val) = @_;
    return defined $val && ref $val eq 'CODE' ? 1 : 0;
}

sub size {
    my ($val) = @_;
    return 0 if !defined $val || is_none($val) || is_jnull($val);
    if (is_jbool($val)) { return $$val ? 1 : 0 }
    if (ref $val) {
        if (islist($val)) { return scalar @$val }
        if (ismap($val))  { return _map_count($val) }
        return 0;
    }
    return _floor($val) if _is_number_sv($val);
    return length($val);
}

# Slice a list, string or number (clamp). Negative indices supported.
# When `mutate` is set, mutates the list in place.
sub slice {
    my ($val, $start, $end, $mutate) = @_;
    if (_is_number_sv($val)) {
        # Number → clamp.
        $val = $start if defined $start && looks_like_number($start) && $val < $start;
        $val = $end - 1 if defined $end && looks_like_number($end) && $val > $end - 1;
        return $val;
    }
    my $vlen = size($val);
    if (defined $end && !defined $start) { $start = 0 }
    if (defined $start) {
        if ($start < 0) {
            $end = $vlen + $start;
            $end = 0 if $end < 0;
            $start = 0;
        }
        elsif (defined $end) {
            if ($end < 0) {
                $end = $vlen + $end;
                $end = 0 if $end < 0;
            }
            elsif ($vlen < $end) {
                $end = $vlen;
            }
        }
        else {
            $end = $vlen;
        }
        $start = $vlen if $vlen < $start;
        if (-1 < $start && $start <= $end && $end <= $vlen) {
            if (islist($val)) {
                if ($mutate) {
                    my @kept = @{$val}[ $start .. $end - 1 ];
                    @$val = @kept;
                    return $val;
                }
                return [ @{$val}[ $start .. $end - 1 ] ];
            }
            elsif (!ref $val) {
                return substr($val, $start, $end - $start);
            }
        }
        else {
            if (islist($val)) {
                @$val = () if $mutate;
                return $mutate ? $val : [];
            }
            elsif (!ref $val) {
                return '';
            }
        }
    }
    return $val;
}

sub pad {
    my ($str, $padding, $padchar) = @_;
    $str = _is_string_sv($str) ? $str : stringify($str);
    $padding = 44 unless defined $padding;
    # Use the first character of padchar (or a space); a multi-char padchar
    # collapses to its first char, matching the canonical TS implementation.
    $padchar = (defined $padchar && length $padchar) ? substr($padchar, 0, 1) : ' ';
    my $s = "$str";
    my $need = abs($padding) - length($s);
    return $s if $need <= 0;
    my $fill = $padchar x $need;
    return $padding < 0 ? $fill . $s : $s . $fill;
}

# Compute a bit-flag describing the type of value.
sub typify {
    my ($value) = @_;
    return T_noval if !defined $value || is_none($value);
    return T_scalar | T_null if is_jnull($value);
    if (is_jbool($value)) { return T_scalar | T_boolean }
    if (is_sentinel($value)) { return T_node | T_map }
    if (ref $value) {
        if (islist($value)) { return T_node | T_list }
        if (isfunc($value)) { return T_scalar | T_function }
        if (_isinstance($value)) { return T_node | T_instance }
        if (ismap($value))  { return T_node | T_map }
        return T_node | T_instance;
    }
    # Scalar.
    if (_is_number_sv($value)) {
        return T_noval if $value != $value;
        # $value - $value is 0 only when $value is finite.
        my $whole = 0 == $value - $value && $value == _floor($value);
        return T_scalar | T_number | ($whole ? T_integer : T_decimal);
    }
    return T_scalar | T_string;
}

# A list key's index, or undef: an integral number, or a string as
# JavaScript's String(n) prints one, so '1' and '-1' but not '01', '+1',
# ' 1', '1.0', '-0' or 1.5.
sub _listkey {
    my ($key) = @_;
    return if !defined $key || ref $key;
    if (_is_number_sv($key)) {
        # $key - $key is 0 only when $key is finite.
        return (0 == $key - $key && $key == int($key)) ? int($key) : undef;
    }
    return $key =~ $R_INTEGER_KEY ? 0 + $key : undef;
}

# The index $key reads in a list of $size items, or -1. With $fromend, as
# getelem reads it, a negative key counts back from the end.
sub _listindex {
    my ($key, $size, $fromend) = @_;
    my $i = _listkey($key);
    return -1 unless defined $i;
    $i += $size if $fromend && $i < 0;
    return (0 <= $i && $i < $size) ? $i : -1;
}

# A map key, or undef when $key is neither a string nor a number.
sub _mapkey {
    my ($key) = @_;
    return (!defined $key || ref $key) ? undef : "$key";
}

# Get an element from a list with negative-index support and a fallback.
# Mirrors TS getelem.
sub getelem {
    my ($val, $key, $alt) = @_;
    $alt = is_none($_[2]) ? $NONE : (exists $_[2] ? $alt : $NONE);
    return $alt unless islist($val);
    # Fallback callback (TS supports getelem(val, key, () => ...)).
    return $key->() if ref $key eq 'CODE';
    my $k = _listindex($key, scalar @$val, 1);
    return $alt if $k < 0;
    my $v = $val->[$k];
    # A null (or absent/NONE) slot counts as "no value" → alt, the same
    # Group A rule getprop applies; a function alt is called.
    if (!defined $v || is_none($v) || is_jnull($v)) {
        return (typify($alt) & T_function) ? $alt->() : $alt;
    }
    return $v;
}

sub getprop {
    my ($val, $key, $alt) = @_;
    $alt = NONE() unless exists $_[2];
    return $alt unless defined $val && ref $val;
    if (islist($val)) {
        my $k = _listindex($key, scalar @$val);
        return $alt if $k < 0;
        my $v = $val->[$k];
        return $alt if !defined $v || is_jnull($v) || is_none($v);
        return $v;
    }
    if (ismap($val)) {
        my $k = _mapkey($key);
        return $alt unless defined $k && exists $val->{$k};
        my $v = $val->{$k};
        # Group A semantics: stored null counts as absent for getprop.
        return $alt if !defined $v || is_jnull($v) || is_none($v);
        return $v;
    }
    return $alt;
}

# Group B: read raw stored value (including JSON null) at a slot.
sub _lookup {
    my ($val, $key) = @_;
    return NONE() unless defined $val && ref $val;
    if (islist($val)) {
        my $k = _listindex($key, scalar @$val);
        return NONE() if $k < 0;
        my $v = $val->[$k];
        return is_none($v) ? NONE() : $v;
    }
    if (ismap($val)) {
        my $k = _mapkey($key);
        return NONE() unless defined $k && exists $val->{$k};
        return $val->{$k};
    }
    return NONE();
}

# int() cuts toward zero.
sub _floor {
    my ($n) = @_;
    my $whole = int($n);
    return $whole > $n ? $whole - 1 : $whole;
}

sub strkey {
    my ($key) = @_;
    return S_MT if !defined $key || is_none($key);
    my $t = typify($key);
    if ($t & T_string)  { return $key }
    if ($t & T_boolean) { return S_MT }
    if ($t & T_number)  {
        return $key == int($key) ? _format_number($key) : _format_number(_floor($key));
    }
    return S_MT;
}

sub keysof {
    my ($val) = @_;
    return [] unless defined $val && ref $val;
    if (islist($val)) {
        my @k = map { "$_" } 0 .. $#$val;
        return \@k;
    }
    if (ismap($val)) {
        my @keys = _map_keys($val);
        return [ sort @keys ];
    }
    return [];
}

sub haskey {
    my ($val, $key) = @_;
    return 0 unless defined $val && ref $val;
    if (islist($val)) {
        my $k = _listindex($key, scalar @$val);
        return 0 if $k < 0;
        my $v = $val->[$k];
        return (defined $v && !is_jnull($v) && !is_none($v)) ? 1 : 0;
    }
    if (ismap($val)) {
        my $k = _mapkey($key);
        return 0 unless defined $k && exists $val->{$k};
        my $v = $val->{$k};
        return (defined $v && !is_jnull($v) && !is_none($v)) ? 1 : 0;
    }
    return 0;
}

# items: return [ [k0,v0], [k1,v1] ... ]. With $apply, apply to each pair.
sub items {
    my ($val, $apply) = @_;
    my $islist = islist($val);
    my @out;
    # keysof() returns sorted map keys (and '0','1',… for lists), so items are
    # in the same order the canonical implementation produces.
    for my $k (@{ keysof($val) }) {
        my $v = $islist ? $val->[$k] : $val->{$k};
        my $pair = [ "$k", $v ];
        push @out, defined $apply ? $apply->($pair) : $pair;
    }
    return \@out;
}

sub flatten {
    my ($list, $depth) = @_;
    return $list unless islist($list);
    $depth = getdef($depth, 1);
    return _flatten_depth($list, $depth);
}

sub _flatten_depth {
    my ($list, $depth) = @_;
    my @out;
    for my $item (@$list) {
        if ($depth > 0 && islist($item)) {
            push @out, @{ _flatten_depth($item, $depth - 1) };
        }
        else {
            push @out, $item;
        }
    }
    return \@out;
}

# Filter a list or map by predicate. Lists return [v...]; maps return [[k,v]...].
sub filter {
    my ($val, $pred) = @_;
    return [] unless defined $val && ref $val;
    my @out;
    if (islist($val)) {
        for (my $i = 0; $i < @$val; $i++) {
            my $pair = [ "$i", $val->[$i] ];
            push @out, $val->[$i] if $pred->($pair);
        }
    }
    elsif (ismap($val)) {
        for my $k (_map_keys($val)) {
            my $pair = [ "$k", $val->{$k} ];
            push @out, $val->{$k} if $pred->($pair);
        }
    }
    return \@out;
}

# A scalar's text. In a string a JSON library's boolean is 1 or 0, not true or false.
sub _text {
    my ($val) = @_;
    return '' unless defined $val;
    return is_jbool($val) ? ($$val ? 'true' : 'false') : "$val";
}

# Escape a string for use as a literal pattern in a regular expression.
sub escre {
    my ($s) = @_;
    $s = _text($s);
    $s =~ s/([.*+?^\${}()|\[\]\\])/\\$1/g;
    return $s;
}

# Escape characters that are unsafe in a URL component.
# Keeps what encodeURIComponent keeps.
sub escurl {
    my ($s) = @_;
    $s = _text($s);

    # By the bytes of its UTF-8: a string that is none as it is holds characters.
    my $bytes = $s;
    utf8::encode($s) if utf8::is_utf8($s) || !utf8::decode($bytes);
    $s =~ s/([^A-Za-z0-9\-_.~!*'()])/sprintf('%%%02X', ord($1))/ge;
    return $s;
}

# Join list parts with a separator. With trailing-separator option.
sub join {
    my ($arr, $sep, $url) = @_;
    my $sarr = size($arr);
    my $sepdef = getdef($sep, S_CM);
    my $sepre = (size($sepdef) == 1) ? escre($sepdef) : $NONE;

    # Keep only the non-empty string elements.
    my $inner = filter($arr, sub {
        my $n = $_[0];
        return (0 < (T_string & typify($n->[1]))) && (S_MT ne $n->[1]);
    });

    # Strip the separator at element boundaries and collapse internal runs of
    # the separator to a single one, so a single sep ends up between elements.
    my $mapped = items($inner, sub {
        my $n = $_[0];
        my $i = 0 + $n->[0];
        my $s = $n->[1];
        if (!is_none($sepre) && S_MT ne $sepre) {
            if ($url && 0 == $i) {
                return re_replace($sepre . '+$', $s, S_MT);
            }
            if (0 < $i) {
                $s = re_replace('^' . $sepre . '+', $s, S_MT);
            }
            if ($i < $sarr - 1 || !$url) {
                $s = re_replace($sepre . '+$', $s, S_MT);
            }
            # A match uses up the character after its run, which hides a run right
            # behind that character, so the pattern runs twice.
            my $runre = re_compile('([^' . $sepre . ']' . $sepre . ')' . $sepre . '+([^' . $sepre . '])');
            $s =~ s/$runre/$1$2/g for 1 .. 2;
        }
        return $s;
    });

    my $result = filter($mapped, sub { S_MT ne $_[0]->[1] });
    return CORE::join($sepdef, @$result);
}

# Convert a path to a dotted string. depth>0 → start at that depth.
sub pathify {
    my ($val, $startin, $endin) = @_;
    my $pathstr = $NONE;

    my $path;
    if (islist($val)) {
        $path = $val;
    }
    elsif (!ref($val) && defined($val) && _is_string_sv($val)) {
        $path = [$val];
    }
    elsif (!ref($val) && defined($val) && _is_number_sv($val)) {
        $path = [$val];
    }
    else {
        $path = $NONE;
    }

    my $start = (!defined $startin) ? 0 : ($startin > -1 ? $startin : 0);
    my $end   = (!defined $endin)   ? 0 : ($endin   > -1 ? $endin   : 0);

    if (!is_none($path) && $start >= 0) {
        $path = slice($path, $start, scalar(@$path) - $end);
        if (scalar(@$path) == 0) {
            $pathstr = '<root>';
        }
        else {
            # Drop non-key segments (booleans, null, nodes), and the dots in a string.
            my $kept = filter($path, sub { iskey($_[0]->[1]) });
            my $segs = items($kept, sub {
                my $p = $_[0]->[1];
                if (!ref($p) && _is_number_sv($p)) { return strkey($p) }
                my $s = "$p";
                $s =~ s/\.//g;
                return $s;
            });
            $pathstr = Voxgig::Struct::join($segs, S_DT);
        }
    }

    if (is_none($pathstr)) {
        # Canonical NONE is `undefined`, so an absent value renders the same as
        # NONE (no trailing ":value").
        my $absent = is_none($val) || !defined($val);
        $pathstr = '<unknown-path'
            . ($absent ? S_MT : (S_CN . stringify($val, 47)))
            . '>';
    }

    return $pathstr;
}

# Compact-format a JSON-like value to a string (no whitespace).
sub jsonify {
    my ($val, $flags) = @_;
    # Canonical signature: jsonify(val, { indent => N, offset => M }). Default
    # indent is 2 (pretty). A bare numeric second arg is also accepted as the
    # indent for backward compatibility.
    my $indent = 2;
    my $offset = 0;
    if (defined $flags) {
        if (ismap($flags)) {
            $indent = $flags->{indent} if defined $flags->{indent};
            $offset = $flags->{offset} if defined $flags->{offset};
        }
        elsif (!ref $flags && Scalar::Util::looks_like_number($flags)) {
            $indent = $flags;
        }
    }
    my $str = do { local $@; eval { _jsonify_inner($val, $indent, 0, {}) } };
    return '__JSONIFY_FAILED__' unless defined $str;
    if (defined $offset && $offset > 0) {
        # Left-offset the entire indented JSON so it aligns with surrounding
        # code indented by $offset. The first brace stays on the assignment line.
        my @lines = split /\n/, $str, -1;
        shift @lines;
        my @padded = map { (' ' x $offset) . $_ } @lines;
        $str = "{\n" . CORE::join("\n", @padded);
    }
    return $str;
}

sub _jsonify_inner {
    my ($val, $indent, $depth, $open) = @_;
    return 'null' if !defined $val || is_jnull($val);
    return 'null' if is_none($val);  # NONE collapses to null when serialised.
    if (is_jbool($val)) { return $$val ? 'true' : 'false' }
    if (is_sentinel($val)) {
        # Sentinel — emit its own backtick marker.
        my ($mark) = _map_keys($val);
        return "\"$mark\"";
    }
    if (!ref $val) {
        if (_is_number_sv($val)) {
            return _format_number($val);
        }
        return _json_string($val);
    }
    my $addr = refaddr($val);
    die S_CIRCULAR if $open->{$addr};
    local $open->{$addr} = 1;
    if (islist($val)) {
        return '[]' unless @$val;
        my @parts;
        for my $v (@$val) {
            push @parts, _jsonify_inner($v, $indent, $depth + 1, $open);
        }
        if ($indent > 0) {
            my $pad = (' ' x $indent) x ($depth + 1);
            my $end = (' ' x $indent) x $depth;
            return "[\n$pad" . CORE::join(",\n$pad", @parts) . "\n$end]";
        }
        return '[' . CORE::join(',', @parts) . ']';
    }
    if (ismap($val)) {
        my @keys = _map_keys($val);
        return '{}' unless @keys;
        my @parts;
        for my $k (@keys) {
            my $kj = _json_string($k);
            my $vj = _jsonify_inner($val->{$k}, $indent, $depth + 1, $open);
            if ($indent > 0) {
                push @parts, "$kj: $vj";
            }
            else {
                push @parts, "$kj:$vj";
            }
        }
        if ($indent > 0) {
            my $pad = (' ' x $indent) x ($depth + 1);
            my $end = (' ' x $indent) x $depth;
            return "{\n$pad" . CORE::join(",\n$pad", @parts) . "\n$end}";
        }
        return '{' . CORE::join(',', @parts) . '}';
    }
    if (isfunc($val)) { return '"<function>"' }
    return 'null';
}

# JSON.stringify's text for a number: the shortest digits that read back as it, laid out as
# JavaScript's Number::toString lays them out. An integer keeps its own digits.
sub _format_number {
    my ($v) = @_;
    if (B::svref_2object(\$v)->FLAGS & B::SVf_IOK()) {
        my $i = 0 + $v;
        return "$i";
    }
    # Through pack, so that a whole value is not turned into an integer on the way.
    my $n = unpack('d', pack('d', $v));
    return 'null' if $n != $n || $n * 0 != 0;
    return sprintf('%d', $n) if $n == int($n) && abs($n) < 1e15;
    my $an = abs($n);
    my ($digits, $exp);
    # Fifteen digits identify one double and read back unchanged, except below the smallest
    # normal double, where the nearest decimal is not always the shortest. Where the nearest of
    # p digits misses an $an on a power of two, the decimal above it can still read back.
    for my $p (($an < 2.2250738585072014e-308 ? 1 : 15) .. 17) {
        ($digits, $exp) = _num_digits($an, $p);
        my $r = _num_value($digits, $exp);
        last if $r == $an || 17 == $p;
        if ($r < $an) {
            my ($up, $upexp) = _num_bump($digits, $exp);
            if (_num_value($up, $upexp) == $an) {
                ($digits, $exp) = ($up, $upexp);
                last;
            }
        }
    }
    $digits =~ s/0+$//;
    my $k    = length $digits;
    my $pt   = $exp + 1;
    my $sign = $n < 0 ? '-' : '';
    return $sign . $digits . ('0' x ($pt - $k)) if $k <= $pt && $pt <= 21;
    return $sign . substr($digits, 0, $pt) . '.' . substr($digits, $pt) if 0 < $pt && $pt <= 21;
    return $sign . '0.' . ('0' x -$pt) . $digits if -6 < $pt && $pt <= 0;
    my $frac = 1 < $k ? '.' . substr($digits, 1) : '';
    return $sign . substr($digits, 0, 1) . $frac . 'e' . (0 < $pt ? '+' : '-') . abs($pt - 1);
}

# The $p significant digits of $an nearest to it, and the decimal exponent of the first.
sub _num_digits {
    my ($an, $p) = @_;
    my ($mant, $exp) = sprintf('%.' . ($p - 1) . 'e', $an) =~ /^(.*)e(.*)$/;
    $mant =~ tr/0-9//cd;
    return ($mant, 0 + $exp);
}

# Read with no radix character, so the locale cannot change it.
sub _num_value {
    my ($digits, $exp) = @_;
    return 0 + ($digits . 'e' . ($exp - length($digits) + 1));
}

# The next decimal up with as many digits.
sub _num_bump {
    my ($digits, $exp) = @_;
    my $i = length($digits) - 1;
    $i-- while 0 <= $i && '9' eq substr($digits, $i, 1);
    return ('1' . ('0' x (length($digits) - 1)), $exp + 1) if $i < 0;
    return (substr($digits, 0, $i) . (substr($digits, $i, 1) + 1) . ('0' x (length($digits) - $i - 1)), $exp);
}

# Escape and quote a JSON string.
sub _json_string {
    my ($s) = @_;
    return '""' unless defined $s;
    $s = "$s";
    $s =~ s/\\/\\\\/g;
    $s =~ s/"/\\"/g;
    $s =~ s/\x08/\\b/g;
    $s =~ s/\x09/\\t/g;
    $s =~ s/\x0A/\\n/g;
    $s =~ s/\x0C/\\f/g;
    $s =~ s/\x0D/\\r/g;
    $s =~ s/([\x00-\x1F])/sprintf('\\u%04x', ord($1))/ge;
    return '"' . $s . '"';
}

# Human-friendly stringification (TS canonical stringify): JSON.stringify
# with a replacer that sorts map keys alphabetically (mirrors TS), then
# strip all double-quotes. Numbers, booleans and null are emitted as bare
# values. Strings come out unquoted at the root.
sub stringify {
    my ($val, $maxlen, $pretty) = @_;
    return $pretty ? '<>' : '' if is_none($val);
    my $s;
    if (!defined $val) {
        $s = '';
    }
    elsif (!ref $val && _is_string_sv($val)) {
        $s = $val;
    }
    else {
        $s = do { local $@; eval { _stringify_inner($val, 1, {}) } };
        if (defined $s) { $s =~ s/"//g }
        else            { $s = '__STRINGIFY_FAILED__' }
    }
    if (defined $maxlen && $maxlen > -1) {
        if (length($s) > $maxlen) {
            $s = substr($s, 0, $maxlen - 3) . '...';
        }
    }
    return $s;
}

sub _stringify_inner {
    my ($val, $sort_keys, $open) = @_;
    return 'null' if !defined $val || is_jnull($val) || is_none($val);
    if (is_jbool($val))     { return $$val ? 'true' : 'false' }
    if (is_sentinel($val)) {
        my ($mark) = _map_keys($val);
        return "\"$mark\"";
    }
    if (!ref $val) {
        if (_is_number_sv($val)) { return _format_number($val) }
        return _json_string($val);
    }
    my $addr = refaddr($val);
    die S_CIRCULAR if $open->{$addr};
    local $open->{$addr} = 1;
    if (islist($val)) {
        return '[]' unless @$val;
        return '[' . CORE::join(',', map { _stringify_inner($_, $sort_keys, $open) } @$val) . ']';
    }
    if (ismap($val)) {
        my @keys = _map_keys($val);
        @keys = sort @keys if $sort_keys;
        return '{}' unless @keys;
        my @parts = map {
            _json_string($_) . ':' . _stringify_inner($val->{$_}, $sort_keys, $open)
        } @keys;
        return '{' . CORE::join(',', @parts) . '}';
    }
    if (isfunc($val)) { return '"<function>"' }
    return 'null';
}

# Deep clone with reference-stability tracking for shared structures.
sub clone {
    my ($val) = @_;
    return _clone_inner($val, {});
}

sub _clone_inner {
    my ($val, $seen) = @_;
    return $val unless defined $val;
    return $val if is_none($val) || is_jnull($val) || is_jbool($val);
    return $val if is_sentinel($val);
    return $val unless ref $val;
    return $val if isfunc($val) || _isinstance($val);
    my $addr = refaddr($val);
    return $seen->{$addr} if defined $addr && exists $seen->{$addr};
    if (islist($val)) {
        my $out = [];
        $seen->{$addr} = $out if defined $addr;
        push @$out, _clone_inner($_, $seen) for @$val;
        return $out;
    }
    if (ismap($val)) {
        my $out = _mkmap();
        $seen->{$addr} = $out if defined $addr;
        for my $k (_map_keys($val)) {
            $out->{$k} = _clone_inner($val->{$k}, $seen);
        }
        return $out;
    }
    return $val;
}

# Delete a property; safe on lists (negative index) and maps.
sub delprop {
    my ($val, $key) = @_;
    return $val unless defined $val && ref $val;
    return $val unless iskey($key);
    die S_CONDENSE_IMMUTABLE if iscondensed($val);
    if (islist($val)) {
        my $k = _listindex($key, scalar @$val);
        splice(@$val, $k, 1) if 0 <= $k;
        return $val;
    }
    if (ismap($val)) {
        my $k = strkey($key);
        return $val if $k eq '';
        delete $val->{$k};
        return $val;
    }
    return $val;
}

# Set a property; sentinels SKIP/DELETE handled specially.
sub setprop {
    my ($val, $key, $newval) = @_;
    return $val unless defined $val && ref $val;
    return $val unless iskey($key);
    die S_CONDENSE_IMMUTABLE if iscondensed($val);
    if (is_sentinel($newval)) {
        my ($mark) = _map_keys($newval);
        if ($mark eq '`$SKIP`')   { return $val }
        if ($mark eq '`$DELETE`') { return delprop($val, $key) }
    }
    if (is_none($newval)) { return delprop($val, $key) }
    if (islist($val)) {
        my $k = _listkey($key);
        return $val unless defined $k;
        my $len = scalar @$val;
        if ($k >= 0) {
            # Set or append; an out-of-bounds index clamps to the end (append).
            $k = $len if $k > $len;
            $val->[$k] = $newval;
        }
        else {
            # A negative index prepends.
            unshift @$val, $newval;
        }
        return $val;
    }
    if (ismap($val)) {
        $val->{ _mapkey($key) } = $newval;
        return $val;
    }
    return $val;
}

1;  # End of Voxgig::Struct (more to come).

# ============================================================================
# Insertion-order-preserving JSON parser.
# Needed because Cpanel::JSON::XS / JSON::PP return plain Perl hashes whose
# key order is randomised. Reads the texts JavaScript's JSON.parse reads.
# ============================================================================

package Voxgig::Struct::JsonParser;
use strict;
use warnings;
no warnings 'recursion';

my %ESCAPE = (
    '"' => '"',    '\\' => '\\',   '/' => '/',    'b' => "\x08",
    'f' => "\x0C", 'n'  => "\x0A", 'r' => "\x0D", 't' => "\x09",
);

# Every match is anchored at \G and consumes at least one character. Reading
# by substr, or by pos(), costs time in the offset when the text is UTF-8.
sub parse {
    my ($text) = @_;
    $text = '' unless defined $text;
    pos($text) = 0;
    my $v = _value(\$text);
    $text =~ /\G[ \t\n\r]+/gc;
    _fail(\$text, 'trailing data') if pos($text) < length($text);
    return $v;
}

sub _fail {
    my ($r, $what) = @_;
    my $at = pos($$r) // 0;
    die "JSON: $what at pos $at";
}

sub _value {
    my ($r) = @_;
    $$r =~ /\G[ \t\n\r]+/gc;
    return _string($r) if $$r =~ /\G"/gc;
    return _object($r) if $$r =~ /\G\{/gc;
    return _array($r)  if $$r =~ /\G\[/gc;
    if ($$r =~ /\G(-?(?:0|[1-9][0-9]*))((?:\.[0-9]+)?(?:[eE][+\-]?[0-9]+)?)/gc) {
        return _number($1, $2);
    }
    return $Voxgig::Struct::JTRUE  if $$r =~ /\Gtrue/gc;
    return $Voxgig::Struct::JFALSE if $$r =~ /\Gfalse/gc;
    return $Voxgig::Struct::JNULL  if $$r =~ /\Gnull/gc;
    _fail($r, (pos($$r) // 0) < length($$r) ? 'unexpected character' : 'unexpected end of text');
}

sub _object {
    my ($r) = @_;
    my %h;
    tie %h, 'Voxgig::Struct::OrderedHash';
    $$r =~ /\G[ \t\n\r]+/gc;
    return \%h if $$r =~ /\G\}/gc;
    while (1) {
        $$r =~ /\G[ \t\n\r]+/gc;
        _fail($r, 'expected string key') unless $$r =~ /\G"/gc;
        my $k = _string($r);
        $$r =~ /\G[ \t\n\r]+/gc;
        _fail($r, 'expected :') unless $$r =~ /\G:/gc;
        my $v = _value($r);
        $h{$k} = $v;
        $$r =~ /\G[ \t\n\r]+/gc;
        next if $$r =~ /\G,/gc;
        last if $$r =~ /\G\}/gc;
        _fail($r, 'expected , or }');
    }
    return \%h;
}

sub _array {
    my ($r) = @_;
    my @a;
    $$r =~ /\G[ \t\n\r]+/gc;
    return \@a if $$r =~ /\G\]/gc;
    while (1) {
        my $v = _value($r);
        push @a, $v;
        $$r =~ /\G[ \t\n\r]+/gc;
        next if $$r =~ /\G,/gc;
        last if $$r =~ /\G\]/gc;
        _fail($r, 'expected , or ]');
    }
    return \@a;
}

sub _string {
    my ($r) = @_;
    if ($$r =~ /\G([^"\\\x00-\x1f]*+)"/gc) {
        my $plain = $1;
        return $plain;
    }
    my $out = '';
    while (1) {
        $out .= $1 if $$r =~ /\G([^"\\\x00-\x1f]+)/gc;
        return $out if $$r =~ /\G"/gc;
        if ($$r =~ /\G\\(["\\\/bfnrt])/gc) {
            $out .= $ESCAPE{$1};
            next;
        }
        if ($$r =~ /\G\\u([0-9a-fA-F]{4})/gc) {
            my $unit = hex($1);
            if ($unit >= 0xD800 && $unit <= 0xDBFF && $$r =~ /\G\\u([dD][c-fC-F][0-9a-fA-F]{2})/gc) {
                $unit = 0x10000 + (($unit - 0xD800) << 10) + (hex($1) - 0xDC00);
            }
            $out .= chr($unit);
            next;
        }
        my $at = pos($$r) // 0;
        _fail($r, 'unterminated string') if $at >= length($$r);
        _fail($r, substr($$r, $at, 1) eq '\\' ? 'bad escape' : 'control character in string');
    }
}

# Force the SV to be IOK or NOK so callers can distinguish from a string.
sub _number {
    my ($whole, $rest) = @_;
    if ($rest ne '') {
        my $n = 0 + ($whole . $rest);
        $n += 0;
        return $n;
    }
    my $n = int($whole);
    $n += 0;
    return $n;
}

package Voxgig::Struct;

sub parse_json {
    my ($text) = @_;
    return Voxgig::Struct::JsonParser::parse($text);
}

# ============================================================================
# Walk: recursive descent with before/after callbacks and depth control.
# ============================================================================

sub walk {
    my ($val, $before, $after, $maxdepth) = @_;
    # Canonical: `maxdepth = null != maxdepth && 0 <= maxdepth ? maxdepth :
    # MAXDEPTH`. A NEGATIVE maxdepth is not "stop immediately" - it falls back
    # to the default, so walk(val, before, after, -1) is a full walk. Taking
    # the negative literally made `$depth >= $maxdepth` true at the root and
    # returned before descending at all.
    $maxdepth =
      ( defined $maxdepth && looks_like_number($maxdepth) && 0 <= $maxdepth )
      ? $maxdepth
      : MAXDEPTH;
    return _walk_inner($val, undef, undef, [], $before, $after, $maxdepth, 0);
}

sub _walk_inner {
    my ($val, $key, $parent, $path, $before, $after, $maxdepth, $depth) = @_;
    if (defined $before) {
        $val = $before->($key, $val, $parent, $path);
    }
    if ($depth >= $maxdepth) {
        return $val;
    }
    if (islist($val)) {
        for (my $i = 0; $i < @$val; $i++) {
            my $sub_path = [ @$path, "$i" ];
            $val->[$i] = _walk_inner($val->[$i], "$i", $val, $sub_path, $before, $after, $maxdepth, $depth + 1);
        }
    }
    elsif (ismap($val)) {
        for my $k (_map_keys($val)) {
            my $sub_path = [ @$path, "$k" ];
            $val->{$k} = _walk_inner($val->{$k}, $k, $val, $sub_path, $before, $after, $maxdepth, $depth + 1);
        }
    }
    if (defined $after) {
        $val = $after->($key, $val, $parent, $path);
    }
    return $val;
}

# ============================================================================
# Merge: deep merge of a list of nodes. Later wins; nodes deep-merge,
# scalars overwrite. With $depth=1, only top-level merges.
# ============================================================================

sub merge {
    my ($vals, $depth) = @_;
    return $vals unless islist($vals);
    return unless @$vals;
    return $vals->[0] if @$vals == 1;

    # Canonical clamps the depth at zero (`slice(maxdepth ?? MAXDEPTH, 0)`),
    # so a negative depth is the same as zero rather than a smaller-than-zero
    # depth that merges nothing and leaves the FIRST element standing.
    my $md =
      ( defined $depth && looks_like_number($depth) )
      ? ( $depth < 0 ? 0 : $depth )
      : MAXDEPTH;

    my $out = $vals->[0];
    for (my $i = 1; $i < @$vals; $i++) {
        $out = _merge_pair($out, $vals->[$i], $md, 0, {});
    }

    # Depth zero means nothing merges, and canonical answers the LAST element
    # rather than the first - emptied when it is a container, because an
    # unmerged container carries no keys anyone asked for.
    if (0 == $md) {
        $out = getelem($vals, -1);
        $out = islist($out) ? [] : ismap($out) ? _mkmap() : $out;
    }

    return $out;
}

# A blessed array is still a list, as an Array subclass is in typescript.
sub _isinstance {
    my ($val) = @_;
    return blessed($val) && !islist($val) ? 1 : 0;
}

sub _merge_pair {
    my ($a, $b, $maxdepth, $depth, $path) = @_;
    return $b unless isnode($b);
    if ($depth >= $maxdepth) { return $b }
    my $rb    = refaddr($b);
    my $fresh = 0;
    # A blessed hash is a class instance, so it and a plain map differ in kind
    # as a list and a map do.
    if (   !isnode($a)
        || islist($a) != islist($b)
        || _isinstance($a) != _isinstance($b) )
    {
        # The override wins: a plain node is copied, so no later merge writes
        # into it. A class instance is kept as is.
        return $b if _isinstance($b);

        # An override that refers back to itself, as clone makes of such an
        # object, closes on the copy already under way for that node.
        my $copy = $path->{"c$rb"};
        return $copy if defined $copy;

        $a     = islist($b) ? _mklist() : _mkmap();
        $fresh = 1;
    }
    elsif ( $path->{ refaddr($a) . ":$rb" } ) {
        # Already being merged into this same node further up.
        return $a;
    }
    local $path->{"c$rb"} = $a if $fresh;
    local $path->{ refaddr($a) . ":$rb" } = 1;
    if (islist($a)) {
        for (my $i = 0; $i < @$b; $i++) {
            $a->[$i] = _merge_pair($a->[$i], $b->[$i], $maxdepth, $depth + 1, $path);
        }
        return $a;
    }
    # Map.
    for my $k (_map_keys($b)) {
        $a->{$k} = _merge_pair($a->{$k}, $b->{$k}, $maxdepth, $depth + 1, $path);
    }
    return $a;
}

# ============================================================================
# setpath: descend a dotted path and set a leaf value (creating maps/lists).
# ============================================================================

sub setpath {
    my ($store, $path_in, $val, $injdef) = @_;

    # Same contract as setprop/delprop: a condensed store is immutable.
    die S_CONDENSE_IMMUTABLE if iscondensed($store);

    # Coerce the path into a parts list via typify, matching canonical:
    # a list path is used as-is, a string path is dot-split, a number path
    # becomes a single-element list; anything else returns NONE.
    my $ptype = typify($path_in);
    my @parts;
    if ($ptype & T_list) {
        @parts = @$path_in;
    }
    elsif ($ptype & T_string) {
        @parts = split /\./, "$path_in", -1;
    }
    elsif ($ptype & T_number) {
        @parts = ($path_in);
    }
    else {
        return NONE();
    }

    my $base = getprop($injdef, S_base);
    my $numparts = scalar @parts;
    # parent = store[base] (defaulting to store), the node we descend from.
    my $parent = getprop($store, $base, $store);

    for (my $i = 0; $i < $numparts - 1; $i++) {
        my $part_key = getelem(\@parts, $i);
        my $next_parent = getprop($parent, $part_key);
        if (!isnode($next_parent)) {
            # A list part is created only when the NEXT path part is a real
            # number; a string-digit (e.g. "0" from a dotted path) makes a map.
            my $nexttype = typify(getelem(\@parts, $i + 1));
            $next_parent = ($nexttype & T_number) ? [] : _mkmap();
            setprop($parent, $part_key, $next_parent);
        }
        $parent = $next_parent;
    }

    # setprop already routes a DELETE sentinel (and NONE) to delprop, matching
    # canonical's `DELETE === val ? delprop(...) : setprop(...)`.
    my $last = getelem(\@parts, -1);
    setprop($parent, $last, $val);

    # Return the leaf key's PARENT node (canonical), not the whole store.
    return $parent;
}

# ============================================================================
# getpath: descend a dotted path with optional injection context.
# Supports ancestor traversal via consecutive dots (".." = parent of parent).
# Absolute paths starting with a top-level key; relative paths starting with
# "." use the injection's dparent.
# ============================================================================

sub getpath {
    my ($store, $path_in, $inj) = @_;

    # Coerce path into a parts list. Anything else returns NONE, as does a
    # list holding a part that is neither a string nor a number.
    my @parts;
    if (islist($path_in)) {
        for my $part (@$path_in) {
            my $k = _mapkey($part);
            return NONE() unless defined $k;
            push @parts, $k;
        }
    }
    elsif (defined $path_in && !ref($path_in) && !is_jbool($path_in) && !is_jnull($path_in)) {
        if (_is_number_sv($path_in)) {
            @parts = (_mapkey($path_in));
        }
        elsif ("$path_in" eq '') {
            @parts = ('');
        }
        else {
            @parts = split /\./, "$path_in", -1;
        }
    }
    else {
        return NONE();
    }

    # A condensed store answers a path as the node it was built from does,
    # touching only the nodes on the path. A base changes what the path
    # resolves against, so then it is expanded instead.
    if (iscondensed($store)) {
        if (!defined $inj || is_none(getprop($inj, S_base))) {
            my $at = _condense_resolve($store, $store->{ S_condroot() }, \@parts);
            my $found = 0 > $at ? NONE() : _condense_materialise($store, $at);
            # Group A: a stored null reads as absent, as getprop has it.
            return is_jnull($found) ? NONE() : $found;
        }
        $store = expand($store);
    }

    my $val = $store;
    my $base = defined $inj ? $inj->{base} : undef;
    my $src = defined $base ? getprop($store, $base, $store) : $store;
    my $numparts = scalar @parts;
    my $dparent = defined $inj ? $inj->{dparent} : undef;

    if (!defined $path_in || !defined $store
        || ($numparts == 1 && $parts[0] eq S_MT))
    {
        $val = $src;
    }
    elsif ($numparts > 0) {
        # Single-part lookup may hit a function.
        if ($numparts == 1) {
            $val = getprop($store, $parts[0]);
        }
        if (!isfunc($val)) {
            $val = $src;
            # Meta-path syntax on first part.
            if (defined $inj && $inj->{meta} && $parts[0] =~ $R_META_PATH) {
                my ($name, $sym, $rest) = ($1, $2, $3);
                $val = getprop($inj->{meta}, $name);
                $parts[0] = $rest;
            }
            my $dpath = defined $inj ? $inj->{dpath} : undef;
            for (my $pI = 0; defined $val && !is_none($val) && $pI < $numparts; $pI++) {
                my $part = $parts[$pI];
                if (defined $inj && defined $part && $part eq S_DKEY) {
                    $part = $inj->{key};
                }
                elsif (defined $inj && defined $part && index($part, '$GET:') == 0) {
                    my $sub = substr($part, 5, length($part) - 6);
                    $part = stringify(getpath($src, $sub));
                }
                elsif (defined $inj && defined $part && index($part, '$REF:') == 0) {
                    my $sub = substr($part, 5, length($part) - 6);
                    $part = stringify(getpath(getprop($store, S_DSPEC), $sub));
                }
                elsif (defined $inj && defined $part && index($part, '$META:') == 0) {
                    my $sub = substr($part, 6, length($part) - 7);
                    $part = stringify(getpath($inj->{meta}, $sub));
                }
                $part = '' unless defined $part;
                # $$ escapes $ (skip the regex for the common no-'$$' segment)
                $part =~ s/\$\$/\$/g if index($part, '$$') >= 0;
                if ($part eq S_MT) {
                    my $ascends = 0;
                    while ($pI + 1 < $numparts && $parts[$pI + 1] eq S_MT) {
                        $ascends++;
                        $pI++;
                    }
                    if (defined $inj && $ascends > 0) {
                        $ascends-- if $pI == $#parts;
                        if ($ascends == 0) { $val = $dparent }
                        else {
                            my @dp = islist($dpath) ? @$dpath : ();
                            my $cut = @dp - $ascends;
                            $cut = 0 if $cut < 0;
                            my @full = @dp[0 .. $cut - 1];
                            push @full, @parts[$pI + 1 .. $#parts] if $pI + 1 <= $#parts;
                            if ($ascends <= scalar @dp) {
                                $val = getpath($store, \@full);
                            }
                            else { $val = NONE() }
                            last;
                        }
                    }
                    else {
                        $val = $dparent;
                    }
                }
                else {
                    $val = getprop($val, $part);
                }
            }
        }
    }

    # Optional handler callback.
    if (defined $inj && defined $inj->{handler} && isfunc($inj->{handler})) {
        my $ref = pathify($path_in);
        $val = $inj->{handler}->($inj, $val, $ref, $store);
    }
    return $val;
}

# ============================================================================
# Injection — recursive state for inject / transform / validate / select.
# Modelled as a plain hashref (not a Perl class) to keep the port lean; the
# canonical TS Injection methods (`child`, `descend`, `setval`) appear as
# helper functions that take the inj hashref as their first argument.
# ============================================================================

# Construct a root Injection bound to a value and its synthetic parent.
sub _new_injection {
    my ($val, $parent) = @_;
    my $meta = _mkmap();
    $meta->{'__d'} = 0;
    return {
        mode    => M_VAL,
        full    => 0,
        named   => 0,
        keyI    => 0,
        keys    => [S_DTOP],
        key     => S_DTOP,
        val     => $val,
        parent  => $parent,
        path    => [S_DTOP],
        nodes   => [$parent],
        handler => \&_injecthandler,
        errs    => [],
        meta    => $meta,
        dparent => $NONE,
        dpath   => [S_DTOP],
        base    => S_DTOP,
    };
}

# child(keyI, keys): build a child injection for the next descent step.
sub _inj_child {
    my ($inj, $keyI, $keys) = @_;
    my $key  = strkey($keys->[$keyI]);
    my $val  = $inj->{val};
    my $cinj = _new_injection(getprop($val, $key), $val);
    $cinj->{keyI} = $keyI;
    $cinj->{keys} = $keys;
    $cinj->{key}  = $key;
    $cinj->{path}  = [ @{ $inj->{path} || [] }, $key ];
    $cinj->{nodes} = [ @{ $inj->{nodes} || [] }, $val ];
    $cinj->{mode}    = $inj->{mode};
    $cinj->{handler} = $inj->{handler};
    $cinj->{modify}  = $inj->{modify};
    $cinj->{base}    = $inj->{base};
    $cinj->{meta}    = $inj->{meta};
    $cinj->{errs}    = $inj->{errs};
    $cinj->{prior}   = $inj;
    $cinj->{dpath}   = [ @{ $inj->{dpath} || [] } ];
    $cinj->{dparent} = $inj->{dparent};
    return $cinj;
}

# descend(): step into the current node. dparent walks down by parentkey,
# dpath grows or contracts past synthetic $:KEY markers (TS canonical).
sub _inj_descend {
    my ($inj) = @_;
    $inj->{meta}{'__d'} = ($inj->{meta}{'__d'} // 0) + 1;
    my $parentkey;
    my $plen = scalar @{ $inj->{path} || [] };
    if ($plen >= 2) { $parentkey = $inj->{path}[ $plen - 2 ] }
    if (is_none($inj->{dparent})) {
        # No data: still grow dpath so relative paths line up with path.
        if (defined $inj->{dpath} && scalar(@{ $inj->{dpath} }) > 1 && defined $parentkey) {
            push @{ $inj->{dpath} }, $parentkey;
        }
    }
    elsif (defined $parentkey) {
        $inj->{dparent} = getprop($inj->{dparent}, $parentkey);
        my $last = (scalar @{ $inj->{dpath} || [] }) > 0
            ? $inj->{dpath}[ scalar(@{ $inj->{dpath} }) - 1 ]
            : '';
        if (defined $last && $last eq '$:' . $parentkey) {
            pop @{ $inj->{dpath} };
        }
        else {
            push @{ $inj->{dpath} }, $parentkey;
        }
    }
    return $inj->{dparent};
}

# setval(val, ancestor?): write a value into the parent (or a higher
# ancestor when ancestor>=2). NONE / SKIP / DELETE delete the slot.
sub _inj_setval {
    my ($inj, $val, $ancestor) = @_;
    my $target;
    my $tkey;
    if (!defined $ancestor || $ancestor < 2) {
        $target = $inj->{parent};
        $tkey   = $inj->{key};
    }
    else {
        my $nlen = scalar @{ $inj->{nodes} || [] };
        my $plen = scalar @{ $inj->{path}  || [] };
        return $inj->{parent} if $ancestor > $nlen || $ancestor > $plen;
        $target = $inj->{nodes}[ $nlen - $ancestor ];
        $tkey   = $inj->{path}[  $plen - $ancestor ];
    }
    if (!is_none($val)) { setprop($target, $tkey, $val) }
    elsif ((!defined $ancestor || $ancestor < 2) && islist($target)) {
        # A list keeps the removed slot as a hole until inject's loop ends;
        # setprop ignores SKIP, so the hole is written directly.
        my $k = _listkey($tkey);
        $target->[$k] = $SKIP if defined $k && $k >= 0 && $k < @$target;
    }
    else { delprop($target, $tkey) }
    return $target;
}

# Default inject handler: if the resolved value is a function and the
# reference looks like a `$NAME` command, invoke it; otherwise return val.
sub _injecthandler {
    my ($inj, $val, $ref, $store) = @_;
    my $iscmd = isfunc($val) && (is_none($ref) || (defined $ref && index($ref, S_DS) == 0));
    if ($iscmd) {
        return $val->($inj, $val, $ref, $store);
    }
    elsif ($inj->{mode} == M_VAL && $inj->{full}) {
        _inj_setval($inj, $val);
    }
    return $val;
}

# Resolve a string scalar that may contain backtick injection refs.
# Returns the resolved value (full injection) or the substituted string
# (partial injection). Mirrors TS _injectstr.
sub _injectstr {
    my ($val, $store, $inj) = @_;
    return '' unless defined $val && !ref($val);
    return '' if $val eq '';
    # Full injection: pattern is `($NAME or [^`]*)[0-9]*`. The optional
    # trailing digits are part of the *match* but NOT part of m[1] —
    # they're an ordering suffix on $NAME commands only.
    my ($pathref) = _injectfull($val);
    if (defined $pathref) {
        $inj->{full} = 1 if defined $inj;
        if (length($pathref) > 3) {
            $pathref =~ s/\$BT/`/g;
            $pathref =~ s/\$DS/\$/g;
        }
        return getpath($store, $pathref, $inj);
    }
    return $val if index($val, '`') == -1;
    $inj->{full} = 0 if defined $inj;
    my $out = $val;
    $out =~ s{`([^`]+)`}{
        my $ref = $1;
        if (length($ref) > 3) {
            $ref =~ s/\$BT/`/g;
            $ref =~ s/\$DS/\$/g;
        }
        $inj->{full} = 0 if defined $inj;
        my $found = getpath($store, $ref, $inj);
        if (is_none($found))                            { '' }
        elsif (!ref $found && _is_string_sv($found))    { $found }
        elsif (is_jnull($found))                        { 'null' }
        elsif (is_jbool($found))                        { $$found ? 'true' : 'false' }
        elsif (isnode($found))                          { _stringify_inner($found, 0, {}) }
        elsif (!ref $found && _is_number_sv($found))    { _format_number($found) }
        else                                             { stringify($found) }
    }ge;
    if (defined $inj && isfunc($inj->{handler})) {
        $inj->{full} = 1;
        $out = $inj->{handler}->($inj, $out, $val, $store);
    }
    return $out;
}

# Recursive inject. Walks $val, performing 3-phase key injection on each
# child of a node, or full / partial string injection on a scalar.
sub inject {
    my ($val, $store, $injdef) = @_;
    my $inj;
    if (!defined $injdef || !defined $injdef->{mode}) {
        my $vp = _mkmap();
        $vp->{ S_DTOP() } = $val;
        $inj = _new_injection($val, $vp);
        $inj->{dparent} = $store;
        $inj->{errs}    = getprop($store, S_DERRS, []);
        $inj->{meta}{'__d'} = 0;
        if (defined $injdef) {
            $inj->{modify}  = $injdef->{modify}  if defined $injdef->{modify};
            $inj->{extra}   = $injdef->{extra}   if defined $injdef->{extra};
            $inj->{meta}    = $injdef->{meta}    if defined $injdef->{meta};
            $inj->{handler} = $injdef->{handler} if defined $injdef->{handler};
        }
    }
    else {
        $inj = $injdef;
    }
    _inj_descend($inj);

    $inj->{named} = 0;

    if (isnode($val)) {
        my @nodekeys;
        if (ismap($val)) {
            my @rawk = _map_keys($val);
            my @raw  = sort @rawk;
            my @plain   = grep { index($_, '`$') < 0 } @raw;
            my @cmd     = grep { index($_, '`$') >= 0 } @raw;
            @nodekeys = (@plain, @cmd);
            $inj->{named} = @plain ? 1 : 0;
        }
        else {
            @nodekeys = map { "$_" } 0 .. $#$val;
        }
        my $nkI = 0;
        while ($nkI < scalar @nodekeys) {
            my $childinj = _inj_child($inj, $nkI, [@nodekeys]);
            my $nodekey  = $childinj->{key};
            $childinj->{mode} = M_KEYPRE;
            my $prekey = _injectstr($nodekey, $store, $childinj);
            $nkI = $childinj->{keyI};
            @nodekeys = @{ $childinj->{keys} };
            if (!is_none($prekey)) {
                $childinj->{val}  = getprop($val, $prekey);
                $childinj->{mode} = M_VAL;
                inject($childinj->{val}, $store, $childinj);
                $nkI = $childinj->{keyI};
                @nodekeys = @{ $childinj->{keys} };
                $childinj->{mode} = M_KEYPOST;
                _injectstr($nodekey, $store, $childinj);
                $nkI = $childinj->{keyI};
                @nodekeys = @{ $childinj->{keys} };
            }
            $nkI++;
        }
        @$val = grep { !(ref $_ && refaddr($_) == refaddr($SKIP)) } @$val if islist($val);
    }
    elsif (defined $val && !ref($val) && _is_string_sv($val)) {
        $inj->{mode} = M_VAL;
        $val = _injectstr($val, $store, $inj);
        if (!(is_sentinel($val) && (_map_keys($val))[0] eq '`$SKIP`')) {
            _inj_setval($inj, $val);
        }
    }

    if ($inj->{modify} && !(is_sentinel($val) && (_map_keys($val))[0] eq '`$SKIP`')) {
        my $mkey = $inj->{key};
        my $mparent = $inj->{parent};
        my $mval = getprop($mparent, $mkey);
        $mval = NONE() if ref $mval && refaddr($mval) == refaddr($SKIP);
        $inj->{modify}->($mval, $mkey, $mparent, $inj, $store);
    }

    $inj->{val} = $val;
    return _lookup($inj->{parent}, S_DTOP);
}

# ============================================================================
# Builder helpers: jm = JSON-map literal, jt = JSON-list literal.
# Both produce insertion-ordered map / list structures from Perl args.
# ============================================================================

sub jm {
    my $m = _mkmap();
    for (my $i = 0; $i < @_; $i += 2) {
        my $k = $_[$i];
        my $v = $_[ $i + 1 ];
        $m->{$k} = $v;
    }
    return $m;
}

sub jt {
    return [@_];
}

# ============================================================================
# checkPlacement / injectorArgs / injectChild — helpers used by custom
# injectors (mirrors TS exports).
# ============================================================================

# Placement names for error messages (a key-mode is "key", value-mode "value").
our %PLACEMENT = (
    M_VAL()     => 'value',
    M_KEYPRE()  => S_key,
    M_KEYPOST() => S_key,
);

sub checkPlacement {
    my ($modes, $name, $parent_types, $inj) = @_;
    # modes can be a single mode bitmask. parent_types is a type-flag mask.
    if (!($inj->{mode} & $modes)) {
        push @{ $inj->{errs} }, '$' . $name . ': invalid placement as '
            . ($PLACEMENT{ $inj->{mode} } // 'unknown') . ', expected: '
            . CORE::join(',', map { $PLACEMENT{$_} // '?' } grep { $modes & $_ } (M_KEYPRE, M_KEYPOST, M_VAL))
            . '.';
        return 0;
    }
    if ($parent_types) {
        my $ptype = typify($inj->{parent});
        if (!($ptype & $parent_types)) {
            push @{ $inj->{errs} }, '$' . $name . ': invalid placement in parent '
                . typename($ptype) . ', expected: ' . typename($parent_types) . '.';
            return 0;
        }
    }
    return 1;
}

sub injectorArgs {
    my ($types, $args) = @_;
    my @given = islist($args) ? @$args : ();
    my @out;
    for (my $i = 0; $i < @$types; $i++) {
        my $expected = $types->[$i];
        my $arg = $i < @given ? $given[$i] : NONE();
        my $atype = typify($arg);
        if ($expected != T_any && !($atype & $expected)) {
            return (
                'invalid argument: ' . stringify($arg, 22) . ' (' . typename($atype)
                    . ' at position ' . ($i + 1) . ') is not of type: ' . typename($expected) . '.',
                @given,
            );
        }
        push @out, $arg;
    }
    return (NONE(), @out);
}

sub injectChild {
    my ($child, $store, $inj) = @_;
    my $cinj = $inj;
    if (defined $inj->{prior}) {
        if (defined $inj->{prior}{prior}) {
            $cinj = _inj_child($inj->{prior}{prior}, $inj->{prior}{keyI}, $inj->{prior}{keys});
            $cinj->{val} = $child;
            setprop($cinj->{parent}, $inj->{prior}{key}, $child);
        }
        else {
            $cinj = _inj_child($inj->{prior}, $inj->{keyI}, $inj->{keys});
            $cinj->{val} = $child;
            setprop($cinj->{parent}, $inj->{key}, $child);
        }
    }
    inject($child, $store, $cinj);
    return $cinj;
}

# ============================================================================
# Transform commands (11)
# ============================================================================

sub transform_DELETE {
    my ($inj) = @_;
    _inj_setval($inj, NONE());
    return NONE();
}

sub transform_COPY {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() unless checkPlacement(M_VAL, 'COPY', T_any, $inj);
    my $out = _lookup($inj->{dparent}, $inj->{key});
    _inj_setval($inj, $out);
    return $out;
}

sub transform_KEY {
    my ($inj) = @_;
    return NONE() if $inj->{mode} != M_VAL;
    my $parent = $inj->{parent};
    my $keyspec = _lookup($parent, S_BKEY);
    if (!is_none($keyspec)) {
        delprop($parent, S_BKEY);
        return getprop($inj->{dparent}, $keyspec);
    }
    my $anno = _lookup($parent, S_BANNO);
    my $k = _lookup($anno, S_KEY);
    if (!is_none($k)) { return $k }
    return getelem($inj->{path}, -2);
}

sub transform_META {
    my ($inj) = @_;
    delprop($inj->{parent}, S_DMETA);
    return NONE();
}

sub transform_ANNO {
    my ($inj) = @_;
    delprop($inj->{parent}, S_BANNO);
    return NONE();
}

sub transform_MERGE {
    my ($inj) = @_;
    my $mode   = $inj->{mode};
    my $key    = $inj->{key};
    my $parent = $inj->{parent};
    my $out    = NONE();
    if ($mode == M_KEYPRE)  { $out = $key }
    elsif ($mode == M_KEYPOST) {
        $out = $key;
        my $args = getprop($parent, $key);
        $args = islist($args) ? $args : [$args];
        _inj_setval($inj, NONE());
        my $merge_list = flatten([[$parent], $args, [clone($parent)]]);
        merge($merge_list);
    }
    return $out;
}

sub transform_EACH {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() unless checkPlacement(M_VAL, 'EACH', T_list, $inj);
    slice($inj->{keys}, 0, 1, 1);
    my $rest = slice($inj->{parent}, 1);
    my ($err, $srcpath, $child) = injectorArgs([T_string, T_any], $rest);
    if (!is_none($err)) {
        push @{ $inj->{errs} }, '$EACH: ' . $err;
        return NONE();
    }
    my $srcstore = getprop($store, $inj->{base}, $store);
    my $src = getpath($srcstore, $srcpath, $inj);
    my $srctype = typify($src);
    my $tcur = [];
    my $tval = [];
    my $tkey = getelem($inj->{path}, -2);
    my $target = getelem(
        $inj->{nodes}, -2,
        sub { getelem($inj->{nodes}, -1) },
    );
    if ($srctype & T_list) {
        $tval = items($src, sub { clone($child) });
    }
    elsif ($srctype & T_map) {
        $tval = items($src, sub {
            my ($pair) = @_;
            my $ann = _mkmap();
            $ann->{ S_BANNO() } = jm('KEY', $pair->[0]);
            merge([clone($child), $ann], 1);
        });
    }
    my $rval = [];
    if (size($tval) > 0) {
        $tcur = (!defined $src || is_none($src)) ? NONE() : items($src, sub { $_[0]->[1] });
        my $ckey = getelem($inj->{path}, -2);
        my $tpath = slice($inj->{path}, -1);
        my $dpath = flatten([S_DTOP, [split /\./, "$srcpath", -1], '$:' . $ckey]);
        my $tcurmap = jm($ckey, $tcur);
        if (size($tpath) > 1) {
            my $pkey = getelem($inj->{path}, -3, S_DTOP);
            $tcurmap = jm($pkey, $tcurmap);
            push @$dpath, '$:' . $pkey;
        }
        my $tinj = _inj_child($inj, 0, [$ckey]);
        $tinj->{path} = $tpath;
        $tinj->{nodes} = slice($inj->{nodes}, -1);
        $tinj->{parent} = getelem($tinj->{nodes}, -1);
        setprop($tinj->{parent}, $ckey, $tval);
        $tinj->{val} = $tval;
        $tinj->{dpath} = $dpath;
        $tinj->{dparent} = $tcurmap;
        inject($tval, $store, $tinj);
        $rval = $tinj->{val};
    }
    setprop($target, $tkey, $rval);
    return getelem($rval, 0);
}

sub transform_PACK {
    my ($inj, $val, $ref, $store) = @_;
    my $key    = $inj->{key};
    my $path   = $inj->{path};
    my $parent = $inj->{parent};
    my $nodes  = $inj->{nodes};
    return NONE() unless checkPlacement(M_KEYPRE, 'PACK', T_map, $inj);
    my $args = getprop($parent, $key);
    my ($err, $srcpath, $origchildspec) = injectorArgs([T_string, T_any], $args);
    if (!is_none($err)) {
        push @{ $inj->{errs} }, '$PACK: ' . $err;
        return NONE();
    }
    my $tkey = getelem($path, -2);
    my $pathsize = size($path);
    my $target = getelem(
        $nodes, $pathsize - 2,
        sub { getelem($nodes, $pathsize - 1) },
    );
    my $srcstore = getprop($store, $inj->{base}, $store);
    my $src = getpath($srcstore, $srcpath, $inj);
    if (!islist($src)) {
        if (ismap($src)) {
            $src = items($src, sub {
                my ($item) = @_;
                setprop($item->[1], S_BANNO, jm('KEY', $item->[0]));
                $item->[1];
            });
        }
        else { $src = NONE() }
    }
    return NONE() if is_none($src) || !defined $src;
    my $keypath = getprop($origchildspec, S_BKEY);
    my $childspec = delprop($origchildspec, S_BKEY);
    my $child = getprop($childspec, S_BVAL, $childspec);
    my $tval = _mkmap();
    items($src, sub {
        my ($item) = @_;
        my ($srckey, $srcnode) = ($item->[0], $item->[1]);
        my $kk = $srckey;
        if (!is_none($keypath)) {
            if (index($keypath, '`') == 0) {
                my $tmap = jm( S_DTOP, $srcnode );
                my $mstore = merge([_mkmap(), $store, $tmap], 1);
                $kk = inject($keypath, $mstore);
            }
            else {
                $kk = getpath($srcnode, $keypath, $inj);
            }
        }
        my $tchild = clone($child);
        setprop($tval, $kk, $tchild);
        my $anno = getprop($srcnode, S_BANNO);
        if (is_none($anno)) { delprop($tchild, S_BANNO) }
        else                { setprop($tchild, S_BANNO, $anno) }
    });
    my $rval = _mkmap();
    if (!isempty($tval)) {
        my $tsrc = _mkmap();
        for (my $i = 0; $i < @$src; $i++) {
            my $n = $src->[$i];
            my $kn;
            if (is_none($keypath)) { $kn = $i }
            elsif (index($keypath, '`') == 0) {
                my $tmap = jm( S_DTOP, $n );
                my $mstore = merge([_mkmap(), $store, $tmap], 1);
                $kn = inject($keypath, $mstore);
            }
            else { $kn = getpath($n, $keypath, $inj) }
            setprop($tsrc, $kn, $n);
        }
        my $tpath = slice($inj->{path}, -1);
        my $ckey = getelem($inj->{path}, -2);
        my $dpath = flatten([S_DTOP, [split /\./, "$srcpath", -1], '$:' . $ckey]);
        my $tcur = jm($ckey, $tsrc);
        if (size($tpath) > 1) {
            my $pkey = getelem($inj->{path}, -3, S_DTOP);
            $tcur = jm($pkey, $tcur);
            push @$dpath, '$:' . $pkey;
        }
        my $tinj = _inj_child($inj, 0, [$ckey]);
        $tinj->{path} = $tpath;
        $tinj->{nodes} = slice($inj->{nodes}, -1);
        $tinj->{parent} = getelem($tinj->{nodes}, -1);
        $tinj->{val} = $tval;
        $tinj->{dpath} = $dpath;
        $tinj->{dparent} = $tcur;
        inject($tval, $store, $tinj);
        $rval = $tinj->{val};
    }
    setprop($target, $tkey, $rval);
    return NONE();
}

# Equal as JavaScript's includes has it: a scalar by value, a reference by identity.
sub _samepath {
    my ($x, $y) = @_;
    return !defined $y unless defined $x;
    return 0 unless defined $y;
    return ref($x) || ref($y) ? ref($x) && ref($y) && refaddr($x) == refaddr($y) : $x eq $y;
}

sub transform_REF {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() if $inj->{mode} != M_VAL;
    # A relative path starts where this slot is, so .x is a sibling.
    my $refpath = _lookup($inj->{parent}, 1);
    $inj->{keyI} = size($inj->{keys});
    my $specfn = getprop($store, S_DSPEC);
    my $spec = isfunc($specfn) ? $specfn->() : $specfn;
    my $dpath = slice($inj->{path}, 1, -2);
    my $sub_inj = {
        dpath   => $dpath,
        dparent => getpath($spec, $dpath),
        base    => S_DTOP,
        meta    => $inj->{meta},
    };
    my $resolved = getpath($spec, $refpath, $sub_inj);
    # A chain of references that comes back to a path it has named names nothing.
    my @seen = ($refpath);
    my $next = $resolved;
    while (islist($next) && defined $next->[0] && !ref($next->[0]) && $next->[0] eq '`$REF`') {
        my $np = $next->[1];
        if (grep { _samepath($_, $np) } @seen) {
            $resolved = NONE();
            last;
        }
        push @seen, $np;
        $next = getpath($spec, $np, $sub_inj);
    }
    my $hasSubRef = 0;
    if (isnode($resolved)) {
        walk($resolved, sub {
            my ($k, $v) = @_;
            if (defined $v && !ref($v) && $v eq '`$REF`') { $hasSubRef = 1 }
            return $v;
        });
    }
    # A recursive reference stops where the data does.
    my $tval = getpath($store, slice($inj->{path}, -1));
    my $rval = (!$hasSubRef || !is_none($tval)) ? clone($resolved) : NONE();
    # The enclosing loop injects the referenced spec in this list's place, so
    # neither this pass nor this element leaves a value for modify to check.
    my $grandparent = _inj_setval($inj, $rval, 2);
    my $prior = $inj->{prior};
    if ($prior) {
        $prior->{modify} = undef;
        if (islist($grandparent) || !is_none($rval)) {
            $prior->{keyI}--;
        }
    }
    return SKIP();
}

# Text that Number() reads as a number.
our $R_DECIMAL = qr/\A\s*([+-]?(?:Infinity|(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?))\s*\z/;
our $R_RADIX   = qr/\A\s*0(?:([xX][0-9a-fA-F]+|[bB][01]+)|[oO]([0-7]+))\s*\z/;

# cmp in the order of UTF-16 code units, as JavaScript compares text: U+E000 to
# U+FFFF come after every other character.
sub _jscompare {
    my ($x, $y) = @_;
    tr/\x{E000}-\x{FFFF}/\x{110000}-\x{111FFF}/ for $x, $y;
    return $x cmp $y;
}

# Number() over a scalar: NaN where it holds no number.
sub _jsnumber {
    # A copy: numifying the caller's SV would turn its text into a number.
    my ($v) = @_;
    return $$v if is_jbool($v);
    return 0 + $v if _is_number_sv($v);
    return 0 + 'NaN' if !defined $v || (ref $v && !blessed($v));
    $v = "$v";    # An object, a Math::BigFloat say, reads as its text.
    return 0 if $v !~ /\S/;
    return 0 + $1 if $v =~ $R_DECIMAL;
    return 0 + 'NaN' if $v !~ $R_RADIX;
    no warnings qw(overflow portable);
    return oct('0' . ($1 // $2));
}

our %FORMATTER = (
    identity => sub { $_[1] },
    upper    => sub {
        my (undef, $v) = @_;
        return $v if isnode($v);
        return uc _text($v);
    },
    lower    => sub {
        my (undef, $v) = @_;
        return $v if isnode($v);
        return lc _text($v);
    },
    string   => sub {
        my (undef, $v) = @_;
        return $v if isnode($v);
        return _text($v);
    },
    number   => sub {
        my (undef, $v) = @_;
        return $v if isnode($v);
        my $n = _jsnumber($v);
        return $n == $n ? $n : 0;
    },
    integer  => sub {
        my (undef, $v) = @_;
        return $v if isnode($v);
        my $n = _jsnumber($v);
        return $n * 0 == 0 ? int($n) : 0;
    },
    concat   => sub {
        my ($k, $v) = @_;
        if (!defined $k && islist($v)) {
            my $out = '';
            for my $e (@$v) {
                $out .= isnode($e) ? '' : _text($e);
            }
            return $out;
        }
        return $v;
    },
);

sub transform_FORMAT {
    my ($inj, $val, $ref, $store) = @_;
    slice($inj->{keys}, 0, 1, 1);
    return NONE() if $inj->{mode} != M_VAL;
    my $name  = _lookup($inj->{parent}, 1);
    my $child = _lookup($inj->{parent}, 2);
    my $tkey = getelem($inj->{path}, -2);
    my $target = getelem(
        $inj->{nodes}, -2,
        sub { getelem($inj->{nodes}, -1) },
    );
    my $cinj = injectChild($child, $store, $inj);
    my $resolved = $cinj->{val};
    my $formatter = (typify($name) & T_function) ? $name : $FORMATTER{$name // ''};
    if (!defined $formatter) {
        push @{ $inj->{errs} }, '$FORMAT: unknown format: ' . stringify($name) . '.';
        return NONE();
    }
    my $out = walk($resolved, $formatter);
    setprop($target, $tkey, $out);
    return $out;
}

sub transform_APPLY {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() unless checkPlacement(M_VAL, 'APPLY', T_list, $inj);
    my $rest = slice($inj->{parent}, 1);
    my ($err, $apply, $child) = injectorArgs([T_function, T_any], $rest);
    if (!is_none($err)) {
        push @{ $inj->{errs} }, '$APPLY: ' . $err;
        return NONE();
    }
    my $tkey = getelem($inj->{path}, -2);
    my $target = getelem(
        $inj->{nodes}, -2,
        sub { getelem($inj->{nodes}, -1) },
    );
    my $cinj = injectChild($child, $store, $inj);
    my $resolved = $cinj->{val};
    my $out = $apply->($resolved, $store, $cinj);
    setprop($target, $tkey, $out);
    return $out;
}

# ============================================================================
# Transform — top-level wrapper.
# ============================================================================

sub transform {
    my ($data, $spec, $injdef) = @_;
    my $origspec = $spec;
    $spec = clone($origspec);
    my $extra = defined $injdef ? $injdef->{extra} : undef;
    my $collect = defined $injdef && defined $injdef->{errs};
    my $errs = ($injdef && $injdef->{errs}) ? $injdef->{errs} : [];
    my $extraTransforms = _mkmap();
    my $extraData;
    if (defined $extra) {
        $extraData = _mkmap();
        for my $pair (@{ items($extra) }) {
            my ($k, $v) = @$pair;
            if (index($k, S_DS) == 0) {
                $extraTransforms->{$k} = $v;
            }
            else {
                $extraData->{$k} = $v;
            }
        }
    }
    # Without extra data the clone is already a private copy, so no merge.
    my $dataClone = (defined $extraData && !isempty($extraData))
        ? merge([ clone($extraData), clone($data) ])
        : clone($data);
    my $base_store = jm(
        S_DTOP, $dataClone,
        '$SPEC', sub { $origspec },
        '$BT',   sub { S_BT },
        '$DS',   sub { S_DS },
        '$WHEN', sub {
            my @t = gmtime;
            return sprintf('%04d-%02d-%02dT%02d:%02d:%02d.000Z',
                $t[5]+1900, $t[4]+1, $t[3], $t[2], $t[1], $t[0]);
        },
        '$DELETE', \&transform_DELETE,
        '$COPY',   \&transform_COPY,
        '$KEY',    \&transform_KEY,
        '$META',   \&transform_META,
        '$ANNO',   \&transform_ANNO,
        '$MERGE',  \&transform_MERGE,
        '$EACH',   \&transform_EACH,
        '$PACK',   \&transform_PACK,
        '$REF',    \&transform_REF,
        '$FORMAT', \&transform_FORMAT,
        '$APPLY',  \&transform_APPLY,
    );
    my $errs_map = jm(S_DERRS, $errs);
    my $store = merge([$base_store, $extraTransforms, $errs_map], 1);
    my $out = inject($spec, $store, $injdef);
    if (size($errs) > 0 && !$collect) {
        die CORE::join(' | ', map { defined $_ ? "$_" : '' } @$errs);
    }
    return $out;
}

# ============================================================================
# Validate checkers (18)
# ============================================================================

sub _invalid_type_msg {
    my ($path, $needtype, $vt, $v, $whence) = @_;
    # Canonical: `null == v` (null OR undefined) renders as "no value", with no
    # "typename: " prefix. Absent (NONE) and JSON null both count.
    my $novalue = (!defined $v || is_none($v) || is_jnull($v));
    my $vs = $novalue ? 'no value' : stringify($v);
    my $field = (size($path) > 1) ? ('field ' . pathify($path, 1) . ' to be ') : '';
    my $extra = $novalue ? '' : (typename($vt) . S_VIZ);
    return 'Expected ' . $field . $needtype . ', but found ' . $extra . $vs . '.';
}

# Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
our @VALIDATE_NAMES = (
    '$TOP', '$SPEC', '$BT', '$DS', '$WHEN', '$ANNO', '$REF', '$FORMAT', '$APPLY', '$OPEN',
);

# Report each checker the spec names that validate lacks, and each misplaced
# $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
sub _checknames {
    my ($spec, $store, $path, $errs, $last) = @_;
    my $name = _refname($spec);
    if (!is_none($name)) {
        if (_unknownname($name, $store)) {
            push @$errs, 'Unknown validator ' . $name . ' at field ' . pathify($path) . '.';
        }
        elsif ('$REST' eq $name) {
            push @$errs, _restmsg($path, ' must be the last element of an array.');
        }
        return;
    }

    my $head = islist($spec) ? _refname($spec->[0]) : NONE();
    return if !is_none($head) && '$EXACT' eq $head;

    if (!is_none($head) && '$REST' eq $head) {
        if (!$last) {
            push @$errs, _restmsg($path, ' must be the last element of an array.');
        }
        elsif (2 != size($spec)) {
            push @$errs, _restmsg($path, ' must have exactly one spec.');
        }
        _checknames($spec->[1], $store, [ @$path, 1 ], $errs);
        return;
    }

    my $restkey = '`$REST`';
    if (ismap($spec) && !is_none(_lookup($spec, '`$CHILD`'))) {
        if (!is_none(_lookup($spec, $restkey))) {
            push @$errs, _restmsg($path, ' cannot be used with $CHILD.');
        }
        if (!is_none(_lookup($spec, '`$MATCH`'))) {
            push @$errs, 'The $MATCH validator at field ' . pathify($path) . ' cannot be used with $CHILD.';
        }
    }

    my $lastkey = islist($spec) ? strkey(size($spec) - 1) : undef;
    for my $key (@{ keysof($spec) }) {
        _checknames($key, $store, $path, $errs) if ismap($spec) && $restkey ne $key;
        _checknames(_lookup($spec, $key), $store, [ @$path, $key ], $errs,
            defined $lastkey && $lastkey eq $key);
    }
    return;
}

# The name a whole-string reference gives, when it is a checker name in any case.
sub _refname {
    my ($val) = @_;
    return NONE() unless defined $val && !ref($val);
    my ($name) = _injectfull($val);
    return defined $name && uc($name) =~ $R_CHECKER_NAME ? $name : NONE();
}

# R_INJECTION_FULL backtracks quadratically on an unclosed string, so it runs
# only where it matches: the second backtick is the last character.
sub _injectfull {
    my ($val) = @_;
    my $n = length $val;
    return () unless $n > 1 && substr( $val, 0, 1 ) eq '`' && index( $val, '`', 1 ) == $n - 1;
    return $val =~ $R_INJECTION_FULL ? ($1) : ();
}

# Unknown: undefined and upper case, or a defined name in another case. Null disables a name.
sub _unknownname {
    my ($name, $store) = @_;
    my $known = sub {
        my ($n) = @_;
        return 1 if grep { $_ eq $n } @VALIDATE_NAMES;
        my $v = _lookup($store, $n);
        return (defined $v && !is_none($v) && !is_jnull($v)) ? 1 : 0;
    };
    my $upper = uc $name;
    return (!$known->($name) && ($upper eq $name || $known->($upper))) ? 1 : 0;
}

# The data value at a list directive's slot. The directive's own dparent was
# read with getprop, which reports a stored null as absent.
sub _slotval {
    my ($inj) = @_;
    my $prior = $inj->{prior};
    return defined $prior ? _lookup($prior->{dparent}, $prior->{key}) : $inj->{dparent};
}

# JSON equality: numbers by value, lists in order, maps by key in any order.
# A pair already being compared further up is equal there: a copy of a cyclic
# record (validate compares one with the record select tagged) closes the
# same cycle.
sub _deepequal {
    my ($x, $y, $seen) = @_;
    return 1 if ref($x) && ref($y) && refaddr($x) == refaddr($y);

    my $xtype = typify($x);
    my $ytype = typify($y);
    return ($x == $y ? 1 : 0) if ($xtype & T_number) && ($ytype & T_number);
    return 0 if $xtype != $ytype;
    return 1 if $xtype & (T_noval | T_null);
    return ($x eq $y ? 1 : 0) if $xtype & T_string;
    return ($$x == $$y ? 1 : 0) if $xtype & T_boolean;
    return 0 unless $xtype & (T_list | T_map);

    my $pair = refaddr($x) . ':' . refaddr($y);
    $seen //= {};
    return 1 if $seen->{$pair};
    $seen->{$pair} = 1;

    my $xkeys = keysof($x);
    my $ykeys = keysof($y);
    return 0 if scalar(@$xkeys) != scalar(@$ykeys);

    for my $kI (0 .. $#$xkeys) {
        my $k = $xkeys->[$kI];
        return 0 if $k ne $ykeys->[$kI] || !_deepequal(_lookup($x, $k), _lookup($y, $k), $seen);
    }
    return 1;
}

# Every member val has is in out, unchanged. A member only out has is a
# default the spec supplied, and is ignored. So is the tag of a tagged
# record, which a closed spec passes over and does not give back.
sub _keeps {
    my ($val, $out, $tagged) = @_;
    return 1 if !defined $val || is_none($val);
    if (!isnode($val) || islist($val) != islist($out) || !isnode($out)) {
        return _deepequal($val, $out);
    }
    for my $k (@{ keysof($val) }) {
        next if $tagged && S_DKEY eq $k;
        return 0 unless _keeps(_lookup($val, $k), _lookup($out, $k));
    }
    return 1;
}

# The keys of a data map that are its own. The $KEY that select tags a
# record with is not one of the record's, though a query can still name it.
sub _ownkeys {
    my ($inj, $val) = @_;
    my $keys = keysof($val);
    return _tagged($inj->{meta}, $val) ? [ grep { S_DKEY ne $_ } @$keys ] : $keys;
}

# A value is the record select tagged when it equals the one meta holds.
# No part of a record equals the whole, so a map inside it never is.
sub _tagged {
    my ($meta, $val) = @_;
    my $record = getprop($meta, S_BKEY);
    return (defined $record && haskey($val, S_DKEY) && _deepequal($val, $record)) ? 1 : 0;
}

# The types each name takes that a trial can check by itself.
my %NAMEDTYPES = (
    '`$STRING`'   => T_string,
    '`$NUMBER`'   => T_number,
    '`$INTEGER`'  => T_integer,
    '`$DECIMAL`'  => T_decimal,
    '`$BOOLEAN`'  => T_boolean,
    '`$NIL`'      => T_noval | T_null,
    '`$MAP`'      => T_map,
    '`$LIST`'     => T_list,
    '`$FUNCTION`' => T_function,
    '`$INSTANCE`' => T_instance,
);
my $PLAINTYPES = T_string | T_number | T_boolean | T_noval | T_null;

# The types a spec takes when it is one type name, else 0, which is also the
# answer for a name the caller gave a checker.
sub _nametype {
    my ($spec, $store) = @_;
    my $namet = defined $spec && !ref $spec ? $NAMEDTYPES{$spec} : undef;
    return 0 if !defined $namet;

    my $own = '`$STRING`' eq $spec ? \&validate_STRING : \&validate_TYPE;
    my $checker = $store->{ substr($spec, 1, -1) };
    return 'CODE' eq ref $checker && $own == $checker ? $namet : 0;
}

# A spec admits a value when validating the value against it finds no error
# and gives back the value as it is.
sub _admits {
    my ($val, $spec, $inj, $store, $meta) = @_;

    # A type name needs no validation, but for a node, a function and NaN.
    if (my $namet = _nametype($spec, $store)) {
        my $valt = typify($val);
        return 0 if !($namet & $valt);
        return S_MT ne $val if $valt & T_string;
        return 1 if $PLAINTYPES & $valt && !($valt & T_number && $val != $val);
    }

    my $terrs = [];
    my $vstore = merge([_mkmap(), $store], 1);
    $vstore->{ S_DTOP() } = $val;
    my $vmeta = getdef($meta, $inj->{meta});
    my $out = validate($val, $spec, {
        extra => $vstore,
        errs  => $terrs,
        meta  => $vmeta,
    });
    return (size($terrs) == 0 && _keeps($val, $out, _tagged($vmeta, $val))) ? 1 : 0;
}

# A condition admits a value as a select query would: its maps are open and
# its literals are what the value has to equal.
sub _admitsquery {
    my ($val, $cond, $inj, $store) = @_;
    my $query = clone($cond);
    _openquery($query);

    my $meta = merge([_mkmap(), $inj->{meta}], 1);
    setprop($meta, S_BEXACT, $JTRUE);

    return _admits($val, $query, $inj, $store, $meta);
}

# The bounds of a $NOF count, and the words for it, which are NONE when the
# count is invalid. Without a max, the bound is the number of specs.
sub _nofcount {
    my ($count, $numtvals) = @_;
    my $isnat = sub { my ($n) = @_; return (T_integer & typify($n)) && $n >= 0 ? 1 : 0 };

    if ($isnat->($count)) {
        return ($count, $count, 0 == $count ? 'none' : 'exactly ' . $count);
    }

    my $min = _lookup($count, 'min');
    my $max = _lookup($count, 'max');
    my $nomin = is_none($min);
    my $nomax = is_none($max);

    my $valid = ismap($count)
        && 0 < size($count)
        && size($count) == ($nomin ? 0 : 1) + ($nomax ? 0 : 1)
        && ($nomin || $isnat->($min))
        && ($nomax || $isnat->($max))
        && ($nomin || $nomax || $min <= $max);

    return (0, 0, NONE()) unless $valid;

    my $lo = $nomin ? 0 : $min;
    my $hi = $nomax ? $numtvals : $max;

    my $desc =
          $nomax      ? 'at least ' . $lo
        : 0 == $hi    ? 'none'
        : $nomin      ? 'at most ' . $hi
        : $lo == $hi  ? 'exactly ' . $lo
        :               $lo . ' to ' . $hi;

    return ($lo, $hi, $desc);
}

sub validate_STRING {
    my ($inj) = @_;
    my $out = _lookup($inj->{dparent}, $inj->{key});
    my $t = typify($out);
    if (!($t & T_string)) {
        push @{ $inj->{errs} }, _invalid_type_msg($inj->{path}, S_string, $t, $out, 'V1010');
        return $out;
    }
    if (defined $out && !ref($out) && $out eq '') {
        push @{ $inj->{errs} }, 'Empty string at ' . pathify($inj->{path}, 1);
        return $out;
    }
    return $out;
}

sub validate_TYPE {
    my ($inj, $val, $ref) = @_;
    my $tname = lc substr($ref, 1);
    my %TNAME_TO_BIT = (
        S_nil()      => T_noval,
        S_boolean()  => T_boolean,
        S_decimal()  => T_decimal,
        S_integer()  => T_integer,
        S_number()   => T_number,
        S_string()   => T_string,
        S_function() => T_function,
        S_symbol()   => T_symbol,
        S_null()     => T_null,
        S_list()     => T_list,
        S_map()      => T_map,
        S_instance() => T_instance,
        S_scalar()   => T_scalar,
        S_node()     => T_node,
        S_any()      => T_any,
    );
    my $typev = $TNAME_TO_BIT{$tname} // 0;
    # Special "number" matches integers & decimals.
    if ($tname eq S_number) {
        $typev = T_integer | T_decimal | T_number;
    }

    # $NIL is absent or null.
    $typev |= T_null if $tname eq S_nil;

    my $out = _lookup($inj->{dparent}, $inj->{key});
    my $t = typify($out);
    if (!($t & $typev)) {
        push @{ $inj->{errs} }, _invalid_type_msg($inj->{path}, $tname, $t, $out, 'V1001');
        return $out;
    }
    return $out;
}

sub validate_ANY {
    my ($inj) = @_;
    return _lookup($inj->{dparent}, $inj->{key});
}

sub validate_CHILD {
    my ($inj) = @_;
    my $mode = $inj->{mode};
    my $key = $inj->{key};
    my $parent = $inj->{parent};
    my $keys = $inj->{keys};
    my $path = $inj->{path};
    if ($mode == M_KEYPRE) {
        my $childtm = getprop($parent, $key);
        my $pkey = getelem($path, -2);
        my $tval = getprop($inj->{dparent}, $pkey);
        if (!defined $tval || is_none($tval)) { $tval = _mkmap() }
        elsif (!ismap($tval)) {
            # _validation reports the mismatch, once.
            return NONE();
        }
        my $ckeys = _ownkeys($inj, $tval);
        for my $ckey (@$ckeys) {
            setprop($parent, $ckey, clone($childtm));
            push @$keys, $ckey;
        }
        _inj_setval($inj, NONE());
        return NONE();
    }
    if ($mode == M_VAL) {
        if (!islist($parent)) {
            push @{ $inj->{errs} }, 'Invalid $CHILD as value';
            return NONE();
        }
        my $childtm = _lookup($parent, 1);
        if (is_none($inj->{dparent})) {
            slice($parent, 0, 0, 1);
            return NONE();
        }
        if (!islist($inj->{dparent})) {
            $inj->{keyI} = size($parent);
            return $inj->{dparent};
        }
        items($inj->{dparent}, sub {
            my ($n) = @_;
            setprop($parent, $n->[0], clone($childtm));
        });
        slice($parent, 0, scalar @{ $inj->{dparent} }, 1);

        # NOTE: modifying inj! This extends the child value loop in inject
        # to cover every cloned child.
        for my $ckeyI (size($keys) .. size($parent) - 1) {
            push @$keys, strkey($ckeyI);
        }

        # Restart the child value loop at the first element (the loop
        # increments keyI on resume) so that the first element is also
        # validated against the child template.
        $inj->{keyI} = -1;

        # SKIP leaves the cloned child template in place at the first
        # element so the resumed loop can validate it.
        return SKIP();
    }
    return NONE();
}

# The members a spec does not name: the map form is a key, the list form a
# tuple's last item. Each places clones of its spec for the loop to check.
sub validate_REST {
    my ($inj) = @_;
    my $mode = $inj->{mode};
    my $key = $inj->{key};
    my $parent = $inj->{parent};
    my $keys = $inj->{keys};
    my $path = $inj->{path};
    if ($mode == M_KEYPRE) {
        my $resttm = _lookup($parent, $key);
        my $tval = getprop($inj->{dparent}, getelem($path, -2));
        if (ismap($tval)) {
            for my $ckey (@{ _ownkeys($inj, $tval) }) {
                next if grep { $_ eq $ckey } @$keys;
                setprop($parent, $ckey, clone($resttm));
                push @$keys, $ckey;
            }
        }
        _inj_setval($inj, NONE());
        return NONE();
    }
    my $prior = $inj->{prior};
    if ($mode != M_VAL || !defined $prior || !islist($prior->{parent}) || 0 != $inj->{keyI}) {
        push @{ $inj->{errs} }, _restmsg(slice($path, 1), ' must be the last element of an array.');
        return NONE();
    }
    $inj->{keyI} = size($keys);
    $prior->{modify} = undef;
    my $tuple = $prior->{parent};
    my $slot = _listkey($prior->{key});
    my $dlist = $prior->{dparent};
    my $numitems = islist($dlist) ? size($dlist) : 0;
    if ($numitems <= $slot) {
        _inj_setval($inj, NONE(), 2);
        return SKIP();
    }
    my $resttm = _lookup($parent, 1);
    for my $i ($slot .. $numitems - 1) {
        setprop($tuple, $i, clone($resttm));
    }
    for my $i (size($prior->{keys}) .. $numitems - 1) {
        push @{ $prior->{keys} }, strkey($i);
    }
    $prior->{keyI}--;
    return SKIP();
}

sub _restmsg {
    my ($path, $problem) = @_;
    return 'The $REST validator at field ' . pathify($path) . $problem;
}

sub validate_EXACT {
    my ($inj) = @_;
    my $mode = $inj->{mode};
    my $parent = $inj->{parent};
    my $key = $inj->{key};
    my $keyI = $inj->{keyI};
    if ($mode == M_VAL) {
        if (!islist($parent) || $keyI != 0) {
            push @{ $inj->{errs} },
                'The $EXACT validator at field ' . pathify($inj->{path}, 1, 1) .
                ' must be the first element of an array.';
            return;
        }
        my $cval = _slotval($inj);
        $inj->{keyI} = size($inj->{keys});

        # Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
        _inj_setval($inj, $cval, 2);

        $inj->{path} = slice($inj->{path}, 0, -1);
        my $tvals = slice($parent, 1);
        if (size($tvals) == 0) {
            push @{ $inj->{errs} },
                'The $EXACT validator at field ' . pathify($inj->{path}, 1, 1) .
                ' must have at least one argument.';
            return SKIP();
        }
        for my $tval (@$tvals) {
            return SKIP() if _deepequal($tval, $cval);
        }
        my $valdesc = CORE::join(', ', map { stringify($_) } @$tvals);
        $valdesc =~ s/`\$([A-Z]+)`/lc($1)/ge;
        push @{ $inj->{errs} }, _invalid_type_msg(
            $inj->{path},
            (size($inj->{path}) > 1 ? '' : 'value ') . 'exactly equal to ' .
                (size($tvals) == 1 ? '' : 'one of ') . $valdesc,
            typify($cval),
            $cval,
            'V0110',
        );
        return SKIP();
    }
    else {
        delprop($parent, $key);
    }
}

# Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
# count is an integer, or a map holding min, max or both.
sub validate_NOF {
    my ($inj, $val, $ref, $store) = @_;
    return _validatecount($inj, $store, '$NOF', 1);
}

# Every spec admits the value: ['`$ALL`', spec, ...].
sub validate_ALL {
    my ($inj, $val, $ref, $store) = @_;
    return _validatecount($inj, $store, '$ALL', 0);
}

# The counting list directives. Without a count, every spec has to admit.
sub _validatecount {
    my ($inj, $store, $name, $counted) = @_;
    my $mode = $inj->{mode};
    my $parent = $inj->{parent};
    my $keyI = $inj->{keyI};

    return NONE() if $mode != M_VAL;

    if (!islist($parent) || $keyI != 0) {
        push @{ $inj->{errs} },
            'The ' . $name . ' validator at field ' . pathify($inj->{path}, 1, 1) .
            ' must be the first element of an array.';
        return NONE();
    }

    my $cval = _slotval($inj);

    $inj->{keyI} = size($inj->{keys});

    # Replace the directive's list with the data value. Each return is SKIP, so
    # that inject leaves the detached list alone and validates nothing in it.
    _inj_setval($inj, $cval, 2);

    $inj->{path} = slice($inj->{path}, -1);

    my $count = $counted ? _lookup($parent, 1) : NONE();
    my $tvals = slice($parent, $counted ? 2 : 1);
    my $numtvals = size($tvals);
    my $field = 'The ' . $name . ' validator at field ' . pathify($inj->{path}, 1);

    if (0 == $numtvals) {
        push @{ $inj->{errs} },
            $field . ($counted ? ' must have a count and' : ' must have') . ' at least one argument.';
        return SKIP();
    }

    my ($lo, $hi, $countdesc) =
        $counted ? _nofcount($count, $numtvals) : ($numtvals, $numtvals, 'all');

    if (is_none($countdesc)) {
        push @{ $inj->{errs} }, $field . ' has an invalid count: ' . stringify($count) . '.';
        return SKIP();
    }

    my $admitted = 0;
    for my $tI (0 .. $numtvals - 1) {
        my $left = $numtvals - $tI;

        # Stop once the specs left cannot change the verdict.
        last if $hi < $admitted || $admitted + $left < $lo
            || ($lo <= $admitted && $admitted + $left <= $hi);

        $admitted++ if _admits($cval, $tvals->[$tI], $inj, $store);
    }

    if ($admitted < $lo || $hi < $admitted) {
        my $valdesc = CORE::join(', ', map { stringify($_) } @$tvals);
        $valdesc =~ s/`\$([A-Z]+)`/lc($1)/ge;
        push @{ $inj->{errs} }, _invalid_type_msg(
            $inj->{path},
            $countdesc . ' of ' . $valdesc,
            typify($cval),
            $cval,
            'V0310',
        );
    }

    return SKIP();
}

# The value's length is within a bound: ['`$LEN`', bound, spec?], where the
# bound is as for a $NOF count. A string's length is in code points.
sub validate_LEN {
    my ($inj, $val, $ref, $store) = @_;
    return _validatebound($inj, $store, '$LEN');
}

# The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
# bound holds min or gt, max or lt, or one of each.
sub validate_RANGE {
    my ($inj, $val, $ref, $store) = @_;
    return _validatebound($inj, $store, '$RANGE');
}

sub validate_LIKE {
    my ($inj, $val, $ref, $store) = @_;
    return _validatebound($inj, $store, '$LIKE');
}

# The bounding list directives: a bound or pattern, then at most one spec that also admits.
sub _validatebound {
    my ($inj, $store, $name) = @_;
    my $mode = $inj->{mode};
    my $parent = $inj->{parent};
    my $keyI = $inj->{keyI};

    return NONE() if $mode != M_VAL;

    if (!islist($parent) || $keyI != 0) {
        push @{ $inj->{errs} },
            'The ' . $name . ' validator at field ' . pathify($inj->{path}, 1, 1) .
            ' must be the first element of an array.';
        return NONE();
    }

    my $cval = _slotval($inj);

    $inj->{keyI} = size($inj->{keys});

    # As for the counting directives: SKIP keeps inject off the detached list.
    _inj_setval($inj, $cval, 2);

    $inj->{path} = slice($inj->{path}, -1);

    my $field = 'The ' . $name . ' validator at field ' . pathify($inj->{path}, 1);
    my $nargs = size($parent) - 1;
    my $islen = '$LEN' eq $name;
    my $islike = '$LIKE' eq $name;
    my $argname = $islike ? 'pattern' : 'bound';

    if ($nargs < 1 || 2 < $nargs) {
        push @{ $inj->{errs} }, $field . ' must have a ' . $argname . ' and at most one spec.';
        return SKIP();
    }

    my $bound = _lookup($parent, 1);
    my $like = $islike ? _likere($bound) : NONE();
    my ($lo, $hi, $desc) = $islen
        ? _lenbound($bound)
        : $islike
        ? (0, 0, is_none($like) ? NONE() : 'like /' . $bound . '/')
        : (0, 0, _rangedesc($bound));

    if (is_none($desc)) {
        push @{ $inj->{errs} },
            $field . ' has an invalid ' . $argname . ': ' . stringify($bound) . '.';
        return SKIP();
    }

    my $ctype = typify($cval);

    if (2 == $nargs && !_admits($cval, _lookup($parent, 2), $inj, $store)) {
        my $specdesc = stringify(_lookup($parent, 2));
        $specdesc =~ s/`\$([A-Z]+)`/lc($1)/ge;
        push @{ $inj->{errs} },
            _invalid_type_msg($inj->{path}, $specdesc, $ctype, $cval, 'V0410');
        return SKIP();
    }

    if (!(($islen ? T_string | T_list | T_map : $islike ? T_string : T_number) & $ctype)) {
        my $needtype = $islen ? 'string, list or map' : $islike ? S_string : S_number;
        push @{ $inj->{errs} },
            _invalid_type_msg($inj->{path}, $needtype, $ctype, $cval, 'V0420');
        return SKIP();
    }

    my $len = !$islen ? 0
        : (T_string & $ctype) ? length($cval)
        : ismap($cval) ? scalar(@{ _ownkeys($inj, $cval) })
        : size($cval);
    my $inbound = $islen
        ? ($lo <= $len && (-1 == $hi || $len <= $hi))
        : $islike
        ? re_test($like, $cval)
        : _inrange($bound, $cval);

    if (!$inbound) {
        my $needtype = (size($inj->{path}) > 1 ? '' : 'value ') . $desc;
        push @{ $inj->{errs} },
            _invalid_type_msg($inj->{path}, $needtype, $ctype, $cval, 'V0430');
    }

    return SKIP();
}

# The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
# which are NONE when the bound is invalid.
sub _lenbound {
    my ($bound) = @_;
    my ($lo, $hi, $countdesc) = _nofcount($bound, -1);

    return (0, 0, NONE()) if is_none($countdesc);

    my $desc = 'of length ' . (
          $lo == $hi ? $lo
        : -1 == $hi  ? 'at least ' . $lo
        : 0 == $lo   ? 'at most ' . $hi
        :              $lo . ' to ' . $hi
    );

    return ($lo, $hi, $desc);
}

# A $LIKE pattern compiled by the port's own regex engine; NONE unless it compiles.
sub _likere {
    my ($pattern) = @_;
    return NONE() unless T_string & typify($pattern);
    my $re = eval { re_compile($pattern) };
    return defined $re ? $re : NONE();
}

# The words for a $RANGE bound, which are NONE when the bound is invalid.
sub _rangedesc {
    my ($bound) = @_;
    return NONE() unless ismap($bound);

    my $min = _lookup($bound, 'min');
    my $max = _lookup($bound, 'max');
    my $gt  = _lookup($bound, 'gt');
    my $lt  = _lookup($bound, 'lt');
    my $lower = is_none($min) ? $gt : $min;
    my $upper = is_none($max) ? $lt : $max;
    my $isnum = sub { my ($n) = @_; return (is_none($n) || (T_number & typify($n))) ? 1 : 0 };

    my $valid = 0 < size($bound)
        && size($bound) == scalar(grep { !is_none($_) } $min, $max, $gt, $lt)
        && (is_none($min) || is_none($gt))
        && (is_none($max) || is_none($lt))
        && $isnum->($min)
        && $isnum->($max)
        && $isnum->($gt)
        && $isnum->($lt)
        && (is_none($lower) || is_none($upper) || $lower <= $upper);

    return NONE() unless $valid;

    my @parts;
    if    (!is_none($min)) { push @parts, 'at least ' . stringify($min) }
    elsif (!is_none($gt))  { push @parts, 'greater than ' . stringify($gt) }
    if    (!is_none($max)) { push @parts, 'at most ' . stringify($max) }
    elsif (!is_none($lt))  { push @parts, 'less than ' . stringify($lt) }

    return CORE::join(' and ', @parts);
}

# A number within a valid $RANGE bound.
sub _inrange {
    my ($bound, $val) = @_;
    my $min = _lookup($bound, 'min');
    my $max = _lookup($bound, 'max');
    my $gt  = _lookup($bound, 'gt');
    my $lt  = _lookup($bound, 'lt');

    return ((is_none($min) || $min <= $val)
        && (is_none($max) || $val <= $max)
        && (is_none($gt) || $gt < $val)
        && (is_none($lt) || $val < $lt)) ? 1 : 0;
}


# Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
sub validate_KEYS {
    my ($inj, $val, $ref, $store) = @_;
    my $path = $inj->{path};

    if ($inj->{mode} != M_KEYPRE) {
        push @{ $inj->{errs} }, _keyonlymsg('$KEYS', $path);
        return NONE();
    }

    my $keyspec = _lookup($inj->{parent}, $inj->{key});
    my $tval = getprop($inj->{dparent}, getelem($path, -2));

    if (ismap($tval)) {
        for my $ckey (@{ _ownkeys($inj, $tval) }) {
            if (!_admits($ckey, $keyspec, $inj, $store)) {
                push @{ $inj->{errs} },
                    'Expected key ' . $ckey . ' at field ' . pathify($path, 1, 1) .
                    ' to match ' . _specdesc($keyspec) . '.';
            }
        }
    }

    _inj_setval($inj, NONE());
    return NONE();
}

# The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
# Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
sub validate_MATCH {
    my ($inj) = @_;
    my $parent = $inj->{parent};
    my $keys = $inj->{keys};
    my $path = $inj->{path};

    if ($inj->{mode} != M_KEYPRE) {
        push @{ $inj->{errs} }, _keyonlymsg('$MATCH', $path);
        return NONE();
    }

    my $matchtm = _lookup($parent, $inj->{key});
    my $tval = getprop($inj->{dparent}, getelem($path, -2));
    my $field = 'The $MATCH validator at field ' . pathify($path, 1, 1);

    _inj_setval($inj, NONE());

    # Patterns name keys, so the map is closed even when they find none.
    $inj->{prior}{named} = 1;

    if (!ismap($matchtm)) {
        push @{ $inj->{errs} }, $field . ' must be a map of patterns.';
        return NONE();
    }

    my $pats = keysof($matchtm);
    my @likes;
    for my $pat (@$pats) {
        my $like = _likere($pat);
        if (is_none($like)) {
            push @{ $inj->{errs} }, $field . ' has an invalid pattern: ' . $pat . '.';
            return NONE();
        }
        push @likes, $like;
    }

    if (ismap($tval)) {
        for my $ckey (@{ _ownkeys($inj, $tval) }) {
            next if grep { $_ eq $ckey } @$keys;

            my @found;
            for my $pI (0 .. $#$pats) {
                if (re_test($likes[$pI], $ckey)) {
                    push @found, clone(_lookup($matchtm, $pats->[$pI]));
                }
            }

            if (@found) {
                setprop($parent, $ckey, 1 == @found ? $found[0] : [ '`$ALL`', @found ]);
                push @$keys, $ckey;
            }
        }
    }

    return NONE();
}

# Definitions a $REF can name, which the data is never matched against:
# { '`$DEFS`': { name: spec, ... } }.
sub validate_DEFS {
    my ($inj) = @_;
    if ($inj->{mode} != M_KEYPRE) {
        push @{ $inj->{errs} }, _keyonlymsg('$DEFS', $inj->{path});
        return NONE();
    }

    _inj_setval($inj, NONE());
    return NONE();
}

sub _keyonlymsg {
    my ($name, $path) = @_;
    return 'The ' . $name . ' validator at field ' . pathify($path, 1) . ' must be a key of a map.';
}

# A spec as an error message shows it.
sub _specdesc {
    my ($spec) = @_;
    my $desc = stringify($spec);
    $desc =~ s/`\$([A-Z]+)`/lc($1)/ge;
    return $desc;
}

# The number of a list's items that a spec admits is within a count:
# ['`$CONTAINS`', count, spec], where the count is as for $NOF.
sub validate_CONTAINS {
    my ($inj, $val, $ref, $store) = @_;
    return _validateitems($inj, $store, '$CONTAINS');
}

# No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
# its map items hold equal values there: ['`$UNIQUE`', key].
sub validate_UNIQUE {
    my ($inj, $val, $ref, $store) = @_;
    return _validateitems($inj, $store, '$UNIQUE');
}

# The list directives that read a list's items.
sub _validateitems {
    my ($inj, $store, $name) = @_;
    my $parent = $inj->{parent};

    return NONE() if $inj->{mode} != M_VAL;

    if (!islist($parent) || $inj->{keyI} != 0) {
        push @{ $inj->{errs} },
            'The ' . $name . ' validator at field ' . pathify($inj->{path}, 1, 1) .
            ' must be the first element of an array.';
        return NONE();
    }

    my $cval = _slotval($inj);

    $inj->{keyI} = size($inj->{keys});

    # As for the counting directives: SKIP keeps inject off the detached list.
    _inj_setval($inj, $cval, 2);

    $inj->{path} = slice($inj->{path}, -1);

    my $field = 'The ' . $name . ' validator at field ' . pathify($inj->{path}, 1);
    my $nargs = size($parent) - 1;
    my $contains = '$CONTAINS' eq $name;

    if ($contains ? 2 != $nargs : 1 < $nargs) {
        push @{ $inj->{errs} },
            $field . ($contains ? ' must have a count and one spec.' : ' must have at most one key.');
        return SKIP();
    }

    my $arg = _lookup($parent, 1);
    my $numitems = islist($cval) ? size($cval) : 0;
    my ($lo, $hi, $countdesc) = $contains ? _nofcount($arg, $numitems) : (0, 0, S_MT);
    my $validarg = $contains
        ? !is_none($countdesc)
        : (0 == $nargs || ((T_string & typify($arg)) && S_MT ne $arg));

    if (!$validarg) {
        push @{ $inj->{errs} },
            $field . ' has an invalid ' . ($contains ? 'count' : 'key') . ': ' . stringify($arg) . '.';
        return SKIP();
    }

    if (!islist($cval)) {
        push @{ $inj->{errs} }, _invalid_type_msg($inj->{path}, S_list, typify($cval), $cval, 'V0510');
        return SKIP();
    }

    if ($contains) {
        my $tval = _lookup($parent, 2);

        my $admitted = 0;
        for my $iI (0 .. $numitems - 1) {
            my $left = $numitems - $iI;

            # Stop once the items left cannot change the verdict.
            last if $hi < $admitted || $admitted + $left < $lo
                || ($lo <= $admitted && $admitted + $left <= $hi);

            $admitted++ if _admits($cval->[$iI], $tval, $inj, $store);
        }

        if ($admitted < $lo || $hi < $admitted) {
            my $needtype = 'a list containing ' . $countdesc . ' of ' . _specdesc($tval);
            push @{ $inj->{errs} },
                _invalid_type_msg($inj->{path}, $needtype, typify($cval), $cval, 'V0520');
        }

        return SKIP();
    }

    # The values to compare, and the item each came from. With a key, an item
    # that lacks it is not compared.
    my $ukey = 0 == $nargs ? NONE() : $arg;
    my @uvals;
    my @uitems;
    for my $iI (0 .. $numitems - 1) {
        my $item = $cval->[$iI];
        if (is_none($ukey)) {
            push @uvals, $item;
            push @uitems, $iI;
        }
        elsif (!ismap($item)) {
            my $ipath = [ @{ $inj->{path} }, strkey($iI) ];
            push @{ $inj->{errs} }, _invalid_type_msg($ipath, S_map, typify($item), $item, 'V0610');
        }
        elsif (!is_none(_lookup($item, $ukey))) {
            push @uvals, _lookup($item, $ukey);
            push @uitems, $iI;
        }
    }

    for my $bI (1 .. $#uvals) {
        for my $aI (0 .. $bI - 1) {
            if (_deepequal($uvals[$aI], $uvals[$bI])) {
                push @{ $inj->{errs} },
                    'Expected unique ' . (is_none($ukey) ? 'items' : $ukey) .
                    ' at field ' . pathify($inj->{path}, 1) .
                    ', but ' . $uitems[$aI] . ' and ' . $uitems[$bI] .
                    ' are both: ' . stringify($uvals[$bI]) . '.';
                return SKIP();
            }
        }
    }

    return SKIP();
}

# The spec a condition picks: ['`$IF`', cond, then, else?], then when the
# condition admits the value. The condition is read as a select query is.
sub validate_IF {
    my ($inj, $val, $ref, $store) = @_;
    my $parent = $inj->{parent};

    return NONE() if $inj->{mode} != M_VAL;

    if (!islist($parent) || $inj->{keyI} != 0) {
        push @{ $inj->{errs} },
            'The $IF validator at field ' . pathify($inj->{path}, 1, 1) .
            ' must be the first element of an array.';
        return NONE();
    }

    my $cval = _slotval($inj);
    my $prior = $inj->{prior};
    my $nargs = size($parent) - 1;

    $inj->{keyI} = size($inj->{keys});

    if ($nargs < 2 || 3 < $nargs) {
        _inj_setval($inj, $cval, 2);
        push @{ $inj->{errs} },
            'The $IF validator at field ' . pathify($inj->{path}, 1, 1) .
            ' must have a condition, a spec, and at most one other spec.';
        return SKIP();
    }

    my $admitted = _admitsquery($cval, _lookup($parent, 1), $inj, $store);

    # Without an else, a value the condition refuses stands as it is.
    if (!$admitted && 2 == $nargs) {
        _inj_setval($inj, $cval, 2);
        return SKIP();
    }

    my $branch = clone(_lookup($parent, $admitted ? 2 : 3));

    # The branch takes this list's place and is validated there. Neither this
    # pass nor this element leaves a value for modify to check.
    $prior->{modify} = undef;

    if (!defined $prior->{prior}) {
        # A root has no enclosing loop to inject the branch, so validate it here.
        my $vstore = merge([_mkmap(), $store], 1);
        $vstore->{ S_DTOP() } = $cval;
        my $out = validate($cval, $branch, {
            extra => $vstore,
            errs  => $inj->{errs},
            meta  => $inj->{meta},
        });
        _inj_setval($inj, $out, 2);
    }
    else {
        _inj_setval($inj, $branch, 2);
        $prior->{keyI}--;
    }

    return SKIP();
}

sub _exact_eq {
    my ($a, $b) = @_;
    # NONE/undef: treat both forms as equivalent.
    my $a_na = !defined $a || is_none($a);
    my $b_na = !defined $b || is_none($b);
    return 1 if $a_na && $b_na;
    return 0 if $a_na || $b_na;
    return 1 if is_jnull($a) && is_jnull($b);
    return 0 if is_jnull($a) || is_jnull($b);
    if (is_jbool($a) && is_jbool($b)) { return $$a == $$b }
    return 0 if is_jbool($a) || is_jbool($b);
    if (!ref($a) && !ref($b)) {
        if (_is_number_sv($a) && _is_number_sv($b)) {
            return 0 + $a == 0 + $b;
        }
        return "$a" eq "$b";
    }
    return 0;
}

# Validation modify: runs after each child's inject pass.
sub _validation {
    my ($pval, $key, $parent, $inj) = @_;
    return if is_none($inj);
    return if is_sentinel($pval) && (_map_keys($pval))[0] eq '`$SKIP`';
    my $exact = getprop($inj->{meta}, S_BEXACT, $JFALSE);
    my $exact_bool = is_jbool($exact) ? !!$$exact : ($exact ? 1 : 0);
    my $cval = getprop($inj->{dparent}, $key);
    return if is_none($inj) || (!$exact_bool && is_none($cval));
    my $ptype = typify($pval);
    # Skip only a whole command: any other text that holds a $ is compared.
    if (($ptype & T_string) && defined $pval && !ref($pval) && $pval =~ $R_COMMAND_FULL) {
        return;
    }
    my $ctype = typify($cval);
    if ($ptype != $ctype && !is_none($pval)) {
        push @{ $inj->{errs} },
            _invalid_type_msg($inj->{path}, typename($ptype), $ctype, $cval, 'V0010');
        return;
    }
    if (ismap($cval)) {
        if (!ismap($pval)) {
            warn "[V0020] key=" . (defined $key ? $key : 'undef')
              . " parent=" . stringify($parent)
              . " pval=" . (defined $pval ? stringify($pval) : 'undef')
              . " path=@{$inj->{path}}\n" if $ENV{STRUCT_TRACE};
            push @{ $inj->{errs} },
                _invalid_type_msg($inj->{path}, typename($ptype), $ctype, $cval, 'V0020');
            return;
        }
        my $ckeys = _ownkeys($inj, $cval);
        my $pkeys = keysof($pval);
        # A map is open only if `$OPEN` is literally true; an absent flag (NONE,
        # which is itself truthy in Perl) leaves the map closed.
        my $open_flag = getprop($pval, '`$OPEN`');
        my $is_open = (is_jbool($open_flag) && ${$open_flag}) ? 1 : 0;
        # Only a spec written as {} is open, even if named keys resolved away.
        if ((size($pkeys) > 0 || $inj->{named}) && !$is_open) {
            my @badkeys;
            for my $ck (@$ckeys) {
                if (is_none(_lookup($pval, $ck))) {
                    push @badkeys, $ck;
                }
            }
            if (@badkeys) {
                push @{ $inj->{errs} },
                    'Unexpected keys at field ' . pathify($inj->{path}, 1) . S_VIZ . CORE::join(', ', @badkeys);
            }
        }
        else {
            merge([$pval, $cval]);
            if (isnode($pval)) { delprop($pval, '`$OPEN`') }
        }
    }
    elsif (islist($cval)) {
        if (!islist($pval)) {
            push @{ $inj->{errs} },
                _invalid_type_msg($inj->{path}, typename($ptype), $ctype, $cval, 'V0030');
        }
        elsif (size($pval) > 0) {
            # Closed list, so reject items past the end of the shape.
            my @badkeys = map { strkey($_) } size($pval) .. size($cval) - 1;
            if (@badkeys) {
                push @{ $inj->{errs} },
                    'Unexpected keys at field ' . pathify($inj->{path}, 1) . S_VIZ . CORE::join(', ', @badkeys);
            }
        }
        else {
            # Empty spec list [] means list can be open (any items).
            merge([$pval, $cval]);
        }
    }
    elsif ($exact_bool) {
        my $eq = _exact_eq($cval, $pval);
        if (!$eq) {
            my $pathmsg = size($inj->{path}) > 1
                ? 'at field ' . pathify($inj->{path}, 1) . S_VIZ
                : S_MT;
            push @{ $inj->{errs} },
                'Value ' . $pathmsg . stringify($cval) . ' should equal ' . stringify($pval) . S_DT;
        }
    }
    else {
        setprop($parent, $key, $cval);
    }
    return;
}

sub _validatehandler {
    my ($inj, $val, $ref, $store) = @_;

    # Only a value's reference in backticks leads to metadata: a plain text is its own ref.
    my $isref = $inj->{mode} == M_VAL && defined $ref && !ref($ref) && $ref ne ($inj->{val} // '');
    if ($isref && $ref =~ $R_META_PATH) {
        my ($name, $sym, $rest) = ($1, $2, $3);
        if ($sym eq '=') {
            _inj_setval($inj, [S_BEXACT, $val]);
        }
        else {
            _inj_setval($inj, $val);
        }
        $inj->{keyI} = -1;
        return SKIP();
    }
    return _injecthandler($inj, $val, $ref, $store);
}

sub validate {
    my ($data, $spec, $injdef) = @_;
    my $extra = defined $injdef ? $injdef->{extra} : undef;
    my $collect = defined $injdef && defined $injdef->{errs};
    my $errs = ($injdef && $injdef->{errs}) ? $injdef->{errs} : [];
    my $base = jm(
        '$DELETE', $JNULL,
        '$COPY',   $JNULL,
        '$KEY',    $JNULL,
        '$META',   $JNULL,
        '$MERGE',  $JNULL,
        '$EACH',   $JNULL,
        '$PACK',   $JNULL,
        '$STRING',   \&validate_STRING,
        '$NUMBER',   \&validate_TYPE,
        '$INTEGER',  \&validate_TYPE,
        '$DECIMAL',  \&validate_TYPE,
        '$BOOLEAN',  \&validate_TYPE,
        '$NULL',     \&validate_TYPE,
        '$NIL',      \&validate_TYPE,
        '$MAP',      \&validate_TYPE,
        '$LIST',     \&validate_TYPE,
        '$FUNCTION', \&validate_TYPE,
        '$INSTANCE', \&validate_TYPE,
        '$ANY',      \&validate_ANY,
        '$CHILD',    \&validate_CHILD,
        '$EXACT',    \&validate_EXACT,
        '$NOF',      \&validate_NOF,
        '$ALL',      \&validate_ALL,
        '$LEN',      \&validate_LEN,
        '$RANGE',    \&validate_RANGE,
        '$LIKE',     \&validate_LIKE,
        '$REST',     \&validate_REST,
        '$KEYS',     \&validate_KEYS,
        '$MATCH',    \&validate_MATCH,
        '$CONTAINS', \&validate_CONTAINS,
        '$UNIQUE',   \&validate_UNIQUE,
        '$IF',       \&validate_IF,
        '$DEFS',     \&validate_DEFS,
    );
    my $errsmap = jm(S_DERRS, $errs);
    my $store = merge([$base, getdef($extra, _mkmap()), $errsmap], 1);
    my $meta = getprop($injdef, 'meta', _mkmap());
    setprop($meta, S_BEXACT, getprop($meta, S_BEXACT, $JFALSE));

    # A spec that names an unknown checker validates nothing.
    my $numerrs = size($errs);
    _checknames($spec, $store, [], $errs);

    my $out = $numerrs < size($errs)
        ? clone($data)
        : transform($data, $spec, {
            meta    => $meta,
            extra   => $store,
            modify  => \&_validation,
            handler => \&_validatehandler,
            errs    => $errs,
        });
    if (size($errs) > 0 && !$collect) {
        die CORE::join(' | ', map { defined $_ ? "$_" : '' } @$errs);
    }
    return $out;
}

# ============================================================================
# Select operators (4)
# ============================================================================

sub select_AND {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() unless $inj->{mode} == M_KEYPRE;
    my $terms = _lookup($inj->{parent}, $inj->{key});
    my $ppath = slice($inj->{path}, -1);
    my $point = getpath($store, $ppath);
    my $vstore = merge([_mkmap(), $store], 1);
    $vstore->{ S_DTOP() } = $point;
    for my $term (@$terms) {
        my $terrs = [];
        validate($point, $term, {
            extra => $vstore,
            errs  => $terrs,
            meta  => $inj->{meta},
        });
        if (size($terrs) != 0) {
            push @{ $inj->{errs} },
                'AND:' . pathify($ppath) . S_VIZ . stringify($point) .
                ' fail:' . stringify($terms);
        }
    }
    my $gkey = getelem($inj->{path}, -2);
    my $gp = getelem($inj->{nodes}, -2);
    setprop($gp, $gkey, $point);
    return NONE();
}

sub select_OR {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() unless $inj->{mode} == M_KEYPRE;
    my $terms = _lookup($inj->{parent}, $inj->{key});
    my $ppath = slice($inj->{path}, -1);
    my $point = getpath($store, $ppath);
    my $vstore = merge([_mkmap(), $store], 1);
    $vstore->{ S_DTOP() } = $point;
    for my $term (@$terms) {
        my $terrs = [];
        validate($point, $term, {
            extra => $vstore,
            errs  => $terrs,
            meta  => $inj->{meta},
        });
        if (size($terrs) == 0) {
            my $gkey = getelem($inj->{path}, -2);
            my $gp = getelem($inj->{nodes}, -2);
            setprop($gp, $gkey, $point);
            return NONE();
        }
    }
    push @{ $inj->{errs} },
        'OR:' . pathify($ppath) . S_VIZ . stringify($point) .
        ' fail:' . stringify($terms);
    return NONE();
}

sub select_NOT {
    my ($inj, $val, $ref, $store) = @_;
    return NONE() unless $inj->{mode} == M_KEYPRE;
    my $term = _lookup($inj->{parent}, $inj->{key});
    my $ppath = slice($inj->{path}, -1);
    my $point = getpath($store, $ppath);
    my $vstore = merge([_mkmap(), $store], 1);
    $vstore->{ S_DTOP() } = $point;
    my $terrs = [];
    validate($point, $term, {
        extra => $vstore,
        errs  => $terrs,
        meta  => $inj->{meta},
    });
    if (size($terrs) == 0) {
        push @{ $inj->{errs} },
            'NOT:' . pathify($ppath) . S_VIZ . stringify($point) .
            ' fail:' . stringify($term);
    }
    my $gkey = getelem($inj->{path}, -2);
    my $gp = getelem($inj->{nodes}, -2);
    setprop($gp, $gkey, $point);
    return NONE();
}

sub select_CMP {
    my ($inj, $val, $ref, $store) = @_;

    # The list form of $LIKE is validate's checker; the key form is this operator.
    return validate_LIKE($inj, $val, $ref, $store) if $inj->{mode} == M_VAL && '$LIKE' eq $ref;

    return NONE() unless $inj->{mode} == M_KEYPRE;
    my $term = _lookup($inj->{parent}, $inj->{key});
    my $gkey = getelem($inj->{path}, -2);
    my $ppath = slice($inj->{path}, -1);
    my $point = getpath($store, $ppath);
    my $pass = 0;
    # Text beside text compares as text, anything else as numbers. A null bound is 0.
    my ($left, $right) = _is_string_sv($point) && _is_string_sv($term)
        ? (_jscompare($point, $term), 0)
        : (_jsnumber($point), defined $term && !is_jnull($term) ? _jsnumber($term) : 0);
    if ($ref eq '$GT') {
        $pass = $left > $right;
    }
    elsif ($ref eq '$LT') {
        $pass = $left < $right;
    }
    elsif ($ref eq '$GTE') {
        $pass = $left >= $right;
    }
    elsif ($ref eq '$LTE') {
        $pass = $left <= $right;
    }
    elsif ($ref eq '$LIKE') {
        my $s = stringify($point);
        $pass = (defined $term && $s =~ /$term/) ? 1 : 0;
    }
    if ($pass) {
        my $gp = getelem($inj->{nodes}, -2);
        setprop($gp, $gkey, $point);
    }
    else {
        push @{ $inj->{errs} },
            'CMP: ' . pathify($ppath) . S_VIZ . stringify($point) .
            ' fail:' . $ref . ' ' . stringify($term);
    }
    return NONE();
}

sub select {
    my ($children, $query) = @_;
    return [] unless isnode($children);
    if (ismap($children)) {
        $children = items($children, sub {
            my ($n) = @_;
            setprop($n->[1], S_DKEY, $n->[0]);
            return $n->[1];
        });
    }
    else {
        $children = items($children, sub {
            my ($n) = @_;
            setprop($n->[1], S_DKEY, int($n->[0]));
            return $n->[1];
        });
    }
    my $results = [];
    my $meta = _mkmap();
    $meta->{ S_BEXACT() } = $JTRUE;
    my $extra = jm(
        '$AND',  \&select_AND,
        '$OR',   \&select_OR,
        '$NOT',  \&select_NOT,
        '$GT',   \&select_CMP,
        '$LT',   \&select_CMP,
        '$GTE',  \&select_CMP,
        '$LTE',  \&select_CMP,
        '$LIKE', \&select_CMP,
    );
    my $q = clone($query);
    _openquery($q);
    for my $child (@$children) {
        my $errs = [];

        # The record whose $KEY is the tag, and no key of its own.
        $meta->{ S_BKEY() } = $child;

        my $injdef = {
            errs  => $errs,
            meta  => $meta,
            extra => $extra,
        };
        validate($child, clone($q), $injdef);
        if (size($errs) == 0) {
            push @$results, $child;
        }
    }
    return $results;
}

# Open every map in a select query, so a child may hold keys the query does
# not name, but leave a directive's literals as written: what $EXACT
# compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
# maps $MATCH and $DEFS hold are not specs, though their members are.
sub _openquery {
    my ($q) = @_;
    if (ismap($q)) {
        setprop($q, '`$OPEN`', getprop($q, '`$OPEN`', $JTRUE));
        for my $key (@{ keysof($q) }) {
            my $holder = ('`$MATCH`' eq $key || '`$DEFS`' eq $key) && ismap($q->{$key});
            if ($holder) {
                for my $hkey (@{ keysof($q->{$key}) }) {
                    _openquery($q->{$key}{$hkey});
                }
            }
            else {
                _openquery($q->{$key});
            }
        }
    }
    elsif (islist($q)) {
        my $head = (defined $q->[0] && !ref $q->[0]) ? $q->[0] : S_MT;
        my $exact = '`$EXACT`' eq $head;
        my $bounded = '`$NOF`' eq $head || '`$LEN`' eq $head || '`$RANGE`' eq $head
            || '`$CONTAINS`' eq $head;
        for my $i (0 .. $#$q) {
            if (0 == $i || !($exact || ($bounded && 1 == $i))) {
                _openquery($q->[$i]);
            }
        }
    }
    return;
}

# ============================================================================
# Regex utility — uniform API across ports (see /REGEX.md). Perl's built-in
# regex handles the RE2 subset directly; these are thin wrappers so the
# canonical names exist for cross-port parity.
# ============================================================================

sub re_compile {
    my ($pattern, $flags) = @_;
    return $pattern if ref($pattern) eq 'Regexp';
    return $flags ? qr/(?$flags:$pattern)/ : qr/$pattern/;
}

sub re_test {
    my ($pattern, $input) = @_;
    return 0 unless defined $input;
    my $re = re_compile($pattern);
    return $input =~ $re ? 1 : 0;
}

# Single match. Returns [whole, $1, $2, ...] or undef. Mirrors JS String.match.
sub re_find {
    my ($pattern, $input) = @_;
    return unless defined $input;
    my $re = re_compile($pattern);
    if ($input =~ $re) {
        my $whole = substr($input, $-[0], $+[0] - $-[0]);
        my @caps;
        for (my $i = 1; $i < scalar @-; $i++) {
            push @caps, defined $-[$i]
                ? substr($input, $-[$i], $+[$i] - $-[$i])
                : undef;
        }
        return [ $whole, @caps ];
    }
    return;
}

# All non-overlapping left-to-right matches. Same shape as re_find per element.
sub re_find_all {
    my ($pattern, $input) = @_;
    return [] unless defined $input;
    my $re = re_compile($pattern);
    my @out;
    while ($input =~ /$re/g) {
        my $whole = substr($input, $-[0], $+[0] - $-[0]);
        my @caps;
        for (my $i = 1; $i < scalar @-; $i++) {
            push @caps, defined $-[$i]
                ? substr($input, $-[$i], $+[$i] - $-[$i])
                : undef;
        }
        push @out, [ $whole, @caps ];
        last if length($whole) == 0 && (pos($input) // 0) >= length($input);
    }
    return \@out;
}

# Replace every match. `replacement` is either a string (literal) or a coderef
# receiving the same array re_find returns.
sub re_replace {
    my ($pattern, $input, $replacement) = @_;
    return '' unless defined $input;
    my $re = re_compile($pattern);
    if (ref($replacement) eq 'CODE') {
        my $s = $input;
        $s =~ s{$re}{
            my $whole = substr($input, $-[0], $+[0] - $-[0]);
            my @caps;
            for (my $i = 1; $i < scalar @-; $i++) {
                push @caps, defined $-[$i]
                    ? substr($input, $-[$i], $+[$i] - $-[$i])
                    : undef;
            }
            $replacement->([ $whole, @caps ]);
        }ge;
        return $s;
    }
    # String replacement: expand $& and $1..$9 (JS-style; $$ is a literal $).
    my $s = $input;
    $s =~ s{$re}{
        my $whole = substr($input, $-[0], $+[0] - $-[0]);
        my @caps;
        for (my $i = 1; $i < scalar @-; $i++) {
            push @caps, defined $-[$i]
                ? substr($input, $-[$i], $+[$i] - $-[$i])
                : '';
        }
        my $r = $replacement;
        $r =~ s/\$(\$|&|[1-9])/
            '$' eq $1 ? '$' : '&' eq $1 ? $whole : ($caps[$1 - 1] \/\/ '')
        /ge;
        $r;
    }ge;
    return $s;
}

sub re_escape { return escre($_[0]) }

# ============================================================================
# Condense: a JSON-shaped tree as a symbol table and a list of shared nodes.
# ============================================================================

sub iscondensed {
    my ($val) = @_;
    return 0 unless ismap($val);

    # The version must MATCH, not merely be numeric: a future profile would
    # otherwise be decoded under this one's schema.
    my $version = $val->{ S_condense() };
    return 0 unless _is_number_sv($version) && CONDENSE_VERSION == $version;

    return ( islist( $val->{ S_condsym() } )
          && islist( $val->{ S_condnode() } )
          && _is_number_sv( $val->{ S_condroot() } ) ) ? 1 : 0;
}

# Pure: the same input always produces a byte-identical result, on every port.
sub condense {
    my ($val) = @_;

    my %symset;
    _condense_collect( $val, \%symset );
    my @sym = sort keys %symset;
    my %symid;
    @symid{@sym} = ( 0 .. $#sym );

    my ( @node, %seen );
    my $root = _condense_build( $val, \%symid, \@node, \%seen );

    my $out = _mkmap();
    $out->{ S_condense() } = CONDENSE_VERSION;
    $out->{ S_condsym() }  = \@sym;
    $out->{ S_condnode() } = \@node;
    $out->{ S_condroot() } = $root;
    return $out;
}

# A value that is not condensed comes back unchanged.
sub expand {
    my ($cond) = @_;
    return $cond unless iscondensed($cond);
    return _condense_materialise( $cond, $cond->{ S_condroot() } );
}

# A cursor into a condensed structure. A memo passed in is shared with every
# view it reaches.
sub condenseview {
    my ( $cond, $idx, $memo ) = @_;
    my $start =
      ( !defined $idx || is_none($idx) || is_jnull($idx) )
      ? ( iscondensed($cond) ? $cond->{ S_condroot() } : -1 )
      : $idx;
    return Voxgig::Struct::CondenseView->_new( $cond, $start,
        ref($memo) eq 'HASH' ? $memo : {} );
}

sub _condense_isstr {
    my ($val) = @_;
    return ( defined $val && !ref $val && !_is_number_sv($val) ) ? 1 : 0;
}

sub _condense_collect {
    my ( $n, $symset ) = @_;
    if ( ismap($n) ) {
        for my $k ( _map_keys($n) ) {
            $symset->{$k} = 1;
            _condense_collect( $n->{$k}, $symset );
        }
    }
    elsif ( islist($n) ) {
        _condense_collect( $_, $symset ) for @$n;
    }
    elsif ( _condense_isstr($n) ) {
        $symset->{$n} = 1;
    }
    return;
}

# Post-order, so identical subtrees are interned before a parent refers to them.
sub _condense_build {
    my ( $n, $symid, $node, $seen ) = @_;
    my $enc;
    if ( ismap($n) ) {
        $enc = [CONDENSE_MAP];

        # keysof sorts by code point, as the symbols are, so the key ids ascend for bisection.
        for my $k ( @{ keysof($n) } ) {
            push @$enc, $symid->{$k}, _condense_build( $n->{$k}, $symid, $node, $seen );
        }
    }
    elsif ( islist($n) ) {
        $enc = [ CONDENSE_LIST, map { _condense_build( $_, $symid, $node, $seen ) } @$n ];
    }
    elsif ( _condense_isstr($n) ) {
        $enc = [ CONDENSE_STR, $symid->{$n} ];
    }
    elsif ( defined $n && !ref $n ) {
        $enc = [ CONDENSE_NUM, $n ];
    }
    elsif ( is_jbool($n) ) {
        $enc = [ $$n ? CONDENSE_TRUE : CONDENSE_FALSE ];
    }
    else {
        $enc = [CONDENSE_NULL];
    }
    return _condense_intern( $enc, $node, $seen );
}

# Numbers key by value, as a JS join spells them: 1 and 1.0 share a node.
sub _condense_intern {
    my ( $enc, $node, $seen ) = @_;
    my $key =
      CONDENSE_NUM == $enc->[0]
      ? CONDENSE_NUM . ',' . _condense_numkey( $enc->[1] )
      : CORE::join( ',', map { sprintf( '%d', $_ ) } @$enc );
    return $seen->{$key} if exists $seen->{$key};
    push @$node, $enc;
    return $seen->{$key} = $#$node;
}

sub _condense_numkey {
    my ($n) = @_;
    return 0 == $n * 0 ? _format_number($n) : sprintf( '%g', $n );
}

# A path part as JavaScript's String() spells it.
sub _condense_str {
    my ($val) = @_;
    return 'undefined' if !defined $val || is_none($val);
    return 'null' if is_jnull($val);
    return ( $$val ? 'true' : 'false' ) if is_jbool($val);
    return "$val" unless ref $val;
    return stringify($val);
}

# The encoding of node $idx, or nothing.
sub _condense_enc {
    my ( $cond, $idx ) = @_;
    my $node = $cond->{ S_condnode() };
    return unless islist($node) && defined $idx && !ref $idx && looks_like_number($idx);
    return unless $idx == int($idx) && 0 <= $idx && $idx < @$node;
    my $enc = $node->[$idx];
    return unless islist($enc);
    return $enc;
}

sub _condense_kind {
    my ($enc) = @_;
    my $kind = $enc->[0];
    return ( _is_number_sv($kind) && $kind == int($kind) ) ? $kind : -1;
}

# Symbol $id, or NONE when the table has none.
sub _condense_sym {
    my ( $sym, $id ) = @_;
    return NONE()
      unless islist($sym) && _is_number_sv($id) && $id == int($id) && 0 <= $id && $id < @$sym;
    return $sym->[$id];
}

# Bisect the sorted symbol table: -1 when the string occurs nowhere.
sub _condense_symid {
    my ( $cond, $key ) = @_;
    my $sym = $cond->{ S_condsym() };
    my ( $lo, $hi ) = ( 0, $#$sym );
    while ( $lo <= $hi ) {
        my $mid = ( $lo + $hi ) >> 1;
        my $cmp = _condense_str( $sym->[$mid] ) cmp $key;
        return $mid if 0 == $cmp;
        if   ( $cmp < 0 ) { $lo = $mid + 1 }
        else              { $hi = $mid - 1 }
    }
    return -1;
}

# The node index of $key inside node $idx, or -1. Touches only this node.
sub _condense_child {
    my ( $cond, $idx, $key ) = @_;
    my $enc = _condense_enc( $cond, $idx );
    return -1 unless defined $enc && defined _mapkey($key);

    my $kind = _condense_kind($enc);
    my $k    = _condense_str($key);

    if ( CONDENSE_MAP == $kind ) {
        my $symid = _condense_symid( $cond, $k );
        return -1 if 0 > $symid;

        # Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
        my ( $lo, $hi ) = ( 0, int( ( @$enc - 1 ) / 2 ) - 1 );
        while ( $lo <= $hi ) {
            my $mid = ( $lo + $hi ) >> 1;
            my $pk  = $enc->[ 1 + $mid * 2 ] // -1;
            return $enc->[ 2 + $mid * 2 ] // -1 if $pk == $symid;
            if   ( $pk < $symid ) { $lo = $mid + 1 }
            else                  { $hi = $mid - 1 }
        }
        return -1;
    }

    if ( CONDENSE_LIST == $kind ) {

        # Read as an ordinary list is, so condensing never changes which value a path selects.
        my $i = _listindex( $key, @$enc - 1 );
        return 0 > $i ? -1 : $enc->[ 1 + $i ];
    }

    return -1;
}

# Walk a path from node $idx, returning the node index or -1.
sub _condense_resolve {
    my ( $cond, $idx, $path ) = @_;
    my @parts;
    if ( islist($path) ) {
        @parts = @$path;
    }
    elsif ( !defined $path || is_none($path) || is_jnull($path) ) {
        @parts = ();
    }
    elsif ( _condense_isstr($path) ) {
        @parts = split /\./, $path, -1;
    }
    else {
        @parts = ( _condense_str($path) );
    }

    my $at = $idx;
    for my $part (@parts) {
        return -1 if 0 > $at;
        next if _condense_isstr($part) && '' eq $part;
        $at = _condense_child( $cond, $at, $part );
    }
    return $at;
}

# Node $idx as a fresh, independent tree; NONE when there is no such node.
sub _condense_materialise {
    my ( $cond, $idx ) = @_;
    return NONE() unless defined $idx && !ref $idx && looks_like_number($idx) && 0 <= $idx;
    return _condense_rebuild( $cond, $cond->{ S_condsym() }, $idx );
}

sub _condense_rebuild {
    my ( $cond, $sym, $i ) = @_;
    my $enc = _condense_enc( $cond, $i );
    return NONE() unless defined $enc;
    my $kind = _condense_kind($enc);

    if ( CONDENSE_MAP == $kind ) {
        my $out = _mkmap();
        for ( my $j = 1 ; $j + 1 < @$enc ; $j += 2 ) {
            my $key   = _condense_sym( $sym, $enc->[$j] );
            my $child = _condense_rebuild( $cond, $sym, $enc->[ $j + 1 ] );
            $out->{ _condense_str($key) } = $child unless is_none($key) || is_none($child);
        }
        return $out;
    }
    if ( CONDENSE_LIST == $kind ) {
        my @out;
        for my $item ( @{$enc}[ 1 .. $#$enc ] ) {
            my $child = _condense_rebuild( $cond, $sym, $item );
            push @out, is_none($child) ? $JNULL : $child;
        }
        return \@out;
    }
    return _condense_sym( $sym, $enc->[1] ) if CONDENSE_STR == $kind;
    return $enc->[1]                        if CONDENSE_NUM == $kind;
    return $JTRUE                           if CONDENSE_TRUE == $kind;
    return $JFALSE                          if CONDENSE_FALSE == $kind;
    return $JNULL;
}

# The keys of node $idx, without materialising any of its values.
sub _condense_keys {
    my ( $cond, $idx ) = @_;
    my $enc = _condense_enc( $cond, $idx );
    return [] unless defined $enc;
    my $kind = _condense_kind($enc);
    if ( CONDENSE_MAP == $kind ) {
        my $sym = $cond->{ S_condsym() };
        my @out;
        for ( my $j = 1 ; $j < @$enc ; $j += 2 ) {
            my $key = _condense_sym( $sym, $enc->[$j] );
            push @out, _condense_str($key) unless is_none($key);
        }
        return \@out;
    }
    return [ map { "$_" } 0 .. $#$enc - 1 ] if CONDENSE_LIST == $kind;
    return [];
}

# Map pair count, list length, else 0.
sub _condense_size {
    my ( $cond, $idx ) = @_;
    my $enc = _condense_enc( $cond, $idx );
    return 0 unless defined $enc;
    my $kind = _condense_kind($enc);
    return int( ( @$enc - 1 ) / 2 ) if CONDENSE_MAP == $kind;
    return scalar(@$enc) - 1 if CONDENSE_LIST == $kind;
    return 0;
}

# ----------------------------------------------------------------------------
# A view into a condensed structure. Reads resolve by node index and touch only
# the nodes on the path; nothing is decoded until a value is asked for.
# ----------------------------------------------------------------------------

package Voxgig::Struct::CondenseView;

sub _new {
    my ( $class, $cond, $start, $memo ) = @_;
    return bless { cond => $cond, start => $start, memo => $memo }, $class;
}

# The value at a path, materialised: a container comes back as a fresh copy.
sub get {
    my ( $self, $path ) = @_;
    my $at = Voxgig::Struct::_condense_resolve( $self->{cond}, $self->{start}, $path );
    return Voxgig::Struct::_condense_materialise( $self->{cond}, $at );
}

sub keys {
    my ( $self, $path ) = @_;
    my $at = Voxgig::Struct::_condense_resolve( $self->{cond}, $self->{start}, $path );
    return 0 > $at ? [] : Voxgig::Struct::_condense_keys( $self->{cond}, $at );
}

sub has {
    my ( $self, $path ) = @_;
    my $at = Voxgig::Struct::_condense_resolve( $self->{cond}, $self->{start}, $path );
    return 0 <= $at ? 1 : 0;
}

# A view at a path, sharing this view's memo.
sub at {
    my ( $self, $path ) = @_;
    my $at = Voxgig::Struct::_condense_resolve( $self->{cond}, $self->{start}, $path );
    return __PACKAGE__->_new( $self->{cond}, $at, $self->{memo} );
}

sub value {
    my ($self) = @_;
    return Voxgig::Struct::_condense_materialise( $self->{cond}, $self->{start} );
}

sub size {
    my ($self) = @_;
    return 0 > $self->{start} ? 0 : Voxgig::Struct::_condense_size( $self->{cond}, $self->{start} );
}

sub exists {
    my ($self) = @_;
    return 0 <= $self->{start} ? 1 : 0;
}

# A SHARED materialisation: the same node for the same index, in every view
# sharing the memo. Mutating it changes what every one of them reads.
sub ref {
    my ($self) = @_;
    my $memo  = $self->{memo};
    my $k     = "$self->{start}";
    my $found = $memo->{$k};
    if ( !defined $found || Voxgig::Struct::is_none($found) ) {
        $found = Voxgig::Struct::_condense_materialise( $self->{cond}, $self->{start} );
        $memo->{$k} = $found;
    }
    return $found;
}

package Voxgig::Struct;

1;
