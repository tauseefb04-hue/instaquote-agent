#!/usr/bin/perl
# Fill the user's InstaQuote Excel template ("NSN Template_Field names") with every quotable row.
#
# Usage: fill_template.pl <template.xlsx> <work_dir> <output.xlsx>
#
# Reads <work_dir>/results.tsv and <work_dir>/matches.tsv. Rows with no cost, no COO, or a unit
# of measure that isn't 2 characters are left out and listed in <work_dir>/template_skipped.tsv.
# The output keeps only the template sheet; the instructions sheet is removed so the upload has
# one sheet. NSNs are written as text so Excel can't turn them into 7.49E+12.

use strict;
use warnings;
use File::Temp qw(tempdir);
use POSIX qw(strftime);

# Company defaults, following the template's instructions sheet. Change them here.
my %SET = (
    action        => 'N',     # N = New quote
    demand_type   => 'NSN',
    daro          => 30,
    valid_days    => 30,
    nsn_type      => 'B',     # S = Spec, E = Equal, B = Brand (quoting the exact AbilityOne item)
    contract_type => 'OM',    # Open Market
    add_docs      => 'N',     # only required when NSN type is E
    hazmat        => 'N',
    markup        => 1.20,
    lci_only      => 1,       # 1 = quote only items on the LCI cost list; 0 = include others, highlighted yellow
    mot           => 1,       # Minimum order threshold (column K): 1 = no minimum
);
my %COO = (USA => 'US', 'UNITED STATES' => 'US', US => 'US');

my ($template, $work, $output) = @ARGV;
die "usage: fill_template.pl <template.xlsx> <work_dir> <output.xlsx>\n" unless defined $output;

sub read_tsv {
    my ($path) = @_;
    open(my $fh, '<:utf8', $path) or die "Can't read $path: $!\n";
    my $head = <$fh>;
    my @rows;
    while (my $line = <$fh>) { $line =~ s/[\r\n]+$//; push @rows, [split /\t/, $line, -1]; }
    return @rows;
}

sub esc {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s =~ s/"/&quot;/g;
    return $s;
}

# The template allows no special characters in the description.
sub clean_desc {
    my ($s) = @_;
    $s =~ s{(\d+)[- ](\d+)/(\d+)}{0 + sprintf('%.3f', $1 + $2 / $3)}ge;   # 4-5/8 -> 4.625
    $s =~ s{\b(\d+)/(\d+)\b}{0 + sprintf('%.3f', $1 / $2)}ge;               # 1/2 -> 0.5
    $s =~ s/(\d)\s*["`\x{201D}]/$1 in/g;
    $s =~ s/&/ and /g;
    $s =~ s/#\s*(\d)/No $1/g;
    $s =~ s/%/ percent/g;
    $s =~ s/[^A-Za-z0-9. ]+/ /g;
    $s =~ s/\s+/ /g; $s =~ s/^ | $//g;
    return substr($s, 0, 500);
}

sub col {
    my ($n) = @_;
    my $s = '';
    while ($n > 0) { my $r = ($n - 1) % 26; $s = chr(65 + $r) . $s; $n = int(($n - 1) / 26); }
    return $s;
}

my %dem;
$dem{$_->[0]} = $_ for read_tsv("$work/matches.tsv");

my $valid = strftime('%m/%d/%Y', localtime(time + $SET{valid_days} * 86400));
my (@out, @skipped, @yellow);
for my $r (read_tsv("$work/results.tsv")) {
    my ($nsn, $desc, $uom, $cage, $part, $mfr, $cost, $pkg, $mot, $coo) = @$r;
    my $country = $COO{uc($coo // '')} // (uc($coo // '') =~ /^[A-Z]{2}$/ ? uc($coo) : undef);
    my $why = $cost eq '' ? 'no price'
            : $SET{lci_only} && ($r->[10] // '') ne 'LC Industries wholesale' ? 'not on the LCI cost list'
            : !$country   ? 'no 2-letter country of origin'
            : $uom !~ /^[A-Z]{2}$/ ? "unit of measure '$uom' is not 2 letters"
            : '';
    if ($why) { push @skipped, "$nsn\t$why\t$r->[12]"; next; }
    push @yellow, ($r->[10] // '') ne 'LC Industries wholesale';   # not priced from the LCI cost list
    push @out, [
        [s => $SET{action}], [s => ''], [s => $nsn], [s => $SET{demand_type}], [s => clean_desc($desc)],
        [s => $uom], [s => $cage], [n => sprintf('%.2f', $cost * $SET{markup})], [n => $SET{daro}],
        [n => $pkg || 1], [n => $SET{mot}], [s => $SET{nsn_type}], [s => $country],
        [s => substr($part, 0, 40)], [s => substr($mfr, 0, 200)], [s => $valid], [s => $SET{contract_type}],
        [s => $SET{add_docs}], [s => $SET{hazmat}],
        # T..AL have no asterisk: the user wants only starred columns filled, so they stay blank.
    ];
}

my $dir = tempdir(CLEANUP => 1);
system('unzip', '-q', $template, '-d', $dir) == 0 or die "Can't unzip $template\n";

sub slurp { my ($p) = @_; open(my $fh, '<:utf8', $p) or die "$p: $!\n"; local $/; my $s = <$fh>; close $fh; $s }
sub spit  { my ($p, $s) = @_; open(my $fh, '>:utf8', $p) or die "$p: $!\n"; print $fh $s; close $fh }

# Add a yellow fill and a cell style that uses it, for rows not priced from the LCI cost list.
my $styles = slurp("$dir/xl/styles.xml");
my ($fills) = $styles =~ /<fills count="(\d+)">/ or die "Template styles have no fills\n";
my ($xfs) = $styles =~ /<cellXfs count="(\d+)">/ or die "Template styles have no cellXfs\n";
$styles =~ s{<fills count="\d+">(.*?)</fills>}{'<fills count="' . ($fills + 1) . qq{">$1<fill><patternFill patternType="solid"><fgColor rgb="FFFFFF00"/><bgColor indexed="64"/></patternFill></fill></fills>}}se;
$styles =~ s{<cellXfs count="\d+">(.*?)</cellXfs>}{'<cellXfs count="' . ($xfs + 1) . qq{">$1<xf numFmtId="0" fontId="0" fillId="$fills" borderId="0" xfId="0" applyFill="1"/></cellXfs>}}se;
spit("$dir/xl/styles.xml", $styles);
my $hl = qq{ s="$xfs"};

my $sheet = slurp("$dir/xl/worksheets/sheet1.xml");
my $last = @out + 1;
my $xml = '';
for my $i (0 .. $#out) {
    my $rn = $i + 2;
    my $s = $yellow[$i] ? $hl : '';
    $xml .= qq{<row r="$rn" spans="1:38">};
    for my $c (0 .. $#{$out[$i]}) {
        my ($type, $v) = @{$out[$i][$c]};
        my $ref = col($c + 1) . $rn;
        if (!defined $v || $v eq '') { $xml .= qq{<c r="$ref"$s/>} if $s; next; }
        $xml .= $type eq 'n' && $v =~ /^-?\d+(\.\d+)?$/
              ? qq{<c r="$ref"$s><v>$v</v></c>}
              : qq{<c r="$ref"$s t="inlineStr"><is><t>} . esc($v) . qq{</t></is></c>};
    }
    $xml .= '</row>';
}
$sheet =~ s{<dimension ref="[^"]*"/>}{<dimension ref="A1:AL$last"/>};
$sheet =~ s{</sheetData>}{$xml</sheetData>} or die "Template sheet has no sheetData\n";
spit("$dir/xl/worksheets/sheet1.xml", $sheet);

# Drop the instructions sheet so the upload has a single sheet.
my %edit = (
    'xl/workbook.xml'           => sub { $_[0] =~ s{<sheet name="[^"]*" sheetId="\d+" r:id="rId2"/>}{} },
    'xl/_rels/workbook.xml.rels'=> sub { $_[0] =~ s{<Relationship Id="rId2" [^>]*/>}{} },
    '[Content_Types].xml'       => sub { $_[0] =~ s{<Override PartName="/xl/worksheets/sheet2.xml"[^>]*/>}{} },
    'docProps/app.xml'          => sub { $_[0] =~ s{<vt:i4>2</vt:i4>}{<vt:i4>1</vt:i4>};
                                         $_[0] =~ s{<vt:vector size="2" baseType="lpstr">(<vt:lpstr>[^<]*</vt:lpstr>)<vt:lpstr>[^<]*</vt:lpstr>}{<vt:vector size="1" baseType="lpstr">$1} },
);
for my $f (keys %edit) {
    next unless -f "$dir/$f";
    my $s = slurp("$dir/$f");
    $edit{$f}->($s);
    spit("$dir/$f", $s);
}
unlink "$dir/xl/worksheets/sheet2.xml";

unlink $output;
my $abs = $output =~ m{^/} ? $output : do { my $p = `pwd`; chomp $p; "$p/$output" };
system("cd '$dir' && zip -q -X '$abs' '[Content_Types].xml' && zip -q -X -D -r '$abs' . -x '[Content_Types].xml'") == 0
    or die "zip failed\n";

open(my $sk, '>:utf8', "$work/template_skipped.tsv") or die $!;
print $sk "NSN\tWhy left out\tNotes\n", map { "$_\n" } @skipped;
close $sk;
printf "Filled %d rows into %s\nLeft out %d rows (see %s/template_skipped.tsv)\n", scalar @out, $output, scalar @skipped, $work;
