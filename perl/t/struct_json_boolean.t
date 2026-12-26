#!perl
# The corpus again, with its booleans left as JSON::PP decoded them.

use 5.018;
use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin";

use OmniBridge;

$OmniBridge::JSON_BOOLEAN = 1;

do "$FindBin::Bin/struct.t" or die $@ || $!;
