#!/usr/bin/perl
# Convert the first worksheet of an .xlsx file to tab-separated text on stdout.
# Uses only core Perl and the system unzip, because this Mac has no working Python.
#
# Usage: xlsx_to_tsv.pl <file.xlsx> [sheet number, default 1]

use strict;
use warnings;

my ($file, $sheet) = @ARGV;
die "usage: xlsx_to_tsv.pl <file.xlsx> [sheet]\n" unless defined $file;
$sheet ||= 1;

sub unzip_member {
    my ($member) = @_;
    open(my $fh, '-|', 'unzip', '-p', $file, $member) or die "unzip failed: $!\n";
    local $/;
    my $data = <$fh>;
    close $fh;
    return defined $data ? $data : '';
}

sub decode {
    my ($s) = @_;
    $s =~ s/&lt;/</g; $s =~ s/&gt;/>/g; $s =~ s/&quot;/"/g; $s =~ s/&apos;/'/g;
    $s =~ s/&#(\d+);/chr($1)/ge; $s =~ s/&#x([0-9a-fA-F]+);/chr(hex($1))/ge;
    $s =~ s/&amp;/&/g;
    $s =~ s/[\t\r\n]+/ /g;
    return $s;
}

my @shared;
my $sst = unzip_member('xl/sharedStrings.xml');
while ($sst =~ m{<si>(.*?)</si>}gs) {
    my $si = $1;
    my $text = '';
    $text .= $1 while $si =~ m{<t(?:\s[^>]*)?>(.*?)</t>}gs;
    push @shared, decode($text);
}

my $xml = unzip_member("xl/worksheets/sheet$sheet.xml");
binmode(STDOUT, ':utf8');
while ($xml =~ m{<row[^>]*>(.*?)</row>}gs) {
    my $row = $1;
    my @cells;
    while ($row =~ m{<c\s([^>]*?)(?:/>|>(.*?)</c>)}gs) {
        my ($attrs, $body) = ($1, defined $2 ? $2 : '');
        my ($ref) = $attrs =~ /\br="([A-Z]+)\d+"/ or next;
        my ($type) = $attrs =~ /\bt="([^"]+)"/;
        my $col = 0;
        $col = $col * 26 + (ord($_) - 64) for split //, $ref;
        my $val = '';
        if (defined $type && $type eq 's') {
            my ($i) = $body =~ m{<v>(\d+)</v>};
            $val = defined $i ? $shared[$i] : '';
        } elsif (defined $type && $type eq 'inlineStr') {
            $val .= $1 while $body =~ m{<t(?:\s[^>]*)?>(.*?)</t>}gs;
            $val = decode($val);
        } else {
            ($val) = $body =~ m{<v>(.*?)</v>}s;
            $val = defined $val ? decode($val) : '';
        }
        $cells[$col - 1] = $val;
    }
    print join("\t", map { defined $_ ? $_ : '' } @cells), "\n";
}
