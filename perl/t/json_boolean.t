#!perl
# A boolean that a JSON library made is a boolean in every function, and comes
# back as the object that went in.

use 5.018;
use strict;
use warnings;

use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP ();
use Scalar::Util qw(refaddr);

use Voxgig::Struct qw();

# JSON::XS and Cpanel::JSON::XS are not core, so one class is blessed by hand.
my %library = (
    'JSON::PP'          => [ JSON::PP::false(), JSON::PP::true() ],
    'Types::Serialiser' => [ map { my $n = $_; bless \$n, 'Types::Serialiser::Boolean' } 0, 1 ],
);

my @own = ( Voxgig::Struct::JFALSE(), Voxgig::Struct::JTRUE() );

sub compact { return Voxgig::Struct::jsonify( $_[0], { indent => 0 } ) }

sub kind { return Voxgig::Struct::typename( Voxgig::Struct::typify( $_[0] ) ) }

# The message validate dies with, or nothing.
sub refusal {
    my ( $data, $spec ) = @_;
    return eval { Voxgig::Struct::validate( $data, $spec ); 1 } ? '' : $@ =~ s/ at \S+ line .*//sr;
}

subtest 'control: what is no boolean stays what it was' => sub {
    is( kind(1),   'integer',  'one' );
    is( kind(0),   'integer',  'zero' );
    is( kind(''),  'string',   'an empty string' );
    is( kind( \1 ), 'instance', 'a reference to one' );
    is( kind( bless \( my $one = 1 ), 'Other::Boolean' ), 'instance', 'a scalar of another class' );
    is( compact( [ 1, 0, '', \1 ] ), '[1,0,"",null]', 'jsonify' );
    is(
        refusal( { a => 1 }, { a => '`$BOOLEAN`' } ),
        'Expected field a to be boolean, but found integer: 1.',
        'validate'
    );
};

for my $name ( sort keys %library ) {
    for my $n ( 0, 1 ) {
        my $bool = $library{$name}[$n];
        my $text = $n ? 'true' : 'false';

        my $same = sub {
            my ( $got, $what ) = @_;
            return ok( ref $got && refaddr($got) == refaddr($bool), "$what keeps the object" );
        };

        subtest "$name $text" => sub {
            is( Voxgig::Struct::typify($bool), Voxgig::Struct::typify( $own[$n] ), 'typify' );
            is( kind($bool),                                 'boolean',            'typename' );
            is( compact( { active => $bool } ),              qq({"active":$text}), 'jsonify' );
            is( Voxgig::Struct::jsonify( [$bool] ),          "[\n  $text\n]",      'jsonify with an indent' );
            is( Voxgig::Struct::stringify( { a => $bool } ), "{a:$text}",          'stringify' );
            is( Voxgig::Struct::size($bool),                 $n,                   'size' );
            is( Voxgig::Struct::escurl($bool),               $text,                'escurl' );
            is( Voxgig::Struct::escre($bool),                $text,                'escre' );

            for my $test (qw(isnode ismap islist iskey isempty isfunc)) {
                ok( !Voxgig::Struct->can($test)->($bool), $test );
            }

            is( Voxgig::Struct::getprop( $bool, 'a', 'ALT' ), 'ALT', 'getprop on it' );
            $same->( Voxgig::Struct::getprop( { a => $bool }, 'a' ), 'getprop' );
            $same->( Voxgig::Struct::clone( { a => $bool } )->{a}, 'clone' );
            $same->( Voxgig::Struct::merge( [ { a => { b => 1 } }, { a => $bool } ] )->{a}, 'merge' );

            my @seen;
            Voxgig::Struct::walk( { a => [$bool] }, sub { push @seen, kind( $_[1] ); return $_[1] } );
            is( "@seen", 'map list boolean', 'walk' );

            my $data = { a => $bool };
            my $inj  = Voxgig::Struct::inject( { x => '`a`', y => 'is `a`' }, $data );
            $same->( $inj->{x}, 'inject' );
            is( $inj->{y}, "is $text", 'inject into a string' );

            my $format = sub { return [ '`$FORMAT`', @_ ] };
            my $out    = Voxgig::Struct::transform(
                $data,
                {
                    x       => '`a`',
                    upper   => $format->( 'upper',   '`a`' ),
                    lower   => $format->( 'lower',   '`a`' ),
                    string  => $format->( 'string',  '`a`' ),
                    number  => $format->( 'number',  '`a`' ),
                    integer => $format->( 'integer', '`a`' ),
                    concat  => $format->( 'concat', [ '`a`', '!' ] ),
                }
            );
            $same->( $out->{x}, 'transform' );
            is( $out->{upper},   uc $text, '$FORMAT upper' );
            is( $out->{lower},   $text,    '$FORMAT lower' );
            is( $out->{string},  $text,    '$FORMAT string' );
            is( $out->{number},  $n,       '$FORMAT number' );
            is( $out->{integer}, $n,       '$FORMAT integer' );
            is( $out->{concat},  "$text!", '$FORMAT concat' );

            $same->( Voxgig::Struct::validate( $data, { a => '`$BOOLEAN`' } )->{a}, 'validate' );
            is( refusal( $data, { a => $own[1] } ), '', 'validate by a default' );
            is( refusal( { a => $own[1] }, $data ), '', 'validate with it as the default' );
            is( refusal( $data, { a => [ '`$EXACT`', $own[$n] ] } ), '', '$EXACT' );
            is(
                refusal( $data, { a => [ '`$EXACT`', $own[ 1 - $n ] ] } ),
                "Expected field a to be exactly equal to $own[ 1 - $n ], but found boolean: $text.",
                '$EXACT with the other'
            );
            is(
                refusal( $data, { a => '`$STRING`' } ),
                "Expected field a to be string, but found boolean: $text.",
                'validate as a string'
            );
            is( refusal( { a => 1, b => 2 }, { a => 1, '`$OPEN`' => $bool } ),
                $n ? '' : 'Unexpected keys at field <root>: b', '$OPEN' );

            my $found = sub {
                my ( $val, $query ) = @_;
                return scalar @{ Voxgig::Struct::select( { r => { a => $val } }, { a => $query } ) };
            };
            is( $found->( $bool, $own[$n] ),                 1, 'select' );
            is( $found->( $bool, $own[ 1 - $n ] ),           0, 'select by the other' );
            is( $found->( $own[$n], $bool ),                 1, 'select with it in the query' );
            is( $found->( $bool, { '`$GTE`' => $own[$n] } ), 1, 'select by $GTE' );

            my $condensed = Voxgig::Struct::condense( { a => $bool } );
            is( compact( Voxgig::Struct::expand($condensed) ), qq({"a":$text}), 'condense' );
        };
    }
}

done_testing();
