#!/bin/sh
# The FBNeo core's gate.
#
# Written against ~/chimera/docs/gates.md, and the ways a gate has already been
# watched to go green on a broken thing:
#
#   * a DEAD machine finishes instantly and every digest agrees with itself,
#     so the machine legs assert the picture is alive first;
#   * an END-STATE digest misses a machine that ran differently and arrived
#     at the same place, so flavors are compared as a per-frame digest STREAM;
#   * a guest build that failed was silently packaged as the PREVIOUS binary,
#     so the package leg checks core.wbx is newer than its sources.
#
# The machine legs need rom sets, which cannot ship: put them (or links to
# them) in tests/roms-local, or point FBNEO_ROMS at a folder holding them. A
# system with no set there is SKIPPED, visibly; a gate that ran no machine at
# all still proves the build and the declarations. The Neo Geo CD's legs need
# a disc: FBNEO_NEOCD names its .cue sheet (the track files beside it), or the
# first .cue in <roms>/neocd is taken; its bios sets are <roms>/neocdz.zip and
# neogeo.zip.
#
# Usage: ./run-gate.sh [-r <chimera root>] [-m <minibox dir>]
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
chimera_root="${CHIMERA_ROOT:-$HOME/chimera}"
mb="${MINIBOX_DIR:-}"
roms="${FBNEO_ROMS:-$root/tests/roms-local}"
while getopts "r:m:" opt; do
	case "$opt" in
		r) chimera_root="$OPTARG" ;;
		m) mb="$OPTARG" ;;
		*) exit 2 ;;
	esac
done
# after the options, so that -r alone moves miniBox with it
[ -n "$mb" ] || mb="$chimera_root/extern/chimera-common-minibox"

work="$root/build/gate"
# A game runs only in a project (Chimera, 2026-10-26): crun_game <package>
# <game> <movie> [chimera-run's options] makes one of the game and the movie,
# with any --settings and --firmware given, and runs it with the rest.
crun_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
crun_game() {
	cg_pkg="$1" cg_game="$2" cg_movie="$3" cg_made=""
	shift 3
	cg_n=$#
	while [ "$cg_n" -gt 0 ]; do
		case "$1" in
			--settings) cg_made="$cg_made --settings $(crun_quote "$2")"; shift 2; cg_n=$((cg_n - 2)); continue ;;
			--settings=*) cg_made="$cg_made --settings $(crun_quote "${1#--settings=}")"; shift; cg_n=$((cg_n - 1)); continue ;;
			--firmware) cg_made="$cg_made --firmware $(crun_quote "$2")"; set -- "$@" "$1" "$2"; shift 2; cg_n=$((cg_n - 2)); continue ;;
			--firmware=*) cg_made="$cg_made --firmware $(crun_quote "${1#--firmware=}")"; set -- "$@" "$1"; shift; cg_n=$((cg_n - 1)); continue ;;
		esac
		set -- "$@" "$1"; shift; cg_n=$((cg_n - 1))
	done
	cg_dir="$(mktemp -d "$work/project.XXXXXX")"
	eval "\"\$run\" --new-project \"\$cg_dir/game.chimeraProject\" \"\$cg_pkg\" \"\$cg_game\" \"\$cg_movie\" $cg_made" \
		> "$cg_dir/make.log" 2>&1 || { echo "chimera-run: no project made: $(tail -1 "$cg_dir/make.log")" >&2; return 2; }
	"$run" --project "$cg_dir/game.chimeraProject" "$cg_pkg" --files "$(dirname "$cg_game")" "$@"
}
rm -rf "$work"; mkdir -p "$work"
native="$root/build/meson-native/run-native"
wbxrun="$root/build/meson-native/run-wbx"
core="$root/build/meson-guest/core.wbx"
run="$chimera_root/build/meson-linux/chimera-run"
pkg="$chimera_root/build/Cores/fbneo.chimeraCore"

pass=0; fail=0; skip=0
report() {
	case "$1" in
		PASS) pass=$((pass+1)) ;;
		FAIL) fail=$((fail+1)) ;;
		SKIP) skip=$((skip+1)) ;;
	esac
	printf '%-6s %-44s %s\n' "$1" "$2" "${3:-}"
}
finish() {
	printf '\n%d passed, %d failed, %d skipped\n' "$pass" "$fail" "$skip"
	[ "$pass" -eq 0 ] && { echo "NOTHING RAN"; exit 1; }
	[ "$fail" -eq 0 ] || exit 1
	exit 0
}

# ---------------------------------------------------------------- 1. build
if [ ! -f "$root/build/meson-native/build.ninja" ]; then
	meson setup "$root/build/meson-native" "$root" -Dminibox_dir="$mb" > "$work/setup.log" 2>&1 || true
fi
if ninja -C "$root/build/meson-native" > "$work/native.log" 2>&1; then
	report PASS "the native reference and harness build"
else
	report FAIL "the native reference and harness build" "see build/gate/native.log"
fi
if sh "$here/build-package.sh" -r "$chimera_root" -m "$mb" > "$work/package.log" 2>&1; then
	report PASS "package builds" "$(grep -o 'sha1 [0-9a-f]*' "$work/package.log")"
else
	report FAIL "package builds" "see build/gate/package.log"
fi
stale=""
for src in "$here"/fbneo-driver.cpp "$here"/wbx-entry.cpp "$here"/frontend-stubs.cpp "$here"/zip-reader.cpp "$here"/cd-drive.cpp "$root"/meson.build; do
	[ "$core" -nt "$src" ] || stale="$stale $(basename "$src")"
done
if [ -f "$core" ] && [ -z "$stale" ]; then
	report PASS "core.wbx is not stale"
else
	report FAIL "core.wbx is not stale" "older than:$stale"
fi

# The declarations are what gen-config.py writes: nobody hand-edits one of the
# three files and leaves the generator (and the panel it mirrors) behind.
mkdir -p "$work/gen"
python3 "$here/gen-config.py" "$work/gen"
drift=""
for f in waterbox.config file_slots.json default_keybinds.json; do
	cmp -s "$work/gen/$f" "$here/$f" || drift="$drift $f"
done
if [ -z "$drift" ]; then
	report PASS "the declarations are gen-config.py's"
else
	report FAIL "the declarations are gen-config.py's" "differs:$drift (run waterbox/gen-config.py)"
fi

# ---------------------------------------------------------- 2. the machines
# system, its rom set's file name, the panel's controller name
sets="cps1:msword.zip cps2:ssf2t.zip cps3:sfiii3.zip system16:shinobi.zip neogeo:samsho4.zip"

# workdir <dir> <system> <set> [bios]: the files a project would mount
workdir() {
	d="$1"; rm -rf "$d"; mkdir -p "$d"
	ln -s "${setdir:-$roms}/$3" "$d/$3"
	[ -n "${4:-}" ] && ln -s "$roms/$4" "$d/$4"
	printf '{"machine":"%s"}' "$2" > "$d/settings"
	printf '{"romset":["%s"]}' "$3" > "$d/slots"
}

stream() { awk '/^frame/' "$1"; }

# One game needs no rom set of anybody's: Frog Feast for the CPS-1, homebrew
# its author gives away, which tests/free-rom/fetch.sh downloads and names
# as FBNeo's cps1frog set (chimera issue 260; for the tests only). It runs
# every leg below on the CPS-1 machine, under the label "frog". That is what
# CI runs.
#   FBNEO_FREE_ROMS   a folder fetch.sh wrote (cps1frog.zip)
freeroms="${FBNEO_FREE_ROMS:-}"
sets="frog:cps1frog.zip $sets"

ran_any=0
for entry in $sets; do
	sys="${entry%%:*}"; set_="${entry#*:}"
	machine="$sys"; setdir="$roms"
	if [ "$sys" = frog ]; then
		machine=cps1; setdir="$freeroms"
		if [ -z "$freeroms" ] || [ ! -f "$freeroms/$set_" ]; then
			report SKIP "frog: every machine leg" "needs FBNEO_FREE_ROMS, a folder tests/free-rom/fetch.sh wrote"
			continue
		fi
	elif [ ! -f "$roms/$set_" ]; then
		report SKIP "$sys: every machine leg" "no $set_ in $roms"
		continue
	fi
	bios=""
	if [ "$sys" = neogeo ]; then
		if [ ! -f "$roms/neogeo.zip" ]; then
			report SKIP "$sys: every machine leg" "no neogeo.zip (the bios set) in $roms"
			continue
		fi
		bios=neogeo.zip
	fi
	ran_any=1
	w="$work/$sys"
	workdir "$w" "$machine" "$set_" "$bios"

	# the panel the core binds is the panel the package declares
	"$wbxrun" "$core" "$w" --frames 1 --list-panel > "$work/$sys.panel" 2>&1 || true
	python3 - "$here/waterbox.config" "$machine" "$work/$sys.panel" > "$work/$sys.panelcheck" 2>&1 <<'PY' && ok=1 || ok=0
import json, re, sys
cfg = json.load(open(sys.argv[1]))
m = [m for m in cfg["machines"] if sys.argv[2] in m["when"]][0]
got = [re.match(r"panel \d+ '(.*)' ", l).group(1) for l in open(sys.argv[3]) if l.startswith("panel ")]
if got != m["input"]["buttons"]:
    sys.exit(f"core: {got}\ndeclared: {m['input']['buttons']}")
print(f"{len(got)} controls, {sum(1 for l in open(sys.argv[3]) if l.rstrip().endswith('active'))} live")
PY
	if [ "$ok" = 1 ]; then
		report PASS "$sys: the panel is the declared one" "$(cat "$work/$sys.panelcheck")"
	else
		report FAIL "$sys: the panel is the declared one" "see build/gate/$sys.panelcheck"
	fi

	# native == sandbox, over an exercised run, as a stream
	"$native" "$w" --frames 1200 --report 50 --exercise > "$work/$sys.n" 2>"$work/$sys.ne" || true
	"$wbxrun" "$core" "$w" --frames 1200 --report 50 --exercise > "$work/$sys.w" 2>"$work/$sys.we" || true
	pics="$(stream "$work/$sys.n" | awk '{print $7}' | sort -u | wc -l)"
	if [ "$(stream "$work/$sys.n" | wc -l)" -ne 24 ] || [ "$pics" -lt 3 ]; then
		report FAIL "$sys: the machine is alive" "$(stream "$work/$sys.n" | wc -l) reports, $pics distinct pictures"
	elif ! cmp -s "$work/$sys.n" "$work/$sys.w"; then
		report FAIL "$sys: native == sandbox (1200 frames, exercised)" \
			"first difference: $(diff "$work/$sys.n" "$work/$sys.w" | awk 'NR==2' | cut -c1-60)"
	else
		report PASS "$sys: native == sandbox (1200 frames, exercised)" "$pics distinct pictures"
	fi

	# the input reaches the machine: an exercised run is not an idle one
	"$wbxrun" "$core" "$w" --frames 1200 --report 50 > "$work/$sys.idle" 2>/dev/null || true
	if [ -s "$work/$sys.idle" ] && ! cmp -s "$work/$sys.idle" "$work/$sys.w"; then
		report PASS "$sys: the input reaches the machine" "negative control: idle differs"
	else
		report FAIL "$sys: the input reaches the machine" "an exercised run digests like an idle one"
	fi

	# savestates: around every frame, and across a new host
	"$wbxrun" "$core" "$w" --frames 600 --report 50 --exercise > "$work/$sys.p" 2>/dev/null || true
	"$wbxrun" "$core" "$w" --frames 600 --report 50 --exercise --rerecord > "$work/$sys.r" 2>"$work/$sys.re" || true
	"$wbxrun" "$core" "$w" --frames 600 --report 50 --exercise --session > "$work/$sys.s" 2>/dev/null || true
	if [ -s "$work/$sys.p" ] && cmp -s "$work/$sys.p" "$work/$sys.r"; then
		report PASS "$sys: rerecord changes nothing" "$(grep -o 'stateBytes=[0-9]*' "$work/$sys.re")"
	else
		report FAIL "$sys: rerecord changes nothing"
	fi
	if [ -s "$work/$sys.p" ] && cmp -s "$work/$sys.p" "$work/$sys.s"; then
		report PASS "$sys: a state reopens in a new host"
	else
		report FAIL "$sys: a state reopens in a new host"
	fi

	# the wrong system is a load error that names the right one
	other=cps1; [ "$machine" = cps1 ] && other=cps2
	printf '{"machine":"%s"}' "$other" > "$w/settings"
	"$wbxrun" "$core" "$w" --frames 1 > "$work/$sys.wrong" 2>&1 || true
	printf '{"machine":"%s"}' "$machine" > "$w/settings"
	if grep -q "error.wrong_machine" "$work/$sys.wrong"; then
		report PASS "$sys: a project for another board refuses it" "$(grep -o 'is a [A-Za-z0-9 -]* game' "$work/$sys.wrong")"
	else
		report FAIL "$sys: a project for another board refuses it" "$(tail -1 "$work/$sys.wrong")"
	fi

	# through the engine: the package in chimera-run, a movie of the live panel
	if [ -x "$run" ] && [ -f "$pkg" ]; then
		python3 - "$work/$sys.panel" "$work/$sys.movie" <<'PY'
import re, sys
live = [re.match(r"panel \d+ '(.*)' (\S+)", l).groups() for l in open(sys.argv[1]) if l.startswith("panel ")]
live = [n for n, a in live if a == "active"]
def player(n):
    m = re.match(r"P(\d+) ", n)
    return int(m.group(1)) if m else 0
groups = max(player(n) for n in live) + 1
coin = next(i for i, n in enumerate([n for n in live if player(n) == 1]) if n == "P1 Coin")
out = []
for f in range(1600):
    parts = []
    for g in range(groups):
        cells = ["." for n in live if player(n) == g]
        if g == 1 and 1500 <= f < 1510:
            cells[coin] = "C"
        parts.append("".join(cells))
    out.append("|" + "|".join(parts) + "|\n")
open(sys.argv[2], "w").write("".join(out))
PY
		fw=""; [ -n "$bios" ] && fw="--firmware neogeo.zip=$roms/neogeo.zip"
		# shellcheck disable=SC2086
		if crun_game "$pkg" "$setdir/$set_" "$work/$sys.movie" --settings "{\"machine\":\"$machine\"}" $fw \
			> "$work/$sys.engine" 2>&1 \
			&& grep -q '^frames=1600' "$work/$sys.engine"; then
			report PASS "$sys: runs 1600 frames in the engine" "a coin at 1500"
		else
			report FAIL "$sys: runs 1600 frames in the engine" "see build/gate/$sys.engine"
		fi
		# a Turbo seek runs frames without drawing them and stores states on
		# the way: each must be the same bytes as a state stored after the
		# same frames drawn (Chimera's turbo states check)
		# shellcheck disable=SC2086
		crun_game "$pkg" "$setdir/$set_" "$work/$sys.movie" --settings "{\"machine\":\"$machine\"}" $fw \
			--check-turbo-states 300,600,900 > "$work/$sys.turbo" 2>&1 && turbo_rc=0 || turbo_rc=$?
		if [ "$turbo_rc" = 0 ] && [ "$(grep -c ': the same' "$work/$sys.turbo")" = 3 ]; then
			report PASS "$sys: a state stored drawn or not is the same" "frames 300, 600 and 900 (Turbo seek)"
		else
			report FAIL "$sys: a state stored drawn or not is the same" "$(grep -m1 -A1 'differs\|rror' "$work/$sys.turbo" | tr '\n' ' ' | cut -c1-120)"
		fi
	else
		report SKIP "$sys: runs in the engine" "no chimera-run or package"
	fi
done

# ------------------------------------------------ 2b. the Neo Geo CD
# A console, and its game a disc image. discdir <dir> <cue> [silent|nobios|
# notrack]: the files a project would mount - the sheet, every track file it
# names, the two bios sets. "silent" puts silence where the audio tracks are
# (files of zeros, the same sizes), "nobios" leaves the console's set out,
# "notrack" leaves out the last track.
discdir() {
	python3 - "$1" "$2" "$roms" "${3:-}" <<'PY'
import json, os, re, sys
d, cue, roms, how = sys.argv[1:5]
os.makedirs(d)
tracks = [m.group(1) for m in (re.match(r'\s*FILE\s+"(.*)"', l) for l in open(cue, encoding="utf-8", errors="replace")) if m]
os.symlink(os.path.abspath(cue), os.path.join(d, os.path.basename(cue)))
for i, t in enumerate(tracks):
    src = os.path.join(os.path.dirname(os.path.abspath(cue)), t)
    if how == "notrack" and i == len(tracks) - 1:
        continue
    if how == "silent" and i > 0:
        with open(os.path.join(d, t), "wb") as f:
            f.truncate(os.path.getsize(src))
    else:
        os.symlink(src, os.path.join(d, t))
for b in ("neocdz.zip", "neogeo.zip"):
    if not (how == "nobios" and b == "neocdz.zip"):
        os.symlink(os.path.join(roms, b), os.path.join(d, b))
open(os.path.join(d, "settings"), "w").write(json.dumps({"machine": "neocd"}))
open(os.path.join(d, "slots"), "w").write(json.dumps({"disc": [os.path.basename(cue)]}))
PY
}
cue="${FBNEO_NEOCD:-}"
[ -n "$cue" ] || cue="$(ls "$roms"/neocd/*.cue 2>/dev/null | head -1)"
if [ -z "$cue" ] || [ ! -f "$cue" ]; then
	report SKIP "neocd: every machine leg" "no disc: FBNEO_NEOCD names no .cue and $roms/neocd holds none"
elif [ ! -f "$roms/neocdz.zip" ] || [ ! -f "$roms/neogeo.zip" ]; then
	report SKIP "neocd: every machine leg" "no neocdz.zip and neogeo.zip (the bios sets) in $roms"
else
	ran_any=1
	w="$work/neocd"
	discdir "$w" "$cue"

	"$wbxrun" "$core" "$w" --frames 1 --list-panel > "$work/neocd.panel" 2>&1 || true
	python3 - "$here/waterbox.config" neocd "$work/neocd.panel" > "$work/neocd.panelcheck" 2>&1 <<'PY' && ok=1 || ok=0
import json, re, sys
cfg = json.load(open(sys.argv[1]))
m = [m for m in cfg["machines"] if sys.argv[2] in m["when"]][0]
got = [re.match(r"panel \d+ '(.*)' ", l).group(1) for l in open(sys.argv[3]) if l.startswith("panel ")]
if got != m["input"]["buttons"]:
    sys.exit(f"core: {got}\ndeclared: {m['input']['buttons']}")
print(f"{len(got)} controls, {sum(1 for l in open(sys.argv[3]) if l.rstrip().endswith('active'))} live")
PY
	if [ "$ok" = 1 ]; then
		report PASS "neocd: the panel is the declared one" "$(cat "$work/neocd.panelcheck")"
	else
		report FAIL "neocd: the panel is the declared one" "see build/gate/neocd.panelcheck"
	fi

	# native == sandbox as a stream: the console starts, reads the disc and
	# takes the pad - 3000 frames, the first 1500 or so its own start-up
	"$native" "$w" --frames 3000 --report 100 --exercise 2>"$work/neocd.ne" | awk '/^frame/' > "$work/neocd.n" || true
	"$wbxrun" "$core" "$w" --frames 3000 --report 100 --exercise 2>"$work/neocd.we" | awk '/^frame/' > "$work/neocd.w" || true
	pics="$(awk '{print $7}' "$work/neocd.n" | sort -u | wc -l)"
	if [ "$(wc -l < "$work/neocd.n")" -ne 30 ] || [ "$pics" -lt 5 ]; then
		report FAIL "neocd: the machine is alive" "$(wc -l < "$work/neocd.n") reports, $pics distinct pictures"
	elif ! cmp -s "$work/neocd.n" "$work/neocd.w"; then
		report FAIL "neocd: native == sandbox (3000 frames, exercised)" \
			"first difference: $(diff "$work/neocd.n" "$work/neocd.w" | awk 'NR==2' | cut -c1-60)"
	else
		report PASS "neocd: native == sandbox (3000 frames, exercised)" "$pics distinct pictures"
	fi

	"$wbxrun" "$core" "$w" --frames 3000 --report 100 2>/dev/null | awk '/^frame/' > "$work/neocd.idle" || true
	if [ -s "$work/neocd.idle" ] && ! cmp -s "$work/neocd.idle" "$work/neocd.w"; then
		report PASS "neocd: the input reaches the machine" "negative control: idle differs"
	else
		report FAIL "neocd: the input reaches the machine" "an exercised run digests like an idle one"
	fi

	# savestates, with the drive reading and playing: around every frame, and
	# across a new host - where a file handle kept in guest state would show
	"$wbxrun" "$core" "$w" --frames 3000 --report 100 --exercise --rerecord 2>"$work/neocd.re" | awk '/^frame/' > "$work/neocd.r" || true
	"$wbxrun" "$core" "$w" --frames 3000 --report 100 --exercise --session 2>/dev/null | awk '/^frame/' > "$work/neocd.s" || true
	if [ -s "$work/neocd.w" ] && cmp -s "$work/neocd.w" "$work/neocd.r"; then
		report PASS "neocd: rerecord changes nothing" "$(grep -o 'stateBytes=[0-9]*' "$work/neocd.re")"
	else
		report FAIL "neocd: rerecord changes nothing"
	fi
	if [ -s "$work/neocd.w" ] && cmp -s "$work/neocd.w" "$work/neocd.s"; then
		report PASS "neocd: a state reopens in a new host"
	else
		report FAIL "neocd: a state reopens in a new host"
	fi

	# The disc's audio tracks reach the sound, and only the sound: with
	# silence in their place the machine and its picture are the same, frame
	# for frame, and what is heard is not.
	discdir "$work/neocd-silent" "$cue" silent
	"$native" "$work/neocd-silent" --frames 3000 --report 100 --exercise 2>/dev/null | awk '/^frame/' > "$work/neocd.q" || true
	awk '{print $2, $4, $7}' "$work/neocd.n" > "$work/neocd.n.machine"
	awk '{print $2, $4, $7}' "$work/neocd.q" > "$work/neocd.q.machine"
	awk '{print $10}' "$work/neocd.n" > "$work/neocd.n.sound"
	awk '{print $10}' "$work/neocd.q" > "$work/neocd.q.sound"
	heard="$(paste -d' ' "$work/neocd.n.sound" "$work/neocd.q.sound" | awk '$1 != $2' | wc -l)"
	if [ ! -s "$work/neocd.q" ] || ! cmp -s "$work/neocd.n.machine" "$work/neocd.q.machine"; then
		report FAIL "neocd: the disc's music is heard" "silent tracks changed the machine or its picture"
	elif [ "$heard" -gt 0 ]; then
		report PASS "neocd: the disc's music is heard" "silent tracks: the sound differs in $heard of 30 reports, the machine and picture in none"
	else
		report FAIL "neocd: the disc's music is heard" "silent tracks sound the same: no audio track was played in 3000 frames"
	fi

	# what is missing is named
	discdir "$work/neocd-nobios" "$cue" nobios
	"$wbxrun" "$core" "$work/neocd-nobios" --frames 1 > "$work/neocd.nobios" 2>&1 || true
	if grep -q "error.neocd_bios_missing.neocdz.zip" "$work/neocd.nobios"; then
		report PASS "neocd: no bios set is a load error that names it"
	else
		report FAIL "neocd: no bios set is a load error that names it" "$(tail -1 "$work/neocd.nobios" | cut -c1-80)"
	fi
	discdir "$work/neocd-notrack" "$cue" notrack
	"$wbxrun" "$core" "$work/neocd-notrack" --frames 1 > "$work/neocd.notrack" 2>&1 || true
	if grep -q "error.disc_unreadable" "$work/neocd.notrack"; then
		report PASS "neocd: a sheet with a track file missing is a load error"
	else
		report FAIL "neocd: a sheet with a track file missing is a load error" "$(tail -1 "$work/neocd.notrack" | cut -c1-80)"
	fi

	# through the engine, as a project: the sheet in the Disc slot brings its
	# tracks, the firmware its conditions call for is the two bios sets
	if [ -x "$run" ] && [ -f "$pkg" ]; then
		if python3 "$here/tests/make-project.py" "$pkg" "$work/neocd.chimeraProject" 1600 neocd \
				"press=P1 A:1500:5" -- "disc=$cue" > "$work/neocd.project" 2>&1 \
			&& "$run" "$pkg" --project "$work/neocd.chimeraProject" --files "$(dirname "$cue")" \
				--firmware "neocdz.zip=$roms/neocdz.zip" --firmware "neogeo.zip=$roms/neogeo.zip" \
				> "$work/neocd.engine" 2>&1 \
			&& grep -q '^frames=1600' "$work/neocd.engine"; then
			report PASS "neocd: a disc project runs 1600 frames in the engine" "$(python3 -c 'import json, sys, zipfile; print(sum(f["slot"] == "support" for f in json.loads(zipfile.ZipFile(sys.argv[1]).read("project.json"))["files"]))' "$work/neocd.chimeraProject") track files with the sheet"
		else
			report FAIL "neocd: a disc project runs 1600 frames in the engine" "see build/gate/neocd.engine"
		fi
	else
		report SKIP "neocd: runs in the engine" "no chimera-run or package"
	fi
fi

# ------------------------------------------------ 3. settings, lag, saves
# A setting run: <workdir> <settings json> [run options] -> the last report line
setrun() {
	d="$1"; cp "$d/settings" "$d/settings.keep"
	printf '%s' "$2" > "$d/settings"; shift 2
	"$wbxrun" "$core" "$d" --frames 1500 --report 1500 "$@" 2>&1 | tail -1
	mv "$d/settings.keep" "$d/settings"
}
field() { echo "$1" | awk -v f="$2" '{for (i=1;i<=NF;i++) if ($i==f) {print $(i+1); exit}}'; }

# lag: counted, never every frame and never none (a game that polls nothing,
# or a flag nobody sets, reads as all lag)
for sys in cps1 cps2 cps3 system16 neogeo; do
	[ -f "$work/$sys.w" ] || continue
	lag="$(tail -1 "$work/$sys.w" | awk '{print $NF}')"
	if [ -n "$lag" ] && [ "$lag" -gt 0 ] && [ "$lag" -lt 1200 ]; then
		report PASS "$sys: lag frames are counted" "$lag of 1200"
	else
		report FAIL "$sys: lag frames are counted" "lag=$lag of 1200"
	fi
done

if [ -d "$work/system16" ]; then
	base="$(setrun "$work/system16" '{"machine":"system16"}')"
	lives="$(setrun "$work/system16" '{"machine":"system16","dip.Lives":"5"}')"
	if [ "$(field "$base" ram)" != "$(field "$lives" ram)" ]; then
		report PASS "system16: a dip switch is part of the machine" "Lives = 5"
	else
		report FAIL "system16: a dip switch is part of the machine" "Lives = 5 changed nothing"
	fi
	bogus="$(setrun "$work/system16" '{"machine":"system16","dip.Lives":"99"}')"
	case "$bogus" in
		*"error.bad_dip"*) report PASS "system16: a switch the game lacks is refused" ;;
		*) report FAIL "system16: a switch the game lacks is refused" "$bogus" ;;
	esac
fi
if [ -d "$work/neogeo" ]; then
	base="$(setrun "$work/neogeo" '{"machine":"neogeo"}' --exercise)"
	usa="$(setrun "$work/neogeo" '{"machine":"neogeo","neogeo_bios":"MVS USA ver. 5 (2 slot)"}' --exercise)"
	[ "$(field "$base" ram)" != "$(field "$usa" ram)" ] \
		&& report PASS "neogeo: the bios setting is part of the machine" "MVS USA ver. 5" \
		|| report FAIL "neogeo: the bios setting is part of the machine"
	hz="$(setrun "$work/neogeo" '{"machine":"neogeo","force_60hz":true}' --exercise)"
	[ "$(field "$base" aud)" = 811 ] && [ "$(field "$hz" aud)" = 800 ] \
		&& report PASS "neogeo: Force 60 Hz runs the board at 60" "811 -> 800 samples a frame" \
		|| report FAIL "neogeo: Force 60 Hz runs the board at 60" "$(field "$base" aud) -> $(field "$hz" aud)"
	fm="$(setrun "$work/neogeo" '{"machine":"neogeo","fm_interpolation":"4-point"}' --exercise)"
	[ "$(field "$base" ram)" = "$(field "$fm" ram)" ] && [ "$(field "$base" aud)" = "$(field "$fm" aud)" ] \
		&& [ "$(echo "$base" | awk '{print $10}')" != "$(echo "$fm" | awk '{print $10}')" ] \
		&& report PASS "neogeo: interpolation is sound only" "same machine, other sound" \
		|| report FAIL "neogeo: interpolation is sound only"
	# P1 Left (2) and Right (3) held together
	lr="--exercise --press 2:1300:200 --press 3:1300:200"
	# shellcheck disable=SC2086
	socd3="$(setrun "$work/neogeo" '{"machine":"neogeo"}' $lr)"
	# shellcheck disable=SC2086
	socd0="$(setrun "$work/neogeo" '{"machine":"neogeo","socd":"off"}' $lr)"
	[ "$(field "$socd3" ram)" != "$(field "$socd0" ram)" ] \
		&& report PASS "neogeo: opposite directions are a setting" "Left+Right, off vs last-input" \
		|| report FAIL "neogeo: opposite directions are a setting"

	# save data: exported after a run, brought back, the same bytes at frame 0
	mkdir -p "$work/save1" "$work/save2" "$work/neosave"
	"$wbxrun" "$core" "$work/neogeo" --frames 1500 --report 1500 --exercise --savedata-out "$work/save1" > /dev/null 2>&1 || true
	workdir "$work/neosave" neogeo samsho4.zip neogeo.zip
	cp "$work/save1"/*.bin "$work/neosave/" 2>/dev/null || true
	printf '{"romset":["samsho4.zip"],"savedata":["NVRAM.bin","Memory_card.bin"]}' > "$work/neosave/slots"
	"$wbxrun" "$core" "$work/neosave" --frames 0 --savedata-out "$work/save2" > /dev/null 2>&1 || true
	fresh="$("$wbxrun" "$core" "$work/neogeo" --frames 60 --report 60 2>/dev/null | tail -1)"
	brought="$("$wbxrun" "$core" "$work/neosave" --frames 60 --report 60 2>/dev/null | tail -1)"
	if [ -s "$work/save1/NVRAM.bin" ] && cmp -s "$work/save1/NVRAM.bin" "$work/save2/NVRAM.bin" \
		&& [ "$(field "$fresh" ram)" != "$(field "$brought" ram)" ]; then
		report PASS "neogeo: save data exports and comes back" "NVRAM.bin, Memory_card.bin"
	else
		report FAIL "neogeo: save data exports and comes back"
	fi
fi
if [ -d "$work/cps2" ]; then
	base="$(setrun "$work/cps2" '{"machine":"cps2"}')"
	fast="$(setrun "$work/cps2" '{"machine":"cps2","cpu_clock":200}')"
	[ "$(field "$base" ram)" != "$(field "$fast" ram)" ] \
		&& report PASS "cps2: the CPU clock is part of the machine" "200%" \
		|| report FAIL "cps2: the CPU clock is part of the machine"
fi

# analog: Forgotten Worlds' rotary aim (P1 Aim X is the first axis). Coin,
# Start, then the aim held; it must change the game, identically in both
# flavors, and survive a save and load around every frame.
if [ -f "$roms/forgottn.zip" ]; then
	workdir "$work/analog" cps1 forgottn.zip
	aim="--press 11:600:6 --press 10:700:6 --axis 0:600:1000:400"
	# shellcheck disable=SC2086
	"$native" "$work/analog" --frames 1500 --report 50 --press 11:600:6 --press 10:700:6 > "$work/analog.still" 2>/dev/null || true
	# shellcheck disable=SC2086
	"$native" "$work/analog" --frames 1500 --report 50 $aim > "$work/analog.n" 2>/dev/null || true
	# shellcheck disable=SC2086
	"$wbxrun" "$core" "$work/analog" --frames 1500 --report 50 $aim > "$work/analog.w" 2>/dev/null || true
	# shellcheck disable=SC2086
	"$wbxrun" "$core" "$work/analog" --frames 1500 --report 50 $aim --rerecord > "$work/analog.r" 2>/dev/null || true
	"$wbxrun" "$core" "$work/analog" --frames 1 --list-panel > "$work/analog.panel" 2>/dev/null || true
	live="$(grep -c '^axis .* active' "$work/analog.panel" || true)"
	if [ "$live" -ge 1 ] && [ -s "$work/analog.n" ] && ! cmp -s "$work/analog.still" "$work/analog.n"; then
		report PASS "cps1: an analog axis moves the game" "Forgotten Worlds' aim, $live axes live"
	else
		report FAIL "cps1: an analog axis moves the game" "$live axes live"
	fi
	if cmp -s "$work/analog.n" "$work/analog.w" && cmp -s "$work/analog.w" "$work/analog.r"; then
		report PASS "cps1: analog native == sandbox == rerecord"
	else
		report FAIL "cps1: analog native == sandbox == rerecord"
	fi
else
	report SKIP "cps1: analog legs" "no forgottn.zip in $roms"
fi

# a vertical game: Varth's monitor stood on its side. FBNeo draws the board's
# landscape scan; the picture handed out must be upright (224x384), the same
# in both flavors, and the engine must be told 3:4 where a landscape game
# says 4:3.
if [ -f "$roms/varth.zip" ]; then
	workdir "$work/vertical" cps1 varth.zip
	"$native" "$work/vertical" --frames 1500 --report 50 --press 11:900:6 --press 10:1000:6 > "$work/vertical.n" 2>/dev/null || true
	"$wbxrun" "$core" "$work/vertical" --frames 1500 --report 50 --press 11:900:6 --press 10:1000:6 > "$work/vertical.w" 2>/dev/null || true
	size="$(tail -1 "$work/vertical.n" | awk '{print $6}')"
	if [ "$size" = 224x384 ] && cmp -s "$work/vertical.n" "$work/vertical.w"; then
		report PASS "cps1: a vertical game is handed out upright" "Varth 224x384, native == sandbox"
	else
		report FAIL "cps1: a vertical game is handed out upright" "size $size"
	fi
	if [ -x "$run" ] && [ -f "$pkg" ]; then
		python3 -c "import sys; open(sys.argv[1],'w').write(('|...|'+'.'*12+'|'+'.'*12+'|\n')*30)" "$work/vertical.movie"
		crun_game "$pkg" "$roms/varth.zip" "$work/vertical.movie" --settings '{"machine":"cps1"}' --meta "$work/vertical.meta" > /dev/null 2>&1 || true
		v="$(grep '^aspect=' "$work/vertical.meta" 2>/dev/null)"
		l=""
		if [ -f "$roms/msword.zip" ]; then
			crun_game "$pkg" "$roms/msword.zip" "$work/vertical.movie" --settings '{"machine":"cps1"}' --meta "$work/landscape.meta" > /dev/null 2>&1 || true
			l="$(grep '^aspect=' "$work/landscape.meta" 2>/dev/null)"
		fi
		if [ "$v" = "aspect=3:4" ] && { [ -z "$l" ] || [ "$l" = "aspect=4:3" ]; }; then
			report PASS "cps1: the engine is told a vertical game's aspect" "Varth 3:4${l:+, Magic Sword 4:3}"
		else
			report FAIL "cps1: the engine is told a vertical game's aspect" "varth '$v', msword '$l'"
		fi
	fi
else
	report SKIP "cps1: vertical legs" "no varth.zip in $roms"
fi

# the game's own settings, as the engine asks for them before a project is
# final: of a project made of the game so far (a game runs only in a
# project, Chimera 2026-10-26)
if [ -x "$run" ] && [ -f "$pkg" ] && [ -f "$roms/msword.zip" ]; then
	sdir="$(mktemp -d "$work/project.XXXXXX")"
	"$run" --new-project "$sdir/suggest.chimeraProject" "$pkg" "$roms/msword.zip" --settings '{"machine":"cps1"}' > "$sdir/make.log" 2>&1 \
		&& "$run" --project "$sdir/suggest.chimeraProject" "$pkg" --files "$roms" --suggest > "$work/suggest.json" 2>&1 || true
	n="$(python3 -c "import json,sys; t=open(sys.argv[1]).read(); print(len(json.loads(t[t.index('{'):])['settings']))" "$work/suggest.json" 2>/dev/null || echo 0)"
	if [ "$n" -gt 0 ]; then
		report PASS "cps1: a game declares its own settings" "$n dip switch groups (Magic Sword)"
	else
		report FAIL "cps1: a game declares its own settings" "see build/gate/suggest.json"
	fi
fi

# The Neo Geo's bios set is firmware: without it the load error says so.
if [ -f "$roms/samsho4.zip" ]; then
	workdir "$work/nobios" neogeo samsho4.zip
	"$wbxrun" "$core" "$work/nobios" --frames 1 > "$work/nobios.log" 2>&1 || true
	if grep -q "error.needs_bios" "$work/nobios.log"; then
		report PASS "neogeo: no bios set is a load error naming it"
	else
		report FAIL "neogeo: no bios set is a load error naming it" "$(tail -1 "$work/nobios.log")"
	fi
fi
[ "$ran_any" = 1 ] || report SKIP "every machine leg" "no rom set in $roms (FBNEO_ROMS)"

finish
