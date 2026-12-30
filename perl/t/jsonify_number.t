use 5.018;
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Voxgig::Struct qw();

# The extremes of a double, and integers past 2**53, which the JSON corpus cannot hold.
my $inf = 9**9**9;
my @rows = (
    [ 53.3498053,              '53.3498053' ],
    [ -53.3498053,             '-53.3498053' ],
    [ 1234567.89,              '1234567.89' ],
    [ 1999.995,                '1999.995' ],
    [ 0.000123456789,          '0.000123456789' ],
    [ 1765432109876.5,         '1765432109876.5' ],
    [ 0.1234567890123456,      '0.1234567890123456' ],
    [ 0.30000000000000004,     '0.30000000000000004' ],
    [ 1e15,                    '1000000000000000' ],
    [ 1e21,                    '1e+21' ],
    [ 2**63,                   '9223372036854776000' ],
    [ 1.5e-7,                  '1.5e-7' ],
    [ 0.000001,                '0.000001' ],
    [ 123e-20,                 '1.23e-18' ],
    [ 4503599627370495.5,      '4503599627370495.5' ],
    [ 5e-324,                  '5e-324' ],
    [ 2.2250738585072014e-308, '2.2250738585072014e-308' ],
    [ -1.7976931348623157e308, '-1.7976931348623157e+308' ],
    # The nearest sixteen digits do not read back; the sixteen above do.
    [ 2**-1017,         '7.120236347223045e-307' ],
    [ -0.0 * 1.0,       '0' ],
    [ $inf - $inf,      'null' ],
    [ $inf,             'null' ],
    [ -$inf,            'null' ],
    [ 9007199254740993, '9007199254740993' ],
    [ -9223372036854775807 - 1, '-9223372036854775808' ],
);
for my $row (@rows) {
    my ( $num, $text ) = @$row;
    is( Voxgig::Struct::jsonify( $num, { indent => 0 } ), $text, "writes $text" );
}
is( Voxgig::Struct::jsonify( [ 0.5, 1234567.89 ], { indent => 0 } ), '[0.5,1234567.89]', 'in a list' );

# A key and a path part are the whole part, whose value they keep.
for my $row (
    [ 9007199254740993, '9007199254740993' ],
    [ 1e19,             '10000000000000000000' ],
    [ -1e19,            '-10000000000000000000' ],
    [ 1e21,             '1e+21' ],
    [ -2.5,             '-3' ],
    [ 5.0,              '5' ],
    )
{
    my ( $num, $key ) = @$row;
    is( Voxgig::Struct::strkey($num), $key, "the key $key" );
    is( Voxgig::Struct::pathify( [ 'a', $num ] ), "a.$key", "the path a.$key" );
}

# A scalar that a program used both ways: a text stays one unless it is a number's own text.
for my $text ( '007', '01234', '1.50', '1e3', ' 7', '+5', '.5', '12', '0.5', '-3', '1e+21' ) {
    my $used = "$text";
    my $sum  = $used + 1;
    my $kept = $text =~ /^(?:12|0\.5|-3|1e\+21)$/ ? $text : qq("$text");
    is( Voxgig::Struct::jsonify( { 'a' => $used }, { indent => 0 } ), qq({"a":$kept}), "'$text' used as a number" );
    is( Voxgig::Struct::typename( Voxgig::Struct::typify($used) ), $kept eq $text ? ( $text =~ /\./ ? 'decimal' : 'integer' ) : 'string',
        "the type of '$text' used as a number" );
}
for my $num ( 7, 1234567.89, 0.1 + 0.2, 1e21, -0.5 ) {
    my $kept = Voxgig::Struct::jsonify($num);
    my $used = $num;
    my $text = "a $used";
    is( Voxgig::Struct::jsonify($used), $kept, "$kept used as a text" );
}

my $ids = [ 9007199254740992, 9007199254740993, 5, 5.0, $inf, -$inf ];
is( join( ' ', @{ Voxgig::Struct::expand( Voxgig::Struct::condense($ids) ) } ), join( ' ', @$ids ),
    'condense keeps two numbers that differ by one apart' );

done_testing();
