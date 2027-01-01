#!/usr/bin/perl
# Run one installer with its output going straight to a private log.
# An installed program may inherit that file and outlive the installer.
# Wait for the installer PID, never for all the writers to close a pipe.
use strict;
use warnings;
use utf8;
use Encode qw(decode encode);
use Errno qw(EINTR);
use File::Temp qw(tempfile);
use POSIX qw(WNOHANG);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC sleep);

use constant REDRAW_SECONDS => 0.1;
use constant FAILED_LINES => 20;
use constant WARNING_LINES => 6;

sub now { clock_gettime(CLOCK_MONOTONIC) }

sub duration {
    my $seconds = int(shift);
    return $seconds < 60 ? $seconds . 's' : sprintf('%dm %02ds', $seconds / 60, $seconds % 60);
}

sub paint {
    my ($code, $text) = @_;
    return $text if exists $ENV{NO_COLOR};
    return "\e[" . $code . "m$text\e[0m";
}

# Losing the terminal must not strand a child halfway through publication.
my $visible = 1;
my $live = 0;
my $clear = "\r\e[K";
my $columns;
my @spinner = split //, '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏';

sub display {
    return unless $visible;
    my $bytes = encode('UTF-8', shift);
    my $offset = 0;
    while ($offset < length $bytes) {
        my $n = syswrite(STDOUT, $bytes, length($bytes) - $offset, $offset);
        next if !defined($n) && $! == EINTR;
        unless ($n) {
            $visible = 0;
            return;
        }
        $offset += $n;
    }
}

sub line {
    display(($live ? $clear : '') . ($_[0] // '') . "\n");
    $live = 0;
}

sub width {
    return $ENV{COLUMNS} if ($ENV{COLUMNS} // '') =~ /^[1-9][0-9]*$/;
    # The shell runs the display only when both outputs are on a terminal.
    # Read its size at startup and on resize, without a terminal extension.
    if (-t STDERR) {
        my $size = qx{stty size <&2 2>/dev/null};
        return $1 if $size =~ /^\s*\d+\s+([1-9]\d*)/;
    }
    return 80;
}

sub start_step {
    my ($name) = @_;
    return { name => $name, started => now(), recent => [], undone => [] };
}

my $started = now();
my $step = start_step('getting ready');
my (@diagnostics, @warned, @next);
my $installed;
my $forward_output = 0;

sub draw {
    return unless $visible && $step;
    $columns //= width();
    my $now = now();
    my $turn = $spinner[int($now / REDRAW_SECONDS) % @spinner];
    my $text = "  $turn $step->{name}  " . duration($now - $step->{started});
    display($clear . substr($text, 0, $columns - 1));
    $live = 1;
}

sub end_step {
    # Each step and the work between steps can fail independently.
    # Keep diagnostics since the most recent step boundary.
    @diagnostics = ();
    return unless $step;
    my $mark = @{$step->{undone}} ? paint(33, '!') : paint(32, '✓');
    my $took = paint(2, duration(now() - $step->{started}));
    line("  $mark $step->{name}  $took");
    $step = undef;
}

sub printed {
    my ($text) = @_;
    if ($forward_output) {
        line($text);
        return;
    }
    push @diagnostics, $text;
    shift @diagnostics if @diagnostics > FAILED_LINES;
    return unless $step;
    push @{$step->{recent}}, $text;
    shift @{$step->{recent}} if @{$step->{recent}} > WARNING_LINES;
}

# Record separator, kind, tab, text, newline. A different commit selected
# with --from may emit new event kinds. Those still appear in the log.
sub event {
    my ($kind, $text) = @_;
    # The selected installer owns its output. Relay its diagnostics until
    # it sends an actual progress record. A plain installer may never do so.
    if ($kind eq 'handoff') {
        $forward_output = 1;
        $step = undef;
        @diagnostics = ();
        line("Installing $text");
    } elsif ($kind eq 'source') {
        line("Installing $text");
    } elsif ($kind eq 'step') {
        $forward_output = 0;
        end_step();
        $step = start_step($text);
    } elsif ($kind eq 'done') {
        end_step();
    } elsif ($kind eq 'warn') {
        $forward_output = 0;
        $step //= start_step('install');
        push @warned, $step unless @{$step->{undone}};
        push @{$step->{undone}}, @{$step->{recent}}, $text;
        printed($text);
        $step->{recent} = [];
    } elsif ($kind eq 'installed') {
        $forward_output = 0;
        $installed = $text;
    } elsif ($kind eq 'next') {
        push @next, $text;
    }
}

my $rest = '';
sub consume {
    my @lines = split /\n/, $rest . $_[0], -1;
    $rest = pop @lines;
    for my $raw (@lines) {
        # A tool may leave its last line unfinished before an event.
        my ($before, $record) = split /\x1e/, $raw, 2;
        my ($kind, $text) = defined $record ? split(/\t/, decode('UTF-8', $record), 2) : ();
        if ($forward_output && !defined $text) {
            line(decode('UTF-8', $raw));
            next;
        }
        printed(decode('UTF-8', $before)) if defined($before) && $before =~ /\S/;
        event($kind, $text) if defined $text;
    }
}

my $offset = 0;
sub read_log {
    my ($reader) = @_;
    # A background service may still be appending as we finish.
    my $end = -s $reader;
    while ($offset < $end) {
        my $left = $end - $offset;
        my $n = sysread($reader, my $chunk, $left > 65536 ? 65536 : $left);
        next if !defined($n) && $! == EINTR;
        last unless $n;
        $offset += $n;
        consume($chunk);
    }
}

sub finish {
    my ($status, $log) = @_;
    my $stopped = $status ? $step : undef;
    if ($status) {
        line('  ' . paint(31, '✗') . " $stopped->{name}") if $stopped;
        line("      $_") for @diagnostics;
    } else {
        end_step();
    }
    line();
    my $where = defined($installed) ? " in $installed" : '';
    my $summary;
    if (!$status) {
        $summary = "MASC is installed$where";
    } elsif (defined($installed) && !$stopped) {
        $summary = "MASC is installed$where, but not all of it is set up";
    } elsif (defined $installed) {
        $summary = "The programs are$where, but the install stopped at $stopped->{name}";
    } else {
        $summary = 'The install stopped';
        $summary .= " at $stopped->{name}" if $stopped;
    }
    line(paint($status ? 31 : 32, $summary) . '  ' . duration(now() - $started));
    my @left = grep { !$stopped || $_ != $stopped } @warned;
    if (@left) {
        line();
        line(paint(33, 'Left undone'));
        for my $item (@left) {
            line("  ! $item->{name}");
            line("      $_") for @{$item->{undone}};
        }
    }
    if (defined($installed) && @next) {
        line();
        line('Next');
        line("  $_") for @next;
    }
    line();
    line(paint(2, 'Full log at ' . decode('UTF-8', $log)));
}

unless (@ARGV) {
    print STDERR "usage: install_progress.pl COMMAND [ARG...]\n";
    exit 2;
}

my ($out, $log) = tempfile('masc-install-XXXXXXXX', TMPDIR => 1, SUFFIX => '.log', UNLINK => 0);
open(my $reader, '<:raw', $log) or die "Cannot read $log: $!\n";
binmode(STDOUT, ':raw');
# Ctrl-C reaches the installer's process group directly. Keep displaying
# the install until its rollback traps have run.
$SIG{INT} = sub {};
my $pid = fork();
die "Cannot start the installer: $!\n" unless defined $pid;
if ($pid == 0) {
    $SIG{INT} = 'DEFAULT';
    open(STDIN, '<', '/dev/null') or die "Cannot detach input: $!\n";
    open(STDOUT, '>&', $out) or die "Cannot redirect installer output: $!\n";
    open(STDERR, '>&', \*STDOUT) or die "Cannot redirect installer errors: $!\n";
    $ENV{MASC_INSTALL_VIEW} = 'events';
    exec { $ARGV[0] } @ARGV or die "Cannot execute $ARGV[0]: $!\n";
}
close $out;
$SIG{PIPE} = 'IGNORE';
$SIG{WINCH} = sub { $columns = undef };
$SIG{TERM} = $SIG{HUP} = sub { kill $_[0], $pid if $pid > 0 };

my $status;
while (1) {
    my $ended = waitpid($pid, WNOHANG);
    if ($ended == $pid) {
        my $result = $?;
        $pid = 0;
        $status = ($result & 127) ? 128 + ($result & 127) : ($result >> 8);
        last;
    }
    next if $ended == -1 && $! == EINTR;
    die "Cannot wait for the installer: $!\n" if $ended == -1;
    read_log($reader);
    draw();
    sleep REDRAW_SECONDS;
}
read_log($reader);
consume("\n") if length $rest;
if ($forward_output) {
    # A plain install has already printed its result. Keep a failed run's
    # diagnostics, and never attribute a successful publication to it.
    if ($status || !$visible || !File::Temp::unlink1($reader, $log)) {
        line(paint(2, 'Full log at ' . decode('UTF-8', $log)));
    }
} else {
    finish($status, $log);
}
exit $status;
