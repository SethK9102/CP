#!/usr/bin/env bash
# Shows what your own practice scorer (ccsclient) reads, to check your image's scoring.
#   sudo bash ccs-audit.sh            capture until 3 scoring cycles in a row show nothing new
#   sudo bash ccs-audit.sh 5          capture exactly 5 cycles
#   sudo bash ccs-audit.sh watch      print every check that starts or stops passing, and what changed in /etc before it
# Found automatically, or set by hand: sudo BIN=/path/ccsclient REPORT=/path/report.html bash ccs-audit.sh
set -u
KEY=ccs-audit OUT=/root/ccs-audit.txt MODE=${1:-auto} BIN=${BIN:-} REPORT=${REPORT:-} MAXWAIT=300 MAXCYCLES=30

[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
[[ $MODE =~ ^(auto|watch|[1-9][0-9]*)$ ]] || { echo "Use: ccs-audit.sh [auto | watch | number of cycles]"; exit 1; }
if [[ -z $BIN ]]; then
  for p in /proc/[0-9]*/exe; do
    e=$(readlink "$p") || continue
    e=${e% (deleted)}
    [[ ${e##*/} == [Cc][Cc][Ss][Cc]lient* ]] && { BIN=$e; break; }
  done
fi
[[ -n $BIN ]] || { echo "No running ccsclient found. Give its path: sudo BIN=/path/to/ccsclient bash ccs-audit.sh"; exit 1; }
BIN=$(readlink -f "$BIN")
[[ -x $BIN ]] || { echo "$BIN not found."; exit 1; }
DIR=${BIN%/*}
if [[ -z $REPORT ]]; then
  REPORT=$(find "$DIR" /opt /srv /var/www /var/lib /usr/local /home /root -maxdepth 4 -type f \( -iname 'scoring-report.htm*' -o -iname 'scoringreport.htm*' \) -printf '%T@\t%p\n' 2>/dev/null | sort -rn | head -n1 | cut -f2-)
fi
case $DIR in ''|/opt|/srv|/root|/home/*|/usr/*|/bin|/sbin|/etc*|/var|/var/lib|/tmp) DIR=$BIN ;; esac
echo "Scorer: $BIN"
echo "Report: ${REPORT:-not found, using one minute per cycle}"

T=$(mktemp -d /root/ccs-audit.XXXXXX)
stamp() { stat -c %Y.%i "$REPORT" 2>/dev/null || echo 0; }
report_text() { sed -e 's/<[^>]*>/\n/g' "$REPORT" 2>/dev/null | sed -E 's/^[[:space:]]+|[[:space:]]+$//g' | grep -E 'out of|pts$|penalt'; }
next_cycle() {
  local old n=0
  [[ -n $REPORT ]] || { sleep 60; return 0; }
  old=$(stamp)
  while [[ $(stamp) == "$old" || $(stamp) == 0 ]]; do
    ((n++ < MAXWAIT)) || { echo "No new report in $MAXWAIT seconds."; return 1; }
    sleep 1
  done
  sleep 1
}

if [[ $MODE == watch ]]; then
  trap 'rm -rf "$T"' EXIT
  trap 'exit 0' INT TERM
  [[ -n $REPORT ]] || { echo "Watching needs the report. Set it with REPORT=/path/report.html"; exit 1; }
  report_text > "$T/old"; touch "$T/mark"
  echo "Watching. Change one thing, wait for the next cycle. Ctrl+C stops."; grep 'out of' "$T/old" | head -n1
  while :; do
    touch "$T/next"
    next_cycle || continue
    report_text > "$T/new"
    [[ -s $T/new ]] || continue
    if ! cmp -s "$T/old" "$T/new"; then
      echo "[$(date +%T)] $(grep 'out of' "$T/new" | head -n1)"
      grep -vxFf "$T/old" "$T/new" | grep -v 'out of' | sed 's/^/  + /'
      grep -vxFf "$T/new" "$T/old" | grep -v 'out of' | sed 's/^/  - /'
      echo "  changed since the last score change:"
      find /etc /var/lib/dpkg/status /var/spool/cron -newer "$T/mark" -type f 2>/dev/null | head -n 20 | sed 's/^/    /'
      cp "$T/new" "$T/old"; touch -r "$T/next" "$T/mark"
    fi
  done
fi

command -v auditctl >/dev/null || apt-get install -y auditd || exit 1
perl -MJSON::PP -e1 2>/dev/null || apt-get install -y perl || echo "Without the full perl package, D-Bus questions are left out."
systemctl start auditd
files="open,openat,stat,lstat,newfstatat,statx,access,faccessat,faccessat2,readlink,readlinkat"
rules() {
  auditctl "$1" always,exit -F arch=b64 -F "exe=$BIN" -S "$files" -S connect -k $KEY &&
    auditctl "$1" always,exit -F arch=b64 -S execve -k $KEY
}
drop() { rules -d 2>/dev/null; auditctl -d always,exit -F arch=b64 -S execve -k $KEY 2>/dev/null; }
bg=()
finish() { drop; ((${#bg[@]})) && kill "${bg[@]}" 2>/dev/null; rm -rf "$T"; }
trap finish EXIT
trap 'exit 130' INT TERM
drop
rules -a || { echo "Could not add the audit rules."; exit 1; }
if command -v busctl >/dev/null; then
  busctl monitor --json=short > "$T/bus" 2>/dev/null & bg+=($!)
  while :; do busctl list --no-legend 2>/dev/null | awk '/^:/ {print $1, $2}'; sleep 0.2; done > "$T/names" & bg+=($!)
fi
from=$(date +%s)

analyze() {
  ausearch --input-logs -k $KEY --raw 2>/dev/null | BIN=$BIN DIR=$DIR FROM=$from T=$T perl -e '
  my $json = eval { require JSON::PP; 1 };
  my (%ev, @order);
  while (<STDIN>) {
    next unless /msg=audit\((\d+)\.\d+:(\d+)\)/ && $1 >= $ENV{FROM};
    push @order, $2 unless $ev{$2}; my $e = $ev{$2} ||= {};
    if (/^type=SYSCALL/) {
      ($e->{pid}) = / pid=(\d+)/; ($e->{ppid}) = / ppid=(\d+)/; $e->{ok} = / success=yes/ ? 1 : 0;
      $e->{exe} = / exe="([^"]*)"/ ? $1 : / exe=([0-9A-F]+)/ ? pack("H*", $1) : "";
    } elsif (/^type=CWD/) { $e->{cwd} = / cwd="([^"]*)"/ ? $1 : "" }
    elsif (/^type=SOCKADDR/ && / saddr=([0-9A-F]+)/) {
      my $s = pack "H*", $1; my $f = unpack "v", $s;
      if ($f == 1) { my $p = substr $s, 2; $p =~ s/^\0/\@/; $p =~ s/\0.*//s; $e->{sock} = $p }
      elsif ($f == 2) { my ($port, @ip) = unpack "x2nC4", $s; $e->{sock} = join(".", @ip) . ":$port" if $port }
      elsif ($f == 10) { my ($port, $ip) = unpack "x2nx4a16", $s; $e->{sock} = "[" . join(":", unpack "(H4)8", $ip) . "]:$port" if $port }
    }
    elsif (/^type=PATH/ && !/nametype=PARENT/) {
      if (/ name="([^"]*)"/) { push @{$e->{path}}, $1 } elsif (/ name=([0-9A-F]+) /) { push @{$e->{path}}, pack("H*", $1) }
    } elsif (/^type=EXECVE/) {
      my @a; while (/ a\d+=(?:"([^"]*)"|([0-9A-F]+))/g) { push @a, defined $1 ? $1 : pack("H*", $2) }
      $e->{argv} = join " ", @a;
    }
  }
  my (%tree, %file, %cmd, %sock);
  for (@order) {
    my $e = $ev{$_}; next unless $e->{pid};
    my $mine = ($e->{exe} // "") eq $ENV{BIN};
    $tree{$e->{pid}} = 1 if $mine || $tree{$e->{ppid}};
    next unless $tree{$e->{pid}};
    if (defined $e->{argv}) { $cmd{$e->{argv}}++ if !$mine; next }
    next unless $mine;
    if (defined $e->{sock}) { $sock{$e->{sock}}++; next }
    for my $p (@{$e->{path} || []}) {
      $p = ($e->{cwd} // "") . "/$p" if $p !~ m{^/};
      $p =~ s{/+}{/}g; $p =~ s{^/proc/\d+(?=/|$)}{/proc/<pid>}; $p =~ s{^(/proc/<pid>/(?:task|fd))/.*}{$1/*};
      next if $p =~ m{^/(dev/null)?$} || $p =~ m{^\Q$ENV{DIR}\E(/|$)} || $p =~ m{\.so(\.\d+)*$|^/(usr/)?lib(64)?/(x86_64|ld-)|^/usr/share/(locale|zoneinfo)|^/etc/ld\.so};
      $file{$p}{n}++; $file{$p}{ok} ||= $e->{ok};
    }
  }
  my @g = (["Users and login", qr{^/etc/(passwd|shadow|group|gshadow|sudoers|login|pam|security|gdm|lightdm|sddm|userdb)|userdb}],
           ["Packages and updates", qr{^/(var/lib/dpkg|etc/apt|var/lib/apt|etc/dpkg|var/log/apt)}],
           ["Kernel and processes", qr{^/(proc|sys)(/|$)}], ["Services and cron", qr{systemd|^/etc/(init|cron|rc)|^/var/spool/cron}],
           ["Home folders", qr{^/(home|root)(/|$)}], ["Other settings in /etc", qr{^/etc(/|$)}], ["Everything else", qr{.}]);
  my %done;
  for my $g (@g) {
    my @p = grep { !$done{$_} && $_ =~ $g->[1] } sort keys %file; next unless @p;
    print "\n== $g->[0]\n"; $done{$_} = 1 for @p;
    printf "%6dx  %s%s\n", $file{$_}{n}, $_, $file{$_}{ok} ? "" : "   (does not exist)" for @p;
  }
  print "\n== Commands it runs\n"; printf "%6dx  %s\n", $cmd{$_}, $_ for sort keys %cmd; print "  none\n" unless %cmd;
  if (%sock) { print "\n== Other programs and servers it talks to\n"; printf "%6dx  %s\n", $sock{$_}, $_ for sort keys %sock }
  my (%pid, %call);
  if (open my $f, "<", "$ENV{T}/names") { while (<$f>) { $pid{$1} = $2 if /^(\S+) (\d+)/ } }
  if ($json && open my $f, "<", "$ENV{T}/bus") {
    while (<$f>) {
      my $m = eval { JSON::PP->new->utf8->decode($_) } or next;
      next unless ($m->{type} // "") eq "method_call" && $tree{$pid{$m->{sender} // ""} // ""};
      next if ($m->{member} // "") =~ /^(Hello|AddMatch|RemoveMatch|GetNameOwner|StartServiceByName)$/;
      my $a = join ", ", map { ref $_ ? JSON::PP->new->canonical->encode($_) : $_ } @{($m->{payload} || {})->{data} || []};
      my $o = $m->{path} // ""; $o =~ s/_([0-9a-f]{2})/chr hex $1/ge;
      $call{($m->{destination} // "") . " $o $m->{member}($a)"}++;
    }
  }
  if (%call) { print "\n== Questions it asks over D-Bus (service state and so on)\n"; printf "%6dx  %s\n", $call{$_}, $_ for sort keys %call }
  if (open my $f, ">", "$ENV{T}/exists") { print $f "$_\n" for grep { $file{$_}{ok} } sort keys %file }'
}

scorer_pids() { local p e; for p in /proc/[0-9]*/exe; do e=$(readlink "$p") || continue; [[ ${e% (deleted)} == "$BIN" ]] && { p=${p%/exe}; echo "${p#/proc/}"; }; done; }
# Linux cannot audit a process that started before auditing was first turned on, only what it starts later.
unseen() {
  [[ -n $pids ]] && ! ausearch --input-logs -k $KEY --raw 2>/dev/null | FROM=$from PIDS=$pids perl -ne '
    BEGIN { %p = map { $_ => 1 } split " ", $ENV{PIDS} }
    $hit = 1 if /^type=SYSCALL msg=audit\((\d+)/ && $1 >= $ENV{FROM} && / pid=(\d+)/ && $p{$1};
    END { exit !$hit }'
}
scorer_unit() { sed -nE 's@^0::/system\.slice/(.*/)?([^/]+\.service)$@\2@p' "/proc/${pids%% *}/cgroup" 2>/dev/null; }

quiet=0 seen=0 i=0 checked='' warning='' restarts=0
pids=$(scorer_pids | xargs)
limit=$([[ $MODE == auto ]] && echo $MAXCYCLES || echo "$MODE")
while ((i < limit)); do
  next_cycle || break
  if [[ -z $checked ]]; then
    checked=1
    if unseen; then
      echo "The scorer was already running before auditing was turned on, so the files it reads can't be seen."
      unit=$(scorer_unit) a=''
      [[ -n $unit ]] && read -rp "Restart $unit now to fix that? [y/N] " a
      if [[ $a == [yY]* ]] && systemctl restart "$unit"; then
        sleep 1; pids=$(scorer_pids | xargs); from=$(date +%s) checked=''
        echo "Restarted $unit, starting over."
        [[ -n $pids ]] || { echo "$unit did not come back up. Check: systemctl status $unit"; exit 1; }
        ((restarts++)) && checked=1
        continue
      fi
      warning="INCOMPLETE: the scorer started before auditing was on, so files it read itself are missing. Restart the scorer (or reboot), then run this again."
      echo "$warning"
    fi
  fi
  i=$((i + 1))
  analyze > "$T/out"
  now=$(grep -cE '^ +[0-9]+x ' "$T/out")
  echo "Cycle $i: $now things seen ($((now - seen)) new)"
  if ((now > seen)); then quiet=0; else quiet=$((quiet + 1)); fi
  seen=$now
  [[ $MODE == auto ]] && ((quiet >= 3)) && break
done
sleep 1; drop
analyze > "$T/out"

values() {
  local f lines
  while IFS= read -r f; do
    [[ -f $f && -r $f ]] || continue
    case $f in
      *shadow*|*/ssh_host_*|*/private/*|/etc/passwd*|/etc/group*|/etc/mtab) continue ;;
      /proc/sys/*|/etc/*|/var/spool/cron/*) ;;
      *) continue ;;
    esac
    grep -Iq . "$f" 2>/dev/null || continue
    lines=$(grep -vE '^[[:space:]]*([#;]|//|$)' "$f" | head -n 41)
    if [[ $f == /proc/sys/* ]]; then echo "$f = $lines"; continue; fi
    echo "--- $f"
    if [[ -z $lines ]]; then echo "    (nothing active, only comments)"; else head -n 40 <<< "$lines" | sed 's/^/    /'; fi
    [[ $(wc -l <<< "$lines") -gt 40 ]] && echo "    ..."
  done < "$T/exists"
}
{
  echo "What $BIN read in $i cycle(s), $(date)"
  [[ -n $warning ]] && echo "$warning"
  cat "$T/out"
  printf '\n== Current values in the settings it reads\n'
  values
  printf '\n== Score report\n'
  if [[ -n $REPORT ]]; then report_text; else echo "  no report found"; fi
} > "$OUT"
cat "$OUT"
echo
echo "Saved to $OUT. To see which value a check wants, run: sudo bash ccs-audit.sh watch"
