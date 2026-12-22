use 5.018;
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Time::HiRes qw(time);
use Voxgig::Struct qw();

my $s     = '`' . ( '1' x 64000 );
my $start = time;
is( Voxgig::Struct::inject( { a => $s }, {} )->{a}, $s, 'inject: an unclosed string is left as it is' );
is( Voxgig::Struct::validate( { a => $s }, { a => $s } )->{a}, $s, 'validate: an unclosed string is a value' );
is( Voxgig::Struct::inject( { a => $s . '``' }, {} )->{a}, '`', 'inject: the second backtick is not the last' );
my $ms = ( time - $start ) * 1000;
cmp_ok( $ms, '<', 1000, 'inject-unclosed-backtick-is-linear' );

is( Voxgig::Struct::inject( { x => "`a`\n" }, { a => 1 } )->{x}, "1\n", 'inject-full-excludes-final-newline' );

done_testing();
