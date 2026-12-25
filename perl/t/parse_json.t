use 5.018;
use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Time::HiRes qw(gettimeofday tv_interval);
use Voxgig::Struct qw();

binmode( Test::More->builder->$_, ':encoding(UTF-8)' ) for qw(output failure_output todo_output);

my @warned;
my $parse = sub {
    local $SIG{__WARN__} = sub { push @warned, $_[0] };
    return Voxgig::Struct::parse_json(@_);
};

my @refused = (
    '',         ' ',          '{"a":}',     '[1,]',      '[,1]',      '{"a":1,}',
    '{,}',      '-',          '--1',        '1e',        '1e+',       '1-2',
    '1.5.5',    '01',         '-01',        '+1',        '1.',        '.5',
    '1.e2',     '0x10',       '1_000',      'NaN',       'Infinity',  '-Infinity',
    'x',        'nul',        'tru',        'truex',     'True',      "'a'",
    '"abc',     '"abc\\',     '"\\v"',      '"\\x01"',   '"\\u12"',   '"\\u12G4"',
    '"\\u+123"', "\"a\nb\"",  "\"a\tb\"",   "\"\x00\"",  "\"\x1f\"",  "\x{FEFF}{}",
    "\x{A0}1",  "\x0B1",      "1\x0C",      '{"a" 1}',   '{a:1}',     '[1 2]',
    '{"a":1 "b":2}', '[1]]',  '{}{}',       '1 2',       '[',         '{',
    '{"a"',     '{"a":',      '[1',         '{"a":1',    ']',         '}',
);
for my $text (@refused) {
    my $got = eval { $parse->($text); 1 };
    ok( !$got, 'refuses ' . Voxgig::Struct::stringify($text) );
    like( $@, qr/^JSON: .* at pos \d+/, '  and says where' );
}

is( $parse->('"\\ud83d\\ude00"'), "\x{1F600}", 'an escaped surrogate pair is one character' );
is( $parse->('"\\uD83D\\uDE00"'), "\x{1F600}", 'in either case' );
is( length( $parse->('"\\ud83d"') ),        1, 'a lone escaped surrogate is kept' );
is( length( $parse->('"\\ud83d\\u0041"') ), 2, 'a high surrogate before an ordinary escape is kept' );
is( $parse->('"\\" \\\\ \\/ \\b \\f \\n \\r \\t \\u0041 \\u00e9"'), "\" \\ / \x08 \x0C \x0A \x0D \x09 A \x{e9}", 'every escape' );
is( $parse->("\"\x{7f} \x{2028} \x{1F600} é\""), "\x{7f} \x{2028} \x{1F600} é", 'characters a string may hold raw' );

my @numbers = (
    [ '0', 0 ],          [ '-0', 0 ],      [ '-1', -1 ],        [ '10', 10 ],
    [ '0.5', 0.5 ],      [ '-0.5e1', -5 ], [ '1e5', 100000 ],   [ '1E+2', 100 ],
    [ '1e-2', 0.01 ],    [ '0e0', 0 ],     [ '1.25E2', 125 ],   [ " \t\r\n7 \n", 7 ],
);
for my $row (@numbers) {
    my ( $text, $want ) = @$row;
    my $got = $parse->($text);
    cmp_ok( $got, '==', $want, 'reads ' . Voxgig::Struct::stringify($text) );
    is( Voxgig::Struct::typify($got) & Voxgig::Struct::T_number(), Voxgig::Struct::T_number(), '  as a number' );
}
is( Voxgig::Struct::typify( $parse->('"7"') ) & Voxgig::Struct::T_string(), Voxgig::Struct::T_string(), 'a string of digits stays a string' );

my $doc = $parse->(qq( {"b" : [ true , false , null , [ ] , { } ] , "a":{"é":"x" , "":1} , "b2":"" } ));
is( Voxgig::Struct::jsonify( $doc, { indent => 0 } ), '{"b":[true,false,null,[],{}],"a":{"é":"x","":1},"b2":""}', 'a document keeps its key order' );
is( Voxgig::Struct::jsonify( $parse->('{"a":1,"b":2,"a":3}'), { indent => 0 } ), '{"a":3,"b":2}', 'a repeated key takes the last value' );

my $deep = $parse->( ( '[' x 500 ) . ( ']' x 500 ) );
is( ref($deep), 'ARRAY', 'reads 500 levels' );

# The same text, held as bytes and as UTF-8, reads in like time.
{
    my $narrow = '[' . CORE::join( ',', map { qq("item-$_") } 1 .. 6000 ) . ']';
    my $wide   = $narrow;
    substr( $wide, 2, 1 ) = "\x{e9}";
    utf8::upgrade($wide);
    my $t0          = [gettimeofday];
    my $from_narrow = $parse->($narrow);
    my $narrow_time = tv_interval($t0);
    $t0 = [gettimeofday];
    my $from_wide = $parse->($wide);
    my $wide_time = tv_interval($t0);
    is( scalar(@$from_wide), scalar(@$from_narrow), 'the UTF-8 text reads whole' );
    is( $from_wide->[0], "\x{e9}tem-1", '  with its character' );
    cmp_ok( $wide_time, '<', 1 + 20 * $narrow_time,
        sprintf( 'and in like time (%.3fs against %.3fs)', $wide_time, $narrow_time ) );
}

is( scalar(@warned), 0, 'no warning is raised' ) or diag(@warned);

done_testing();
