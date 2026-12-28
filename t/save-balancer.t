#!/usr/bin/perl

use strict;
use warnings;
use FindBin;
use Test::More;
our (%in, $b, $oldb);

# Run the editor's save handler up to the configuration write.
local $INC{'./virtual-server-lib.pl'} = __FILE__;
my $member = 'http://127.0.0.1:38123 upgrade=any';
my $other = 'https://127.0.0.1:38124';
my $current = $member;
my ($pending, $saved);

sub ReadParse { }
sub licence_status { }
sub get_domain { return {}; }
sub can_edit_domain { 1 }
sub can_edit_forward { 1 }
sub has_proxy_balancer { 2 }
sub domain_has_website { 'web' }
sub error_setup { }
sub obtain_lock_web {
	# A competing save may finish while this request waits for the lock.
	$current = $pending if (defined($pending));
	}
sub list_proxy_balancers {
	return { path => '/', balancer => 'podman', urls => [ $current ] };
	}
sub add_unix_localhost { }
sub error { die "$_[0]\n"; }
sub text { return $_[0]; }
sub save_proxy {
	$saved = $_[1]->{'urls'};
	die "saved\n";
	}
sub modify_proxy_balancer { save_proxy(@_); }
sub create_proxy_balancer { save_proxy(@_); }

sub submit {
	my ($urls, $new) = @_;
	local %in = (old => '/', path => '/', urls => $urls, new => $new);
	local ($b, $oldb);
	$saved = undef;
	do "$FindBin::Bin/../save_balancer.cgi";
	return $@;
	}

is(submit($member), "saved\n", 'save the unchanged proxy');
is_deeply($saved, [$member], 'keep the upgrade option on its destination');
is(submit("$other\r\n$member"), "saved\n", 'add another destination');
is_deeply($saved, [$other, $member], 'keep options with the original URL');
is(submit($other), "saved\n", 'replace the destination with a plain URL');
is_deeply($saved, [$other], 'do not transfer options to the replacement');

for my $case (
	["$other\r\n$member", 1, 'create a new proxy with options'],
	["$other upgrade=any", 0, 'copy options to another destination'],
	["$other\r\n$member retry=1", 0, 'change options on the last line']) {
	is(submit(@$case[0,1]), "balancer_eurl\n", "reject request to $case->[2]");
	is($saved, undef, 'no destinations written');
	}

$pending = "$other upgrade=any";
is(submit($member), "balancer_eurl\n", 'reject a destination replaced while waiting');
is($saved, undef, 'do not restore the old destination');

done_testing();
