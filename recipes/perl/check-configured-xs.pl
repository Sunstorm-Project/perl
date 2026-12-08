use strict;use warnings;use Config;
my @extensions=split /\s+/,$Config{dynamic_ext};@extensions or die "empty XS set\n";
for my $name(@extensions){my ($base)=$name=~m{([^/]+)$};-s "lib/auto/$name/$base.so" or die "missing configured XS $name\n";}
print scalar(@extensions)," configured XS outputs present\n";
