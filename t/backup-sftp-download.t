#!/usr/bin/perl
# Exercise OpenSSH's path parsing against a local SFTP server.
package virtual_server;
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Path qw(remove_tree);
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json decode_json);

my ($server) = grep { -x } map { "$_/sftp-server" }
	qw(/usr/libexec /usr/lib/openssh /usr/libexec/openssh /usr/lib/ssh);
my ($client) = grep { -x } map { "$_/sftp" } split(/:/, $ENV{'PATH'});
plan(skip_all => 'sftp and sftp-server are needed') if (!$server || !$client);

my $base = tempdir(CLEANUP => 1);
my ($count, $sessions) = (0, 0);
# Supply Webmin's file and metadata operations for the temporary tree.
sub transname { return "$base/".(++$count); }
sub get_default_s3_account { return undef; }
sub check_ip6address { return 0; }
sub has_command { return $_[0]; }
sub split_quoted_string { return split(/ /, $_[0]); }
sub backquote_command { return scalar(`$_[0]`); }
sub text { return join(' ', @_); }
sub make_dir { return mkdir($_[0]); }
sub unlink_file { remove_tree(@_); }
sub unserialise_variable { return decode_json($_[0]); }
sub read_file_contents
{
open(my $fh, '<', $_[0]) or return undef;
local $/;
return <$fh>;
}

do "$FindBin::Bin/../virtual-server-lib-funcs.pl" or die $@ || $!;
do "$FindBin::Bin/../backups-lib.pl" or die $@ || $!;

# Run the generated commands without an SSH login.
no warnings qw(redefine once);
*get_domain_by = sub { return undef; };
*sftp_commands = sub {
	$sessions++;
	open(my $fh, '>', "$base/commands") or die $!;
	print $fh map { "$_\n" } @{$_[3]};
	close($fh);
	return scalar(`\Q$client\E -D \Q$server\E < \Q$base\E/commands 2>&1`);
	};

# Use the directory name as the archive contents to catch wrong matches.
sub remote_dir
{
my ($name, %files) = @_;
mkdir("$base/$name") or die $!;
foreach my $file (keys %files) {
	open(my $fh, '>', "$base/$name/$file") or die $!;
	print $fh $files{$file} ? encode_json($files{$file}) : $name;
	}
return "sftp://user:pass\@host:$base/$name";
}

my $a = { 'a.test' => [ 'dir' ] };
my $b = { 'b.test' => [ 'dir' ] };
my $both = [ 'a.test', 'b.test' ];
my %one = ('a.test.tar.gz' => undef, 'a.test.tar.gz.info' => $a);
my $plain = remote_dir('plain', %one, 'b.test.zip' => undef, 'c.test.tar' => undef);
my $dir = transname();
is(download_backup($plain, $dir, $both), undef, 'two domains downloaded');
ok(-f "$dir/a.test.tar.gz" && -f "$dir/a.test.tar.gz.info" &&
   -f "$dir/b.test.zip", 'both domains, including one without metadata');
ok(!-e "$dir/c.test.tar", 'unrequested domain excluded');
is($sessions, 1, 'one SFTP session for both domains');

my %wrong = ('a.test.tar.gz' => undef, 'a.test.tar.gz.info' => { 'c.test' => ['dir'] });
my $shared = remote_dir('shared', %wrong, 'all.tar.gz' => undef,
			 'all.tar.gz.info' => { %$a, %$b });
$dir = transname();
ok(!download_backup($shared, $dir, $both) && -f "$dir/all.tar.gz" && -f "$dir/all.tar.gz.info",
   'fall back to a shared archive when the named file holds another domain');
is(download_backup(remote_dir('wrong', %wrong), transname(), ['a.test']),
   'restore_emissingarchive a.test', 'wrong domain rejected');
ok(download_backup("$plain/gone", transname(), $both), 'missing source reported');

# Without .info, a renamed archive can only be identified by its contents.
open(my $feature, '>', "$base/b.test_dir") or die $!;
close($feature);
system('tar', 'cf', "$base/b.tar", '-C', $base, 'b.test_dir') == 0
	or die "Cannot create test archive";
foreach my $name ('other.tar', 'other.tgz', 'other') {
	my $url = remote_dir("with $name", %one);
	link("$base/b.tar", "$base/with $name/$name") or die $!;
	is(download_backup($url, transname(), ['d.test']),
	   'restore_emissingarchive d.test', "$name does not hide a missing domain");
	$dir = transname();
	ok(!download_backup($url, $dir, ['b.test']) && -f "$dir/$name",
	   "$name is identified by its contents");
	}

my $missing = remote_dir('missing', %one, 'a.test.tar.gz.dom' => {
	'a.test' => { dom => 'a.test' } }, 'b.test.tar.gz.info' => $b);
is(download_backup($missing, transname(), $both),
   'restore_emissingarchive b.test', 'metadata alone is not an archive');
my ($preview) = backup_contents($missing, 1);
is_deeply([sort keys %$preview], ['a.test'], 'only one archive in preview');
$sessions = 0;
is(download_backup($missing, transname(), $both, undef, 0, undef, undef, $preview),
   'restore_emissingarchive b.test', 'missing archive after preview');
# The restore skips settings that a backup lacks, so they are not required.
is(download_backup($missing, transname(), ['a.test'], ['config'],
		   0, undef, undef, $preview),
   undef, 'absent settings are skipped after preview');
is(download_backup($missing, transname(), $both),
   'restore_emissingarchive b.test', 'check cached files when no preview is supplied');
is($sessions, 0, 'reuse the directory downloaded for preview');

# A logged restore can limit the preview to the owner's domains.
my $logged = remote_dir('logged', %one, 'a.test.tar.gz.dom' => {
	'a.test' => { dom => 'a.test' } }, 'other.tar.info' => $b);
link("$base/b.tar", "$base/logged/other.tar") or die $!;
my ($contents) = backup_contents($logged, 1);
is_deeply([sort keys %$contents], $both, 'preview identifies a renamed archive');
delete($contents->{'a.test'});
$sessions = 0;
is(download_backup($logged, transname(), ['b.test'], undef, 0, undef, undef,
		   $contents),
   undef, 'reuse a renamed archive identified by the preview');
is(download_backup($logged, transname(), $both, undef, 0, undef, undef, $contents),
   'restore_emissingarchive a.test', 'honor the filtered preview passed by the caller');
is($sessions, 0, 'checking the preview needs no new SFTP session');

$dir = transname();
is(download_backup(remote_dir('nosettings', %one), $dir, ['a.test'], ['config']),
   undef, 'absent settings do not stop a domain restore');
ok(-f "$dir/a.test.tar.gz", 'domain archive kept without settings');
is(download_backup(remote_dir('nosettings2', %one), transname(), undef, ['config']),
   undef, 'absent settings do not fail a settings-only restore');
my $settings = remote_dir('settings', %one, 'virtualmin.tar.gz' => undef);
$sessions = 0;
$dir = transname();
ok(!download_backup($settings, $dir, undef, ['config']) && $sessions == 1 &&
   -f "$dir/virtualmin.tar.gz" && !-e "$dir/a.test.tar.gz",
   'settings alone are selected');

remote_dir('daily1', %one);
foreach my $name ('daily[1]', 'daily?', 'daily*', 'daily:1300', 'd "q" \'s\' #1 \\[x') {
	my $url = remote_dir($name, %one);
	$sessions = 0;
	$dir = transname();
	my $err = download_backup($url, $dir, ['a.test']);
	is(read_file_contents("$dir/a.test.tar.gz"), $name, "$name is literal");
	ok(!$err && $sessions == 1, "$name needs no second download");
	my $temp = transname();
	download_backup($url, $temp, undef, undef, 1);
	ok(-r "$temp/a.test.tar.gz.info", "$name can be previewed");
	}

done_testing();
