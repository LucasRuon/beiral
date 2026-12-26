# Usage: perl mediabridge.pl <dylib> <stream|command>
use strict; use warnings; use DynaLoader;
my ($lib, $mode) = @ARGV;
my $h = DynaLoader::dl_load_file($lib, 0) or die "failed to load $lib\n";
my $fn = $mode eq 'stream' ? 'mn_stream' : 'mn_command';
my $sym = DynaLoader::dl_find_symbol($h, $fn) or die "missing symbol $fn\n";
my $xs = DynaLoader::dl_install_xsub("main::$fn", $sym);
&$xs;
