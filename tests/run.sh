#!/bin/sh
# Behavior checks for the tam command foundation (introduction, --help,
# --version, argument errors). None of these paths may write state.
set -eu

TAM=${1:-build/tam-test}
case $TAM in
    /*) ;;
    *) TAM=$(cd "$(dirname "$TAM")" && pwd)/$(basename "$TAM") ;;
esac

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
knowledge=${TAM_TEST_KNOWLEDGE_DIR:-"$root/knowledge"}
export TAM_KNOWLEDGE_DIR="$knowledge"
# PTY pager fixtures need a real terminfo profile; separate cases exercise dumb.
export TERM=xterm-256color
unset NO_COLOR

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
pass() { printf 'ok - %s\n' "$1"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Pager cases change the reader's level lens; keep its state file here.
export XDG_STATE_HOME="$tmp/state-default"
# Rendered man pages and groff scratch files stay inside the test directory.
export XDG_CACHE_HOME="$tmp/cache-default" XDG_RUNTIME_DIR="$tmp/runtime-default"
unset TAM_LEVEL

esc=$(printf '\033')
home="$tmp/home"
config="$tmp/config"
state="$tmp/state"

# Run the command with no cultivar metadata visible, whatever the caller's env.
iso() {
    env HOME="$home" XDG_CONFIG_HOME="$config" XDG_STATE_HOME="$state" \
        env -u TAMLINUX_VERSION "$@"
}

# Bare invocation: exit 0, useful output, no state written.
out=$(iso "$TAM")
[ -n "$out" ] || fail "bare tam produced no output"
if [ -n "$(find "$tmp" -mindepth 1 -print -quit 2>/dev/null)" ]; then
    fail "bare tam wrote state under an isolated home"
fi
pass "bare invocation prints an introduction and writes no state"

# The additive parent column must not alter the existing updated column;
# a legacy ten-column index must continue to load as well.
compat="$tmp/index-compat"
mkdir -p "$compat/shell"
cp "$knowledge/terminal/shell/pipelines.html" "$compat/shell/pipelines.html"
cp "$knowledge/index.html" "$compat/index.html"
printf 'topic\tpath\ttitle\tsummary\tkeywords\tlevel\ttrack\tprereqs\trev\tupdated\n' > "$compat/index.tsv"
printf 'pipelines\tshell/pipelines.html\tPipelines\tSummary\tpipes\tbeginner\tuse\t\t7\t2026-10-18 10:25\n' >> "$compat/index.tsv"
printf 'path\tparent\nshell/pipelines.html\tshell/index.html\n' > "$compat/index.parents.tsv"
extended=$(TAM_KNOWLEDGE_DIR="$compat" "$TAM" show shell/pipelines --pipe)
printf '%s\n' "$extended" | grep -q 'Rev 7 Last updated 2026-10-18 10:25' \
    || fail "parent sidecar changed legacy updated metadata"
printf 'topic\tpath\ttitle\tsummary\tkeywords\tlevel\ttrack\tprereqs\trev\tupdated\n' > "$compat/index.tsv"
printf 'pipelines\tshell/pipelines.html\tPipelines\tSummary\tpipes\tbeginner\tuse\t\t7\t2026-10-18 10:25\n' >> "$compat/index.tsv"
rm "$compat/index.parents.tsv"
legacy=$(TAM_KNOWLEDGE_DIR="$compat" "$TAM" show shell/pipelines --pipe)
printf '%s\n' "$legacy" | grep -q 'Rev 7 Last updated 2026-10-18 10:25' \
    || fail "legacy ten-column index no longer loads"
pass "additive and legacy index columns preserve existing page metadata"

# The revision stamp is pager chrome, but plain text still carries it once so
# the corpus build and guides can verify page history.
rev_text=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/revision" "$TAM" show --pipe revision)
[ "$(printf '%s\n' "$rev_text" | grep -c '^Rev 3 Last updated 2026-11-16 10:00$')" -eq 1 ] \
    || fail "piped page lost its revision stamp"
pass "piped text carries the revision stamp exactly once"

# Help.
"$TAM" --help | grep -q 'Usage:' || fail "--help is missing usage"
[ $(printf '%s\n' "$("$TAM" --help)" | wc -l) -le 35 ] || fail "--help exceeds 35 lines"
[ "$("$TAM" -h)" = "$("$TAM" --help)" ] || fail "-h differs from --help"
"$TAM" help | grep -q 'Usage:' || fail "help is missing usage"
[ "$("$TAM" help)" = "$("$TAM" --help)" ] || fail "help differs from --help"
[ "$("$TAM")" = "$("$TAM" --help)" ] || fail "bare tam differs from --help"
if "$TAM" help extra >/dev/null 2>&1; then fail "help with extra args exited 0"; fi

# Terse help.
"$TAM" --terse | grep -q 'Essential Subcommands:' || fail "--terse missing Essential Subcommands"
[ $(printf '%s\n' "$("$TAM" --terse)" | wc -l) -le 15 ] || fail "--terse exceeds 15 lines"
[ "$("$TAM" --terse)" = "$("$TAM" --help --terse)" ] || fail "--terse differs from --help --terse"
[ "$("$TAM" --terse)" = "$("$TAM" help --terse)" ] || fail "--terse differs from help --terse"

# Verbose help.
"$TAM" --verbose | grep -q 'TAM_KNOWLEDGE_DIR' || fail "--verbose missing environment"
[ "$("$TAM" --verbose)" = "$("$TAM" --help --verbose)" ] || fail "--verbose differs from --help --verbose"
[ "$("$TAM" --verbose)" = "$("$TAM" help --verbose)" ] || fail "--verbose differs from help --verbose"
pass "--help, -h, help, --terse, and --verbose"

# Version: command, knowledge corpus, and library versions are reported; metadata is explicit.
# The command version is asserted here; the corpus version comes from the
# corpus itself, so a corpus release needs no change to this file.
corpus_version=$(cat "$knowledge/version")
"$TAM" --version | grep -q '^tam command 0.76.1' || fail "--version missing command version"
TAM_TEST_BIN="$TAM" python3 -B tests/test_bundle_identity.py || fail "bundle identity and ownership"
python3 -B tests/test_documentation.py || fail "optional documentation and native identity"
"$TAM" --version | grep -q "^knowledge corpus $corpus_version" || fail "--version missing corpus version"
"$TAM" --version | grep -q 'knowledge corpus' || fail "--version missing knowledge corpus"
"$TAM" --version | grep -q 'libtam' || fail "--version missing libtam"
[ "$("$TAM" -v)" = "$("$TAM" --version)" ] || fail "-v differs from --version"
[ "$("$TAM" -V)" = "$("$TAM" --version)" ] || fail "-V differs from --version"
if "$TAM" -v extra >/dev/null 2>&1; then fail "-v with extra args exited 0"; fi
iso "$TAM" --version | grep -q 'unavailable' || fail "missing cultivar metadata note"
pass "--version, -v, and -V"

# Wipe help and read-only list must work from a command build without a live image.
wipe_help=$(iso "$TAM" wipe --help) || fail "tam wipe --help failed"
printf '%s\n' "$wipe_help" | grep -q '^usage: tam wipe' || fail "wipe usage missing"
printf '%s\n' "$wipe_help" | grep -q -- '--review' || fail "wipe review option missing"
iso "$TAM" wipe --list >/dev/null || fail "tam wipe --list failed"
pass "wipe help and --list are available offline"

# tam grow --help documents --cultivar.
grow_help=$(iso "$TAM" grow --help) || fail "tam grow --help failed"
printf '%s\n' "$grow_help" | grep -q -- '--cultivar' || fail "grow --cultivar option missing"
pass "grow help documents --cultivar"

# tam look displays combined host and hardware info.
look_out=$(iso "$TAM" look --pipe) || fail "tam look --pipe failed"
printf '%s\n' "$look_out" | grep -q 'Host Information:' || fail "tam look missing Host Information"
printf '%s\n' "$look_out" | grep -q 'Hardware Information:' || fail "tam look missing Hardware Information"
look_json=$(iso "$TAM" look --json) || fail "tam look --json failed"
printf '%s\n' "$look_json" | grep -q '"source": "tam look"' || fail "tam look --json missing source"
printf '%s\n' "$look_json" | grep -q '"hardware":' || fail "tam look --json missing hardware"
pass "tam look reports host and hardware information"

# tam start --help, --list, and --check work offline.
start_help=$(iso "$TAM" start --help) || fail "tam start --help failed"
printf '%s\n' "$start_help" | grep -q 'Usage: tam start' || fail "tam start usage missing"
start_list=$(START_MENU="$root/data/start/menu.json" iso "$TAM" start --list) || fail "tam start --list failed"
printf '%s\n' "$start_list" | grep -q 'tam-guide' || fail "tam start --list missing tam-guide"
start_check=$(START_MENU="$root/data/start/menu.json" iso "$TAM" start --check) || fail "tam start --check failed"
printf '%s\n' "$start_check" | grep -q 'activities installed' || fail "tam start --check missing summary"
pass "tam start --help, --list, and --check work offline"

# Source upgrade help and argument validation remain offline and write-free.
upgrade_help=$(iso "$TAM" upgrade --help) || fail "tam upgrade --help failed"
printf '%s\n' "$upgrade_help" | grep -q 'Usage: tam upgrade' || fail "upgrade help missing usage"
switch_help=$(iso "$TAM" switch --help) || fail "tam switch --help failed"
printf '%s\n' "$switch_help" | grep -q 'tam switch --rollback' || fail "switch help missing rollback"
[ -z "$(find "$home" "$config" "$state" -mindepth 1 -print -quit 2>/dev/null)" ] || fail "upgrade help wrote state under isolated home"
set +e
iso "$TAM" upgrade --apply --json >/dev/null 2>&1
upgrade_conflict_rc=$?
iso "$TAM" switch --version 1.2.3 >/dev/null 2>&1
switch_conflict_rc=$?
set -e
[ "$upgrade_conflict_rc" -eq 2 ] || fail "upgrade conflicting options should exit 2"
[ "$switch_conflict_rc" -eq 2 ] || fail "switch version without release should exit 2"
[ -z "$(find "$home" "$config" "$state" -mindepth 1 -print -quit 2>/dev/null)" ] || fail "invalid upgrade invocation wrote state"
pass "upgrade and switch help are offline; invalid mutations fail before writes"

# Decoupled versioning: knowledge corpus version can diverge from command version.
mock_corpus="$tmp/mock_corpus"
mkdir -p "$mock_corpus"
printf '0.99.1\n' > "$mock_corpus/version"
printf 'mock789\n' > "$mock_corpus/.build_id"
touch "$mock_corpus/index.html"
env TAM_KNOWLEDGE_DIR="$mock_corpus" "$TAM" --version | grep -q 'knowledge corpus 0.99.1 (dev mock789)' \
    || fail "decoupled corpus version not reported in --version"
env TAM_KNOWLEDGE_DIR="$mock_corpus" "$TAM" | grep -q 'showing corpus version 0.99.1 (dev mock789)' \
    || fail "decoupled corpus version not reported in bare tam"
rm "$mock_corpus/version"
env TAM_KNOWLEDGE_DIR="$mock_corpus" "$TAM" --version | grep -q 'knowledge corpus unversioned' \
    || fail "corpus without a version file not reported as unversioned"
pass "decoupled corpus version resolution"

# Cultivar version: env fallback, and the installed file wins over env.
env HOME="$home" XDG_CONFIG_HOME="$config" XDG_STATE_HOME="$state" \
    TAMLINUX_VERSION=9.9.9 "$TAM" --version | grep -q '9.9.9' \
    || fail "env override ignored"
mkdir -p "$config/tamlinux"
printf '7.7.7\n' > "$config/tamlinux/version"
env HOME="$home" XDG_CONFIG_HOME="$config" XDG_STATE_HOME="$state" \
    TAMLINUX_VERSION=9.9.9 "$TAM" --version | grep -q '7.7.7' \
    || fail "version file not preferred over env"
printf 'Incipiens\n' > "$config/tamlinux/cultivar"
iso "$TAM" --version | grep -q '^Tamlinux cultivar Incipiens 7.7.7$' \
    || fail "--version missing cultivar name"
rm -f "$config/tamlinux/cultivar"
iso "$TAM" --version | grep -q '^Tamlinux cultivar 7.7.7$' \
    || fail "--version without a name file should print the bare version"
pass "cultivar version resolution"

# Piped output must not contain terminal control sequences.
if "$TAM" | grep -q "$esc"; then fail "bare output contains escape sequences"; fi
if "$TAM" --help | grep -q "$esc"; then fail "help contains escape sequences"; fi
if "$TAM" explain | grep -q "$esc"; then fail "bare explain contains escape sequences"; fi
if "$TAM" explain pipelines --pipe | grep -q "$esc"; then fail "explain contains escape sequences"; fi
if "$TAM" install | grep -q "$esc"; then fail "install contains escape sequences"; fi
if "$TAM" inspect | grep -q "$esc"; then fail "inspect contains escape sequences"; fi
if "$TAM" check | grep -q "$esc"; then fail "check contains escape sequences"; fi
pass "piped output has no control sequences"

# Unknown argument is an error that points at --help.
if "$TAM" --nope >/dev/null 2>&1; then fail "unknown argument exited 0"; fi
"$TAM" --nope 2>&1 | grep -q 'help' || fail "error does not point to --help"
if "$TAM" --help extra >/dev/null 2>&1; then fail "extra arguments exited 0"; fi
"$TAM" --help extra 2>&1 | grep -qi 'too many' || fail "no message for extra arguments"
pass "argument errors"

# Welcome command: displays orientation and records welcome_seen on success.
welcome_fixture="$root/tests/fixtures/guide"
w_state="$tmp/welcome_state"
welcome_cmd() {
    env TAM_KNOWLEDGE_DIR="$welcome_fixture" HOME="$tmp/w_home" \
        XDG_STATE_HOME="$w_state" "$TAM" "$@"
}
w_expected=$(welcome_cmd show --pipe welcome)
w_out=$(welcome_cmd welcome --pipe)
[ -n "$w_expected" ] && [ "$w_out" = "$w_expected" ] || fail "welcome did not render the fixture page"
if printf '%s\n' "$w_out" | grep -q "$esc"; then fail "welcome contains escape sequences"; fi
[ -f "$w_state/tamlinux/tam/welcome_seen" ] || fail "welcome did not create tamlinux/tam/welcome_seen"
[ ! -e "$w_state/tamlinux/welcome_seen" ] || fail "welcome wrote the retired top-level welcome_seen"
grep -q '^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T' "$w_state/tamlinux/tam/welcome_seen" \
    || fail "welcome_seen missing timestamp"
if welcome_cmd welcome extra >/dev/null 2>&1; then
    fail "welcome with extra arguments exited 0"
fi
pass "welcome displays orientation and records welcome_seen"

# hello and hi aliases for welcome
for name in hello hi; do
    alias_out=$(welcome_cmd "$name" --pipe)
    [ "$alias_out" = "$w_out" ] || fail "tam $name did not render welcome"
done
pass "hello and hi aliases for welcome"

# Welcome isolation: bare tam, show, help, version, explain, install NEVER write welcome state.
iso_state="$tmp/iso_state"
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" show --pipe >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" --help >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" help >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" --version >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" explain >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" explain pipelines --pipe >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" explain nonexistent >/dev/null 2>&1 || true
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" search pipelines >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" install >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" inspect >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" check >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" install --help >/dev/null
env HOME="$tmp/iso_home" XDG_STATE_HOME="$iso_state" "$TAM" man --help >/dev/null
if [ -n "$(find "$iso_state" -mindepth 1 -print -quit 2>/dev/null)" ]; then
    fail "isolated commands wrote state: $(find "$iso_state" -mindepth 1 | head -3)"
fi
pass "state isolation: bare, show, help, version, search, explain, inspect, check, install, man do not touch welcome_seen"

# Show command: displays guide index or page; browse subcommand is retired.
sh_out=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --pipe)
printf '%s\n' "$sh_out" | grep -q 'Fixture Guide' || fail "tam show --pipe failed"
sh_page=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show welcome --pipe)
printf '%s\n' "$sh_page" | grep -q 'Fixture Welcome' || fail "tam show welcome failed"

fixture="$root/tests/fixtures/guide"
# A stable ID is looked up before a guide path with the same name.
sh_stable=$(TAM_KNOWLEDGE_DIR="$fixture" "$TAM" show shadow-path --pipe) || fail "stable ID lookup failed"
printf '%s\n' "$sh_stable" | grep -q 'FIXTURE_STABLE_ID' || fail "stable ID did not win over a path"
if printf '%s\n' "$sh_stable" | grep -q 'FIXTURE_SHADOW_PATH'; then fail "stable ID opened the shadow path"; fi

# A shared keyword is a search alias, not a stable ID; its path still wins.
sh_keyword=$(TAM_KNOWLEDGE_DIR="$fixture" "$TAM" show keyword-shadow --pipe) || fail "keyword-shadow page failed"
printf '%s\n' "$sh_keyword" | grep -q 'FIXTURE_KEYWORD_SHADOW' || fail "keyword shadowed a guide path"
if printf '%s\n' "$sh_keyword" | grep -q 'Topic Guide: keyword-shadow'; then fail "keyword opened a choices view"; fi

# Ambiguous exact matches keep the existing choices view.
sh_ambiguous=$(TAM_KNOWLEDGE_DIR="$fixture" "$TAM" show ambiguous-id --pipe) || fail "ambiguous stable ID lookup failed"
printf '%s\n' "$sh_ambiguous" | grep -q 'Topic Guide: ambiguous-id' || fail "ambiguous ID lost its choices view"
printf '%s\n' "$sh_ambiguous" | grep -q 'ambiguous-a.html' || fail "ambiguous choices missing first page"
printf '%s\n' "$sh_ambiguous" | grep -q 'ambiguous-b.html' || fail "ambiguous choices missing second page"

# A genuine stable-ID miss is distinct from an ordinary guide-path miss.
set +e
sh_id_miss=$(TAM_KNOWLEDGE_DIR="$fixture" "$TAM" show no-such-id --pipe 2>&1)
sh_id_miss_rc=$?
set -e
[ "$sh_id_miss_rc" -eq 3 ] || fail "stable ID miss expected exit 3, got $sh_id_miss_rc"
printf '%s\n' "$sh_id_miss" | grep -q "no guide page or stable ID named 'no-such-id' (not found)" || fail "stable ID miss message missing"
printf '%s\n' "$sh_id_miss" | grep -q "Try 'tam search no-such-id' for related pages." || fail "stable ID miss suggestion missing"

set +e
sh_path_miss=$(TAM_KNOWLEDGE_DIR="$fixture" "$TAM" show missing/page --pipe 2>&1)
sh_path_miss_rc=$?
set -e
[ "$sh_path_miss_rc" -eq 1 ] || fail "guide path miss expected exit 1, got $sh_path_miss_rc"
printf '%s\n' "$sh_path_miss" | grep -q 'guide page not found: missing/page.html' || fail "guide path miss message missing"

sh_topics=$("$TAM" show topics --pipe)
printf '%s\n' "$sh_topics" | grep -q '^Topic .*Covers' || fail "tam show topics table missing"
if printf '%s\n' "$sh_topics" | grep -q 'Topics A to Z'; then fail "tam show topics repeated the breadcrumb in a heading"; fi
if printf '%s\n' "$sh_topics" | grep -q 'Every topic tam can explain'; then fail "tam show topics still has an intro above the table"; fi
printf '%s\n' "$sh_topics" | grep -q 'Showing all text' || fail "tam show topics missing line Lb"
[ "$(printf '%s\n' "$sh_topics" | sed -n '2p')" = "" ] || fail "tam show topics needs a blank line after the breadcrumb"
sh_topics_pseudo=$("$TAM" show tam:topics --pipe)
[ "$sh_topics" = "$sh_topics_pseudo" ] || fail "tam show topics and tam:topics differ"

# In the pager Lb sits between the breadcrumb and the table header. This view
# is generated from the indexed corpus, so it has no small page fixture.
# live-corpus: the topics view is generated from the corpus index, not a fixture page
python3 - "$TAM" "$knowledge" <<'PYTOPICS'
import fcntl, os, pty, re, select, struct, subprocess, sys, termios, time
tam, knowledge = sys.argv[1], sys.argv[2]
env = dict(os.environ, TAM_KNOWLEDGE_DIR=knowledge, TERM="xterm-256color", NO_COLOR="")
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, 80, 0, 0))
with subprocess.Popen([tam, "show", "topics"], stdin=slave, stdout=slave, stderr=slave,
                      env=env) as proc:
    os.close(slave)
    def until(marker):
        out = bytearray()
        deadline = time.monotonic() + 3
        while marker not in out:
            ready, _, _ = select.select([master], [], [], max(0, deadline - time.monotonic()))
            assert ready, out.decode(errors="replace")
            out.extend(os.read(master, 65536))
        return out
    try:
        screen = until(b"Covers")
        plain = re.sub(rb"\x1b(?:\[[0-9;?]*[ -/]*[@-~]|\([A-Z0-9])", b"", screen)
        assert b"Guide > Topics" in plain, plain
        assert b"Showing all text" in plain, plain
        # The footer still shows the document title; only the page body is
        # allowed to lose it, so it must not appear before the table header.
        if b"Topics A to Z" in plain:
            assert plain.index(b"Topics A to Z") > plain.index(b"Covers"), plain
        assert b"Every topic tam can explain" not in plain, plain
        assert (plain.index(b"Guide > Topics") <
                plain.index(b"Showing all text") <
                plain.index(b"Covers")), plain
    finally:
        os.write(master, b"q")
        try:
            proc.wait(timeout=3)
        finally:
            if proc.poll() is None:
                proc.kill()
            os.close(master)
PYTOPICS
pass "tam:topics shows Lb between breadcrumb and table"
sh_hubs=$("$TAM" show hubs --pipe)
printf '%s\n' "$sh_hubs" | grep -q 'Browse hubs' || fail "tam show hubs failed"
if printf '%s\n' "$sh_hubs" | grep -q 'Subject Hubs in Your Tamlinux User Guide'; then fail "tam show hubs repeated the breadcrumb in a heading"; fi
printf '%s\n' "$sh_hubs" | grep -q 'Hubs are the subject homes' || fail "tam show hubs intro failed"
printf '%s\n' "$sh_hubs" | grep -q 'Using your system' || fail "tam show hubs first group failed"
printf '%s\n' "$sh_hubs" | grep -q 'Understanding computing' || fail "tam show hubs second group failed"
sh_hubs_pseudo=$("$TAM" show tam:hubs --pipe)
[ "$sh_hubs" = "$sh_hubs_pseudo" ] || fail "tam show hubs and tam:hubs differ"

# The hub browser's intro is a first-time aside: closed by default in the
# pager, with no title line, and openable/closable with the reveal/hide keys. This view
# is generated from the indexed corpus, so it has no small page fixture.
# live-corpus: the hubs view is generated from the corpus index, not a fixture page
python3 - "$TAM" "$knowledge" <<'PYHUBS'
import fcntl, os, pty, select, struct, subprocess, sys, termios, time
tam, knowledge = sys.argv[1], sys.argv[2]
env = dict(os.environ, TAM_KNOWLEDGE_DIR=knowledge, TERM="xterm-256color", NO_COLOR="")
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 14, 80, 0, 0))
with subprocess.Popen([tam, "show", "hubs"], stdin=slave, stdout=slave, stderr=slave,
                      env=env) as proc:
    os.close(slave)
    def expect(marker):
        out = bytearray()
        deadline = time.monotonic() + 3
        while marker not in out:
            ready, _, _ = select.select([master], [], [], max(0, deadline - time.monotonic()))
            assert ready, out.decode(errors="replace")
            out.extend(os.read(master, 65536))
        return out
    try:
        closed = expect(b"[+] You may want to know... (-> to show)")
        assert b"Hubs are the subject homes" not in closed, closed
        assert b"Subject Hubs in Your Tamlinux User Guide" not in closed, closed
        assert b"Using your system" in closed, closed
        os.write(master, b"r")
        opened = expect(b"[-] You may want to know... (<- to hide)")
        assert b"Hubs are the subject homes" in opened, opened
        os.write(master, b"a")
        expect(b"[+] You may want to know... (-> to show)")
    finally:
        os.write(master, b"q")
        try:
            proc.wait(timeout=3)
        finally:
            if proc.poll() is None:
                proc.kill()
            os.close(master)
PYHUBS
pass "tam:hubs intro is a toggleable first-time aside"
sh_paths=$("$TAM" show paths --pipe)
printf '%s\n' "$sh_paths" | grep -q 'Learning Paths' || fail "tam show paths failed"
sh_paths_intro=$(printf '%s\n' "$sh_paths" | tr '\n' ' ' | tr -s ' ')
printf '%s' "$sh_paths_intro" | grep -Fq 'Learning paths are short courses you can follow at your own pace. Each one tells you what you will be able to do, what you need first, and about how long it takes, then walks you through a few pages with checkpoints and a final task. Choose the outcome you want; the Guide keeps your place when a page belongs to more than one path.' || fail "tam show paths intro failed"
if printf '%s\n' "$sh_paths" | grep -q 'Learn step by step'; then fail "tam show paths repeated the breadcrumb in a heading"; fi
printf '%s\n' "$sh_paths" | grep -q 'Showing all text' || fail "tam show paths missing line Lb"
[ "$(printf '%s\n' "$sh_paths" | sed -n '2p')" = "" ] || fail "tam show paths needs a blank line after the breadcrumb"
sh_paths_pseudo=$("$TAM" show tam:paths --pipe)
[ "$sh_paths" = "$sh_paths_pseudo" ] || fail "tam show paths and tam:paths differ"

# In the pager Lb sits between the breadcrumb and the intro. This view is
# generated from the indexed corpus, so it has no small page fixture.
# live-corpus: the paths view is generated from the corpus index, not a fixture page
python3 - "$TAM" "$knowledge" <<'PYPATHS'
import fcntl, os, pty, re, select, struct, subprocess, sys, termios, time
tam, knowledge = sys.argv[1], sys.argv[2]
env = dict(os.environ, TAM_KNOWLEDGE_DIR=knowledge, TERM="xterm-256color", NO_COLOR="")
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, 80, 0, 0))
with subprocess.Popen([tam, "show", "paths"], stdin=slave, stdout=slave, stderr=slave,
                      env=env) as proc:
    os.close(slave)
    def until(marker):
        out = bytearray()
        deadline = time.monotonic() + 3
        while marker not in out:
            ready, _, _ = select.select([master], [], [], max(0, deadline - time.monotonic()))
            assert ready, out.decode(errors="replace")
            out.extend(os.read(master, 65536))
        return out
    try:
        screen = until(b"Learning paths are short courses")
        plain = re.sub(rb"\x1b(?:\[[0-9;?]*[ -/]*[@-~]|\([A-Z0-9])", b"", screen)
        assert b"Guide > Learning Paths" in plain, plain
        assert b"Showing all text" in plain, plain
        assert b"Learn step by step" not in plain, plain
        assert (plain.index(b"Guide > Learning Paths") <
                plain.index(b"Showing all text") <
                plain.index(b"Learning paths are short courses")), plain
    finally:
        os.write(master, b"q")
        try:
            proc.wait(timeout=3)
        finally:
            if proc.poll() is None:
                proc.kill()
            os.close(master)
PYPATHS
pass "tam:paths shows Lb between breadcrumb and intro"

# page: addresses, tam:keywords, and tam:explain under show
sh_pipe1=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show page:shell/pipelines --pipe) || fail "show page:shell/pipelines --pipe failed"
sh_pipe2=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show shell/pipelines --pipe) || fail "show shell/pipelines --pipe failed"
[ "$sh_pipe1" = "$sh_pipe2" ] || fail "show page:shell/pipelines output differs from show shell/pipelines"
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show tam:keywords --pipe >/dev/null || fail "show tam:keywords --pipe failed"
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show 'tam:explain?topic=pipelines' --pipe >/dev/null || fail "show tam:explain?topic=pipelines --pipe failed"
set +e
sh_page_empty_err=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show page: --pipe 2>&1)
sh_page_empty_rc=$?
set -e
[ "$sh_page_empty_rc" -eq 2 ] || fail "show page: expected exit 2, got $sh_page_empty_rc"
printf '%s\n' "$sh_page_empty_err" | grep -q "missing guide page after 'page:'" || fail "missing guide page error message missing"

# Show with - reads HTML from stdin and renders tables and definition lists.
stdin_html='<h1>Custom HTML</h1><dl><dt>Alpha</dt><dd>First letter</dd></dl><table><tr><th>Name</th><th>Value</th></tr><tr><td>Foo</td><td>Bar</td></tr></table>'
sh_stdin=$(printf '%s\n' "$stdin_html" | "$TAM" show - --pipe)
printf '%s\n' "$sh_stdin" | grep -q 'Custom HTML' || fail "tam show - failed to render heading"
printf '%s\n' "$sh_stdin" | grep -q 'First letter' || fail "tam show - failed to render definition list"
printf '%s\n' "$sh_stdin" | grep -q 'Name  Value' || fail "tam show - failed to render table headers"
printf '%s\n' "$sh_stdin" | grep -q -- '----  -----' || fail "tam show - failed to render table separator"
printf '%s\n' "$sh_stdin" | grep -q 'Foo   Bar' || fail "tam show - failed to render table cells"

colspan_html='<table><tr><th>Key</th><th>Context</th><th>Action</th></tr><tr><td colspan="2">Right Arrow (or f / j)</td><td>Follow active link</td></tr><tr><td>Tab</td><td>Anywhere</td><td>Select next link</td></tr></table>'
sh_colspan=$(printf '%s\n' "$colspan_html" | "$TAM" show - --pipe)
printf '%s\n' "$sh_colspan" | grep -q 'Key  Context            Action' || fail "colspan table header alignment failed"
printf '%s\n' "$sh_colspan" | grep -q 'Right Arrow (or f / j)  Follow active link' || fail "colspan=2 cell failed to span columns"
printf '%s\n' "$sh_colspan" | grep -q 'Tab  Anywhere           Select next link' || fail "colspan table normal row alignment failed"

align_html='<p align="left">Left text</p><p align="center">Centered text</p><p align="right">Right text</p>'
sh_align=$(printf '%s\n' "$align_html" | "$TAM" show - --pipe)
printf '%s\n' "$sh_align" | grep -q '^Left text$' || fail "p align=left failed"
printf '%s\n' "$sh_align" | grep -q '^                                 Centered text$' || fail "p align=center failed"
printf '%s\n' "$sh_align" | grep -q '^                                                                      Right text$' || fail "p align=right failed"

if "$TAM" browse >/dev/null 2>&1; then fail "tam browse unexpectedly succeeded"; fi
"$TAM" browse 2>&1 | grep -q "unrecognized argument 'browse'" || fail "tam browse missing unrecognized argument message"
pass "show subcommand and retired browse subcommand"

# Pager link navigation: Tab advances forward, Shift-Tab and N circulate backward.
# Uses the root index in tests/fixtures/link-cycle/ (no breadcrumb) so corpus
# edits cannot change the link order.
if python3 -c 'import pty' >/dev/null 2>&1; then
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

last_target = ""
def send_and_get_target(key):
    global last_target
    drain_pty(master, timeout=0.002)
    os.write(master, key)
    buf = drain_pty(master, timeout=0.04, quiet=0.005)
    lines = [l for l in buf.split(b"\x1b[22;1H") if b"->" in l]
    if not lines:
        return last_target
    # The link is the first word after "->"; the version follows at the right.
    words = lines[-1].split(b"->")[-1].split(b"\x1b", 1)[0].split()
    last_target = words[0].decode("utf-8", "replace") if words else ""
    return last_target

drain_pty(master, timeout=0.1, quiet=0.01)
# 1. ] from no selection selects the first link, exactly like Tab
t1 = send_and_get_target(b"]")
assert t1 == "first.html", f"expected first.html, got {t1}"
# 2. [ from first link wraps backward to last link, exactly like Shift-Tab
t_wrap = send_and_get_target(b"[")
assert t_wrap == "info:dir", f"expected info:dir, got {t_wrap}"
# 3. ] forward wraps back to first link
t1_tab = send_and_get_target(b"]")
assert t1_tab == "first.html", f"expected first.html, got {t1_tab}"
# 4. Tab forward selects second link
t2 = send_and_get_target(b"\t")
assert t2 == "second.html", f"expected second.html, got {t2}"
# 5. [ circulates backward to first link
t3 = send_and_get_target(b"[")
assert t3 == "first.html", f"expected first.html, got {t3}"
# 6. Shift-Tab from first link wraps backward to last link
t4 = send_and_get_target(b"\x1b[Z")
assert t4 == "info:dir", f"expected info:dir, got {t4}"
# 7. Shift-Tab variants (CSI 1;2Z, Kitty 9;2u, modifyOtherKeys 27;2;9~)
t5 = send_and_get_target(b"\x1b[1;2Z")
assert t5 == "tam:man", f"expected tam:man, got {t5}"
t6 = send_and_get_target(b"\x1b[9;2u")
assert t6 == "docs/help.html", f"expected docs/help.html, got {t6}"
t7 = send_and_get_target(b"\x1b[27;2;9~")
assert t7 == "tam:topics", f"expected tam:topics, got {t7}"
# 8. N with no search active leaves the selected link unchanged
t8 = send_and_get_target(b"N")
assert t8 == "tam:topics", f"expected tam:topics, got {t8}"
# 9. [ moves backward to previous link
t9 = send_and_get_target(b"[")
assert t9 == "tam:search", f"expected tam:search, got {t9}"
# 10. ] moves forward to next link
t10 = send_and_get_target(b"]")
assert t10 == "tam:topics", f"expected tam:topics, got {t10}"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures/link-cycle" || fail "interactive pager link navigation failed"
    pass "pager link navigation: Tab and ] forward, Shift-Tab and [ backward circulation"

    # Pager home-row keys (D175) and Info dir rebind to i
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

# 1. Home-row navigation on the nav-grid fixture
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "nav-grid")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

def send_and_get_target(key):
    drain_pty(master, timeout=0.002)
    os.write(master, key)
    buf = drain_pty(master, timeout=0.04, quiet=0.005)
    lines = [l for l in buf.split(b"\x1b[22;1H") if b"->" in l]
    if not lines:
        return ""
    return lines[-1].split(b"->")[-1].split(b"\x1b", 1)[0].split(b"  ")[0].strip().decode("utf-8", "replace")

def send_and_get_state(key):
    drain_pty(master, timeout=0.002)
    os.write(master, key)
    buf = drain_pty(master, timeout=0.04, quiet=0.005)
    lines = [l for l in buf.split(b"\x1b[23;1H") if b"|" in l]
    last = lines[-1].split(b"\x1b[K", 1)[0] if lines else b""
    pos = last.split(b"|")[1].strip().decode() if b"|" in last else ""
    slines = [l for l in buf.split(b"\x1b[22;1H") if b"]" in l]
    slast = slines[-1].split(b"\x1b[K", 1)[0] if slines else b""
    if b"]" in slast:
        _end = slast.rfind(b"]")
        _start = slast.rfind(b"[", 0, _end)
        msg = slast[_start + 1:_end].decode("utf-8", "replace") if _start >= 0 else ""
    else:
        msg = ""
    return pos, msg

drain_pty(master, timeout=0.1, quiet=0.01)
# k moves the attention line down one row; the first link row catches tl.html.
assert send_and_get_target(b"k") == ""
t = send_and_get_target(b"k")
assert t == "tl.html", f"expected k to reach the first link row, got {t}"

# ] selects next link (tr.html), [ selects previous link (tl.html); both circulate across all links.
assert send_and_get_target(b"]") == "tr.html"
assert send_and_get_target(b"[") == "tl.html"
assert send_and_get_target(b"[") == "index.html", "expected [ to move to breadcrumb link index.html"
assert send_and_get_target(b"[") == "br.html", "expected [ to wrap backward to last link br.html"
assert send_and_get_target(b"]") == "index.html", "expected ] to wrap forward to breadcrumb link index.html"
assert send_and_get_target(b"]") == "tl.html", "expected ] to move to first content link tl.html"

# Down (d) steps across links on the row, then catches the first link on the next row; ] selects next link.
assert send_and_get_target(b"d") == "tr.html"
assert send_and_get_target(b"d") == "bl.html"
assert send_and_get_target(b"]") == "br.html"
# Up (l, s) steps backward across links on the row, then catches the last link on the previous row.
assert send_and_get_target(b"l") == "bl.html"
assert send_and_get_target(b"l") == "tr.html"
assert send_and_get_target(b"s") == "tl.html"
assert send_and_get_target(b"s") == "", "moving off the link row deactivates the link"

# Bottom (c, ,) and top (x, .) jump to the ends of the page; G is retired.
pos, _ = send_and_get_state(b"x")
assert pos.startswith("L1 "), f"expected x to reach the top, got {pos}"
pos, _ = send_and_get_state(b"c")
assert pos.startswith("L4 "), f"expected c to reach the bottom, got {pos}"
pos, _ = send_and_get_state(b".")
assert pos.startswith("L1 "), f"expected . to reach the top, got {pos}"
pos, _ = send_and_get_state(b",")
assert pos.startswith("L4 "), f"expected , to reach the bottom, got {pos}"
send_and_get_state(b"x")
pos, _ = send_and_get_state(b"G")
assert pos == "", f"expected retired G to do nothing, got {pos}"

# Follow link: f and j are Right Arrow synonyms and follow the caught link.
send_and_get_target(b"c")
assert send_and_get_target(b"]") == "br.html"
_, msg = send_and_get_state(b"f")
assert msg == "cannot open br.html", f"expected f to follow br.html, got [{msg}]"

assert send_and_get_target(b"[") == "bl.html"
_, msg = send_and_get_state(b"j")
assert msg == "cannot open bl.html", f"expected j to follow bl.html, got [{msg}]"

# Go back: a and ; are Left Arrow synonyms (at root, reports no earlier page).
_, msg = send_and_get_state(b";")
assert "no earlier page" in msg, f"expected ; to report no earlier page, got [{msg}]"
send_and_get_target(b"[")
_, msg = send_and_get_state(b"a")
assert "no earlier page" in msg, f"expected a to report no earlier page, got [{msg}]"

# h jumps to the Guide index page (index.html).
os.write(master, b"h")
buf = drain_pty(master, timeout=0.1, quiet=0.01)
assert b"Link fixture index" in buf, f"expected h to jump to index, got {buf}"

os.write(master, b"q")
os.waitpid(pid, 0)

# 3. Test key i jumps to a private Info directory, independent of host packages.
import tempfile
info_fixture = tempfile.TemporaryDirectory()
with open(info_fixture.name + "/dir", "w") as index:
    index.write("File: dir, Node: Top\n\nGNU Info Directory\n* Menu:\n* Fixture: (fixture). Test manual.\n")
os.environ["INFOPATH"] = info_fixture.name
m, s = pty.openpty()
fcntl.ioctl(s, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
p = os.fork()
if p == 0:
    os.close(m)
    os.dup2(s, 0)
    os.dup2(s, 1)
    os.dup2(s, 2)
    os.close(s)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[3]
    os.execl(sys.argv[1], sys.argv[1], "show")
os.close(s)
drain_pty(m, timeout=0.1, quiet=0.01)
os.write(m, b"i")
buf = drain_pty(m, timeout=0.04, quiet=0.005)
lines = [l for l in buf.split(b"\x1b[23;1H") if b"|" in l]
title = lines[-1].split(b"|")[0].split(b"\x1b[K", 1)[0].strip().decode("utf-8", "replace") if lines else ""
assert "GNU Info Directory" in title or "dir" in title, f"expected Info Directory title, got {title}"
os.write(m, b"q")
os.waitpid(p, 0)

' "$TAM" "$root/tests/fixtures" "$root/tests/fixtures/guide" || fail "interactive pager home-row keys or i dir key failed"
    pass "pager home-row keys: s/l d/k one row, a/; back, f/j follow, x/. c/ top and bottom, g guide, i dir"

    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

buf = drain_pty(master, timeout=0.1, quiet=0.01)

last_info = ("", "")
def parse_info(buf):
    global last_info
    lines = [l for l in buf.split(b"\x1b[23;1H") if b"|" in l]
    title = last_info[0]
    if lines:
        last = lines[-1].split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
        last = re.sub(r"\x1b\[[0-9;]*m", "", last)
        title = last.split("|")[0].strip()
    target = last_info[1]
    slines = [l for l in buf.split(b"\x1b[22;1H")]
    if len(slines) > 1:
        slast = slines[-1].split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
        slast = re.sub(r"\x1b\[[0-9;]*m", "", slast)
        target = ""
        if "->" in slast and not ("]" in slast and slast.rfind("]") > slast.rfind("->")):
            target = slast.split("->")[-1].split("\x1b", 1)[0].split("  ")[0].strip()
    last_info = (title, target)
    return last_info

last_buf = b""
def send_and_get_info(key):
    global last_buf
    drain_pty(master, timeout=0.002)
    os.write(master, key)
    buf = drain_pty(master, timeout=0.04, quiet=0.005)
    last_buf = buf
    return parse_info(buf)

t, tg = parse_info(buf)
assert t == "Fixture Guide" and tg == "", f"got {t!r} {tg!r} buf={buf!r}"

# 1. At tip of exploration and no link selected: right arrow does nothing
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Guide" and tg == "", f"got {t!r} {tg!r}"

# 2. Select first link (welcome.html)
t, tg = send_and_get_info(b"\t")
assert t == "Fixture Guide" and tg == "welcome.html"

# 3. At tip of exploration with link selected: right arrow extends exploration
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Welcome" and tg == ""

# 4. At new tip with no link selected: right arrow does nothing
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Welcome" and tg == ""

# 5. Left arrow restores the index page and its selected link
t, tg = send_and_get_info(b"\x1b[D")
assert t == "Fixture Guide" and tg == "welcome.html", f"got {t!r} {tg!r}"

# 6. Arrived via left arrow with focus restored: right arrow follows welcome.html
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Welcome" and tg == ""

# 7. On welcome.html, skip navigation links and follow the desktop link;
# the fixed Guide breadcrumb remains available at the end of Tab traversal.
for _ in range(10):
    t, tg = send_and_get_info(b"\t")
    if tg == "desktop/index.html":
        break
assert tg == "desktop/index.html", f"desktop link not reached, got {tg!r}"
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Desktop" and tg == ""

# 8. Multi-step left arrow: back to welcome, then back to index
t, tg = send_and_get_info(b"\x1b[D")
assert t == "Fixture Welcome"
t, tg = send_and_get_info(b"\x1b[D")
assert t == "Fixture Guide"

# 9. Multi-step right arrow: forward to welcome, then forward to desktop, then tip (does nothing)
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Welcome"
# Following a selected root link starts a new branch and clears forward history.
# Find the desktop link without depending on the number of navigation links.
for _ in range(10):
    t, tg = send_and_get_info(b"\t")
    if tg == "desktop/index.html":
        break
assert tg == "desktop/index.html", f"desktop link not reached, got {tg!r}"
t, tg = send_and_get_info(b"\r")
assert t == "Fixture Desktop", f"got {t!r} {tg!r} raw={last_buf!r}"
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Desktop"

# 10. Return to index, then select DIFFERENT link (install/index.html), right arrow extends branch
t, tg = send_and_get_info(b"\x1b[D")
assert t == "Fixture Welcome"
t, tg = send_and_get_info(b"\x1b[D")
assert t == "Fixture Guide"
# The previously focused welcome link is restored; one Tab selects install/index.html.
t, tg = send_and_get_info(b"\t")
assert tg == "install/index.html"
# Right arrow extends this branch
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Installing" and tg == ""
# At tip of new branch: right arrow does nothing
t, tg = send_and_get_info(b"\x1b[C")
assert t == "Fixture Installing" and tg == ""

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive pager forward navigation failed"
    pass "pager forward navigation: right arrow forward, referring page memory, and branch extension"

    # Hyperlink display: no leading-space underline; multiline wrapped links are single links with continuation highlight
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 150, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "link-wrap")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

buf = drain_pty(master, timeout=0.1, quiet=0.01)

# 1. No unselected hyperlink underlines the leading space; underline starts with first non-space character
assert b"\x1b[4m " not in buf, "unselected link underlines leading space"

# 2. Tab selects the first link (one.html); its label wraps two lines and both are highlighted
os.write(master, b"\t")
buf = drain_pty(master, timeout=0.04, quiet=0.005)

lines = [l for l in buf.split(b"\x1b[23;1H") if b"->" in l]
target = lines[-1].split(b"->")[-1].split(b"\x1b", 1)[0].split(b"  ")[0].strip().decode("utf-8", "replace") if lines else ""
assert target == "one.html", f"expected one.html, got {target}"
assert b"\x1b[1m" in buf, "line 1 of wrapped link not bold"
assert b"\x1b[7m" in buf, "selected link lacks reverse-video emphasis"
assert b"\x1b[7mALPHA this anchor" in buf, "spaces inside selected link lost reverse-video emphasis"
assert buf.count(b"\x1b[1m") >= 2, "wrapped link continuation not highlighted"
assert b"\x1b[1m " not in buf, "leading space before wrapped link must not be highlighted"

# 3. Tab advances to the next link (two.html) — the wrapped link was one link, not two
os.write(master, b"\t")
buf = drain_pty(master, timeout=0.04, quiet=0.005)

lines = [l for l in buf.split(b"\x1b[23;1H") if b"->" in l]
target = lines[-1].split(b"->")[-1].split(b"\x1b", 1)[0].split(b"  ")[0].strip().decode("utf-8", "replace") if lines else ""
assert target == "two.html", f"expected two.html, got {target}"

# 4. Shift-Tab returns to the wrapped link, highlighting its lines again
os.write(master, b"\x1b[Z")
buf = drain_pty(master, timeout=0.04, quiet=0.005)

lines = [l for l in buf.split(b"\x1b[23;1H") if b"->" in l]
target = lines[-1].split(b"->")[-1].split(b"\x1b", 1)[0].split(b"  ")[0].strip().decode("utf-8", "replace") if lines else ""
assert target == "one.html", f"expected one.html, got {target}"
assert b"\x1b[7m" in buf, "wrapped link not reverse-highlighted after Shift-Tab"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures" || fail "hyperlink display test failed"
    pass "pager hyperlink display: selected-link reverse emphasis including spaces, leading-space protection, and wrapped continuation"

    # A layout separator before a hyperlink is attached to its span. It must
    # remain outside the selected highlight, while interior link spaces stay highlighted.
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 120, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "link-leading-space")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

buf = drain_pty(master, timeout=0.1, quiet=0.01)
assert b"\x1b[4m " not in buf, "unselected link underlined leading space"
assert b"the desktop guide" in buf, "interior spaces in unselected link lost underline"

os.write(master, b"\t")
buf = drain_pty(master, timeout=0.04, quiet=0.005)
# The status row now repeats a selected link label with the same reverse
# styling; only check the page rows for the leading-space boundary.
page = buf.split(b"\x1b[22;1H", 1)[0]

assert b"\x1b[7m the" not in page, "space before hyperlink received selected reverse emphasis"
assert b"\x1b[7mthe desktop guide" in page, "interior hyperlink spaces lost selected reverse emphasis"
os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures" || fail "selected hyperlink boundary spacing failed"
    pass "pager hyperlink boundary spacing: leading separator unhighlighted and interior space highlighted"

    # Italic spans emit sitm (CSI 3m) when the terminal description provides it.
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "pager-italic")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

buf = drain_pty(master, timeout=0.1, quiet=0.01)

assert b"\x1b[3mLarix laricina" in buf, f"italic span missing sitm CSI 3m: {buf!r}"
os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures" || fail "pager italic sitm emission failed"
    pass "pager italic: sitm CSI 3m around <i> spans"

    # In-pager text search (/), hit jumping (n / N), Esc clear, and reading telemetry
    python3 -c '
import pty, os, re, time, sys, select, termios, struct, fcntl

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "shell/pipelines")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

buf = drain_pty(master, timeout=0.1, quiet=0.01)

# 1. Reading telemetry: verify status line contains position metric
assert b"L1 1-" in buf and b"/" in buf, f"status line missing position metric: {buf}"
# The status row lists Navigate, Select links, Help and Quit, then the lens and version.
assert b"asdf jkl; Navigate  [] Select links  g Guidance  q Quit | " in buf and b"123 showing All text" in buf, f"status line missing key hints: {buf}"
assert b"/ n/N" not in buf and b"Esc Quit" not in buf, f"status line kept old hints: {buf}"
assert re.search(rb"v\d+\.\d+\.\d+ \([^)]*\)(?:\x1b\(B\x1b\[m)?\x1b\[K", buf), f"status line missing version: {buf}"

# 2. In-pager text search: search for "redirection"
os.write(master, b"/redirection\r")
buf = drain_pty(master, timeout=0.04, quiet=0.005)

assert b"redirection" in buf, "search term missing from status bar message"
assert b"[" in buf and b"]" in buf, "match indicator missing from status message"
assert b"\x1b[4mRedirection" in buf or b"\x1b[4mredirection" in buf, "search hit not highlighted"

# 3. Next match (n)
os.write(master, b"n")
buf = drain_pty(master, timeout=0.04, quiet=0.005)
assert b"redirection" in buf

# 4. Previous match (N)
os.write(master, b"N")
buf = drain_pty(master, timeout=0.04, quiet=0.005)
assert b"redirection" in buf

# 5. Esc clears search query and highlights
os.write(master, b"\x1b")
buf = drain_pty(master, timeout=0.09, quiet=0.005)
assert b"\x1b[4mRedirection" not in buf and b"\x1b[4mredirection" not in buf, "search highlights not cleared by Esc"

# 6. Miss search pattern
os.write(master, b"/nonexistent_pattern_12345\r")
buf = drain_pty(master, timeout=0.08, quiet=0.005)
assert b"Pattern not found" in buf, f"expected Pattern not found message, got: {buf}"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive pager search and telemetry test failed"
    pass "in-pager text search (/), match navigation (n/N), Esc clear, and reading telemetry"

    # Quick Guide index return (`): jump immediately to index.html from any depth, push history
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "shell/pipelines")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

def get_title(key=None):
    if key:
        drain_pty(master, timeout=0.002)
        os.write(master, key)
    buf = drain_pty(master, timeout=0.05, quiet=0.005)
    lines = [l for l in buf.split(b"\x1b[23;1H") if b"|" in l]
    if not lines:
        return ""
    last = lines[-1].split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
    last = re.sub(r"\x1b\[[0-9;]*m", "", last)
    return last.split("|")[0].strip()

# 1. Initial page is pipelines
t = get_title()
assert t == "Fixture pipelines", f"unexpected initial title: {t}"

# 2. Press backtick (`) to jump to index.html
t = get_title(b"`")
assert t == "Fixture Guide", f"expected index title after backtick, got: {t}"

# 3. Press u to return to shell/pipelines
t = get_title(b"u")
assert t == "Fixture pipelines", f"expected pipelines title after u, got: {t}"

# 4. Press backtick again, then quit
t = get_title(b"`")
assert t == "Fixture Guide", f"expected index title after second backtick, got: {t}"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive pager backtick return failed"
    pass "pager quick Guide index return (\`): immediate index jump and history push"

    # Pager '=' address display and toggle
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "shell/pipelines")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

last_status = ""
last_footer2 = ""
def get_status_line(key=None, timeout=None):
    global last_status, last_footer2
    if key:
        drain_pty(master, timeout=0.002)
        os.write(master, key)
    if timeout is None:
        timeout = 0.09 if key == b"\x1b" else 0.05
    buf = drain_pty(master, timeout=timeout, quiet=0.005)
    if b"\x1b[22;1H" in buf:
        part = buf.split(b"\x1b[22;1H")[-1]
        last = part.split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
        last = re.sub(r"\x1b\[[0-9;]*m", "", last)
        last_status = last.strip()
    if b"\x1b[23;1H" in buf:
        part = buf.split(b"\x1b[23;1H")[-1]
        last = part.split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
        last = re.sub(r"\x1b\[[0-9;]*m", "", last)
        last_footer2 = last.strip()
    return f"{last_status} | {last_footer2}".strip()

# Initial state shows position metric
status0 = get_status_line(timeout=0.1)
assert "L1 1-" in status0, f"expected L1 position at start, got: {status0}"

# 1. = shows Path = page:shell/pipelines.html
status = get_status_line(b"=")
assert "Path = page:shell/pipelines.html" in status, f"expected Path = page:shell/pipelines.html, got: {status}"

# 2. A line-down key moves the attention line, so the path gives way to the
#    destination under the new attention line (or an empty status row here)
status = get_status_line(b"d")
assert "Path = " not in status and "L2 1-" in status, f"expected path cleared after line down, got: {status}"

# 3. = shows the path again at the new line; Esc removes it
status = get_status_line(b"=")
assert "Path = page:shell/pipelines.html" in status, f"expected Path = ... after = on L2, got: {status}"
status = get_status_line(b"\x1b")
assert "Path = " not in status and "L2 1-" in status, f"expected position restored after Esc, got: {status}"

# 4. = twice shows and then hides it
status = get_status_line(b"=")
assert "Path = page:shell/pipelines.html" in status, f"expected Path = ... after first =, got: {status}"
status = get_status_line(b"=")
assert "Path = " not in status and "L2 1-" in status, f"expected position restored after second =, got: {status}"

# 5. = and then following a link removes it on the new page
status = get_status_line(b"=")
assert "Path = page:shell/pipelines.html" in status
# Shift-Tab selects the breadcrumb link (index.html), Enter follows it
os.write(master, b"\x1b[Z")
drain_pty(master, timeout=0.02, quiet=0.005)
os.write(master, b"\r")
buf = drain_pty(master, timeout=0.06, quiet=0.005)
lines = [l for l in buf.split(b"\x1b[22;1H") if l]
last = lines[-1].split(b"\x1b[K", 1)[0].decode("utf-8", "replace") if lines else ""
last = re.sub(r"\x1b\[[0-9;]*m", "", last).strip()
assert "Path = " not in last, f"expected address cleared on new page, got: {last}"
assert "Fixture Guide" in buf.decode("utf-8", "replace"), "expected to be on Fixture Guide"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive pager address toggle failed"
    pass "pager address toggle (=): path display, dismissal on attention movement, Esc clear, and navigation reset"

    # Pager guide search ('\') and in-page search ('/') prompts; show quick-keys links
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

binary, corpus = sys.argv[1], sys.argv[2]

def launch(args):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
    pid = os.fork()
    if pid == 0:
        os.close(master)
        os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2); os.close(slave)
        env = os.environ.copy()
        env["TAM_KNOWLEDGE_DIR"] = corpus
        env["TERM"] = "xterm-256color"
        os.execve(binary, [binary] + args, env)
    os.close(slave)
    return pid, master

def drain_pty(fd, timeout=0.05, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

def drain(fd, delay=0.05):
    return drain_pty(fd, timeout=delay, quiet=0.005)

# 1. \ shows Search in guide \, typing pipe and Enter shows Results for and Fixture pipelines
pid, master = launch(["show", "welcome"])
drain(master, 0.15)
os.write(master, b"\\")
buf = drain(master, 0.1)
assert b"Search in guide \\" in buf, f"expected guide search prompt, got: {buf}"
os.write(master, b"pipe\r")
buf = drain(master, 0.3)
assert b"Results for" in buf and b"Fixture pipelines" in buf, f"expected search results, got: {buf}"
os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# 2. / shows Search in page /
pid, master = launch(["show", "welcome"])
drain(master, 0.15)
os.write(master, b"/")
buf = drain(master, 0.1)
assert b"Search in page /" in buf, f"expected page search prompt, got: {buf}"
os.write(master, b"\x1b")
drain(master, 0.1)
os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# 2b. w shows whatis: prompt; typing argument opens glossary page; miss reports clearly
pid, master = launch(["show", "welcome"])
drain(master, 0.15)
os.write(master, b"w")
buf = drain(master, 0.1)
assert b"whatis: " in buf, f"expected whatis prompt, got: {buf}"
os.write(master, b"argument\r")
buf = drain(master, 0.3)
assert b"Fixture Argument" in buf, f"expected glossary page, got: {buf}"
os.write(master, b"u")
buf = drain(master, 0.2)
assert b"Fixture Welcome" in buf, f"expected return to welcome, got: {buf}"
os.write(master, b"w")
drain(master, 0.1)
os.write(master, b"argumant\r")
buf = drain(master, 0.3)
assert b"Fixture Argument" in buf, f"expected fuzzy typo match, got: {buf}"
os.write(master, b"u")
drain(master, 0.2)
os.write(master, b"w")
drain(master, 0.1)
# Short nonsense near fixture keyword 'bus' must miss (not fuzzy-redirect)
os.write(master, b"bogus\r")
buf = drain(master, 0.2)
assert b"no glossary match" in buf, f"expected miss message in status, got: {buf}"
assert b"Fixture Argument" not in buf, f"bogus must not open glossary via short alias, got: {buf}"
os.write(master, b"w")
drain(master, 0.1)
os.write(master, b"\x1b")
drain(master, 0.1)
os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# Shared keywords must not beat the named definition in the glossary prompt.
pid, master = launch(["show", "welcome"])
drain(master, 0.15)
os.write(master, b"w")
drain(master, 0.1)
os.write(master, b"volt\r")
buf = drain(master, 0.3)
assert b"Fixture volt definition" in buf and b"Fixture Argument" not in buf, buf
os.write(master, b"u")
drain(master, 0.2)
os.write(master, b"w")
drain(master, 0.1)
os.write(master, b"electric concept\r")
buf = drain(master, 0.3)
assert b"multiple glossary matches" in buf, buf
os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# The interactive search opens the same ranked results.
pid, master = launch(["search", "volt"])
buf = drain(master, 0.3)
assert b"Volt - Potential Difference" in buf, buf
assert b"Fixture Argument" in buf and buf.index(b"Volt - Potential Difference") < buf.index(b"Fixture Argument"), buf
os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# 3. show quick-keys: following each link opens page search, guide search, and help overlay
pid, master = launch(["show", "quick-keys"])
drain(master, 0.15)

# First link: Search in page /
os.write(master, b"\t")
drain(master, 0.05)
os.write(master, b"\r")
buf = drain(master, 0.1)
assert b"Search in page /" in buf, f"expected page search prompt from link, got: {buf}"
os.write(master, b"\x1b")
drain(master, 0.1)

# Second link: Search in guide \
os.write(master, b"\t")
drain(master, 0.05)
os.write(master, b"\r")
buf = drain(master, 0.1)
assert b"Search in guide \\" in buf, f"expected guide search prompt from link, got: {buf}"
os.write(master, b"\x1b")
drain(master, 0.1)

# Third link: Whatis glossary lookup
os.write(master, b"\t")
drain(master, 0.05)
os.write(master, b"\r")
buf = drain(master, 0.1)
assert b"whatis: " in buf, f"expected whatis prompt from link, got: {buf}"
os.write(master, b"\x1b")
drain(master, 0.1)

# Fourth link: Navigation help
os.write(master, b"\t")
drain(master, 0.05)
os.write(master, b"\r")
buf = drain(master, 0.1)
assert b"help" in buf.lower(), f"expected help page from link, got: {buf}"
os.write(master, b"g")
drain(master, 0.1)

os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# 4. tam search on a terminal opens the results page in the pager; its links follow
pid, master = launch(["search", "pipe"])
buf = drain(master, 0.3)
assert b"Results for" in buf and b"Fixture pipelines" in buf, f"expected search results in pager, got: {buf}"
os.write(master, b"=")
buf = drain(master, 0.1)
assert b"tam:search?query=pipe" in buf, f"expected search address, got: {buf}"
os.write(master, b"\x1b")
drain(master, 0.1)
os.write(master, b"\t")
buf = drain(master, 0.05)
assert b"-> shell/pipelines.html" in buf, f"expected result link selected, got: {buf}"
os.write(master, b"\r")
buf = drain(master, 0.3)
assert b"Fixture pipelines |" in buf and b"Results for" not in buf, f"expected pipelines page from result link, got: {buf}"
os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)

# 5. A search miss stays on the terminal with suggestions and a failing status
pid, master = launch(["search", "zzzqqq"])
_, status = os.waitpid(pid, 0)
buf = b""
while True:
    try:
        chunk = os.read(master, 8192)
    except OSError:
        break
    if not chunk:
        break
    buf += chunk
os.close(master)
assert b"no topic found" in buf, f"expected miss banner, got: {buf}"
assert os.WEXITSTATUS(status) == 1, f"expected exit 1 on miss, got {status}"
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive pager prompt and quick-keys tests failed"
    pass "pager search prompts (\\ and /), quick-keys links, and tam search in the pager"

    # Pager help page (help/index.html), keys (g and ?), navigation, and return to invoking page
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

binary, corpus = sys.argv[1], sys.argv[2]

def launch(args):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
    pid = os.fork()
    if pid == 0:
        os.close(master)
        os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2); os.close(slave)
        env = os.environ.copy()
        env["TAM_KNOWLEDGE_DIR"] = corpus
        env["TERM"] = "xterm-256color"
        os.execve(binary, [binary] + args, env)
    os.close(slave)
    return pid, master

def drain_pty(fd, timeout=0.05, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

def drain(fd, delay=0.05):
    return drain_pty(fd, timeout=delay, quiet=0.005)

# 1. Start on shell/pipelines
pid, master = launch(["show", "shell/pipelines"])
buf = drain(master, 0.15)
assert b"Fixture pipelines" in buf, f"expected pipelines page, got: {buf}"

# 2. Press g to show help/index.html
os.write(master, b"g")
buf = drain(master, 0.1)
assert b"Navigation Help" in buf or b"help" in buf.lower(), f"expected help page, got: {buf}"

# 3. Regular navigation works on help page: move attention line down with k
os.write(master, b"k")
drain(master, 0.05)

# 4. Press g from help page returns to shell/pipelines
os.write(master, b"g")
buf = drain(master, 0.1)
assert b"Fixture pipelines" in buf, f"expected return to pipelines after g, got: {buf}"

# 5. Press ? to show help/index.html
os.write(master, b"?")
buf = drain(master, 0.1)
assert b"Navigation Help" in buf or b"help" in buf.lower(), f"expected help page from ?, got: {buf}"

# 6. Press ? from help page returns to shell/pipelines
os.write(master, b"?")
buf = drain(master, 0.1)
assert b"Fixture pipelines" in buf, f"expected return to pipelines after ?, got: {buf}"

os.write(master, b"q")
os.waitpid(pid, 0)
os.close(master)
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive pager help page tests failed"
    pass "pager help page (help/index.html) navigation and return on help keys (g and ?)"

    # Interactive hyperlinked topics pager (tam explain topics)
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "explain", "topics")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

def get_status_info(key=None):
    if key:
        drain_pty(master, timeout=0.002)
        os.write(master, key)
    buf = drain_pty(master, timeout=0.05, quiet=0.005)
    lines = [l for l in buf.split(b"\x1b[23;1H") if b"|" in l]
    title = ""
    if lines:
        last = lines[-1].split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
        last = re.sub(r"\x1b\[[0-9;]*m", "", last)
        title = last.split("|")[0].strip()
    target = ""
    slines = [l for l in buf.split(b"\x1b[22;1H") if b"->" in l]
    if slines:
        slast = slines[-1].split(b"\x1b[K", 1)[0].decode("utf-8", "replace")
        slast = re.sub(r"\x1b\[[0-9;]*m", "", slast)
        if not ("]" in slast and slast.rfind("]") > slast.rfind("->")):
            target = slast.split("->")[-1].split("\x1b", 1)[0].split("  ")[0].strip()
    return (title, target)

# 1. Initial page is Topics A to Z
title, _ = get_status_info()
assert title == "Topics A to Z", f"unexpected topics title: {title}"

# 2. Tab selects first topic link
title, target = get_status_info(b"\t")
assert target != "", "expected link target to be selected by Tab"

# 3. Enter follows selected topic link into explanation
title_topic, _ = get_status_info(b"\r")
assert title_topic != "Topics A to Z", f"did not follow link into topic explanation: {title_topic}"

# 4. u returns to catalog page
title_back, _ = get_status_info(b"u")
assert title_back == "Topics A to Z", f"did not return to topics page: {title_back}"

# 5. Backtick (`) jumps to root guide index.html
title_home, _ = get_status_info(b"`")
assert title_home == "Fixture Guide", f"did not jump to guide index: {title_home}"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures/guide" || fail "interactive explain topics pager failed"
    pass "tam explain topics: interactive pager with live hyperlinks, back, and home shortcut"

    # Pager attention line, directional link catching, anchored Tab, and safe Enter activation
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re

# Part 1: Directional catching and visible retention on nav-grid
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "nav-grid")
os.close(slave)

def drain_pty(fd, timeout=0.04, quiet=0.005):
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

last_title = ""
last_pos = ""
def get_state(timeout=0.04):
    global last_title, last_pos
    buf = drain_pty(master, timeout=timeout, quiet=0.005)
    lines = [l for l in buf.split(b"\x1b[23;1H") if b"|" in l]
    if lines:
        last = lines[-1].split(b"\x1b[K", 1)[0].strip()
        last = re.sub(rb"\x1b\[[0-9;]*m", b"", last)
        parts = last.split(b"|")
        last_title = parts[0].strip().decode("utf-8", "replace") if len(parts) > 0 else ""
        last_pos = parts[1].strip().decode("utf-8", "replace") if len(parts) > 1 else ""
    title, pos = last_title, last_pos
    slines = [l for l in buf.split(b"\x1b[22;1H")]
    slast = slines[-1].split(b"\x1b[K", 1)[0].strip() if len(slines) > 1 else b""
    slast = re.sub(rb"\x1b\[[0-9;]*m", b"", slast)
    target = ""
    if b"->" in slast and not (b"]" in slast and slast.rfind(b"]") > slast.rfind(b"->")):
        target = slast.split(b"->")[-1].split(b"\x1b", 1)[0].split(b"  ")[0].strip().decode("utf-8", "replace")
    msg = ""
    if b"[" in slast and b"]" in slast:
        msg = slast.split(b"[")[-1].split(b"]")[0].strip().decode("utf-8", "replace")
    has_tint = b"\x1b[48;5;236m" in buf
    return title, pos, target, msg, has_tint

def send_key(key):
    drain_pty(master, timeout=0.002)
    os.write(master, key)
    return get_state()

title, pos, target, msg, has_tint = get_state(timeout=0.08)
assert has_tint, "expected attention line background tint in output buffer"
assert "L1 1-4/4" in pos, f"expected L1 1-4/4 in position metric, got: {pos}"
assert target == "", f"expected no initial selection, got: {target}"

# 1. First k moves to blank separator line: no link
title, pos, target, msg, has_tint = send_key(b"k")
assert "L2 1-4/4" in pos and target == "", f"expected blank line, got: {pos} {target}"

# 2. Second k moves onto links line 1: downward sweep catches FIRST link (tl.html)
title, pos, target, msg, has_tint = send_key(b"k")
assert "L3 1-4/4" in pos and target == "tl.html", f"expected downward sweep to catch first link tl.html, got: {target}"

# 3. Third k steps to SECOND link on line 1 (tr.html)
title, pos, target, msg, has_tint = send_key(b"k")
assert "L3 1-4/4" in pos and target == "tr.html", f"expected k to step to second link tr.html, got: {pos} {target}"

# 4. Fourth k moves onto links line 2: downward sweep catches FIRST link (bl.html)
title, pos, target, msg, has_tint = send_key(b"k")
assert "L4 1-4/4" in pos and target == "bl.html", f"expected downward sweep to catch first link bl.html, got: {pos} {target}"

# 5. Fifth k steps to SECOND link on line 2 (br.html)
title, pos, target, msg, has_tint = send_key(b"k")
assert "L4 1-4/4" in pos and target == "br.html", f"expected k to step to second link br.html, got: {pos} {target}"

# 6. Sixth k at last link on last line stays at br.html (verified by stepping back with l)
send_key(b"k")

# 7. Upward sweep (l) steps to FIRST link on line 2 (bl.html)
title, pos, target, msg, has_tint = send_key(b"l")
assert "L4 1-4/4" in pos and target == "bl.html", f"expected upward sweep on line 2 to step to bl.html, got: {pos} {target}"

# 8. Upward sweep (l) back to line 1: catches LAST link (tr.html)
title, pos, target, msg, has_tint = send_key(b"l")
assert "L3 1-4/4" in pos and target == "tr.html", f"expected upward sweep to catch last link tr.html, got: {pos} {target}"

# 9. Upward sweep (l) steps to FIRST link on line 1 (tl.html)
title, pos, target, msg, has_tint = send_key(b"l")
assert "L3 1-4/4" in pos and target == "tl.html", f"expected upward sweep on line 1 to step to tl.html, got: {pos} {target}"

# 10. Upward sweep (l) to blank line: link deactivates when moving off its line
title, pos, target, msg, has_tint = send_key(b"l")
assert "L2 1-4/4" in pos and target == "", f"expected link to deactivate on blank line, got: {target}"

# 11. Upward sweep (l) to heading line: no link on heading line
title, pos, target, msg, has_tint = send_key(b"l")
assert "L1 1-4/4" in pos and target == "", f"expected no link on heading line, got: {target}"

os.write(master, b"q")
os.waitpid(pid, 0)

# Part 2: Fixed breadcrumb links remain reachable while the page scrolls
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[3]
    os.execl(sys.argv[1], sys.argv[1], "show", "welcome")
os.close(slave)

drain_pty(master, timeout=0.08, quiet=0.005)
# Shift-Tab from no selection wraps to the final canonical parent breadcrumb.
title, pos, target, msg, has_tint = send_key(b"\x1b[Z")
assert target == "learn/index.html", f"expected Learning breadcrumb, got: {target}"
# Page down: the fixed parent breadcrumb remains selected and available.
title, pos, target, msg, has_tint = send_key(b" ")
# Enter follows the visible parent breadcrumb.
title, pos, target, msg, has_tint = send_key(b"\r")
assert title == "Fixture Learning", f"expected Learning after following breadcrumb, got: {title}"
# The parent page still exposes Guide as a selectable ancestor.
title, pos, target, msg, has_tint = send_key(b"\x1b[Z")
assert target == "index.html", f"expected Guide breadcrumb, got: {target}"
title, pos, target, msg, has_tint = send_key(b"\r")
assert title == "Fixture Guide", f"expected Guide after following breadcrumb, got: {title}"

os.write(master, b"q")
os.waitpid(pid, 0)

# Part 3: Navigation history and forward stack restores cursor_line, top, and selected link
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))

pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "nav-grid")
os.close(slave)

get_state(timeout=0.08)
# Move down to line 4 (L4/4) and select second link on line 4 (br.html)
send_key(b"k")
send_key(b"k")
send_key(b"k")
send_key(b"k")
title, pos, target, msg, _ = send_key(b"k")
assert "L4 1-4/4" in pos and target == "br.html", f"expected L4 1-4/4 br.html before jump, got: {pos} {target}"
# Jump to index.html via backtick (`), then scroll down 1 line on index.html
title, pos, target, msg, _ = send_key(b"`")
assert "L1 " in pos, f"expected L1 on index.html after backtick jump, got: {pos}"
title, pos_idx, _, _, _ = send_key(b"k")
assert "L2 " in pos_idx, f"expected L2 on index.html after k, got: {pos_idx}"
# Go back (Left Arrow \x1b[D): restore L4 1-4/4 and its focused br.html link.
title, pos, target, msg, _ = send_key(b"\x1b[D")
assert "L4 1-4/4" in pos and target == "br.html", f"expected back to restore L4 1-4/4 and br.html focus, got: {pos} {target}"
# The restored focus remains actionable.
title, pos, target, msg, _ = send_key(b"\x1b[C")
assert title != "Pager fixture", f"expected Right Arrow to follow restored focus, got: {title}"
os.write(master, b"q")
os.waitpid(pid, 0)

# Also verify forward navigation (\x1b[C when no link selected) restores saved line position
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[3]
    os.execl(sys.argv[1], sys.argv[1], "show", "welcome")
os.close(slave)

get_state(timeout=0.08)
# Page down on welcome so no link is selected (L24/...)
title, pos_w, target_w, _, _ = send_key(b" ")
assert target_w == "" and not pos_w.startswith("L1 "), f"expected scrolled welcome with no link, got: {pos_w} {target_w}"
# Jump to index.html with backtick (`), then page down on index.html
send_key(b"`")
title, pos_i, _, _, _ = send_key(b" ")
assert not pos_i.startswith("L1 "), f"expected scrolled index.html, got: {pos_i}"
# Left Arrow (\x1b[D) returns to welcome at saved line pos_w (with no link selected)
title, pos_back, target_back, _, _ = send_key(b"\x1b[D")
# Compare the cursor line metric independently of the viewport status label.
assert title == "Fixture Welcome" and pos_back.split()[0] == pos_w.split()[0] and target_back == "", f"expected Welcome at {pos_w}, got: {title} {pos_back} {target_back}"
# Right Arrow (\x1b[C) with no link selected goes forward to index.html at saved line pos_i
title, pos_fwd, target_fwd, _, _ = send_key(b"\x1b[C")
assert title == "Fixture Guide" and target_fwd == "", f"expected forward to restore the Guide root, got: {title} {pos_fwd} {target_fwd}"

os.write(master, b"q")
os.waitpid(pid, 0)

# Part 4: Down leaves the breadcrumb on a page whose only links are breadcrumbs
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "breadcrumb-only")
os.close(slave)

_, pos, target, _, _ = get_state(timeout=0.08)
assert pos.startswith("L1 ") and target == "", f"expected L1 with no selection, got: {pos} {target}"
_, pos, target, _, _ = send_key(b"\x1b[A")
assert pos.startswith("Lb ") and target == "", f"expected Up from L1 to reach Lb, got: {pos} {target}"
_, pos, target, _, _ = send_key(b"\x1b[A")
assert target == "index.html", f"expected Up on Lb to focus the breadcrumb, got: {target}"
_, pos, target, _, _ = send_key(b"\x1b[B")
assert pos.startswith("Lb ") and target == "", f"expected Down to return to Lb, got: {pos} {target}"
_, pos, target, _, _ = send_key(b"\x1b[B")
assert pos.startswith("L1 ") and target == "", f"expected Down to return to the first line, got: {pos} {target}"
_, pos, target, _, _ = send_key(b"\x1b[B")
assert pos.startswith("L2 ") and target == "", f"expected Down to move the attention line, got: {pos} {target}"
_, pos, target, _, _ = send_key(b"\x1b[A")
assert pos.startswith("L1 ") and target == "", f"expected Up to move the attention line, got: {pos} {target}"
# From mid-page, Shift-Tab focuses the breadcrumb; Down and k return to the same line.
_, pos_mid, _, _, _ = send_key(b"kk")
assert pos_mid.startswith("L3 "), f"expected kk to reach L3, got: {pos_mid}"
_, _, target, _, _ = send_key(b"\x1b[Z")
assert target == "index.html", f"expected Shift-Tab to focus the breadcrumb, got: {target}"
_, pos, target, _, _ = send_key(b"\x1b[B")
assert pos.split()[0] == pos_mid.split()[0] and target == "", f"expected Down to return to {pos_mid}, got: {pos} {target}"
send_key(b"\x1b[Z")
_, pos, target, _, _ = send_key(b"k")
assert pos.split()[0] == pos_mid.split()[0] and target == "", f"expected k to return to {pos_mid}, got: {pos} {target}"

os.write(master, b"q")
os.waitpid(pid, 0)

# Part 5: Right Arrow unselected navigation, cancellation, next link jump, and next page meta
# 5a. Right arrow unselected prompt, cancellation, and next link jump on nav-grid
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "nav-grid")
os.close(slave)

# On nav-grid L1: no link selected, no forward history
_, pos, target, msg, _ = get_state(timeout=0.08)
assert "L1 " in pos and target == "", f"expected L1 with no selection, got: {pos} {target}"

# 1st Right Arrow: prompts to move to next link
_, pos, target, msg, _ = send_key(b"\x1b[C")
assert "No forward history. Move to next link? (-> again)" in msg, f"expected 1st Right Arrow prompt, got msg: {msg}"
assert target == "", f"expected no link selected during prompt, got: {target}"

# Pressing another key (e.g. k) cancels the armed prompt
_, pos, target, msg, _ = send_key(b"k")
assert "L2 " in pos and target == "" and msg == "", f"expected cancel and move to L2, got: {pos} {target} {msg}"

# 1st Right Arrow again from L2: prompts again
_, pos, target, msg, _ = send_key(b"\x1b[C")
assert "No forward history. Move to next link? (-> again)" in msg, f"expected prompt again on Right Arrow, got msg: {msg}"

# 2nd Right Arrow: jumps to next link below attention line (L3: tl.html) and activates it
_, pos, target, msg, _ = send_key(b"\x1b[C")
assert "L3 " in pos and target == "tl.html", f"expected jump to L3 with tl.html active, got: {pos} {target}"
assert msg == "", f"expected prompt cleared, got msg: {msg}"

# 3rd Right Arrow while link is active: follows it!
title, _, _, msg, _ = send_key(b"\x1b[C")
assert "cannot open tl.html" in msg or title != "Nav grid", f"expected Right Arrow to follow active link, got: {title} {msg}"

os.write(master, b"q")
os.waitpid(pid, 0)

# 5b. Right Arrow with meta name="next" when no more links on page
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "next-meta")
os.close(slave)

_, pos, target, msg, _ = get_state(timeout=0.08)
assert target == "", f"expected no selection on next-meta, got: {target}"

# 1st Right Arrow: No forward history prompt
_, _, _, msg, _ = send_key(b"\x1b[C")
assert "No forward history. Move to next link? (-> again)" in msg, f"expected 1st Right Arrow prompt, got: {msg}"

# 2nd Right Arrow: No links below, but next page metadata exists -> prompts for next page
_, _, _, msg, _ = send_key(b"\x1b[C")
assert "No more links. Open " in msg and "? (-> again)" in msg, f"expected next page prompt, got: {msg}"

# 3rd Right Arrow: follows next page metadata to index.html
title, _, _, _, _ = send_key(b"\x1b[C")
assert title == "Pager fixture", f"expected next page open Pager fixture, got title: {title}"

os.write(master, b"q")
os.waitpid(pid, 0)

# 5c. Right Arrow with no links below and no next page
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 160, 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.dup2(slave, 0)
    os.dup2(slave, 1)
    os.dup2(slave, 2)
    os.close(slave)
    os.environ["TAM_KNOWLEDGE_DIR"] = sys.argv[2]
    os.execl(sys.argv[1], sys.argv[1], "show", "breadcrumb-only")
os.close(slave)

_, pos, target, msg, _ = get_state(timeout=0.08)
assert target == "", f"expected no selection on breadcrumb-only, got: {target}"

# 1st Right Arrow: No forward history prompt
_, _, _, msg, _ = send_key(b"\x1b[C")
assert "No forward history. Move to next link? (-> again)" in msg, f"expected 1st Right Arrow prompt, got: {msg}"

# 2nd Right Arrow: No links below and no next page -> displays message, does nothing
_, _, _, msg, _ = send_key(b"\x1b[C")
assert "No more links and no next page" in msg, f"expected no more links and no next page message, got: {msg}"

# 3rd Right Arrow: does nothing
title, pos, target, msg3, _ = send_key(b"\x1b[C")
assert "Breadcrumb only" in title and target == "", f"expected to remain on breadcrumb-only, got: {title}"

os.write(master, b"q")
os.waitpid(pid, 0)
' "$TAM" "$root/tests/fixtures" "$root/tests/fixtures/guide" || fail "interactive pager attention line test failed"
    pass "attention line: charcoal tint, directional link catching, anchored Enter, and history position stack"

    python3 "$here/pager_screen.py" "$TAM" "$root/tests/fixtures" || fail "pager PTY screen-state checks failed"
    python3 "$here/external_links.py" "$TAM" "$root/tests/fixtures" || fail "external link checks failed"

    # Level lens (TCK21): 0-3 set one lens that holds across links, Back and
    # a restart, is saved in tamlinux/tam/level, and never dead-ends a page.
    python3 -c '
import pty, os, time, sys, select, termios, struct, fcntl, re, re

tam, guide, tldr, tmp = sys.argv[1:5]

def strip_ansi(s):
    # terminfo emits character-set selection (ESC ( B) around styled links
    # as well as CSI controls; neither is visible text.
    return re.sub(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|[()][0-~])", "", s)

class Pager:
    def __init__(self, args, state, cols=160, env=None, stdin=None):
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, cols, 0, 0))
        self.pid = os.fork()
        if self.pid == 0:
            os.close(self.master)
            # Standard input is a pipe: the pager reads keys from /dev/tty.
            os.setsid()
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            if stdin is not None:
                r, w = os.pipe()
                os.write(w, stdin)
                os.close(w)
                os.dup2(r, 0)
            else:
                os.dup2(slave, 0)
            os.dup2(slave, 1)
            os.dup2(slave, 2)
            os.close(slave)
            os.environ["TAM_KNOWLEDGE_DIR"] = guide
            os.environ["TAM_TLDR_DIR"] = tldr
            os.environ["XDG_STATE_HOME"] = state
            os.environ.pop("TAM_LEVEL", None)
            os.environ.update(env or {})
            os.execl(tam, tam, *args)
        os.close(slave)
        self.first = self.drain(timeout=0.08, quiet=0.005)

    def drain(self, timeout=0.04, quiet=0.005):
        buf = bytearray()
        deadline = time.monotonic() + timeout
        while True:
            wait = quiet if buf else max(0.0, deadline - time.monotonic())
            ready, _, _ = select.select([self.master], [], [], wait)
            if not ready:
                break
            try:
                part = os.read(self.master, 65536)
            except OSError:
                break
            if not part:
                break
            buf.extend(part)
        self.last_raw = bytes(buf)
        return strip_ansi(self.last_raw.decode("utf-8", "replace"))

    def key(self, k):
        self.drain(timeout=0.002, quiet=0.001)
        os.write(self.master, k)
        return self.drain(timeout=0.04, quiet=0.005)

    def quit(self):
        os.write(self.master, b"q")
        os.waitpid(self.pid, 0)
        os.close(self.master)

def saved(state):
    try:
        with open(os.path.join(state, "tamlinux", "tam", "level")) as f:
            return f.read().strip()
    except FileNotFoundError:
        return None

state = os.path.join(tmp, "lens-state")

# A fresh reader starts at All; 0 says so and writes nothing.
p = Pager(["show", "shell/pipelines"], state)
assert "Showing all text" in p.first, p.first
assert "0123 showing All text" in p.first, f"status row lacks the lens: {p.first}"
# The page opens on its title, line 1; the level line above it is Lb and the
# breadcrumb row La, and the range and total count only numbered lines.
assert "L1 1-" in p.first, f"page did not open on its title as L1: {p.first}"
b = p.key(b"\x1b[A")
assert "Lb 1-" in b, f"level line is not Lb: {b}"
# On line Lb, activate (Right, f, j, Return) increments 0->1->2->3->0 and
# go back (Left, a, ;) decrements 0->3->2->1->0, keeping attention on Lb.
b = p.key(b"\x1b[C")
assert "Showing novice text" in b and "0123 showing Novice text" in b, b
b = p.key(b"f")
assert "Showing learner text" in b and "0123 showing Learner text" in b, b
b = p.key(b"j")
assert "Showing expert text" in b and "0123 showing Expert text" in b, b
b = p.key(b"\r")
assert "Showing all text" in b and "0123 showing All text" in b, b
b = p.key(b"\x1b[D")
assert "Showing expert text" in b and "0123 showing Expert text" in b, b
b = p.key(b"a")
assert "Showing learner text" in b and "0123 showing Learner text" in b, b
b = p.key(b";")
assert "Showing novice text" in b and "0123 showing Novice text" in b, b
b = p.key(b"\x1b[D")
assert "Showing all text" in b and "0123 showing All text" in b, b
# Clear saved state back to fresh for the remaining assertions.
os.remove(os.path.join(state, "tamlinux", "tam", "level"))
p.quit()

p = Pager(["show", "shell/pipelines"], state)
assert "L1 1-" in p.first, p.first
b = p.key(b"\x1b[A")
assert "Lb 1-" in b, f"level line is not Lb: {b}"
b = p.key(b"\x1b[A")
assert "La 1-" in b, f"breadcrumb row is not La: {b}"
b = p.key(b"\x1b[B")
assert "Lb 1-" in b, f"down from the breadcrumb did not return to Lb: {b}"
b = p.key(b"\x1b[B")
assert "L1 1-" in b, f"down from the level line did not reach L1: {b}"
# The top of the page is the title, not the level line above it.
for top in (b"x", b"."):
    p.key(b"c")
    b = p.key(top)
    assert "L1 1-" in b, f"{top!r} did not go to L1: {b}"
b = p.key(b"0")
assert "already at Level 0 All" in b, b
assert saved(state) is None, "pressing the current lens wrote state"

# 2 re-renders in place: level line, section markers, status, message.
b = p.key(b"2")
assert "Showing learner text" in b, b
assert "Hiding novice text" in b, b
assert "Hiding expert text" in b, b
assert "Level 2 Learner: 2 sections hidden" in b, b
assert "0123 showing Learner text" in b, b
assert saved(state) == "learner", saved(state)

# Moving attention to an in-page lens line and pressing Return, Right Arrow, f, j
# increments (2->3->0->1->2) and Left Arrow, a, ; decrements (2->1->0->3->2),
# toggling the section on or off while keeping attention on that lens line
# and keeping the attention line visible in the viewport.
import re
def assert_attention_visible(screen, expected_lens):
    assert expected_lens in screen, (expected_lens, screen)
    m = re.search(r"L(\d+) (\d+)-(\d+)/(\d+)", screen)
    if m:
        line_no, first_no, last_no = int(m.group(1)), int(m.group(2)), int(m.group(3))
        assert first_no <= line_no <= last_no, f"attention line L{line_no} outside {first_no}-{last_no}: {screen}"

p.key(b".")
for _ in range(6):
    p.key(b"k")
b_ret = p.key(b"\r")
assert_attention_visible(b_ret, "0123 showing Expert text")
assert saved(state) == "expert", saved(state)
b_arr = p.key(b"\x1b[C")
assert_attention_visible(b_arr, "0123 showing All text")
assert saved(state) == "all", saved(state)
b_f = p.key(b"f")
assert_attention_visible(b_f, "0123 showing Novice text")
assert saved(state) == "novice", saved(state)
b_j = p.key(b"j")
assert_attention_visible(b_j, "0123 showing Learner text")
assert saved(state) == "learner", saved(state)
b_left = p.key(b"\x1b[D")
assert_attention_visible(b_left, "0123 showing Novice text")
assert saved(state) == "novice", saved(state)
b_a = p.key(b"a")
assert_attention_visible(b_a, "0123 showing All text")
assert saved(state) == "all", saved(state)
b_semi = p.key(b";")
assert_attention_visible(b_semi, "0123 showing Expert text")
assert saved(state) == "expert", saved(state)
# Direct digit keys on a lens line also keep attention on that lens line.
b_one = p.key(b"1")
assert_attention_visible(b_one, "0123 showing Novice text")
b_two = p.key(b"2")
assert_attention_visible(b_two, "0123 showing Learner text")
assert saved(state) == "learner", saved(state)

# The lens holds across a link to a single-level page, which opens under a
# truthful level line instead of failing, and the status row says so.
b = p.key(b"h")
# The relatives line links children of the page at the lens level, from
# index.parents.tsv.
assert "See also -> Fixture pipelines" in b, b
assert "(not on page)" in b, b
# = shows the address with the lens.
b = p.key(b"=")
assert "Path = page:index.html?level=learner" in b, b
p.key(b"=")

# Back returns to the page at the current lens; it does not undo the lens.
b = p.key(b"\x1b[D")
assert "Fixture pipelines" in b, b
p.key(b".")
b = p.key(b"3")
assert "Showing expert text" in b and "0123 showing Expert text" in b, b
b = p.key(b"\x1b[D")
# Only changed rows repaint, so the unchanged lens row is checked through the
# address, which carries the lens.
assert "showing Learner text" not in b, f"Back undid the lens change: {b}"
b = p.key(b"=")
assert "level=expert" in b, f"Back undid the lens change: {b}"
p.key(b"=")
p.quit()

# The lens survives a restart.
p = Pager(["show", "shell/pipelines"], state)
assert "Showing expert text" in p.first, p.first
# A link that names a level sets the lens.
for _ in range(12):
    b = p.key(b"\t")
    if "-> shell/pipelines.html?level=novice" in b:
        break
else:
    raise AssertionError("no beginner link on the page")
b = p.key(b"\r")
assert "Showing novice text" in b, b
assert saved(state) == "novice", saved(state)
p.quit()

# TAM_LEVEL overrides the file and is never written back.
p = Pager(["show", "shell/pipelines"], state, env={"TAM_LEVEL": "expert"})
assert "Showing expert text" in p.first, p.first
b = p.key(b"2")
assert "Showing learner text" in b, b
p.quit()
assert saved(state) == "novice", f"TAM_LEVEL run wrote the lens: {saved(state)}"

# --level overrides both for this run only.
p = Pager(["show", "--level", "3", "shell/pipelines"], state)
assert "Showing expert text" in p.first, p.first
p.quit()
assert saved(state) == "novice", saved(state)

# An unreadable or invalid state file means All, silently.
with open(os.path.join(state, "tamlinux", "tam", "level"), "w") as f:
    f.write("seven\n")
p = Pager(["show", "shell/pipelines"], state)
assert "Showing all text" in p.first, p.first

# Pressing 0, 1, 2, 3 in the pager selects each level and updates line b with distinct highlighting.
assert b"\x1b[36m all text" in p.last_raw, f"level 0 not cyan: {p.last_raw}"
assert "Showing novice text" in p.first, p.first
b1 = p.key(b"1")
assert "Showing novice text" in b1, b1
assert "Hiding learner text" in b1, b1
assert "Hiding expert text" in b1, b1
assert b"\x1b[32m novice text" in p.last_raw, f"level 1 not green: {p.last_raw}"
assert b"\x1b[33m learner text" in p.last_raw, f"Hiding learner text not yellow: {p.last_raw}"
assert b"\x1b[35m expert text" in p.last_raw, f"Hiding expert text not magenta: {p.last_raw}"
b2 = p.key(b"2")
assert "Showing learner text" in b2, b2
assert "Hiding novice text" in b2, b2
assert b"\x1b[33m learner text" in p.last_raw, f"level 2 not yellow: {p.last_raw}"
assert b"\x1b[32m novice text" in p.last_raw, f"Hiding novice text not green: {p.last_raw}"
b3 = p.key(b"3")
assert "Showing expert text" in b3, b3
assert "Hiding learner text" in b3, b3
assert b"\x1b[35m expert text" in p.last_raw, f"level 3 not magenta: {p.last_raw}"
assert b"\x1b[33m learner text" in p.last_raw, f"Hiding learner text not yellow: {p.last_raw}"
b0 = p.key(b"0")
assert "Showing all text" in b0, b0
assert b"\x1b[36m all text" in p.last_raw, f"level 0 not cyan: {p.last_raw}"
p.quit()

# One-level pages: tldr and standard input keep the lens and say so.
p = Pager(["show", "tldr:tar"], state)
b = p.key(b"2")
assert "Level 2 Learner set; this page has one level" in b, b
p.quit()
p = Pager(["show", "-"], state, stdin=b"<html><body><h1>Piped</h1><p>Text.</p></body></html>")
b = p.key(b"1")
assert "Level 1 Novice set; this page has one level" in b, b
p.quit()

# Footer: the lower row shows the lens, "0123 showing Novice text", at
# every width; the row above holds the line and range.
for cols in (120, 80, 40):
    p = Pager(["show", "shell/pipelines"], state, cols=cols)
    p.key(b"1") if "Showing novice text" not in p.first else None
    b = p.key(b"x")
    text = p.first + b
    at = max(text.rfind("L1 "), text.rfind("Lb "))
    status = text[at:] if at >= 0 else ""
    assert "0123 showing Novice text" in status, f"{cols} columns: {status!r}"
    p.quit()

# 4..9 do nothing.
p = Pager(["show", "shell/pipelines"], state)
assert p.key(b"4") == "", "key 4 changed the display"
p.quit()

# TCK22: fold keys use ordinary links and never navigate or expose private
# state in the address. Leaving via a link, Back or Forward hides answers.
p = Pager(["show", "folds.html"], state, env={"TAM_LEVEL": "all"})
assert "SECRET_ALPHA" not in p.first and "SECRET_BETA" not in p.first, p.first
assert "[+] Answer (-> to show)" in p.first, p.first
assert "[+] Model answer (-> to show)" in p.first, p.first
# + and - act on the answer on the attention line or selected; elsewhere they
# say where to go.
b = p.key(b"+")
assert "Move to a [+] line to show an answer" in b and "SECRET_ALPHA" not in b, b
p.key(b"\t")
b = p.key(b"+")
assert "SECRET_ALPHA" in b and "[-] Answer (<- to hide)" in b and "Quiz 1/2 revealed" in b, b
assert "| SECRET_ALPHA" in b and "+---" in b, b
b = p.key(b"+")
assert "Quiz 0/2 revealed" not in b, f"+ on a shown answer hid it: {b}"
b = p.key(b"-")
assert "SECRET_ALPHA" not in b and "[+] Answer (-> to show)" in b and "Quiz 0/2 revealed" in b, b
assert "Quiz" not in p.key(b"-"), "- on a hidden answer changed it"
# Left Arrow hides a shown answer and stays on the page; on a hidden answer
# it goes back, and the first page has nowhere to go.
p.key(b"+")
b = p.key(b"\x1b[D")
assert "SECRET_ALPHA" not in b and "[+] Answer (-> to show)" in b and "Quiz 0/2 revealed" in b, b
b = p.key(b"\x1b[D")
assert "no earlier page" in b and "SECRET_ALPHA" not in b, b
# The hints name the arrows: Right Arrow shows, Left Arrow hides.
b = p.key(b"\x1b[C")
assert "SECRET_ALPHA" in b and "[-] Answer (<- to hide)" in b, b
b = p.key(b"\x1b[D")
assert "SECRET_ALPHA" not in b and "[+] Answer (-> to show)" in b, b
# Enter (and Right Arrow) toggle silently.
b = p.key(b"\r")
assert "SECRET_ALPHA" in b and "SECRET_BETA" not in b and "Quiz 1/2 revealed" in b, b
b = p.key(b"\r")
assert "SECRET_ALPHA" not in b and "Quiz 0/2 revealed" in b, b
b = p.key(b"r")
assert "SECRET_ALPHA" in b and "SECRET_BETA" not in b, b
b = p.key(b"r")
assert "SECRET_BETA" in b and "Quiz 2/2 revealed" in b, b
assert "all answers shown" in p.key(b"r")
b = p.key(b"*")
assert "SECRET_ALPHA" not in b and "SECRET_BETA" not in b and "Quiz 0/2 revealed" in b, b
b = p.key(b"*")
assert "SECRET_ALPHA" in b and "SECRET_BETA" in b and "Quiz 2/2 revealed" in b, b
b = p.key(b"=")
assert "fold=" not in b and "Path = page:folds.html" in b, b
p.key(b"n")
b = p.key(b"\x1b[D")
assert "[+] Answer" in b and "SECRET_ALPHA" not in b and "SECRET_BETA" not in b, b
p.key(b"*")
p.key(b"\x1b[C")
b = p.key(b"\x1b[D")
assert "SECRET_ALPHA" not in b and "SECRET_BETA" not in b, b
p.quit()

# Stable numbering across level filtering: the shared quiz stays fold 2.
p = Pager(["show", "layered.html"], state, env={"TAM_LEVEL": "all"})
p.key(b"1")
b = p.key(b"r")
assert "SHARED_ANSWER" in b and "EXPERT_ANSWER" not in b and "Quiz 1/1 revealed" in b, b
b = p.key(b"0")
assert "EXPERT_ANSWER" not in b, b
# The expert blocks push the shared answer below the initial viewport.
b = p.key(b"c")
assert "SHARED_ANSWER" in b and "EXPERT_ANSWER" not in b, b
p.quit()

# Standard-input HTML has the same folding behavior and can be reloaded.
p = Pager(["show", "-"], state, env={"TAM_LEVEL": "all"},
          stdin=b"<h1>Input quiz</h1><details class=\"q\"><summary>Input?</summary>INPUT_SECRET</details>")
assert "INPUT_SECRET" not in p.first, p.first
assert "INPUT_SECRET" in p.key(b"r")
p.quit()

# Fold notices describe where they were written: moving the attention line
# clears them, but a key that writes a fresh notice still shows it.
p = Pager(["show", "folds.html"], state, env={"TAM_LEVEL": "all"})
p.key(b"\t")
b = p.key(b"+")
assert "Quiz 1/2 revealed" in b, b
b = p.key(b"d")
assert "Quiz 1/2 revealed" not in b, b
b = p.key(b"r")
assert "Quiz 2/2 revealed" in b, b
p.quit()

# Quiz summary/details spacing, section spacing, and box-width lens alignment.
import shutil
quiz_kb = os.path.join(tmp, "quiz_kb")
shutil.rmtree(quiz_kb, ignore_errors=True)
shutil.copytree(guide, quiz_kb)
with open(os.path.join(quiz_kb, "quiz.html"), "w") as f:
    f.write(
        "<!doctype html><html><head><title>Quiz</title></head><body><h1>Quiz</h1>"
        "<section class=\"quiz\">"
        "<details class=\"q\">"
        "<summary><i>When you read this guide, how much detail do you want?</i></summary>"
        "<section data-level=\"novice\"><code>1</code> Novice text only</section>"
        "<section data-level=\"learner\"><code>2</code> Learner text only (with teaching examples for practice)</section>"
        "<section data-level=\"expert\"><code>3</code> Expert text only (with usage examples as reminders)</section>"
        "<code>0</code> All text - you get the whole enchilada!"
        "</details>"
        "</section></body></html>"
    )
p = Pager(["show", "quiz.html"], state,
          env={"TAM_LEVEL": "all", "TAM_KNOWLEDGE_DIR": quiz_kb}, cols=80)
assert "When you read this guide, how much detail do you want?" in p.first, p.first
assert "[+] Answer (-> to show)" in p.first, p.first
# Closed: no blank line between summary and [+] Answer (-> to show).
idx_q = p.first.index("how much detail do you want?")
idx_a = p.first.index("[+] Answer (-> to show)")
between = p.first[idx_q + len("how much detail do you want?"):idx_a]
assert len(between) < 80 and "\n\n" not in between, repr(between)
b = p.key(b"r")
for exp in [
    "[-] Answer (<- to hide) -------------------------------------+",
    " |                                                           |",
    " |                                       Showing novice text |",
    " | 1 Novice text only                                        |",
    " |                                      Showing learner text |",
    " | 2 Learner text only (with teaching examples for practice) |",
    " |                                       Showing expert text |",
    " | 3 Expert text only (with usage examples as reminders)     |",
    " | 0 All text - you get the whole enchilada!                 |",
    " +-----------------------------------------------------------+",
]:
    assert exp in b, (exp, b)
assert "1-17/17" in b, b
p.quit()

# <p> and <h1>..<h6> render with one blank line before (unless first) and after (unless last);
# <section> does not suppress blank lines around <p> or headings.
p = Pager(["show", "-"], state, env={"TAM_LEVEL": "all"}, cols=80, stdin=(
    b"<table><tr><td><code>q</code></td><td>quit</td></tr></table>\n"
    b"<p><section class=\"quiz\">\n"
    b"<details class=\"q\">\n"
    b"<summary><i>When you read this guide, how much detail do you want?</i></summary>\n"
    b"<section data-level=\"novice\"><code>1</code> Novice text only</section>\n"
    b"</details>\n"
    b"</section></p>\n"
    b"<p>nextline</p>"
))
assert "When you read this guide, how much detail do you want?" in p.first, p.first
assert "[+] Answer (-> to show)" in p.first, p.first
assert "nextline" in p.first, p.first
assert "1-6/6" in p.first, p.first
p.quit()

import subprocess
pipe_out = subprocess.check_output(
    [tam, "show", "--pipe", "-"],
    input="<h1>H1</h1><h2>H2</h2><h3>H3</h3><h4>H4</h4><h5>H5</h5><h6>H6</h6><p>Last</p>",
    env={**os.environ, "TAM_KNOWLEDGE_DIR": guide, "XDG_STATE_HOME": state},
    text=True,
)
hlines = [ln.rstrip() for ln in pipe_out.splitlines()]
assert hlines == [
    "H1", "", "H2", "", "H3", "", "H4", "", "H5", "", "H6", "", "Last"
], hlines
' "$TAM" "$root/tests/fixtures/guide" "$root/tests/fixtures/tldr" "$tmp" || fail "interactive pager level lens test failed"
    pass "level lens: 0-3 persist across links, Back and restarts; TAM_LEVEL and --level override; level line, markers and status row"

    # Multi-path interactive navigation: picker, course switching, off-path detour + Back
    python3 - "$TAM" "$root/tools/build-index.py" "$tmp" <<'PYMPATH'
import importlib.util, os, pty, re, select, struct, sys, termios, time, fcntl
from pathlib import Path

tam, builder_path, tmp = sys.argv[1:]
multi = Path(tmp) / "multi-path-corpus"
kb = multi / "knowledge"
(kb / "learn/paths").mkdir(parents=True, exist_ok=True)
(kb / "use").mkdir(parents=True, exist_ok=True)
(kb / "version").write_text("0.81.0\n")

def mk(title, track, parent, body, extra_meta=""):
    nav = "" if title == "Guide" else (
        f'<nav aria-label="Breadcrumb"><p><a href="index.html">Guide</a> / {title}</p></nav>'
    )
    topic = title.lower().replace(" ", "-")
    return (
        f"<!doctype html><html><head><title>{title}</title>"
        f'<meta name="topic" content="{topic}">'
        f'<meta name="summary" content="{title} summary">'
        f'<meta name="level" content="novice">'
        f'<meta name="track" content="{track}">'
        + (f'<meta name="parent" content="{parent}">' if parent else "")
        + extra_meta
        + f"</head><body>{nav}<h1>{title}</h1>{body}</body></html>\n"
    )

(kb / "index.html").write_text(mk("Guide", "", None, "<p>Root.</p>"))
(kb / "learn/paths/alpha.html").write_text(
    mk("Alpha Track", "learn", "index.html", "<p>Alpha intro.</p>", '<meta name="kind" content="path">')
    .replace('content="alpha-track"', 'content="alpha"')
)
(kb / "learn/paths/beta.html").write_text(
    mk("Beta Track", "learn", "index.html", "<p>Beta intro.</p>", '<meta name="kind" content="path">')
    .replace('content="beta-track"', 'content="beta"')
)
(kb / "use/shared.html").write_text(
    mk("Shared Step", "use", "index.html", '<p>Common lesson. See <a href="use/detour.html">Detour</a>.</p>',
       '<meta name="paths" content="alpha:1, beta:1">')
)
(kb / "use/alpha2.html").write_text(
    mk("Alpha Two", "use", "index.html", "<p>Second alpha.</p>", '<meta name="paths" content="alpha:2">')
)
(kb / "use/beta2.html").write_text(
    mk("Beta Two", "use", "index.html", "<p>Second beta.</p>", '<meta name="paths" content="beta:2">')
)
(kb / "use/detour.html").write_text(
    mk("Detour Page", "use", "index.html", "<p>Side note.</p>")
)

spec = importlib.util.spec_from_file_location("bidx", builder_path)
bidx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bidx)
rc = bidx.main(multi)
assert rc == 0, f"build-index failed on multi-path fixture: rc={rc}"

def strip_ansi(s):
    return re.sub(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|[()][0-~])", "", s)

class Pager:
    def __init__(self, args, state):
        self.master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 140, 0, 0))
        self.pid = os.fork()
        if self.pid == 0:
            os.close(self.master)
            os.setsid()
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2)
            os.close(slave)
            os.environ["TAM_KNOWLEDGE_DIR"] = str(kb)
            os.environ["XDG_STATE_HOME"] = state
            os.environ.pop("TAM_LEVEL", None)
            os.execl(tam, tam, *args)
        os.close(slave)
        self.screen = self.drain(timeout=0.10, quiet=0.01)

    def drain(self, timeout=0.05, quiet=0.008):
        buf = bytearray()
        deadline = time.monotonic() + timeout
        while True:
            wait = quiet if buf else max(0.0, deadline - time.monotonic())
            ready, _, _ = select.select([self.master], [], [], wait)
            if not ready:
                break
            try:
                part = os.read(self.master, 65536)
            except OSError:
                break
            if not part:
                break
            buf.extend(part)
        return strip_ansi(buf.decode("utf-8", "replace"))

    def key(self, k):
        self.drain(timeout=0.002, quiet=0.001)
        os.write(self.master, k)
        out = self.drain(timeout=0.05, quiet=0.008)
        self.screen += out
        return out

    def quit(self):
        os.write(self.master, b"q")
        os.waitpid(self.pid, 0)
        os.close(self.master)

state = os.path.join(tmp, "mpath-state")

def click_target(p, substr):
    for _ in range(12):
        out = p.key(b"\t")
        if substr in out:
            return p.key(b"\r")
    raise AssertionError(f"never saw target {substr!r} while tabbing: {p.screen}")

# 1. Unattached shared page offers Follow a path from here; picking Alpha activates it.
p = Pager(["show", "use/shared"], state)
assert "Follow a path from here:" in p.screen, p.screen
assert "Alpha Track (Step 1 of 2)" in p.screen and "Beta Track (Step 1 of 2)" in p.screen, p.screen
b = click_target(p, "use/shared.html?path=alpha")
assert "Following path: alpha" in b, b
assert "Learning path: Alpha Track (Step 1 of 2)" in b, b
assert "Next: Alpha Two" in b, b
assert "Switch course: Beta Track (Step 1 of 2)" in b, b

# 2. Switch course stays on same page and flips Next target to Beta Two.
b = click_target(p, "use/shared.html?path=beta")
assert "Following path: beta" in b, b
assert "Learning path: Beta Track (Step 1 of 2)" in b, b
assert "Next: Beta Two" in b, b

# 3. Follow Next: Beta Two -> keeps Beta active and shows Path complete.
b = click_target(p, "use/beta2.html?path=beta")
assert "Second beta." in b, b
assert "Learning path: Beta Track (Step 2 of 2)" in b, b
assert "Path complete" in b, b

# 4. Left Arrow returns to Shared Step on Beta; following Detour shows Active path + Resume path; Left Arrow returns to Shared Step on Beta.
b = p.key(b"\x1b[D")
assert "Learning path: Beta Track (Step 1 of 2)" in b, b
b = click_target(p, "use/detour.html")
assert "Side note." in b, b
assert "Active path: Beta Track (off-path page)" in b, b
assert "Resume path" in b, b
b = p.key(b"\x1b[D")
assert "Learning path: Beta Track (Step 1 of 2)" in b, b
p.quit()
PYMPATH
    pass "multi-path PTY navigation: course picker, switch course, path continuity, and detour recovery"
fi


# TCK22 pipe output: answers follow the questions and are collected per
# section; block filtering must also hide answers from filtered details.
python3 - "$TAM" "$root/tests/fixtures/guide" <<'PYFOLD'
import os, subprocess, sys
tam, guide = sys.argv[1:]
def show(page, *args):
    return subprocess.check_output([tam, "show", page, *args], text=True,
        env={**os.environ, "TAM_KNOWLEDGE_DIR": guide})
s = show("folds.html", "--pipe")
assert s.index("Question beta?") < s.index("Answers") < s.index("SECRET_ALPHA") < s.index("SECRET_BETA"), s
assert "1. Question alpha?" in s and "1. Answer" in s and "2. Model answer" in s, s
assert "tam:fold:" not in s and "(Enter)" not in s, s
assert show("folds.html") == s, "non-terminal show did not use pipe folding"
s = show("layered.html", "--pipe", "--level", "1")
assert "SHARED_CONTENT" in s and "SHARED_ITEM" in s and "SHARED_ANSWER" in s, s
assert "EXPERT_" not in s and "NESTED_DIV" not in s and "COMMENT_" not in s, s
assert "2. SHARED_QUESTION" in s and "2. Answer" in s, s
s = show("layered.html", "--pipe", "--level", "3")
for block in ("ASIDE", "PARAGRAPH", "ITEM", "PRE", "QUESTION", "ANSWER", "DIV", "TABLE"):
    assert "EXPERT_" + block in s, s
assert "NESTED_DIV" in s and "SHARED_ANSWER" in s, s

# W96 characterization: depth/fold/path query param split pipeline.
# fold= is accepted by depth split and handled by fold renderer.
s = show("folds.html?fold=1", "--pipe")
assert "SECRET_ALPHA" in s and "SECRET_BETA" in s, s
# fold= combined with level= is accepted.
s = show("folds.html?fold=1&level=novice", "--pipe")
assert "Fold fixture" in s, s
# path= is accepted by depth split (corpus/path loader handles selection).
s = show("folds.html?path=alpha", "--pipe")
assert "Fold fixture" in s, s
# unknown query param is rejected by depth split (characterized behavior).
try:
    show("folds.html?bogus=1", "--pipe")
    raise AssertionError("expected failure for unknown depth param")
except subprocess.CalledProcessError:
    pass
PYFOLD
pass "folds: pipe answers collected, non-terminal show, stable IDs and block-level filtering"

# First-time aside: closed label without duplicate heading, and boxed layout when open.
python3 - "$TAM" "$root/tests/fixtures/guide" <<'PYASIDE'
import fcntl, os, pty, re, select, shutil, struct, subprocess, sys, tempfile, termios, time

tam, guide = sys.argv[1:]
def strip_ansi(s):
    s = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", s)
    s = re.sub(r"\x1b\([A-Za-z0-9]", "", s)
    s = re.sub(r"\x1b\][^\x07]*\x07", "", s)
    return s

with tempfile.TemporaryDirectory() as td:
    gdir = os.path.join(td, "guide")
    shutil.copytree(guide, gdir)
    with open(os.path.join(gdir, "aside.html"), "w") as f:
        f.write(
            "<!doctype html><html><head><title>Aside fixture</title></head><body>\n"
            "<h1>Aside fixture</h1>\n"
            "<aside class=\"first-time\">\n"
            "<p>Text goes here, with one line above and below and one space padding left and right.</p>\n"
            "<p>Size of box depends on longest line. Long lines do word wrapping as normal.</p>\n"
            "</aside>\n"
            "</body></html>\n"
        )
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 95, 0, 0))
    env = {**os.environ, "TAM_KNOWLEDGE_DIR": gdir, "TERM": "xterm-256color"}
    proc = subprocess.Popen([tam, "show", "aside.html"], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
    os.close(slave)
    def drain(timeout=0.3, quiet=0.02):
        buf = bytearray()
        deadline = time.monotonic() + timeout
        while True:
            wait = quiet if buf else max(0.0, deadline - time.monotonic())
            r, _, _ = select.select([master], [], [], wait)
            if not r:
                break
            try:
                part = os.read(master, 65536)
            except OSError:
                break
            if not part:
                break
            buf.extend(part)
        return strip_ansi(buf.decode("utf-8", "replace"))
    closed = drain()
    assert "[+] You may want to know... (-> to show)" in closed, closed
    assert "New to this?" not in closed, closed
    os.write(master, b"*")
    opened = drain()
    assert "[-] You may want to know... (<- to hide) ----------------------------------------------+" in opened, opened
    assert " | Text goes here, with one line above and below and one space padding left and right. |" in opened, opened
    assert " | Size of box depends on longest line. Long lines do word wrapping as normal.         |" in opened, opened
    assert " +-------------------------------------------------------------------------------------+" in opened, opened
    os.write(master, b"q")
    proc.wait(timeout=2)
    os.close(master)
PYASIDE
pass "first-time aside: single toggle label when closed and boxed layout when open"

# Explain command: curated topics resolve, bare explain lists topics, and errors report cleanly.
ex_out=$("$TAM" explain pipelines --pipe)
printf '%s\n' "$ex_out" | grep -q 'Connecting programs' || fail "explain pipelines failed"
ex_pipe=$("$TAM" explain '>' --pipe)
printf '%s\n' "$ex_pipe" | grep -Fq 'terminal/shell/pipelines.html' || fail "explain '>' failed"
ex_pipe_sym=$("$TAM" explain '|' --pipe)
printf '%s\n' "$ex_pipe_sym" | grep -q 'Connecting programs' || fail "explain '|' failed"
ex_pipe_q1=$("$TAM" explain "'|'" --pipe)
printf '%s\n' "$ex_pipe_q1" | grep -q 'Connecting programs' || fail "explain \"'|'\" failed"
ex_pipe_q2=$("$TAM" explain '"|"' --pipe)
printf '%s\n' "$ex_pipe_q2" | grep -q 'Connecting programs' || fail "explain '\"|\"' failed"
ex_browse=$("$TAM" explain browse --pipe)
printf '%s\n' "$ex_browse" | grep -q 'Your Tamlinux User Guide' || fail "explain browse failed"
ex_show=$("$TAM" explain show --pipe)
printf '%s\n' "$ex_show" | grep -q 'Your Tamlinux User Guide' || fail "explain show failed"
ex_man=$("$TAM" explain man --pipe)
printf '%s\n' "$ex_man" | grep -q 'Finding instructions for programs' || fail "explain man failed"

# Use track curated topics.
ex_shell=$("$TAM" explain shell --pipe)
printf '%s\n' "$ex_shell" | grep -q 'Giving your computer written instructions' || fail "explain shell failed"
ex_jobs=$("$TAM" explain jobs --pipe)
printf '%s\n' "$ex_jobs" | grep -q 'Managing running programs' || fail "explain jobs failed"
ex_sig=$("$TAM" explain sigkill --pipe)
printf '%s\n' "$ex_sig" | grep -q 'Managing running programs' || fail "explain sigkill failed"
ex_fs=$("$TAM" explain filesystem --pipe)
printf '%s\n' "$ex_fs" | grep -q 'Files and folders' || fail "explain filesystem failed"
ex_perm=$("$TAM" explain permissions --pipe)
printf '%s\n' "$ex_perm" | grep -q 'Who can use a file' || fail "explain permissions failed"
ex_desk=$("$TAM" explain desktop --pipe)
printf '%s\n' "$ex_desk" | grep -q 'The Tamlinux Desktop' || fail "explain desktop failed"
ex_ws=$("$TAM" explain workspaces --pipe)
printf '%s\n' "$ex_ws" | grep -q 'Organizing windows and screens' || fail "explain workspaces failed"
ex_res=$("$TAM" explain resources --pipe)
printf '%s\n' "$ex_res" | grep -q 'How your computer uses its resources' || fail "explain resources failed"
ex_lua=$("$TAM" explain lua --pipe)
printf '%s\n' "$ex_lua" | grep -q 'Lua: a language for giving programs instructions' || fail "explain lua failed"
printf '%s\n' "$ex_lua" | grep -q 'Levels: novice' || fail "explain lua missing levels line"

# Maintain track curated topics.
ex_maint=$("$TAM" explain maintain --pipe)
printf '%s\n' "$ex_maint" | grep -q 'System Maintenance and Reliability' || fail "explain maintain failed"
ex_upd=$("$TAM" explain updates --pipe)
[ -n "$ex_upd" ] || fail "explain updates produced no output"
ex_rb=$("$TAM" explain rollback --pipe)
printf '%s\n' "$ex_rb" | grep -q 'Returning to an earlier working state' || fail "explain rollback failed"
ex_log=$("$TAM" explain logs --pipe)
printf '%s\n' "$ex_log" | grep -q 'Reading messages about what happened' || fail "explain logs failed"
ex_pwr=$("$TAM" explain power --pipe)
printf '%s\n' "$ex_pwr" | grep -q 'When your computer rests or sleeps' || fail "explain power failed"
ex_rec=$("$TAM" explain recovery --pipe)
printf '%s\n' "$ex_rec" | grep -q 'Emergency Disaster Recovery' || fail "explain recovery failed"

# Improve track curated topics.
ex_imp=$("$TAM" explain improve --pipe)
printf '%s\n' "$ex_imp" | grep -q 'Developing Tamlinux' || fail "explain improve failed"
ex_eff=$("$TAM" explain efficiency --pipe)
printf '%s\n' "$ex_eff" | grep -q 'How software can wait for work efficiently' || fail "explain efficiency failed"
ex_zram=$("$TAM" explain zram --pipe)
printf '%s\n' "$ex_zram" | grep -q 'Making better use of working memory' || fail "explain zram failed"
ex_term=$("$TAM" explain terminal --pipe)
printf '%s\n' "$ex_term" | grep -q 'A comfortable place to type and edit text' || fail "explain terminal failed"
ex_scr=$("$TAM" explain scripting --pipe)
printf '%s\n' "$ex_scr" | grep -q 'Writing instructions your computer can repeat' || fail "explain scripting failed"
ex_tool=$("$TAM" explain toolchains --pipe)
printf '%s\n' "$ex_tool" | grep -q 'Tools for building programs' || fail "explain toolchains failed"
ex_aip=$("$TAM" explain ai-performance --pipe)
printf '%s\n' "$ex_aip" | grep -q 'The speed and energy use of AI on your computer' || fail "explain ai-performance failed"

# Explain with - reads topic from stdin.
ex_stdin=$(printf 'jobs\n' | "$TAM" explain - --pipe)
printf '%s\n' "$ex_stdin" | grep -q 'Managing running programs' || fail "explain - failed to read topic from stdin"

# Explain usage synopsis: explain --help, -h, and help display strictly concise usage synopsis (<=15 lines screen budget) and exit 0.
ex_help=$("$TAM" explain --help)
[ $(printf '%s\n' "$ex_help" | wc -l) -le 15 ] || fail "explain --help exceeds 15 lines"
printf '%s\n' "$ex_help" | grep -q 'tam explain topics' || fail "explain --help missing topics pointer"
printf '%s\n' "$ex_help" | grep -q 'tam explain TOPIC' || fail "explain --help missing usage"
printf '%s\n' "$ex_help" | grep -q 'tam show' || fail "explain --help missing show pointer"
[ "$("$TAM" explain help)" = "$ex_help" ] || fail "explain help differs from explain --help"
[ "$("$TAM" explain -h)" = "$ex_help" ] || fail "explain -h differs from explain --help"

# Bare explain displays dynamic topic keywords catalog.
ex_kw=$("$TAM" explain --pipe)
printf '%s\n' "$ex_kw" | grep -q 'Guide Search' || fail "bare explain missing search entrance"
printf '%s\n' "$ex_kw" | grep -q 'All pages A' || fail "bare explain missing secondary catalog"
printf '%s\n' "$ex_kw" | grep -q 'tam' || fail "bare explain missing tam topic keyword"
printf '%s\n' "$ex_kw" | grep -q 'Search for a word' || fail "bare explain missing search action"

# tam explain TOPIC displays a Topic Guide (never takes user directly to a page)
ex_tg_tam=$("$TAM" explain tam --pipe)
printf '%s\n' "$ex_tg_tam" | grep -q 'Topic Guide: tam' || fail "explain tam missing Topic Guide header"
printf '%s\n' "$ex_tg_tam" | grep -q 'The tam Command' || fail "explain tam missing The tam Command page"
printf '%s\n' "$ex_tg_tam" | grep -q 'tamlinux/development/tam.html' || fail "explain tam missing tamlinux/development/tam.html link"

# tam show tam directly displays the dedicated tam page
sh_tam=$("$TAM" show tam --pipe)
printf '%s\n' "$sh_tam" | grep -q 'The tam Command' || fail "tam show tam missing heading"
printf '%s\n' "$sh_tam" | grep -qi 'C17' || fail "tam show tam missing C17 language"
printf '%s\n' "$sh_tam" | grep -Eq 'Make(file)? targets?' || fail "tam show tam missing Make targets"
printf '%s\n' "$sh_tam" | grep -q 'libtam' || fail "tam show tam missing libtam"
printf '%s\n' "$sh_tam" | grep -qi 'develop -> test -> run -> release' || fail "tam show tam missing release cycle"

# tam explain topics lists available topics and exits 0.
ex_topics=$("$TAM" explain topics --pipe)
printf '%s\n' "$ex_topics" | grep -q 'Topics A to Z:' || fail "explain topics missing heading"
printf '%s\n' "$ex_topics" | grep -q 'install' || fail "explain topics missing install"
printf '%s\n' "$ex_topics" | grep -q 'shell' || fail "explain topics missing shell"
printf '%s\n' "$ex_topics" | grep -q 'pipelines' || fail "explain topics missing pipelines"
printf '%s\n' "$ex_topics" | grep -q 'jobs' || fail "explain topics missing jobs"
printf '%s\n' "$ex_topics" | grep -q 'filesystem' || fail "explain topics missing filesystem"
printf '%s\n' "$ex_topics" | grep -q 'permissions' || fail "explain topics missing permissions"
printf '%s\n' "$ex_topics" | grep -q 'desktop' || fail "explain topics missing desktop"
printf '%s\n' "$ex_topics" | grep -q 'workspaces' || fail "explain topics missing workspaces"
printf '%s\n' "$ex_topics" | grep -q 'resources' || fail "explain topics missing resources"
printf '%s\n' "$ex_topics" | grep -q 'man' || fail "explain topics missing man"
printf '%s\n' "$ex_topics" | grep -q 'guide' || fail "explain topics missing guide"
printf '%s\n' "$ex_topics" | grep -q '  lua ' || fail "explain topics missing lua"

# tam explain topics --terse emits one topic slug per line.
ex_terse=$("$TAM" explain topics --terse)
printf '%s\n' "$ex_terse" | grep -qx 'pipelines' || fail "terse topics missing pipelines"
printf '%s\n' "$ex_terse" | grep -qx 'jobs' || fail "terse topics missing jobs"
if printf '%s\n' "$ex_terse" | grep -q ' '; then fail "terse output contains spaces"; fi

# tam explain topics --verbose emits detailed metadata and keyword arrays.
ex_verbose=$("$TAM" explain topics --verbose)
printf '%s\n' "$ex_verbose" | grep -q 'Keywords:' || fail "verbose topics missing Keywords"
printf '%s\n' "$ex_verbose" | grep -q 'Path:' || fail "verbose topics missing Path"
printf '%s\n' "$ex_verbose" | grep -q 'Title:' || fail "verbose topics missing Title"
printf '%s\n' "$ex_verbose" | grep -Eq 'Revision: +Rev [1-9][0-9]* Last updated [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}' \
    || fail "verbose topics missing Revision line"

# tam explain topics lists all topics; levels apply to pages, not topics.
ex_expert_terse=$("$TAM" explain topics --level expert --terse)
printf '%s\n' "$ex_expert_terse" | grep -qx 'pipelines' || fail "expert terse missing pipelines"
printf '%s\n' "$ex_expert_terse" | grep -qx 'jobs' || fail "expert terse missing jobs"

# Multi-word explain resolves via search fallback path.
ex_multi=$("$TAM" explain cpu load --pipe)
printf '%s\n' "$ex_multi" | grep -q 'systems/maintenance/resources.html' || fail "explain cpu load failed"

# Topic guide depth ladder: tam explain --level LEVEL TOPIC
ex_tg_lvl_b=$("$TAM" explain --level novice pipelines --pipe)
printf '%s\n' "$ex_tg_lvl_b" | grep -q 'Topic Guide: pipelines (novice Level)' || fail "explain --level novice pipelines failed"
printf '%s\n' "$ex_tg_lvl_b" | grep -q 'terminal/shell/pipelines.html?level=novice' || fail "explain --level novice missing link target"

# Unmatched topic: clear diagnostic and reference to show.
if "$TAM" explain no_such_topic >/dev/null 2>&1; then fail "unmatched topic exited 0"; fi
"$TAM" explain no_such_topic 2>&1 | grep -q "no topic found for 'no_such_topic'" \
    || fail "missing clear miss diagnostic"
"$TAM" explain no_such_topic 2>&1 | grep -q "tam show" \
    || fail "miss diagnostic does not point to tam show"

# Safe input handling: arbitrary shell strings are treated strictly as data.
if "$TAM" explain 'cat foo | grep bar; rm -rf /' >/dev/null 2>&1; then
    fail "shell string topic unexpectedly exited 0"
fi
"$TAM" explain 'cat foo | grep bar; rm -rf /' 2>&1 | grep -q "no topic found for 'cat foo | grep bar; rm -rf /'" \
    || fail "shell metacharacters not treated as plain query data"

# Content-depth ladder on direct show: tam show --level LEVEL PAGE
fixture_show() {
    env TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show "$@"
}
sh_lvl_b=$(fixture_show --level novice pipelines --pipe)
printf '%s\n' "$sh_lvl_b" | grep -q '^Novice' || fail "show --level novice pipelines failed"
printf '%s\n' "$sh_lvl_b" | grep -q 'Use a pipe to count lines' || fail "show --level novice missing fixture content"
if printf '%s\n' "$sh_lvl_b" | grep -q '^Expert'; then fail "novice level contains expert section"; fi
printf '%s\n' "$sh_lvl_b" | grep -qE '^ +Showing novice text$' || fail "novice level missing novice show notice"
printf '%s\n' "$sh_lvl_b" | grep -qE '^ +Hiding expert text$' || fail "novice level missing hidden-section marker"
printf '%s\n' "$sh_lvl_b" | grep -qE '^ +Hiding learner text$' || fail "novice level missing learner hidden-section marker"

sh_lvl_i=$(fixture_show --level learner pipelines --pipe)
printf '%s\n' "$sh_lvl_i" | grep -q '^Learner' || fail "show --level learner pipelines failed"
printf '%s\n' "$sh_lvl_i" | grep -q 'Redirection of standard error' || fail "show --level learner missing fixture content"
if printf '%s\n' "$sh_lvl_i" | grep -q '^Novice'; then fail "learner level contains novice section"; fi
printf '%s\n' "$sh_lvl_i" | grep -qE '^ +Hiding novice text$' || fail "learner level missing novice hidden-section marker"
printf '%s\n' "$sh_lvl_i" | grep -qE '^ +Showing learner text$' || fail "learner level missing learner show notice"
printf '%s\n' "$sh_lvl_i" | grep -qE '^ +Hiding expert text$' || fail "learner level missing expert hidden-section marker"

sh_lvl_e=$(fixture_show --level expert pipelines --pipe)
printf '%s\n' "$sh_lvl_e" | grep -q '^Expert' || fail "show --level expert pipelines failed"
printf '%s\n' "$sh_lvl_e" | grep -q 'Every redirection is applied' || fail "show --level expert missing fixture content"
if printf '%s\n' "$sh_lvl_e" | grep -q '^Novice'; then fail "expert level contains novice section"; fi
printf '%s\n' "$sh_lvl_e" | grep -qE '^ +Hiding novice text$' || fail "expert level missing novice hidden-section marker"
printf '%s\n' "$sh_lvl_e" | grep -qE '^ +Hiding learner text$' || fail "expert level missing learner hidden-section marker"
printf '%s\n' "$sh_lvl_e" | grep -qE '^ +Showing expert text$' || fail "expert level missing expert show notice"

# A page without the requested level opens under its level line, exit 0.
sh_banner=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --level 2 welcome --pipe) \
    || fail "show --level 2 on a single-level page failed"
printf '%s\n' "$sh_banner" | grep -qE '^ +Showing learner text$' \
    || fail "single-level page missing its right-aligned level line"
printf '%s\n' "$sh_banner" | grep -q 'Fixture Welcome' || fail "level-line page lost its content"
# Related pages come from parent links: a page with no relative at the level
# shows only the level line; siblings, then the parent, are offered next.
if printf '%s\n' "$sh_banner" | grep -q 'See also ->'; then
    fail "level line without relatives at the level must not show relatives"
fi
sh_sib=$(TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --level 3 learn/index --pipe) \
    || fail "show --level 3 on the learning hub failed"
printf '%s\n' "$sh_sib" | grep -q 'See also -> Fixture pipelines' \
    || fail "relatives line did not link a sibling at the level"
if printf '%s\n' "$sh_sib" | grep 'See also ->' | grep -q 'Welcome'; then
    fail "relatives line linked a child without the level"
fi
# Exercise the ranking contract independently of live page titles and tracks.
python3 - "$TAM" "$tmp/banner-ranking" <<'PY' || fail "banner parent ranking failed"
import csv
import os
from pathlib import Path
import subprocess
import sys

tam, corpus = sys.argv[1], Path(sys.argv[2])
corpus.mkdir()
(corpus / "index.html").write_text(
    '<html><head><meta name="level" content="novice"></head>'
    '<body><h1>Banner fixture</h1><section data-level="novice">'
    '<h2>Novice</h2><p>Read this page.</p></section></body></html>'
)
header = "topic path title summary keywords level track prereqs rev updated".split()

def entry(topic, title, parent, prereqs="", level="learner", track="other"):
    path = "index.html" if topic == "current" else topic + ".html"
    return [topic, path, title, "Summary", topic, level, track, prereqs,
            "1", "2026-10-21 06:00"], parent

current = entry("current", "Current", "parent.html", "shell, pipes", "novice", "use")
parent = entry("parent", "Parent", "root.html", "shell, pipes", track="use")
sibling = entry("sibling", "Sibling", "parent.html", "shell, pipes", track="use")
child = entry("child", "Child", "index.html")
# A stronger prerequisite match in the same track is still unrelated.
unrelated = entry("unrelated", "Unrelated", "elsewhere.html", "shell, pipes", track="use")
wrong_level = entry("wrong-level", "Wrong level", "index.html", level="expert")

def banner(entries, parents=True):
    rows = [current, unrelated, wrong_level, *entries]
    with (corpus / "index.tsv").open("w") as f:
        writer = csv.writer(f, delimiter="\t", lineterminator="\n")
        writer.writerow(header)
        writer.writerows(row for row, _ in rows)
    sidecar = corpus / "index.parents.tsv"
    with sidecar.open("w") as f:
        writer = csv.writer(f, delimiter="\t", lineterminator="\n")
        writer.writerow(["path", "parent"])
        writer.writerows((row[1], p) for row, p in rows)
    if not parents:
        sidecar.unlink()
    out = subprocess.check_output(
        [tam, "show", "--level", "2", "current", "--pipe"], text=True,
        env={**os.environ, "TAM_KNOWLEDGE_DIR": str(corpus)},
    )
    return next((line.strip() for line in out.splitlines()
                 if line.strip().startswith("See also ->")), None)

assert banner([parent, sibling, child]) == "See also -> Child | Sibling | Parent"
assert banner([parent, sibling]) == "See also -> Sibling | Parent"
assert banner([parent]) == "See also -> Parent"
# Ties use shared prerequisites, then title, and stop at three links.
children = [entry("zulu", "Zulu", "index.html", "shell"),
            entry("alpha", "Alpha", "index.html"),
            entry("beta", "Beta", "index.html", "shell"),
            entry("delta", "Delta", "index.html", "shell, pipes")]
assert banner([parent, sibling, *children]) == "See also -> Delta | Beta | Zulu"
assert banner([]) is None
assert banner([parent, sibling, child], parents=False) is None
PY
pass "level-line relatives: children, siblings, parent, tie breaks, cap and fallback"
# Piped output ignores the saved lens.
mkdir -p "$tmp/pipe-lens/tamlinux/tam"
printf 'expert\n' > "$tmp/pipe-lens/tamlinux/tam/level"
[ "$(XDG_STATE_HOME="$tmp/pipe-lens" fixture_show pipelines --pipe)" = "$(fixture_show pipelines --pipe)" ] \
    || fail "piped output followed the saved lens"

# Numeric and 'all' level synonyms (0|all, 1|novice|beginner, 2|learner|intermediate, 3|expert)
sh_lvl_all=$(fixture_show pipelines --pipe)
[ "$(fixture_show --level 1 pipelines --pipe)" = "$sh_lvl_b" ] || fail "show --level 1 differs from novice"
[ "$(fixture_show --level novice pipelines --pipe)" = "$sh_lvl_b" ] || fail "show --level novice differs from novice"
[ "$(fixture_show --level 2 pipelines --pipe)" = "$sh_lvl_i" ] || fail "show --level 2 differs from learner"
[ "$(fixture_show --level learner pipelines --pipe)" = "$sh_lvl_i" ] || fail "show --level learner differs from learner"
[ "$(fixture_show --level 3 pipelines --pipe)" = "$sh_lvl_e" ] || fail "show --level 3 differs from expert"
[ "$(fixture_show --level expert pipelines --pipe)" = "$sh_lvl_e" ] || fail "show --level expert differs from 3"
[ "$(fixture_show --level 0 pipelines --pipe)" = "$sh_lvl_all" ] || fail "show --level 0 differs from all levels"
[ "$(fixture_show --level all pipelines --pipe)" = "$sh_lvl_all" ] || fail "show --level all differs from all levels"
[ "$(fixture_show "pipelines?level=1" --pipe)" = "$sh_lvl_b" ] || fail "show pipelines?level=1 differs from novice"
[ "$(fixture_show "pipelines?level=novice" --pipe)" = "$sh_lvl_b" ] || fail "show pipelines?level=novice differs from novice"
[ "$(fixture_show "pipelines?level=2" --pipe)" = "$sh_lvl_i" ] || fail "show pipelines?level=2 differs from learner"
[ "$(fixture_show "pipelines?level=learner" --pipe)" = "$sh_lvl_i" ] || fail "show pipelines?level=learner differs from learner"
[ "$(fixture_show "pipelines?level=3" --pipe)" = "$sh_lvl_e" ] || fail "show pipelines?level=3 differs from expert"
[ "$(fixture_show "pipelines?level=0" --pipe)" = "$sh_lvl_all" ] || fail "show pipelines?level=0 differs from all levels"
[ "$(fixture_show "pipelines?level=all" --pipe)" = "$sh_lvl_all" ] || fail "show pipelines?level=all differs from all levels"

[ "$("$TAM" explain --level 1 pipelines --pipe)" = "$ex_tg_lvl_b" ] || fail "explain --level 1 pipelines differs from novice"
[ "$("$TAM" explain --level 0 pipelines --pipe)" = "$ex_out" ] || fail "explain --level 0 pipelines differs from all levels"
[ "$("$TAM" explain --level all pipelines --pipe)" = "$ex_out" ] || fail "explain --level all pipelines differs from all levels"
[ "$("$TAM" explain topics --level 3 --terse)" = "$ex_expert_terse" ] || fail "explain topics --level 3 --terse differs from expert"
[ "$("$TAM" explain topics --level 0 --terse)" = "$ex_terse" ] || fail "explain topics --level 0 --terse differs from all levels"
[ "$("$TAM" explain topics --level all --terse)" = "$ex_terse" ] || fail "explain topics --level all --terse differs from all levels"

# A selected lens still opens the shared search entrance.
ex_cat_expert=$("$TAM" explain --level expert)
printf '%s\n' "$ex_cat_expert" | grep 'Guide Search' >/dev/null || fail "expert search entrance missing heading"
printf '%s\n' "$ex_cat_expert" | grep 'Search for a word' >/dev/null || fail "expert search entrance missing action"

# Invalid level argument produces exit code 2 (usage error)
if "$TAM" explain --level invalid pipelines >/dev/null 2>&1; then fail "explain --level invalid exited 0"; fi
"$TAM" explain --level invalid pipelines 2>&1 | grep -q "unknown level 'invalid'" || fail "missing unknown level message"

# A topic lacking the requested level lists every level under its level line.
ex_no_exp=$(welcome_cmd explain --level expert welcome --pipe) || fail "explain --level expert welcome failed"
printf '%s\n' "$ex_no_exp" | grep -q "Showing expert text" || fail "missing topic level line"

pass "explain resolves curated topics, handles misses, and treats shell strings as data"

# whatis subcommand: exact synonym for explain
whatis_out=$("$TAM" whatis pipelines --pipe)
[ "$whatis_out" = "$ex_out" ] || fail "whatis pipelines differs from explain pipelines"
whatis_lvl=$("$TAM" whatis --level novice pipelines --pipe)
[ "$whatis_lvl" = "$ex_tg_lvl_b" ] || fail "whatis --level novice pipelines differs from explain"
whatis_topics=$("$TAM" whatis topics --pipe)
[ "$whatis_topics" = "$ex_topics" ] || fail "whatis topics differs from explain topics"
if "$TAM" whatis no_such_topic >/dev/null 2>&1; then fail "whatis unmatched topic exited 0"; fi
"$TAM" whatis no_such_topic 2>&1 | grep -q "no topic found for 'no_such_topic'" || fail "whatis missing miss message"
pass "whatis subcommand operates as an exact synonym for explain"

# Search command: ranked search over corpus index, json output, canonical queries, and miss banner.
"$TAM" search >/dev/null || fail "bare search failed"
"$TAM" search --help | grep -q 'Usage:' || fail "search --help missing usage"

# Lookup and search must agree even when an earlier page shares the keyword.
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" python3 - "$TAM" <<'PYTHON'
import json
import subprocess
import sys

def tam(*args, check=True):
    return subprocess.run([sys.argv[1], *args], text=True, capture_output=True, check=check)

path = "learn/glossary/volt.html"
for query in ("VOLT", "potential difference", ' " volt " '):
    assert "Fixture volt definition." in tam("show", query, "--pipe").stdout
    topic = tam("whatis", query, "--pipe").stdout
    assert topic.index(path) < topic.index("learn/glossary/argument.html"), topic
    result = tam("search", query, "--pipe").stdout
    first = result.splitlines()[3]
    assert path in first, result
    hits = json.loads(tam("search", "--json", query).stdout)
    assert hits[0]["page"] == path and '"volt"' in hits[0]["summary"], hits

choices = tam("show", "--level", "novice", "electric concept", "--pipe").stdout
assert "Topic Guide: electric concept (novice Level)" in choices, choices
assert path + "?level=novice" in choices and "learn/glossary/argument.html" in choices, choices
assert "Fixture volt definition." in tam("show", "voltage-unit", "--pipe").stdout

# A strong reference result must appear above a weaker glossary group.
guide = tam("show", "tam:search?query=pipelines", "--pipe").stdout
assert guide.index("Fixture pipelines") < guide.index("Fixture Argument"), guide
assert tam("search", "volt unmatchableword", "--pipe", check=False).returncode == 1
assert tam("whatis", "volt unmatchableword", "--pipe", check=False).returncode == 1
PYTHON
pass "lookup and search rank canonical names above shared keywords"

# Canonical query: "change file owner" -> permissions page
s_owner=$("$TAM" search "change file owner")
printf '%s\n' "$s_owner" | grep -q 'permissions' || fail "search 'change file owner' missing permissions topic"
printf '%s\n' "$s_owner" | grep -q 'security/permissions.html' || fail "search 'change file owner' missing permissions page"
printf '%s\n' "$s_owner" | grep -q 'Levels:' || fail "search missing Levels indicator"
if printf '%s\n' "$s_owner" | grep -q 'Depth'; then fail "search still says Depth"; fi
printf '%s\n' "$s_owner" | grep -q 'track: security' || fail "search missing track indicator"

# JSON output
s_json=$("$TAM" search --json "change file owner")
printf '%s\n' "$s_json" | grep -q '"topic": "permissions"' || fail "search --json missing topic field"
printf '%s\n' "$s_json" | grep -q '"page": "security/permissions.html"' || fail "search --json missing page field"
printf '%s\n' "$s_json" | grep -q '"levels":' || fail "search --json missing levels field"
printf '%s\n' "$s_json" | grep -q '"track": "security"' || fail "search --json missing track field"

# Piped plain text has no escapes
if "$TAM" search --pipe "change file owner" | grep -q "$esc"; then
    fail "search piped output contains escape sequences"
fi

# Derived search projection: body terms, boost order, exclusions and CLI tokens.
TAM_KNOWLEDGE_DIR="$here/fixtures/search" python3 - "$TAM" <<'PYTHON'
import json
import subprocess
import sys

def search(*args):
    result = subprocess.run(
        [sys.argv[1], "search", "--json", "--pipe", *args],
        text=True, capture_output=True, check=True)
    return json.loads(result.stdout)

def pages(*args):
    return [hit["page"] for hit in search(*args)]

assert pages("quarkbody") == ["plain.html"], search("quarkbody")
ranked = pages("quarkboost")
assert ranked[:2] == ["boosted.html", "plain.html"], ranked
hidden = pages("quarkhide")
assert hidden == ["plain.html"], hidden
assert pages("--", "--pipe") == ["flags.html"], search("--", "--pipe")
assert pages("--", "-h") == ["flags.html"], search("--", "-h")
assert pages("shell.novice") == ["ids.html"], search("shell.novice")
assert pages("0.71.0") == ["version.html"], search("0.71.0")
assert pages("limine-snapper-sync") == ["hyphen.html"], search("limine-snapper-sync")
PYTHON
pass "search uses derived terms, boost, exclusions and CLI-aware tokens"

# Canonical queries from research/prototype
"$TAM" search "pipe output to grep" | grep -q 'pipelines' || fail "search 'pipe output to grep' failed"
"$TAM" search "redirect stderr" | grep -q 'pipelines' || fail "search 'redirect stderr' failed"
"$TAM" search "background a process" | grep -q 'jobs' || fail "search 'background a process' failed"
"$TAM" search "what is /etc" | grep -q 'filesystem' || fail "search 'what is /etc' failed"
"$TAM" search "check disk space" | grep -q 'resources' || fail "search 'check disk space' failed"
"$TAM" search "multi monitor" | grep -q 'workspaces' || fail "search 'multi monitor' failed"
"$TAM" search "man pages" | grep -q 'man' || fail "search 'man pages' failed"
"$TAM" search sway | grep -q 'desktop/session/compositors.html' || fail "search 'sway' failed"
"$TAM" search runit | grep -q 'systems/init.html' || fail "search 'runit' failed"
"$TAM" search "carried patch" | grep -q 'tamlinux/development/patches.html' || fail "search 'carried patch' failed"
"$TAM" search lua | grep -q 'programming/lua.html' || fail "search 'lua' failed"

# Out-of-corpus query produces clear miss banner and exits 1 (no auto-redirect)
if "$TAM" search cron >/dev/null 2>&1; then fail "search cron unexpectedly exited 0"; fi
"$TAM" search cron 2>&1 | grep -q "no topic found for 'cron'" || fail "search cron missing clear miss message"
"$TAM" search cron 2>&1 | grep -q "Top candidates:" || fail "search cron missing candidate banner"
"$TAM" search cron 2>&1 | grep -q "tam show" || fail "search cron missing tam show pointer"

# Bounded did-you-mean for typo
"$TAM" search permisions 2>&1 | grep -qi "Did you mean" || fail "search typo missing Did you mean"

pass "search subcommand, corpus index retrieval, json output, and canonical query set"

# Install and grow commands: bare overview, help, and retirement of inspect under install.
"$TAM" install | grep -q 'Usage:' || fail "bare install missing usage"
"$TAM" install | grep -q 'tam install build' || fail "bare install missing grow/install commands"
"$TAM" grow --help | grep -q 'Usage: tam grow' || fail "grow --help missing usage"
"$TAM" grow --help | grep -q -- '--cultivar' || fail "grow --help missing --cultivar"
"$TAM" install --help | grep -q 'Usage:' || fail "install --help missing usage"
"$TAM" install help | grep -q 'Usage:' || fail "install help missing usage"
[ "$("$TAM" install help)" = "$("$TAM" install --help)" ] || fail "install help differs from install --help"

# Retired subcommand under install reports usage error.
if "$TAM" install inspect >/dev/null 2>&1; then fail "install inspect exited 0"; fi
"$TAM" install inspect 2>&1 | grep -q "unrecognized argument 'inspect'" || fail "install inspect missing retirement error"

# Inspect subcommand: reports host facts, capabilities, profiles, and findings.
ins_out=$("$TAM" inspect)
printf '%s\n' "$ins_out" | grep -q 'Host Information:' || fail "inspect missing Host Information"
printf '%s\n' "$ins_out" | grep -q 'Operating system:' || fail "inspect missing Operating system"
printf '%s\n' "$ins_out" | grep -q 'Architecture:' || fail "inspect missing Architecture"
printf '%s\n' "$ins_out" | grep -q 'Kernel release:' || fail "inspect missing Kernel release"
printf '%s\n' "$ins_out" | grep -q 'Installation Capabilities:' || fail "inspect missing Capabilities"
printf '%s\n' "$ins_out" | grep -q 'Init system:' || fail "inspect missing Init system"
printf '%s\n' "$ins_out" | grep -q 'Package tools:' || fail "inspect missing Package tools"
printf '%s\n' "$ins_out" | grep -q 'Privilege tool:' || fail "inspect missing Privilege tool"
printf '%s\n' "$ins_out" | grep -q 'Root filesystem:' || fail "inspect missing Root filesystem"
printf '%s\n' "$ins_out" | grep -q 'Graphics device:' || fail "inspect missing Graphics device"
printf '%s\n' "$ins_out" | grep -q 'Installation Profiles:' || fail "inspect missing Profiles"
printf '%s\n' "$ins_out" | grep -q 'Supported:' || fail "inspect missing Supported"
printf '%s\n' "$ins_out" | grep -q 'Target base:' || fail "inspect missing Target base"

# Inspection Findings in text report
printf '%s\n' "$ins_out" | grep -q 'Inspection Findings:' || fail "inspect missing Inspection Findings"
printf '%s\n' "$ins_out" | grep -q 'privilege_pkexec' || fail "inspect missing privilege_pkexec finding"
printf '%s\n' "$ins_out" | grep -q 'storage_btrfs' || fail "inspect missing storage_btrfs finding"
printf '%s\n' "$ins_out" | grep -q 'storage_root_space' || fail "inspect missing storage_root_space finding"
printf '%s\n' "$ins_out" | grep -q 'init_systemd' || fail "inspect missing init_systemd finding"
printf '%s\n' "$ins_out" | grep -q 'graphics_card' || fail "inspect missing graphics_card finding"
printf '%s\n' "$ins_out" | grep -q 'package_manager' || fail "inspect missing package_manager finding"
printf '%s\n' "$ins_out" | grep -q 'kernel_release' || fail "inspect missing kernel_release finding"
printf '%s\n' "$ins_out" | grep -q 'Help:' || fail "inspect missing Help deep-link"

# Cultivar resolution in inspect matches environment / isolated config.
iso "$TAM" inspect | grep -q 'Tamlinux cultivar: 7.7.7' || fail "inspect missing cultivar version from file"
printf 'Incipiens\n' > "$config/tamlinux/cultivar"
iso "$TAM" inspect | grep -q 'Tamlinux cultivar: Incipiens 7.7.7' || fail "inspect missing cultivar name"
iso "$TAM" inspect --json | grep -q '"tamlinux_cultivar": "Incipiens"' || fail "inspect --json missing tamlinux_cultivar"
iso "$TAM" inspect --json | grep -q '"tamlinux_version": "7.7.7"' || fail "inspect --json missing tamlinux_version"
iso "$TAM" inspect | grep -q 'tamlinux_version: Tamlinux 7.7.7 is deployed for' || fail "inspect missing deployment finding"
rm -f "$config/tamlinux/version" "$config/tamlinux/cultivar"
if [ "$(id -u)" -ne 0 ]; then
    iso "$TAM" inspect | grep -q 'Tamlinux cultivar: not deployed for .* (per-user install)' \
        || fail "isolated inspect missing not-deployed row"
    iso "$TAM" inspect | grep -q '\[info\] tamlinux_version: Tamlinux is not deployed for' \
        || fail "isolated inspect missing not-deployed finding"
    iso "$TAM" inspect --json | grep -q '"tamlinux_version": null' || fail "inspect --json version should be null"
fi
env HOME="$home" XDG_CONFIG_HOME="$config" XDG_STATE_HOME="$state" \
    TAMLINUX_VERSION=8.8.8 "$TAM" inspect | grep -q '8.8.8' || fail "inspect ignored cultivar env"

# Operating system identity from fixture os-release files (TAM_INSPECT_ROOT).
os_fixtures="$root/tests/fixtures/os-release"
arch_out=$(env TAM_INSPECT_ROOT="$os_fixtures/arch" "$TAM" inspect)
printf '%s\n' "$arch_out" | grep -q 'Operating system:  Arch Linux (rolling)$' || fail "inspect missing Arch Linux (rolling)"
if printf '%s\n' "$arch_out" | grep -q 'OS version:'; then fail "OS version row shown without VERSION_ID"; fi
printf '%s\n' "$arch_out" | grep -q '\[info\] os_identity: os-release names the installed distribution' \
    || fail "inspect missing passing os_identity"
over_out=$(env TAM_INSPECT_ROOT="$os_fixtures/override" "$TAM" inspect)
printf '%s\n' "$over_out" | grep -q 'Operating system:  Overlay (arch-like)$' || fail "inspect missing override name"
printf '%s\n' "$over_out" | grep -q 'OS version:        1.2.3' || fail "inspect missing OS version row"
printf '%s\n' "$over_out" | grep -q 'ID=overlay over /usr/lib/os-release ID=arch' || fail "inspect missing os_identity override evidence"
env TAM_INSPECT_ROOT="$os_fixtures/override" "$TAM" check os_identity | grep -q '"status": "fail"' \
    || fail "check os_identity should fail on an override"
pass "inspect operating system identity"

# Inspect pipe flag.
"$TAM" inspect --pipe | grep -q 'Host Information:' || fail "inspect --pipe failed"

# Inspect JSON output: machine-readable findings and checks schema
ins_json=$("$TAM" inspect --json)
printf '%s\n' "$ins_json" | grep -q '"schema_version": "1.0.0"' || fail "inspect --json missing schema_version"
printf '%s\n' "$ins_json" | grep -q '"findings":' || fail "inspect --json missing findings"
printf '%s\n' "$ins_json" | grep -q '"checks":' || fail "inspect --json missing checks"
printf '%s\n' "$ins_json" | grep -q '"id": "privilege_pkexec"' || fail "inspect --json missing privilege_pkexec finding id"
printf '%s\n' "$ins_json" | grep -q '"help_link":' || fail "inspect --json missing help_link"

# Check contract via inspect: tam inspect --check <task_id>
chk_btrfs=$("$TAM" inspect --check storage_btrfs)
printf '%s\n' "$chk_btrfs" | grep -q '"task_id": "storage_btrfs"' || fail "--check storage_btrfs missing task_id"
printf '%s\n' "$chk_btrfs" | grep -q '"status": "pass"' || fail "--check storage_btrfs missing status pass"
printf '%s\n' "$chk_btrfs" | grep -q '"pass": true' || fail "--check storage_btrfs missing pass boolean"
printf '%s\n' "$chk_btrfs" | grep -q '"fail": false' || fail "--check storage_btrfs missing fail boolean"
printf '%s\n' "$chk_btrfs" | grep -q '"evidence":' || fail "--check storage_btrfs missing evidence"
printf '%s\n' "$chk_btrfs" | grep -q '"help_ref": "systems/recovery/rollback.html"' || fail "--check storage_btrfs missing help_ref"
printf '%s\n' "$chk_btrfs" | grep -q '"source": "tam inspect"' || fail "--check storage_btrfs missing source"
printf '%s\n' "$chk_btrfs" | grep -q '"schema_version": "1.0.0"' || fail "--check storage_btrfs missing schema_version"

# Check subcommand: tam check lists available checks; --json emits check array
chk_list=$("$TAM" check)
printf '%s\n' "$chk_list" | grep -q 'Available checks:' || fail "tam check missing Available checks"
printf '%s\n' "$chk_list" | grep -q 'storage_btrfs' || fail "tam check missing storage_btrfs"
printf '%s\n' "$chk_list" | grep -q 'privilege_pkexec' || fail "tam check missing privilege_pkexec"

chk_json=$("$TAM" check --json)
printf '%s\n' "$chk_json" | grep -q '"task_id": "storage_root_space"' || fail "tam check --json missing storage_root_space"

# Direct check execution: tam check <task_id>
chk_space=$("$TAM" check storage_root_space)
printf '%s\n' "$chk_space" | grep -q '"task_id": "storage_root_space"' || fail "tam check storage_root_space failed"
printf '%s\n' "$chk_space" | grep -q '"status": "pass"' || fail "tam check storage_root_space status not pass"
printf '%s\n' "$chk_space" | grep -q '"source": "tam check"' || fail "tam check storage_root_space missing source"

# Terse check outputs: compact task_id status lines
chk_terse=$("$TAM" check --terse)
printf '%s\n' "$chk_terse" | grep -q '^privilege_pkexec pass' || fail "check --terse missing privilege_pkexec"
printf '%s\n' "$chk_terse" | grep -q '^storage_btrfs pass' || fail "check --terse missing storage_btrfs"

chk_single_terse=$("$TAM" check storage_root_space --terse)
[ "$chk_single_terse" = "storage_root_space pass" ] || fail "single check --terse incorrect: $chk_single_terse"

# Privilege detect-and-degrade: when pkexec is absent from PATH
no_pk_out=$(env PATH="$tmp" "$TAM" inspect)
printf '%s\n' "$no_pk_out" | grep -q 'privilege tool unavailable: limited inspection' \
    || fail "pkexec absence missing degrade warning finding"
no_pk_chk=$(env PATH="$tmp" "$TAM" inspect --check privilege_pkexec)
printf '%s\n' "$no_pk_chk" | grep -q '"status": "unknown"' || fail "degraded check missing status unknown"
printf '%s\n' "$no_pk_chk" | grep -q '"pass": false' || fail "degraded check pass should be false"
printf '%s\n' "$no_pk_chk" | grep -q '"severity": "warn"' || fail "degraded check severity should be warn"

# Unknown check diagnostic and error handling
if "$TAM" inspect --check nonexistent_check >/dev/null 2>&1; then
    fail "inspect --check nonexistent exited 0"
fi
"$TAM" inspect --check nonexistent_check 2>&1 | grep -q "unknown check 'nonexistent_check'" \
    || fail "inspect --check nonexistent missing unknown check diagnostic"

if "$TAM" check nonexistent_check >/dev/null 2>&1; then
    fail "check nonexistent exited 0"
fi
"$TAM" check nonexistent_check 2>&1 | grep -q "unknown check 'nonexistent_check'" \
    || fail "check nonexistent missing unknown check diagnostic"

# Grow-backed install operations dispatch to the scion grow engine.
"$TAM" install status >/dev/null || fail "install status failed"
if "$TAM" install apply >/dev/null 2>&1; then fail "install apply without --root exited 0"; fi

# Argument errors under install.
if "$TAM" install bogus >/dev/null 2>&1; then fail "install bogus exited 0"; fi
"$TAM" install bogus 2>&1 | grep -q "unrecognized argument" || fail "install bogus missing error message"
if "$TAM" install --help extra >/dev/null 2>&1; then fail "install --help extra exited 0"; fi

# Argument errors under inspect and check.
if "$TAM" inspect extra >/dev/null 2>&1; then fail "inspect extra exited 0"; fi
"$TAM" inspect extra 2>&1 | grep -q "too many arguments" || fail "inspect extra missing error message"
if "$TAM" inspect --bogus >/dev/null 2>&1; then fail "inspect --bogus exited 0"; fi
if "$TAM" check extra1 extra2 >/dev/null 2>&1; then fail "check extra exited 0"; fi
"$TAM" check extra1 extra2 2>&1 | grep -q "too many arguments" || fail "check extra missing error message"
if "$TAM" check --bogus >/dev/null 2>&1; then fail "check --bogus exited 0"; fi

pass "install framework overview, inspect probes, check runner, and argument errors"

# Man command: view man pages, section resolution, cross-reference hyperlinking, and tam-man wrapper.
man_landing=$("$TAM" man)
printf '%s\n' "$man_landing" | grep -q '^Guide > Man pages$' || fail "bare man missing landing location"
printf '%s\n' "$man_landing" | grep -q 'Open a man page' || fail "bare man missing open-page action"
printf '%s\n' "$man_landing" | grep -q 'Find by keyword' || fail "bare man missing keyword action"
printf '%s\n' "$man_landing" | grep -q 'Browse a section' || fail "bare man missing section action"
[ "$(printf '%s\n' "$man_landing" | grep -c 'tam:man:section?section=')" -eq 9 ] \
    || fail "section guide should link names only, not numbers"
"$TAM" man --help | grep -q 'Usage:' || fail "man --help missing usage"
"$TAM" man help | grep -q 'Usage:' || fail "man help missing usage"
[ "$("$TAM" man help)" = "$("$TAM" man --help)" ] || fail "man help differs from man --help"
manual_uri=$("$TAM" show tam:man --pipe)
printf '%s\n' "$manual_uri" | grep -q 'Find by keyword' || fail "tam:man URI did not open manual discovery"
printf '%s\n' "$manual_uri" | grep -q 'tam:man:section?section=1' || fail "tam:man URI missing section 1 link"
printf '%s\n' "$manual_uri" | grep -q 'tam:man:section?section=9' || fail "tam:man URI missing section 9 link"
search_uri=$("$TAM" show 'tam:search?query=pipe' --pipe)
printf '%s\n' "$search_uri" | grep -q 'Results for pipe' || fail "tam:search URI did not return Guide results"

# Deterministic manual lookup helper: argv remains literal, section browsing
# is complete and sorted, and missing tools/no matches have distinct messages.
lookup_bin="$tmp/lookup-bin"
mkdir -p "$lookup_bin"
cat > "$lookup_bin/apropos" <<'EOF'
#!/bin/sh
printf '<%s>\n' "$@" >> "$TAM_TEST_APROPOS_LOG"
if [ "$1" = "-e" ]; then
    printf '%s\n' 'printf (1) - format and print data' 'printf (3) - formatted output conversion'
    exit 0
fi
if [ "$1" = "-s" ]; then
    section=$2
    [ "$3" = "-l" ] || exit 2
    [ "$section" = "9" ] && exit 16
    if [ "$section" = "bad" ]; then
        printf 'partial (bad) - should not display failed lookup output\n'
        exit 2
    fi
    i=2999
    while [ "$i" -ge 0 ]; do
        printf 'demo%04d (%s) - section browser fixture\n' "$i" "$section"
        i=$((i - 1))
    done
    printf 'Alpha (%s) - mixed case sorting fixture\n' "$section"
    printf 'alpha (%s) - mixed case sorting fixture\n' "$section"
    printf 'Zebra (%s) - mixed case sorting fixture\n' "$section"
    printf 'IO::Socket::IP (%s) - namespaced manual fixture\n' "$section"
    printf 'systemd-unit@.service (%s) - template manual fixture\n' "$section"
    printf 'long_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx (%s) - long manual name fixture\n' "$section"
    printf 'demo2999 (%s) - duplicate from a second database\n' "$section"
    exit 0
fi
if [ "$2" = "flood" ]; then
    i=0
    while [ "$i" -lt 5000 ]; do
        printf 'flood%04d (1) - bounded output fixture\n' "$i"
        i=$((i + 1))
    done
    exit 0
fi
if [ "$2" = "printf" ]; then
    printf '%s\n' 'printf (1) - format and print data'
    exit 0
fi
exit 16
EOF
chmod +x "$lookup_bin/apropos"
export TAM_TEST_APROPOS_LOG="$tmp/apropos-argv.log"
lookup_keyword=$(PATH="$lookup_bin:$PATH" "$TAM" show 'tam:man:keyword?query=printf' --pipe)
printf '%s\n' "$lookup_keyword" | grep -q 'printf(1)' || fail "manual keyword lookup missing result"
# More than 96 KiB, deliberately reversed: every section/subsection must be
# one complete document, including when opening a legacy offset URI.
for section in 1 2 3 4 5 6 7 8 3p; do
    PATH="$lookup_bin:$PATH" "$TAM" show "tam:man:section?section=$section&offset=24" --pipe > "$tmp/section-list"
    python3 - "$tmp/section-list" "$section" <<'PYLIST'
import re, sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
section = sys.argv[2]
names = re.findall(r"^\s*\[\d+\] man:(.+)\(" + section + r"\)$", text, re.M)
expected = ["Alpha", "alpha"] + [f"demo{i:04d}" for i in range(3000)] + ["IO::Socket::IP", "long_" + "x" * 80, "systemd-unit@.service", "Zebra"]
assert names == expected, (section, len(names), names[:5], names[-5:])
assert "safe lookup limit" not in text and "More results" not in text
assert "offset=" not in text
PYLIST
done
lookup_empty=$(PATH="$lookup_bin:$PATH" "$TAM" show 'tam:man:section?section=9' --pipe)
printf '%s\n' "$lookup_empty" | grep -q 'No installed manual pages' || fail "empty section message missing"
lookup_failed=$(PATH="$lookup_bin:$PATH" "$TAM" show 'tam:man:section?section=bad' --pipe)
printf '%s\n' "$lookup_failed" | grep -q 'complete manual section could not be read' || fail "failed section lookup displayed partial results"
lookup_open=$(PATH="$lookup_bin:$PATH" "$TAM" show 'tam:man:open?query=printf' --pipe)
printf '%s\n' "$lookup_open" | grep -q 'Several installed sections match' || fail "ambiguous manual sections were not listed"
lookup_flood=$(PATH="$lookup_bin:$PATH" "$TAM" show 'tam:man:keyword?query=flood' --pipe)
printf '%s\n' "$lookup_flood" | grep -q 'Output reached the safe lookup limit' || fail "manual lookup output limit was not reported"
hostile_marker="$tmp/tam-lookup-injection-marker"
hostile_uri="tam:man:keyword?query=%24%28touch%20$hostile_marker%29"
: > "$TAM_TEST_APROPOS_LOG"
lookup_miss=$(PATH="$lookup_bin:$PATH" "$TAM" show "$hostile_uri" --pipe)
printf '%s\n' "$lookup_miss" | grep -q 'No manual entries matched this keyword' || fail "manual keyword no-hit message missing"
[ ! -e "$hostile_marker" ] || fail "manual lookup executed hostile query text"
grep -Fq 'tam-lookup-injection-marker' "$TAM_TEST_APROPOS_LOG" \
    || { cat "$TAM_TEST_APROPOS_LOG" >&2; fail "manual helper did not receive hostile query as one literal argv element"; }
[ "$(wc -l < "$TAM_TEST_APROPOS_LOG")" -eq 2 ] \
    || fail "manual helper received split query arguments"
missing_apropos=$(PATH="$tmp/no-apropos" "$TAM" show 'tam:man:keyword?query=printf' --pipe)
printf '%s\n' "$missing_apropos" | grep -q 'apropos tool is unavailable' \
    || fail "missing apropos tool message missing"
cat > "$lookup_bin/man" <<'EOF'
#!/bin/sh
[ "$1" = "-w" ] || exit 1
printf '%s\n' "$TAM_TEST_MAN_PAGE"
EOF
cat > "$lookup_bin/groff" <<'EOF'
#!/bin/sh
printf '%s\n' '<html><head><title>Fixture printf(1)</title></head><body><h1>Fixture printf(1)</h1><p>Loaded fixture manual.</p></body></html>'
EOF
chmod +x "$lookup_bin/man" "$lookup_bin/groff"
printf 'fixture\n' > "$tmp/printf.1"
export TAM_TEST_MAN_PAGE="$tmp/printf.1"

# Listed namespace/template and long names must also open when followed.
for page in 'IO::Socket::IP' 'systemd-unit@.service' 'long_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'; do
    opened=$(PATH="$lookup_bin:$PATH" "$TAM" show "man:$page(3)" --pipe)
    printf '%s\n' "$opened" | grep -q 'Loaded fixture manual' || fail "listed manual name could not be opened: $page"
done

python3 -c '
import fcntl, os, pty, re, select, struct, sys, termios, time

binary, helper, corpus = sys.argv[1:]
def launch(args):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 120, 0, 0))
    pid = os.fork()
    if pid == 0:
        os.close(master)
        os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2); os.close(slave)
        env = os.environ.copy()
        env["TAM_KNOWLEDGE_DIR"] = corpus
        env["PATH"] = helper + os.pathsep + env.get("PATH", "")
        os.execve(binary, [binary] + args, env)
    os.close(slave)
    return pid, master

def drain(fd, delay=0.04):
    buf = bytearray()
    quiet = 0.04 if delay >= 0.2 else 0.005
    deadline = time.monotonic() + delay
    while True:
        wait = quiet if buf else max(0.0, deadline - time.monotonic())
        ready, _, _ = select.select([fd], [], [], wait)
        if not ready:
            break
        try:
            part = os.read(fd, 65536)
        except OSError:
            break
        if not part:
            break
        buf.extend(part)
    return bytes(buf)

def parse_info(buf):
    lines = [line for line in buf.split(b"\x1b[23;1H") if b"|" in line]
    last = lines[-1].split(b"\x1b[K", 1)[0] if lines else b""
    last = re.sub(rb"\x1b\[[0-9;]*m", b"", last)
    title = last.split(b"|")[0].strip().decode("utf-8", "replace")
    slines = [line for line in buf.split(b"\x1b[22;1H")]
    slast = slines[-1].split(b"\x1b[K", 1)[0] if len(slines) > 1 else b""
    slast = re.sub(rb"\x1b\[[0-9;]*m", b"", slast)
    target = slast.split(b"->")[-1].split(b"\x1b", 1)[0].split(b"  ")[0].strip().decode("utf-8", "replace") if b"->" in slast else ""
    return title, target

# The fixed breadcrumb row is keyboard reachable from the first document line.
pid, master = launch(["man"])
buf = drain(master)
title, target = parse_info(buf)
assert title == "Man Pages" and target == "", (title, target)
os.write(master, b"\x1b[A")
title, target = parse_info(drain(master))
assert title == "Man Pages" and target == "tam:man", f"Up did not focus the last breadcrumb: {target}"
os.write(master, b"[")
title, target = parse_info(drain(master))
assert target == "index.html", f"[ did not move left across breadcrumbs: {target}"
os.write(master, b"]")
title, target = parse_info(drain(master))
assert target == "tam:man", f"] did not move right across breadcrumbs: {target}"
os.write(master, b"s")
title, target = parse_info(drain(master))
assert target == "index.html", f"s did not move to the previous breadcrumb: {target}"
os.write(master, b"d")
title, target = parse_info(drain(master))
assert target == "tam:man", f"d did not move to the next breadcrumb: {target}"
os.write(master, b"d")
title, target = parse_info(drain(master))
assert target != "index.html" and target != "tam:man", f"d did not return from the last breadcrumb to the page: {target}"
os.write(master, b"x\x1b[A")
title, target = parse_info(drain(master))
assert target == "tam:man", f"Up did not return from the document to the breadcrumb: {target}"
os.write(master, b"\x1b[Z")
title, target = parse_info(drain(master))
assert target == "index.html", f"Shift-Tab did not move to the previous breadcrumb: {target}"
os.write(master, b"\t")
title, target = parse_info(drain(master))
assert target == "tam:man", f"Tab did not move to the next breadcrumb: {target}"
os.write(master, b"[\r")
title, target = parse_info(drain(master, 0.3))
assert title == "Fixture Guide", f"Enter did not follow the Guide breadcrumb: {title}"
os.write(master, b"q"); os.waitpid(pid, 0); os.close(master)

pid, master = launch(["man"])
buf = drain(master)
os.write(master, b"\t\r")
buf += drain(master)
os.write(master, b"printf\r")
buf += drain(master, 0.3)
assert b"Several installed sections match" in buf, buf
os.write(master, b"q"); os.waitpid(pid, 0); os.close(master)

# Scrolling down to Section guide selects section link; Enter follows to section index.
pid, master = launch(["man"])
buf = drain(master)
target = ""
for _ in range(20):
    os.write(master, b"d")
    buf = drain(master, 0.05)
    title, target = parse_info(buf)
    if target == "tam:man:section?section=1":
        break
assert target == "tam:man:section?section=1", f"Section 1 link not reached by scrolling: {target}"
os.write(master, b"\r")
buf = drain(master, 0.3)
assert b"Manual section 1" in buf, buf
# Search reaches an entry far beyond the former 24-row and capture limits.
os.write(master, b"/demo2999\r")
buf = drain(master, 0.3)
assert b"demo2999" in buf and b"[1/1]" in buf, buf
# End scrolls to the alphabetical tail of the same document.
os.write(master, b"x\x1b[F")
buf = drain(master, 0.3)
assert b"Zebra(1)" in buf, buf
os.write(master, b"u")
buf = drain(master, 0.3)
assert b"Section guide" in buf, buf
assert parse_info(buf)[1] == "tam:man:section?section=1", f"u did not restore section 1 link: {parse_info(buf)}"
os.write(master, b"q"); os.waitpid(pid, 0); os.close(master)

pid, master = launch(["show", "tam:search"])
buf = drain(master)
# First Tab is the Man pages utility link; the next is Start a Guide search.
os.write(master, b"\t\t\r")
buf += drain(master)
os.write(master, b"pipe\r")
buf += drain(master, 0.3)
assert b"Results for" in buf and b"Fixture pipelines" in buf, buf
os.write(master, b"q"); os.waitpid(pid, 0); os.close(master)

pid, master = launch(["show", "tam:man:keyword?query=printf"])
buf = drain(master)
os.write(master, b"\t\r")
buf += drain(master, 0.3)
assert b"Fixture printf(1)" in buf and b"Loaded fixture manual" in buf, buf
os.write(master, b"q"); os.waitpid(pid, 0); os.close(master)
' "$TAM" "$lookup_bin" "$root/tests/fixtures/guide" || fail "manual and Guide search prompts failed"
pass "manual discovery, breadcrumb keyboard focus, bounded literal helper calls, pagination, and Guide Search prompts"

# Pages installed on the host: a package build sandbox has no man pages or
# groff, so these checks run only where the pages can be rendered.
if command -v groff >/dev/null 2>&1 && man -w grep >/dev/null 2>&1 \
        && man -w 5 fstab >/dev/null 2>&1; then
    # View grep manual page: check content and hyperlinked cross references in SEE ALSO.
    man_grep=$("$TAM" man grep --pipe)
    printf '%s\n' "$man_grep" | grep -q '^Guide > Man pages > ' || fail "tam man pipe missing location trail"
    printf '%s\n' "$man_grep" | grep -q 'grep - print lines that match patterns' || fail "tam man grep missing description"
    printf '%s\n' "$man_grep" | grep -q 'man:sed(1)' || fail "tam man grep missing hyperlinked sed(1) cross reference"
    printf '%s\n' "$man_grep" | grep -q 'man:awk(1)' || fail "tam man grep missing hyperlinked awk(1) cross reference"

    # View section 5 fstab manual page using both section argument and parenthesized syntax.
    man_fstab=$("$TAM" man 5 fstab --pipe)
    printf '%s\n' "$man_fstab" | grep -q 'static information about the filesystems' || fail "tam man 5 fstab failed"
    man_fstab_paren=$("$TAM" man "fstab(5)" --pipe)
    printf '%s\n' "$man_fstab_paren" | grep -q 'static information about the filesystems' || fail "tam man fstab(5) failed"

    # Wrapper script bin/tam-man delegates to tam man.
    if [ -x "$root/bin/tam-man" ]; then
        man_wrap=$("$root/bin/tam-man" grep --pipe)
        printf '%s\n' "$man_wrap" | grep -q 'man:sed(1)' || fail "tam-man wrapper missing live hyperlinked cross reference"
        pass "tam-man wrapper script executes and hyperlinks manual pages"
    fi

    # View tam(1) manual page
    man_tam=$("$TAM" man tam --pipe)
    printf '%s\n' "$man_tam" | grep -q 'tam - terminal entry point' || fail "tam man tam missing title"
    printf '%s\n' "$man_tam" | grep -q 'SUBCOMMANDS' || fail "tam man tam missing subcommands section"
else
    printf 'skip - host manual pages (man, groff or pages unavailable)\n'
fi

# Missing manual page reports clear diagnostic and exit 1.
if "$TAM" man nonexistent_xyz >/dev/null 2>&1; then fail "missing man page exited 0"; fi
"$TAM" man nonexistent_xyz 2>&1 | grep -q "no manual page found for 'nonexistent_xyz'" || fail "missing man page diagnostic unclear"
if "$TAM" man 1 nonexistent_xyz >/dev/null 2>&1; then fail "missing section man page exited 0"; fi
"$TAM" man 1 nonexistent_xyz 2>&1 | grep -q "in section 1" || fail "missing section diagnostic unclear"
pass "man subcommand, cross-reference hyperlinking, and error handling"

# Man pages render the same from every compression format, through groff run
# without a shell, and leave no scratch files behind.
mkdir -p "$tmp/manz/man1" "$tmp/manz-run"
for z in gz bz2 xz zst plain; do
    cp "$root/man/tam.1" "$tmp/manz/man1/tamz$z.1"
done
gzip "$tmp/manz/man1/tamzgz.1"
command -v bzip2 >/dev/null && bzip2 "$tmp/manz/man1/tamzbz2.1"
command -v xz >/dev/null && xz "$tmp/manz/man1/tamzxz.1"
command -v zstd >/dev/null && zstd -q --rm "$tmp/manz/man1/tamzzst.1"
want=$(MANPATH="$tmp/manz" XDG_RUNTIME_DIR="$tmp/manz-run" "$TAM" man tamzplain --pipe | sed 1,3d)
printf '%s\n' "$want" | grep -q 'SYNOPSIS' || fail "plain man page did not render"
for z in gz bz2 xz zst; do
    [ -e "$tmp/manz/man1/tamz$z.1.$z" ] || continue
    got=$(MANPATH="$tmp/manz" XDG_RUNTIME_DIR="$tmp/manz-run" "$TAM" man "tamz$z" --pipe | sed 1,3d)
    [ "$got" = "$want" ] || fail "$z-compressed man page renders differently"
done
leftover=$(find "$tmp/manz-run" -mindepth 3 2>/dev/null)
[ -z "$leftover" ] || fail "man rendering left scratch files: $leftover"
pass "man pages render alike from gzip, bzip2, xz and zstd with no scratch files left"

# Use both plain and compressed sources so the coding tag must work even
# when tam decompresses the input itself.
python3 - "$tmp/manz/man1" <<'PY'
import codecs
import gzip
from pathlib import Path
import sys

root = Path(sys.argv[1])
header = ".TH ENCODING 1\n.SH DESCRIPTION\n"
text = header + "café — déjà vu\n"
pages = {
    "utf8": text.encode("utf-8"),
    "bom": codecs.BOM_UTF16_LE + text.encode("utf-16-le"),
    "declared": (r'.\" -*- coding: windows-1252 -*-' + "\n" + text).encode("cp1252"),
    "latin1": (header + "café déjà vu\n").encode("latin-1"),
}
for name, data in pages.items():
    (root / f"plain-{name}.1").write_bytes(data)
    (root / f"gzip-{name}.1.gz").write_bytes(gzip.compress(data))
PY
for encoding in utf8 bom declared latin1; do
    expected='café — déjà vu'
    [ "$encoding" != latin1 ] || expected='café déjà vu'
    for source in plain gzip; do
        MANPATH="$tmp/manz" LC_ALL=C.UTF-8 "$TAM" man "$source-$encoding" --pipe |
            grep -Fq "$expected" || fail "$source $encoding manual decoded incorrectly"
    done
done
pass "manual source encoding: UTF-8, BOM, coding tag, and Latin-1 fallback"

# A rendered man page is cached, one file per source, reused while the source
# is unchanged and rendered again when it changes.
cache_dir="$tmp/manz-cache/tamlinux/tam/man"
first=$(MANPATH="$tmp/manz" XDG_CACHE_HOME="$tmp/manz-cache" "$TAM" man tamzplain --pipe)
[ "$(find "$cache_dir" -name '*.html' | wc -l)" -eq 1 ] || fail "man cache did not store one page"
head -1 "$cache_dir"/*.html | grep -q '^<!-- tam-man-cache 2 ' || fail "man cache entry has no stamp"
sed -i '1s/tam-man-cache 2 /tam-man-cache 1 /' "$cache_dir"/*.html
second=$(MANPATH="$tmp/manz" XDG_CACHE_HOME="$tmp/manz-cache" "$TAM" man tamzplain --pipe)
[ "$first" = "$second" ] || fail "regenerated man page renders differently"
head -1 "$cache_dir"/*.html | grep -q '^<!-- tam-man-cache 2 ' || fail "old man cache entry was reused"
cache_entry=$(find "$cache_dir" -name '*.html')
printf '\n<!-- REUSED -->\n' >> "$cache_entry"
second=$(MANPATH="$tmp/manz" XDG_CACHE_HOME="$tmp/manz-cache" "$TAM" man tamzplain --pipe)
[ "$first" = "$second" ] || fail "cached man page renders differently"
grep -q REUSED "$cache_dir"/*.html || fail "valid man cache entry was rewritten"
override_dir="$tmp/man-override"
GROFF_ENCODING=latin1 XDG_CACHE_HOME="$override_dir" MANPATH="$tmp/manz" LC_ALL=C.UTF-8 \
    "$TAM" man plain-utf8 --pipe | grep -Fq 'cafÃ©' || fail "groff encoding override was ignored"
[ ! -e "$override_dir/tamlinux/tam/man" ] || fail "explicit groff encoding override cached a page"
sed -i 's/^\.SH NAME$/.SH NAME\nCACHE-CHANGED/' "$tmp/manz/man1/tamzplain.1"
touch -d '+1 minute' "$tmp/manz/man1/tamzplain.1"
MANPATH="$tmp/manz" XDG_CACHE_HOME="$tmp/manz-cache" "$TAM" man tamzplain --pipe | grep -q 'CACHE-CHANGED' \
    || fail "a changed man page was served from the cache"
[ "$(find "$cache_dir" -name '*.html' | wc -l)" -eq 1 ] || fail "a changed man page left a second cache file"
pass "man page cache: one file per source, reused, refreshed when the source changes"

# One loader serves every address. "man:" alone (the man breadcrumb's link)
# opens the Man pages view; --level reaches every view that takes the lens;
# a guide address never leaves the guide.
"$TAM" show man: --pipe | grep -q 'Man pages' || fail "man: did not open the Man pages view"
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show tam:keywords --level 3 --pipe \
    | grep -q 'Guide Search' || fail "--level did not reach tam:keywords"
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show "tam:explain?topic=pipelines" --level 3 --pipe \
    | grep -q 'Topic Guide: pipelines (expert Level)' || fail "--level did not reach tam:explain"
for bad in "page:../run.sh" "page:shell/../../run.sh" "../run.sh"; do
    if TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show "$bad" --pipe >/dev/null 2>&1; then
        fail "guide address $bad left the guide"
    fi
done
pass "one address loader: man: view, --level on views, guide paths stay inside"

# One tag scanner reads attributes as name=value pairs: text inside another
# value, or a longer name such as data-href, never counts; <abbr> in the
# breadcrumb is not a link.
scan_out=$(printf '%s' '<html><head><title>T</title></head><body><nav aria-label="Breadcrumb"><p><abbr title="x">G</abbr> <a href="index.html">Guide</a> / Here</p></nav><h1>T</h1><p><a data-href="wrong.html" href="right.html">one</a> and <a title="href=bad.html" href="good.html">two</a>.</p></body></html>' \
    | TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show - --pipe)
printf '%s\n' "$scan_out" | head -1 | grep -qx 'Guide > Here' || fail "breadcrumb misread around <abbr>: $scan_out"
printf '%s\n' "$scan_out" | grep -q 'right.html' || fail "href lost beside data-href: $scan_out"
printf '%s\n' "$scan_out" | grep -q 'good.html' || fail "href lost after a title holding href=: $scan_out"
if printf '%s\n' "$scan_out" | grep -q 'wrong.html\|bad.html'; then
    fail "attribute text read as a link target: $scan_out"
fi
pass "one tag scanner: attributes are name=value pairs, breadcrumb links are <a> only"

# -----------------------------------------------------------------------------
# Milestone 14: GNU Info Subsystem (tam info)
# -----------------------------------------------------------------------------
# Keep optional documentation tests independent of host packages.
export INFOPATH="$tmp/info-fixture"
mkdir -p "$INFOPATH"
python3 - "$INFOPATH" <<'INFO_FIXTURE'
from pathlib import Path
import sys
root=Path(sys.argv[1])
(root/'dir').write_text("File: dir, Node: Top\n\nGNU Info Directory\n* Menu:\n* Coreutils: (coreutils). Test manual.\n")
(root/'coreutils.info').write_text("\x1f\nFile: coreutils.info, Node: Top, Next: head invocation, Up: (dir)\n\nGNU Coreutils\n*************\nTest manual.\n\x1f\nFile: coreutils.info, Node: head invocation, Up: Top\n\nhead invocation\n===============\nOutput the first part of files.\nSee *note Common options::.\n")
(root/'libc.info').write_text("Indirect:\nlibc.info-1: 0\n\x1f\nTag Table:\n(Indirect)\nNode: Top\x7f0\nNode: Unconstrained Allocation\x7f100\n\x1f\nEnd Tag Table\n")
(root/'libc.info-1').write_text("\x1f\nFile: libc.info, Node: Top, Up: (dir)\n\nThe GNU C Library Reference Manual\n**********************************\nTest split manual.\n\x1f\nFile: libc.info, Node: Unconstrained Allocation, Up: Top\n\nUnconstrained Allocation\n***********************\nTest split node.\n")
INFO_FIXTURE

# Wrapper script bin/tam-info delegates to tam info.
if [ -x "$root/bin/tam-info" ]; then
    info_wrap=$("$root/bin/tam-info" --pipe)
    printf '%s\n' "$info_wrap" | grep -q 'GNU Info Directory' || fail "tam-info wrapper failed to render directory"
    pass "tam-info wrapper script executes and renders directory catalog"
fi

# Directory catalog rendering under --pipe
info_dir=$("$TAM" info --pipe)
printf '%s\n' "$info_dir" | grep -q '^Guide > Info manuals$' || fail "tam info pipe missing location trail"
printf '%s\n' "$info_dir" | grep -q 'GNU Info Directory' || fail "tam info --pipe missing title"
printf '%s\n' "$info_dir" | grep -q 'Coreutils' || fail "tam info --pipe missing Coreutils"
printf '%s\n' "$info_dir" | grep -q 'info:coreutils' || fail "tam info --pipe missing info:coreutils link"

# The generated Info directory supports the same interactive aside as guide pages.
python3 - "$TAM" <<'PYINFOASIDE'
import fcntl, os, pty, re, select, struct, subprocess, sys, termios, time
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 100, 0, 0))
proc = subprocess.Popen([sys.argv[1], 'info'], stdin=slave, stdout=slave, stderr=slave,
                        env={**os.environ, 'TERM': 'xterm-256color'}, close_fds=True)
os.close(slave)
def read_screen():
    data = bytearray()
    deadline = time.monotonic() + 2
    while time.monotonic() < deadline:
        ready, _, _ = select.select([master], [], [], .1 if data else 1)
        if not ready:
            if data: break
            continue
        data.extend(os.read(master, 65536))
    return re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', data.decode('utf-8', 'replace'))
closed = read_screen()
assert '[+] You may want to know... (-> to show)' in closed, closed
assert 'Do not rely on them' not in closed, closed
os.write(master, b'*')
opened = read_screen()
assert 'Do not rely on them for accuracy.' in opened, opened
assert 'Man pages' in opened and 'Tamlinux workstation.' in opened, opened
os.write(master, b'q')
proc.wait(timeout=2)
os.close(master)
PYINFOASIDE

# Manual top node rendering (coreutils)
info_core=$("$TAM" info coreutils --pipe)
printf '%s\n' "$info_core" | grep -q 'GNU Coreutils' || fail "tam info coreutils missing title"
printf '%s\n' "$info_core" | grep -q 'Node: Top' || fail "tam info coreutils missing Node: Top"

# Targeted node lookup (head invocation)
info_head=$("$TAM" info coreutils "head invocation" --pipe)
printf '%s\n' "$info_head" | grep -q 'Node: head invocation' || fail "tam info coreutils 'head invocation' missing node header"
printf '%s\n' "$info_head" | grep -q "Output the first part of files" || fail "tam info coreutils 'head invocation' missing body text"
printf '%s\n' "$info_head" | grep -q "info:coreutils/Common options" || fail "tam info coreutils missing linkified cross reference"

# Split manual lookup (libc)
info_libc=$("$TAM" info libc --pipe)
printf '%s\n' "$info_libc" | grep -q 'The GNU C Library Reference Manual' || fail "tam info libc missing title"
info_libc_sub=$("$TAM" info libc "Unconstrained Allocation" --pipe)
printf '%s\n' "$info_libc_sub" | grep -q 'Unconstrained Allocation' || fail "tam info libc indirect subfile node lookup failed"

# Virtual URI routing in tam show
info_show=$("$TAM" show info:coreutils --pipe)
printf '%s\n' "$info_show" | grep -q 'GNU Coreutils' || fail "tam show info:coreutils failed"
info_show_node=$("$TAM" show "info:coreutils/head invocation" --pipe)
printf '%s\n' "$info_show_node" | grep -q 'head invocation' || fail "tam show info:coreutils/head invocation failed"

# Piped output has no escape sequences
if "$TAM" info coreutils --pipe | grep -q "$esc"; then
    fail "piped info output contains escape sequences"
fi

# Error handling
set +e
"$TAM" info nonexistent_man_xyz >/dev/null 2>&1
rc_no_man=$?
"$TAM" info coreutils nonexistent_node_xyz >/dev/null 2>&1
rc_no_node=$?
"$TAM" info --unknown-flag >/dev/null 2>&1
rc_flag=$?
"$TAM" info a b c >/dev/null 2>&1
rc_args=$?
set -e
[ "$rc_no_man" -eq 1 ] || fail "expected exit 1 on nonexistent manual, got $rc_no_man"
[ "$rc_no_node" -eq 1 ] || fail "expected exit 1 on nonexistent node, got $rc_no_node"
[ "$rc_flag" -eq 2 ] || fail "expected exit 2 on unknown flag, got $rc_flag"
[ "$rc_args" -eq 2 ] || fail "expected exit 2 on too many args, got $rc_args"

# Help output
"$TAM" info --help | grep -q 'tam info - browse GNU Info manuals' || fail "tam info --help missing title"
"$TAM" info -h | grep -q 'Usage:' || fail "tam info -h missing usage"
"$TAM" info --help | grep -q 'i                         jump to root Info directory catalog' || fail "tam info --help missing i dir"
"$TAM" info --help | grep -q 'a/j f/;' || fail "tam info --help missing the home-row keys"

pass "tam info subcommand, node parsing, cross-references, and error handling"

# -----------------------------------------------------------------------------
# Native tldr Pages Subsystem (tam tldr)
# -----------------------------------------------------------------------------
tldr_fix="$here/fixtures/tldr"
guide_fix="$here/fixtures/guide"

[ -x "$root/bin/tam-tldr" ] || fail "bin/tam-tldr is missing or not executable"
tldr_wrap=$(TAM_TLDR_DIR="$tldr_fix" "$root/bin/tam-tldr" tar --pipe)
printf '%s\n' "$tldr_wrap" | grep -q 'Archiving utility' || fail "bin/tam-tldr did not delegate to tam tldr"

tldr_landing=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr --pipe)
printf '%s\n' "$tldr_landing" | grep -q '^Guide > tldr pages$' || fail "tam tldr landing missing location trail"
printf '%s\n' "$tldr_landing" | grep -q 'tam:prompt:tldr-open' || fail "tam tldr landing missing open prompt link"
printf '%s\n' "$tldr_landing" | grep -q 'tam:prompt:tldr-keyword' || fail "tam tldr landing missing keyword prompt link"
printf '%s\n' "$tldr_landing" | grep -q 'tam:tldr:list' || fail "tam tldr landing missing list link"

python3 - "$TAM" "$guide_fix" "$tldr_fix" <<'PYTLDR'
import fcntl, os, pty, select, shutil, struct, subprocess, sys, tempfile, termios, time
from pathlib import Path

tam, guide, tldr = sys.argv[1:]
env = {**os.environ, "TAM_KNOWLEDGE_DIR": guide, "TAM_TLDR_DIR": tldr,
       "TERM": "xterm-256color"}
def read(*args, overrides=None):
    return subprocess.check_output([tam, *args], text=True, env=overrides or env)

landing = read("show", "tam:tldr", "--pipe")
assert landing == read("tldr", "--pipe") == read("tldr"), landing
assert landing.index("TLDR stands") < landing.index("Open a tldr page"), landing
assert "tam:fold:" not in landing and "info:dir" in landing, landing
assert "C — cat\n" in landing and "G — git-commit to gzip" in landing, landing
assert "tam:tldr:list?letter=g" in landing and "tam:tldr:list?letter=a" not in landing, landing
assert "tam:tldr:list?letter=0" not in landing, landing
filtered = read("show", "tam:tldr:list?letter=c&platform=linux", "--pipe")
assert "tldr:linux/cat" in filtered and "tldr:common/cat" not in filtered, filtered
listing = read("tldr", "--list", "--pipe")
assert listing.index("Print and concatenate files (GNU coreutils).") < listing.index("Browse by letter: All"), listing

with tempfile.TemporaryDirectory() as tmp_tldr:
    tmp_root = Path(tmp_tldr)
    fixture_tar = tmp_root / "pages/common/tar.md"
    fixture_tar.parent.mkdir(parents=True)
    shutil.copyfile(Path(tldr) / "pages/common/tar.md", fixture_tar)
    tmp_env = {**env, "TAM_TLDR_DIR": tmp_tldr}
    missing = read("tldr", "--pipe", overrides=tmp_env)
    assert "index is unavailable" in missing and "tldr:tar" in missing, missing
    index = tmp_root / "index.tsv"
    index.write_text("name\tplatform\tsummary\n")
    empty = read("tldr", "--pipe", overrides=tmp_env)
    for result in (missing, empty):
        assert "tam:prompt:tldr-open" in result and "tam:tldr:list" not in result, result
    assert "index is empty" in empty, empty
    index.write_text(index.read_text() + "7z\tcommon\tArchive files\n" +
                     "".join(f"test{i:02}\tcommon\tFixture\n" for i in range(61)))
    numeric = read("tldr", "--pipe", overrides=tmp_env)
    assert "0–9 — 7z" in numeric and "tam:tldr:list?letter=0" in numeric, numeric
    assert "tldr:common/7z" in read("show", "tam:tldr:list?letter=0", "--pipe", overrides=tmp_env)
    page = read("show", "tam:tldr:list?letter=t&platform=common", "--pipe", overrides=tmp_env)
    next_page = "tam:tldr:list?letter=t&platform=common&offset=60"
    assert next_page in page and "tldr:common/test60" not in page, page
    assert "tldr:common/test60" in read("show", next_page, "--pipe", overrides=tmp_env)

master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 45, 100, 0, 0))
with subprocess.Popen([tam, "tldr"], stdin=slave, stdout=slave, stderr=slave, env=env) as proc:
    os.close(slave)
    def expect(marker):
        output = bytearray()
        deadline = time.monotonic() + 3
        while marker not in output:
            ready, _, _ = select.select([master], [], [], max(0, deadline - time.monotonic()))
            assert ready, output.decode(errors="replace")
            output.extend(os.read(master, 65536))
        return output
    try:
        closed = expect(b"[+] You may want to know...")
        assert b"TLDR stands" not in closed, closed
        os.write(master, b"r")
        expect(b"TLDR stands")
        os.write(master, b"a")
        expect(b"[+] You may want to know...")
        os.write(master, b"]]]]]]]f")
        expect(b"tldr index: G")
    finally:
        os.write(master, b"q")
        try:
            proc.wait(timeout=3)
        finally:
            if proc.poll() is None:
                proc.kill()
            os.close(master)
PYTLDR

tldr_tar=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr tar --pipe)
printf '%s\n' "$tldr_tar" | grep -q '^Guide > tldr pages > tar$' || fail "tam tldr tar missing location trail"
printf '%s\n' "$tldr_tar" | grep -Fq '[-C|--directory]' || fail "tam tldr tar missing both-form option [-C|--directory]"
printf '%s\n' "$tldr_tar" | grep -q 'tldr:gzip' || fail "tam tldr tar missing See also link to tldr:gzip"
printf '%s\n' "$tldr_tar" | grep -q 'tam:tldr' || fail "tam tldr tar missing link back to tam:tldr"
printf '%s\n' "$tldr_tar" | grep -q 'index.html' || fail "tam tldr tar missing link back to Guide index.html"

tldr_gc=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr git commit --pipe)
printf '%s\n' "$tldr_gc" | grep -q '^Guide > tldr pages > git-commit$' || fail "multi-word tam tldr git commit failed"
printf '%s\n' "$tldr_gc" | grep -Fq '[-a|--all]' || fail "git-commit missing [-a|--all]"
printf '%s\n' "$tldr_gc" | grep -Fq 'stash@{0}' || fail "git-commit nested braces {{stash@{0}}} failed"
printf '%s\n' "$tldr_gc" | grep -Fq '{{literal}}' || fail "git-commit escaped braces \{\{literal\}\} failed"

tldr_cat_l=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr cat --pipe)
printf '%s\n' "$tldr_cat_l" | grep -Fq 'cat (linux)' || fail "tam tldr cat did not prefer linux section"
printf '%s\n' "$tldr_cat_l" | grep -Fq 'tldr:common/cat' || fail "tam tldr cat missing alternate platform link"

tldr_cat_c=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr --platform common cat --pipe)
printf '%s\n' "$tldr_cat_c" | grep -Fq 'cat (common)' || fail "tam tldr --platform common cat failed"
printf '%s\n' "$tldr_cat_c" | grep -Fq 'tldr:linux/cat' || fail "tam tldr common/cat missing linux/cat link"

tldr_alias=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr ll --pipe)
printf '%s\n' "$tldr_alias" | grep -q 'tldr:ls' || fail "tam tldr alias page ll did not link to tldr:ls"

tldr_list=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr --list --pipe)
printf '%s\n' "$tldr_list" | grep -q '^Guide > tldr pages > tldr index$' || fail "tam tldr --list missing location trail"
printf '%s\n' "$tldr_list" | grep -q 'tldr:common/tar' || fail "tam tldr --list missing tar entry"

tldr_kw=$(TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr --search Archiving --pipe)
printf '%s\n' "$tldr_kw" | grep -q 'tldr:common/tar' || fail "tam tldr --search Archiving did not find tar"

show_tldr=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_TLDR_DIR="$tldr_fix" "$TAM" show tldr:tar --pipe)
printf '%s\n' "$show_tldr" | grep -q '^Guide > tldr pages > tar$' || fail "tam show tldr:tar failed"

show_tldr_idx=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_TLDR_DIR="$tldr_fix" "$TAM" show tam:tldr --pipe)
printf '%s\n' "$show_tldr_idx" | grep -q '^Guide > tldr pages$' || fail "tam show tam:tldr failed"

"$TAM" tldr --help | grep -q 'tam tldr - view concise command-example pages' || fail "tam tldr --help missing title"
set +e
TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr no-such-tldr-cmd >/dev/null 2>&1
rc_tldr_miss=$?
TAM_TLDR_DIR="$tldr_fix" "$TAM" tldr --bad-flag >/dev/null 2>&1
rc_tldr_flag=$?
set -e
[ "$rc_tldr_miss" -eq 1 ] || fail "expected exit 1 on missing tldr page, got $rc_tldr_miss"
[ "$rc_tldr_flag" -eq 2 ] || fail "expected exit 2 on invalid tldr flag, got $rc_tldr_flag"

pass "tam tldr subcommand, index discovery, option formatting, and hyperlinks"

# ----------------------------------------------------------------------------
# Native Arch Wiki Subsystem (tam archwiki)
# ----------------------------------------------------------------------------
aw_fix="$tmp/archwiki"
mkdir -p "$aw_fix"
cat >"$aw_fix/Arch_Linux.html" <<'EOF'
<!DOCTYPE html><html><head><title>Arch Linux - ArchWiki</title></head><body>
<nav id="mw-panel-toc"><button>Toggle</button>Sidebar TOC</nav>
<div id="mw-content-text" class="mw-body-content">
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr">
<p>Arch Linux uses <a href="../en/Pacman.html">pacman</a> and <a href="https://kernel.org/">Linux</a>.</p>
<p>See <a href="#Principles">Principles</a> and <a href="../Special:Categories.html">Categories</a>.</p>
</div></div>
<div id="catlinks">Category: About Arch</div>
</body></html>
EOF
mkdir -p "$aw_fix/Pacman"
cat >"$aw_fix/Pacman.html" <<'EOF'
<!DOCTYPE html><html><head><title>pacman - ArchWiki</title></head><body>
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr">
<p>The pacman package manager for <a href="../en/Arch_Linux.html#Principles">Arch Linux</a>,
<a href="../en/Pacman/Package_signing.html">signing</a>,
<a href="https://man.archlinux.org/man/tamtest.1">tamtest(1)</a>, and
<a href="https://man.archlinux.org/man/missing_man_xyz.8">missing(8)</a>.</p>
</div>
<div id="catlinks">Category: Package management</div>
</body></html>
EOF
cat >"$aw_fix/Pacman/Package_signing.html" <<'EOF'
<!DOCTYPE html><html><head><title>Pacman/Package signing - ArchWiki</title></head><body>
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr">
<p>Subpage for <a href="../../en/Pacman.html">pacman</a>.</p>
</div></body></html>
EOF
aw_man="$tmp/aw_man"
mkdir -p "$aw_man/man1"
printf '.TH TAMTEST 1\n.SH NAME\ntamtest \\- test\n' >"$aw_man/man1/tamtest.1"

[ -x "$root/bin/tam-archwiki" ] || fail "bin/tam-archwiki is missing or not executable"
aw_wrap=$(TAM_ARCHWIKI_DIR="$aw_fix" "$root/bin/tam-archwiki" Pacman --pipe)
printf '%s\n' "$aw_wrap" | grep -q 'pacman package manager' || fail "bin/tam-archwiki did not delegate to tam archwiki"

aw_landing=$(TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" archwiki --pipe)
printf '%s\n' "$aw_landing" | grep -q '^Guide > Arch Wiki$' || fail "tam archwiki landing missing location trail"
printf '%s\n' "$aw_landing" | grep -q 'tam:prompt:archwiki-open' || fail "tam archwiki landing missing open prompt link"
printf '%s\n' "$aw_landing" | grep -q 'tam:prompt:archwiki-keyword' || fail "tam archwiki landing missing keyword prompt link"
printf '%s\n' "$aw_landing" | grep -q 'tam:archwiki:list' || fail "tam archwiki landing missing list link"

aw_page=$(TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" archwiki Arch Linux --pipe)
printf '%s\n' "$aw_page" | grep -q '^Guide > Arch Wiki > Arch Linux$' || fail "tam archwiki Arch Linux missing location trail"
printf '%s\n' "$aw_page" | grep -q 'archwiki:Pacman' || fail "tam archwiki Arch Linux missing rewritten archwiki:Pacman link"
printf '%s\n' "$aw_page" | grep -q 'https://kernel.org/' || fail "tam archwiki Arch Linux missing external link"
if printf '%s\n' "$aw_page" | grep -q 'Sidebar TOC'; then
    fail "tam archwiki leaked sidebar TOC"
fi
if printf '%s\n' "$aw_page" | grep -q 'Category: About Arch'; then
    fail "tam archwiki leaked catlinks footer"
fi

aw_list=$(TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" archwiki --list --pipe)
printf '%s\n' "$aw_list" | grep -q '^Guide > Arch Wiki > Arch Wiki index$' || fail "tam archwiki --list missing location trail"
printf '%s\n' "$aw_list" | grep -q 'archwiki:Pacman' || fail "tam archwiki --list missing Pacman"
aw_page_line=$(printf '%s\n' "$aw_list" | grep -n '^- Pacman$' | head -1 | cut -d: -f1)
aw_bar_line=$(printf '%s\n' "$aw_list" | grep -n '^All A B C' | head -1 | cut -d: -f1)
[ -n "$aw_page_line" ] && [ -n "$aw_bar_line" ] && [ "$aw_page_line" -lt "$aw_bar_line" ] ||
    fail "tam archwiki --list A-Z bar must follow the page list"

aw_kw=$(TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" archwiki --search Pacman --pipe)
printf '%s\n' "$aw_kw" | grep -q 'archwiki:Pacman' || fail "tam archwiki --search Pacman failed"

show_aw=$(MANPATH="$aw_man" TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show archwiki:Pacman --pipe)
printf '%s\n' "$show_aw" | grep -q '^Guide > Arch Wiki > pacman$' || fail "tam show archwiki:Pacman failed"
printf '%s\n' "$show_aw" | grep -q 'man:tamtest(1)' || fail "tam archwiki failed to rewrite local man.archlinux.org link to man:"
printf '%s\n' "$show_aw" | grep -q 'https://man.archlinux.org/man/missing_man_xyz.8' || fail "tam archwiki failed to preserve remote link for missing man page"

show_aw_sub=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show archwiki:Pacman/Package_signing --pipe)
printf '%s\n' "$show_aw_sub" | grep -q 'Subpage for' || fail "tam show archwiki subpage failed"
printf '%s\n' "$show_aw_sub" | grep -q 'archwiki:Pacman' || fail "tam archwiki subpage ../../en/ link rewrite failed"

show_aw_broken=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show "tam:archwiki:broken?target=Missing_Page&from=Pacman" --pipe)
printf '%s\n' "$show_aw_broken" | grep -q 'Broken internal link:' || fail "tam:archwiki:broken missing message"
printf '%s\n' "$show_aw_broken" | grep -q 'archwiki:Pacman' || fail "tam:archwiki:broken missing return link"
printf '%s\n' "$show_aw_broken" | grep -q 'tam:archwiki:keyword?query=Missing%20Page' || fail "tam:archwiki:broken missing keyword search link"

show_aw_idx=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show tam:archwiki --pipe)
printf '%s\n' "$show_aw_idx" | grep -q '^Guide > Arch Wiki$' || fail "tam show tam:archwiki failed"

"$TAM" archwiki --help | grep -q 'tam archwiki - browse offline Arch Wiki documentation' || fail "tam archwiki --help missing title"
set +e
TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" archwiki No_Such_Arch_Wiki_Page >/dev/null 2>&1
rc_aw_miss=$?
TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" archwiki --bad-flag >/dev/null 2>&1
rc_aw_flag=$?
set -e
[ "$rc_aw_miss" -eq 1 ] || fail "expected exit 1 on missing archwiki page, got $rc_aw_miss"
[ "$rc_aw_flag" -eq 2 ] || fail "expected exit 2 on invalid archwiki flag, got $rc_aw_flag"

pass "tam archwiki subcommand, index discovery, HTML extraction, and hyperlinks"

# R1 step 1: breadcrumb/location href classification characterization
guide_fix="$root/tests/fixtures/guide"
loc_guide=$(TAM_KNOWLEDGE_DIR="$guide_fix" "$TAM" show welcome --pipe)
printf '%s\n' "$loc_guide" | grep -q '^Guide > .*Welcome' || fail "location: guide page"
loc_man=$(TAM_KNOWLEDGE_DIR="$guide_fix" "$TAM" show man:ls --pipe)
printf '%s\n' "$loc_man" | grep -q '^Guide > Man pages > ' || fail "location: man: page"
loc_tldr=$(TAM_KNOWLEDGE_DIR="$guide_fix" "$TAM" show tldr:tar --pipe)
printf '%s\n' "$loc_tldr" | grep -q '^Guide > tldr pages > tar$' || fail "location: tldr: page"
loc_tldr_view=$(TAM_KNOWLEDGE_DIR="$guide_fix" "$TAM" show tam:tldr:tar --pipe)
printf '%s\n' "$loc_tldr_view" | grep -q '^Guide > tldr pages > ' || fail "location: tam:tldr: page"
loc_tldr_landing=$(TAM_KNOWLEDGE_DIR="$guide_fix" "$TAM" show tam:tldr --pipe)
printf '%s\n' "$loc_tldr_landing" | grep -q '^Guide > tldr pages$' || fail "location: tam:tldr landing"
loc_aw=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show archwiki:Arch_Linux --pipe)
printf '%s\n' "$loc_aw" | grep -q '^Guide > Arch Wiki > Arch Linux$' || fail "location: archwiki: page"
loc_aw_view=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show tam:archwiki:Arch_Linux --pipe)
printf '%s\n' "$loc_aw_view" | grep -q '^Guide > Arch Wiki > ' || fail "location: tam:archwiki: page"
loc_aw_landing=$(TAM_KNOWLEDGE_DIR="$guide_fix" TAM_ARCHWIKI_DIR="$aw_fix" "$TAM" show tam:archwiki --pipe)
printf '%s\n' "$loc_aw_landing" | grep -q '^Guide > Arch Wiki$' || fail "location: tam:archwiki landing"
loc_info_dir=$(INFOPATH="$tmp/info-fixture" "$TAM" show info:dir --pipe)
printf '%s\n' "$loc_info_dir" | grep -q '^Guide > Info manuals$' || fail "location: info:dir"
loc_info_manual=$(INFOPATH="$tmp/info-fixture" "$TAM" show info:coreutils --pipe)
printf '%s\n' "$loc_info_manual" | grep -q '^Guide > Info manuals > coreutils$' || fail "location: info:manual"
loc_info_node=$(INFOPATH="$tmp/info-fixture" "$TAM" show "info:coreutils/head invocation" --pipe)
printf '%s\n' "$loc_info_node" | grep -q '^Guide > Info manuals > coreutils > coreutils: head invocation$' || fail "location: info:manual/node"
pass "R1 step 1 breadcrumb/location href classification characterization"

# Shell completion scripts verification (Tamlinux supports bash)
bash -n "$root/completions/bash/tam" || fail "bash completion syntax error"

# Test bash completion behavior
bash_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam "")
COMP_CWORD=1
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_test" | grep -q 'show' || fail "bash completion missing show subcommand"
printf '%s\n' "$bash_test" | grep -q 'info' || fail "bash completion missing info subcommand"
printf '%s\n' "$bash_test" | grep -q 'tldr' || fail "bash completion missing tldr subcommand"
printf '%s\n' "$bash_test" | grep -q 'archwiki' || fail "bash completion missing archwiki subcommand"
printf '%s\n' "$bash_test" | grep -q 'inspect' || fail "bash completion missing inspect subcommand"
printf '%s\n' "$bash_test" | grep -q 'check' || fail "bash completion missing check subcommand"
printf '%s\n' "$bash_test" | grep -q 'install' || fail "bash completion missing install subcommand"
printf '%s\n' "$bash_test" | grep -q 'search' || fail "bash completion missing search subcommand"
printf '%s\n' "$bash_test" | grep -q -- '--help' || fail "bash completion missing --help"
printf '%s\n' "$bash_test" | grep -q -- '--terse' || fail "bash completion missing --terse"
printf '%s\n' "$bash_test" | grep -q -- '--verbose' || fail "bash completion missing --verbose"

bash_install_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam install "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_install_test" | grep -q 'plan' || fail "bash completion missing install plan"
printf '%s\n' "$bash_install_test" | grep -q 'apply' || fail "bash completion missing install apply"
printf '%s\n' "$bash_install_test" | grep -q 'verify' || fail "bash completion missing install verify"

bash_inspect_flags=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam inspect "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_inspect_flags" | grep -q -- '--json' || fail "bash completion missing inspect --json"
printf '%s\n' "$bash_inspect_flags" | grep -q -- '--check' || fail "bash completion missing inspect --check"

bash_inspect_check_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam inspect --check "")
COMP_CWORD=3
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_inspect_check_test" | grep -q 'storage_btrfs' || fail "bash completion missing inspect --check storage_btrfs"
printf '%s\n' "$bash_inspect_check_test" | grep -q 'privilege_pkexec' || fail "bash completion missing inspect --check privilege_pkexec"

bash_check_tasks=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam check "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_check_tasks" | grep -q 'storage_root_space' || fail "bash completion missing check storage_root_space"
printf '%s\n' "$bash_check_tasks" | grep -q -- '--json' || fail "bash completion missing check --json"

bash_search_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam search "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_search_test" | grep -q -- '--json' || fail "bash completion missing search --json"
printf '%s\n' "$bash_search_test" | grep -q -- '--pipe' || fail "bash completion missing search --pipe"

bash_explain_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam explain "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_explain_test" | grep -q -- '--level' || fail "bash completion missing explain --level"

bash_whatis_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam whatis "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_whatis_test" | grep -q -- '--level' || fail "bash completion missing whatis --level"

bash_level_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam explain --level "")
COMP_CWORD=3
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_level_test" | grep -q 'all' || fail "bash completion missing level all"
printf '%s\n' "$bash_level_test" | grep -q 'novice' || fail "bash completion missing level novice"
printf '%s\n' "$bash_level_test" | grep -q 'learner' || fail "bash completion missing level learner"
printf '%s\n' "$bash_level_test" | # beginner removed || fail "bash completion missing level beginner"
printf '%s\n' "$bash_level_test" | # intermediate removed || fail "bash completion missing level intermediate"
printf '%s\n' "$bash_level_test" | grep -q 'expert' || fail "bash completion missing level expert"
printf '%s\n' "$bash_level_test" | grep -qx '0' || fail "bash completion missing level 0"
printf '%s\n' "$bash_level_test" | grep -qx '1' || fail "bash completion missing level 1"
printf '%s\n' "$bash_level_test" | grep -qx '2' || fail "bash completion missing level 2"
printf '%s\n' "$bash_level_test" | grep -qx '3' || fail "bash completion missing level 3"

bash_ask_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam ask "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_ask_test" | grep -q -- '--model' || fail "bash completion missing ask --model"
printf '%s\n' "$bash_ask_test" | grep -q -- '--server' || fail "bash completion missing ask --server"
printf '%s\n' "$bash_ask_test" | grep -q -- '--json' || fail "bash completion missing ask --json"
printf '%s\n' "$bash_ask_test" | grep -q -- '--pipe' || fail "bash completion missing ask --pipe"

bash_info_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam info "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_info_test" | grep -q 'coreutils' || fail "bash completion missing info coreutils"
printf '%s\n' "$bash_info_test" | grep -q 'bash' || fail "bash completion missing info bash"
printf '%s\n' "$bash_info_test" | grep -q -- '--pipe' || fail "bash completion missing info --pipe"

bash_tldr_test=$(bash -c '
source "'"$root"'/completions/bash/tam"
COMP_WORDS=(tam tldr "")
COMP_CWORD=2
_tam_completions
printf "%s\n" "${COMPREPLY[@]}"
')
printf '%s\n' "$bash_tldr_test" | grep -q 'tar' || fail "bash completion missing tldr tar"
printf '%s\n' "$bash_tldr_test" | grep -q -- '--list' || fail "bash completion missing tldr --list"
printf '%s\n' "$bash_tldr_test" | grep -q -- '--pipe' || fail "bash completion missing tldr --pipe"

pass "static bash shell auto-completion script"

# -----------------------------------------------------------------------------
# Milestone 9: Grounded ask surface, offline boundary, and non-interactive refusal
# -----------------------------------------------------------------------------
"$TAM" --help | grep -q 'tam ask' || fail "--help missing tam ask"

# Bare invocation missing question
set +e
ask_bare_err=$("$TAM" ask 2>&1)
ask_bare_rc=$?
set -e
[ "$ask_bare_rc" -eq 2 ] || fail "expected bare tam ask exit 2, got $ask_bare_rc"
echo "$ask_bare_err" | grep -q 'missing question' || fail "bare tam ask did not report missing question"

# tam ask --help
"$TAM" ask --help | grep -q 'Usage:' || fail "tam ask --help missing usage"
"$TAM" ask -h | grep -q 'Usage:' || fail "tam ask -h missing usage"

# Non-interactive refusal when server is unreachable (exit code 2)
set +e
ask_refusal_out=$("$TAM" ask --server http://127.0.0.1:59999 --pipe "what is a pipeline" 2>&1)
ask_refusal_code=$?
set -e
[ "$ask_refusal_code" -eq 2 ] || fail "expected exit 2 on unreachable server under --pipe, got $ask_refusal_code"
echo "$ask_refusal_out" | grep -q 'tam: ask requires a local model; run interactively to fetch or start Ollama' || fail "unexpected refusal message: $ask_refusal_out"

# The remaining checks talk to a running local Ollama server with the
# qwen2.5-coder:1.5b and llama3.2:1b models. Without a server they are skipped,
# visibly, instead of aborting the whole suite.
if [ "${TAM_TEST_SKIP_OLLAMA:-0}" = 1 ]; then
    pass "tam ask live-server checks explicitly skipped for source validation"
elif python3 -c 'import socket, sys; s = socket.socket(); s.settimeout(1); sys.exit(s.connect_ex(("127.0.0.1", 11434)))' 2>/dev/null; then
    # Grounding miss on unrelated topic
    ask_miss_out=$("$TAM" ask --server http://127.0.0.1:11434 "what is the capital of Mars")
    echo "$ask_miss_out" | grep -q 'Not found in Tamlinux guide.' || fail "missing 'Not found' in miss output"
    echo "$ask_miss_out" | grep -q 'Sources: (none)' || fail "missing 'Sources: (none)' in miss output"

    # Grounding miss with --json
    ask_json_miss=$("$TAM" ask --json --server http://127.0.0.1:11434 "what is the capital of Mars")
    echo "$ask_json_miss" | grep -q '"grounded": false' || fail "json miss missing grounded: false"
    echo "$ask_json_miss" | grep -q '"sources": \[\]' || fail "json miss missing empty sources array"

    # Live inference query with default model (qwen2.5-coder:1.5b)
    ask_live_out=$("$TAM" ask --pipe "what is a pipeline")
    echo "$ask_live_out" | grep -qi 'pipeline' || fail "live answer missing pipeline text"
    echo "$ask_live_out" | grep -qi 'Sources:' || fail "live answer missing Sources:"

    # Live query with --json asserts default qwen2.5-coder:1.5b
    ask_live_json=$("$TAM" ask --json --pipe "what is a pipeline")
    echo "$ask_live_json" | grep -q '"grounded": true' || fail "live json missing grounded: true"
    echo "$ask_live_json" | grep -q 'shell/pipelines.html' || fail "live json missing shell/pipelines.html source"
    echo "$ask_live_json" | grep -q 'qwen2.5-coder:1.5b' || fail "live json missing qwen2.5-coder:1.5b model"

    # Live query with explicit model override (--model llama3.2:1b)
    ask_llama_json=$("$TAM" ask --model llama3.2:1b --json --pipe "what is a pipeline")
    echo "$ask_llama_json" | grep -q 'llama3.2:1b' || fail "explicit model json missing llama3.2:1b model"

    # Reading question from stdin via '-'
    ask_stdin_out=$(echo "how do I view background jobs?" | "$TAM" ask --pipe -)
    echo "$ask_stdin_out" | grep -qi 'job' || fail "stdin answer missing job text"
    echo "$ask_stdin_out" | grep -qi 'Sources:' || fail "stdin answer missing Sources:"

    # Piped output has no escape sequences
    if "$TAM" ask --pipe "what is a pipeline" | grep -q "$esc"; then
        fail "piped ask output contains escape sequences"
    fi

    pass "tam ask grounded retrieval, local server client, and non-interactive refusal"
else
    pass "tam ask offline boundary and non-interactive refusal"
    printf 'skip - tam ask live-server checks (no Ollama at 127.0.0.1:11434)\n'
fi

# Shell sandbox disclosure, live cursor, virtual filesystem, and pipe rendering.
mkdir -p "$tmp/sb_guide"
cp -R "$root/tests/fixtures/guide/." "$tmp/sb_guide/"
cp "$root/tests/fixtures/sandbox.html" "$tmp/sb_guide/sandbox.html"
sb_pipe=$(TAM_KNOWLEDGE_DIR="$tmp/sb_guide" "$TAM" show page:sandbox.html --pipe)
printf '%s\n' "$sb_pipe" | grep -Fq '[-] Flags Practice' || fail "sandbox pipe missing title"
printf '%s\n' "$sb_pipe" | grep -Fq 'Practice commands in this sandbox' || fail "sandbox pipe missing simulation disclaimer"
printf '%s\n' "$sb_pipe" | grep -Fq '| Goals' || fail "sandbox pipe missing goals heading"
printf '%s\n' "$sb_pipe" | grep -Fq '[ ] List hidden files with ls -a' || fail "sandbox pipe missing goal"
pass "sandbox pipe shows the exercise"

if python3 -c 'import pty' >/dev/null 2>&1; then
    python3 - "$TAM" "page:sandbox.html" "$tmp/sb_guide" "$tmp" <<'PY' || fail "interactive sandbox PTY checks failed"
import fcntl, os, pty, re, select, struct, termios, time, sys

tam, page, guide_dir, tmp = sys.argv[1:5]

def strip_ansi(s):
    s = re.sub(r'\x1b\([A-Z0-9]', '', s)
    s = re.sub(r'\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)', '', s)
    return re.sub(r'\x1b\[[0-9;?]*[ -/]*[@-~]', '', s)

def read_frame(fd, timeout=3.0):
    buf = b''
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.15 if buf else 0.5)
        if ready:
            buf += os.read(fd, 8192)
        elif buf:
            break
    return buf.decode('utf-8', 'replace')

def cursor_position(frame):
    moves = re.findall(r'\x1b\[(\d+);(\d+)H', frame)
    assert moves, f"missing cursor position: {frame!r}"
    return tuple(map(int, moves[-1]))

def assert_input_focus(frame, prompt_column):
    row, col = cursor_position(frame)
    rendered_input = f'\x1b[{row};1H'
    assert rendered_input in frame, f"cursor is off the drawn input row: {frame!r}"
    prompt_row = frame.split(rendered_input)[-1].split(f'\x1b[{row};{col}H')[0]
    assert '\x1b[48;5;236m' in prompt_row, f"prompt has no attention tint: {prompt_row!r}"
    assert 'you@tamlinux:~ $ ' in strip_ansi(prompt_row), f"cursor is off prompt: {prompt_row!r}"
    assert col == prompt_column, (row, col, prompt_column)
    return row

pid, master = pty.fork()
if pid == 0:
    os.environ['TERM'] = 'xterm-256color'
    os.environ['TAM_KNOWLEDGE_DIR'] = guide_dir
    os.environ['XDG_CONFIG_HOME'] = tmp
    os.environ['XDG_STATE_HOME'] = tmp
    os.environ['XDG_DATA_HOME'] = tmp
    os.execv(tam, [tam, 'show', page])

fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 12, 90, 0, 0))
out = read_frame(master)
plain = strip_ansi(out)
closed = '[+] Sandbox: Flags Practice (-> to try)'
assert closed in plain, plain
assert 'Goals' not in plain and 'you@tamlinux:' not in plain, plain

# Navigate with the attention line, pass the sandbox, and return to open it.
os.write(master, b'\x1b[B' * 4)
out = read_frame(master)
assert '\x1b[3 q' not in out and '[-] Flags Practice' not in strip_ansi(out)
os.write(master, b'\x1b[B\x1b[A\r')
out = read_frame(master)
assert '[-] Flags Practice' in strip_ansi(out), strip_ansi(out)
assert '\x1b[3 q' in out and '\x1b[?12;25h' in out, repr(out)
prompt_col = len(' | you@tamlinux:~ $ ') + 1
opened_row = assert_input_focus(out, prompt_col)
border = re.search(rf'\x1b\[{opened_row + 1};1H(.*?)(?=\x1b\[\d+;\d+H)', out, re.S)
assert border and re.match(r' +\+-+\+', strip_ansi(border[1])), "sandbox bottom border is offscreen"
plain = strip_ansi(out)
assert "Playing in sandbox -- Esc to close" in plain
assert "Practice commands in this sandbox -- Esc to close" in plain
assert "Type a command, then press Return or Enter" in plain
assert "| Goals" in plain and "[ ] List hidden files with ls -a" in plain

fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 90, 0, 0))
opened_row = assert_input_focus(read_frame(master), prompt_col)

# Moving Left within input moves only the insertion point.
os.write(master, b'ls -a')
out = read_frame(master)
assert_input_focus(out, prompt_col + 5)
os.write(master, b'\x1b[D')
out = read_frame(master)
assert cursor_position(out) == (opened_row, prompt_col + 4)

# Running the command moves the attention line and cursor to the new prompt.
os.write(master, b'\r')
out = read_frame(master)
plain = strip_ansi(out)
assert '.bashrc' in plain and '[x] List hidden files with ls -a' in plain, plain
assert '38;5;81m' in out or ';81m' in out, "missing flag highlight color for -a"
assert '38;5;221m' in out or ';221m' in out, "missing command highlight color for ls"
assert assert_input_focus(out, prompt_col) > opened_row

# Mutating command stays in memory.
real_target = os.path.join(tmp, 'should_not_exist_on_disk')
os.write(master, f'touch {real_target}\r'.encode())
read_frame(master)
assert not os.path.exists(real_target), "sandbox touched the real filesystem!"

# Resize through a short viewport and keep the cursor on the active input.
fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 10, 36, 0, 0))
out = read_frame(master)
resized_row = assert_input_focus(out, prompt_col)
assert resized_row <= 7, "cursor landed below the content"
os.write(master, b'echo ' + b'x' * 48)
out = read_frame(master)
assert assert_input_focus(out, 33) == resized_row

fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 90, 0, 0))
read_frame(master)
os.write(master, b'\x15')

# Esc collapses and restores the title. Right Arrow reopens with progress.
os.write(master, b'\x1b')
out = read_frame(master)
assert closed in strip_ansi(out) and '\x1b[?25l' in out and '\x1b[2 q' in out, repr(out)
os.write(master, b'\x1b[C')
out = read_frame(master)
assert '[x] List hidden files with ls -a' in strip_ansi(out), strip_ansi(out)
assert_input_focus(out, prompt_col)
os.write(master, b'\x1b[D')
out = read_frame(master)
assert closed in strip_ansi(out) and '\x1b[?25l' in out and '\x1b[2 q' in out, repr(out)

os.write(master, b'q')
_, status = os.waitpid(pid, 0)
os.close(master)
assert os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0, f"pager exited with {status}"
PY
    pass "interactive sandbox PTY: disclosure, cursor position, resize, progress and VFS isolation"
fi

# Embedded tam:start action: suspends pager, runs built-in tam start in
# foreground, and resumes pager after Esc + Return.
mkdir -p "$tmp/start_guide"
cp -R "$root/tests/fixtures/guide/." "$tmp/start_guide/"
cat > "$tmp/start_guide/start.html" <<'HTML'
<!DOCTYPE html>
<html>
<head><title>Start Action</title><meta name="level" content="novice"></head>
<body>
<h1>Start Action</h1>
<p>Ready to <a href="tam:start">start using</a> your workstation?</p>
</body>
</html>
HTML

if python3 -c 'import pty' >/dev/null 2>&1; then
    python3 - "$TAM" "page:start.html" "$tmp/start_guide" "$tmp" "$root/data/start/menu.json" <<'PY' || fail "tam:start PTY checks failed"
import fcntl, os, pty, re, select, struct, termios, time, sys

tam, page, guide_dir, tmp, menu_json = sys.argv[1:6]

def strip_ansi(s):
    s = re.sub(r'\x1b\([A-Z0-9]', '', s)
    s = re.sub(r'\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)', '', s)
    return re.sub(r'\x1b\[[0-9;?]*[ -/]*[@-~]', '', s)

def read_until(fd, pat, timeout=3.0):
    buf = b''
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        r, _, _ = select.select([fd], [], [], 0.1)
        if fd in r:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
            if pat in strip_ansi(buf.decode('utf-8', 'replace')):
                break
    return buf.decode('utf-8', 'replace')

pid, master = pty.fork()
if pid == 0:
    os.environ['TERM'] = 'xterm-256color'
    os.environ['TAM_KNOWLEDGE_DIR'] = guide_dir
    os.environ['START_MENU'] = menu_json
    os.environ['XDG_CONFIG_HOME'] = tmp
    os.environ['XDG_STATE_HOME'] = tmp
    os.environ['XDG_DATA_HOME'] = tmp
    os.execv(tam, [tam, 'show', page])
fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 90, 0, 0))
out = read_until(master, 'Start Action')
assert 'Start Action' in strip_ansi(out), f"initial draw missing title: {strip_ansi(out)}"
os.write(master, b'\t')
out = read_until(master, '-> tam:start')
assert '-> tam:start' in strip_ansi(out), f"Tab did not select tam:start: {strip_ansi(out)}"
os.write(master, b'\r')
out = read_until(master, 'Start graphical desktop shell')
assert 'Start graphical desktop shell' in strip_ansi(out), f"tam start menu did not render: {strip_ansi(out)}"
os.write(master, b'\x1b')
out = read_until(master, 'Press any key to return to the guide...')
assert 'Press any key to return to the guide...' in strip_ansi(out), f"missing return prompt: {strip_ansi(out)}"
os.write(master, b'\r')
out = read_until(master, 'back from')
assert 'back from' in strip_ansi(out), f"expected return status, got: {strip_ansi(out)}"
os.write(master, b'q')
_, status = os.waitpid(pid, 0)
os.close(master)
assert os.WIFEXITED(status) and os.WEXITSTATUS(status) == 0, f"pager exited with {status}"
PY
    pass "tam:start PTY: suspends pager, runs built-in tam start, resumes pager"
fi

# B2: tam where must not claim nonexistent paths by prefix alone.
b2dir=$(mktemp -d "${TMPDIR:-/tmp}/tam-b2.XXXXXX")
mkdir -p "$b2dir/state/manifests" "$b2dir/bin"
cat > "$b2dir/state/active.json" <<'JSON'
{"current":"aaaaaaaaaaaaaaaaaaaaaaaa"}
JSON
cat > "$b2dir/state/manifests/aaaaaaaaaaaaaaaaaaaaaaaa.json" <<'JSON'
{"usr/share/doc/tamlinux/manifest-owned.txt":{"path":"usr/share/doc/tamlinux/manifest-owned.txt"}}
JSON
cat > "$b2dir/bin/pacman" <<'SH'
#!/bin/sh
if [ "$1" = "-Qo" ]; then
  echo "pacman-fixture $3"
  exit 0
fi
exit 1
SH
chmod +x "$b2dir/bin/pacman"
touch "$b2dir/unowned-child.txt"

# Missing child under a known cultivar directory must not be claimed.
if TAM_STATE_DIR="$b2dir/state" PATH="$b2dir/bin:$PATH" "$TAM" where /usr/share/doc/tamlinux/definitely-not-real-b2 >/tmp/tam-b2-missing.out 2>&1; then
    if grep -q 'owned by tamlinux' /tmp/tam-b2-missing.out; then
        fail "B2: missing child under cultivar dir claimed as owned"
    fi
else
    # Falling through to native lookup failure is acceptable; ownership claim is not.
    if grep -q 'owned by tamlinux' /tmp/tam-b2-missing.out; then
        fail "B2: missing child under cultivar dir claimed as owned"
    fi
fi
pass "B2: missing cultivar child is not claimed by prefix"

# Existing unowned child falls through to native package lookup fixture.
TAM_STATE_DIR="$b2dir/state" PATH="$b2dir/bin:$PATH" "$TAM" where "$b2dir/unowned-child.txt" >/tmp/tam-b2-unowned.out 2>&1 || true
grep -q 'pacman-fixture' /tmp/tam-b2-unowned.out || fail "B2: existing unowned child did not use native package lookup fixture"
if grep -q 'owned by tamlinux' /tmp/tam-b2-unowned.out; then
    fail "B2: existing unowned child claimed as owned by tamlinux"
fi
pass "B2: existing unowned child uses native package lookup"

# Known manifest member is owned by tamlinux.
TAM_STATE_DIR="$b2dir/state" PATH="$b2dir/bin:$PATH" "$TAM" where /usr/share/doc/tamlinux/manifest-owned.txt >/tmp/tam-b2-manifest.out 2>&1
grep -q 'owned by tamlinux' /tmp/tam-b2-manifest.out || fail "B2: known manifest member not reported as owned"
pass "B2: known manifest member is reported as owned"

rm -rf "$b2dir" /tmp/tam-b2-missing.out /tmp/tam-b2-unowned.out /tmp/tam-b2-manifest.out

# B3: tam:search address parsing must preserve query boundaries.
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --pipe 'tam:search?query=pipelines' >/tmp/tam-b3-base.out
TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --pipe 'tam:search?query=pipelines#details' >/tmp/tam-b3-frag.out
cmp -s /tmp/tam-b3-base.out /tmp/tam-b3-frag.out || fail "B3: fragment changed tam:search query"
pass "B3: fragment does not change tam:search query"

TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --pipe 'tam:search?query=https://example.invalid' >/tmp/tam-b3-url.out
grep -q 'Guide Search' /tmp/tam-b3-url.out || fail "B3: literal URL query misrouted"
pass "B3: literal URL query reaches Guide Search"

TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --pipe 'tam:search?query=https%3A%2F%2Fexample.invalid' >/tmp/tam-b3-urlenc.out
grep -q 'Guide Search' /tmp/tam-b3-urlenc.out || fail "B3: percent-encoded URL query misrouted"
pass "B3: percent-encoded URL query reaches Guide Search"

TAM_KNOWLEDGE_DIR="$root/tests/fixtures/guide" "$TAM" show --pipe 'tam:search?query=pipe%26line' >/tmp/tam-b3-encdelim.out
grep -q 'Results for pipe&line' /tmp/tam-b3-encdelim.out || fail "B3: encoded delimiter not preserved in query"
pass "B3: encoded delimiter preserved in tam:search query"

rm -f /tmp/tam-b3-base.out /tmp/tam-b3-frag.out /tmp/tam-b3-url.out /tmp/tam-b3-urlenc.out /tmp/tam-b3-encdelim.out

# B3 pager entry point: initial address with fragment reaches Guide Search.
TAM="$TAM" ROOT="$root" python3 - <<'PY'
import os, pty, re, select, signal, struct, fcntl, termios, time, sys
tam = os.environ['TAM']
root = os.environ['ROOT']
env = os.environ.copy()
env['TAM_KNOWLEDGE_DIR'] = os.path.join(root, 'tests/fixtures/guide')
env['TERM'] = 'xterm-256color'
master, slave = pty.openpty()
fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 80, 0, 0))
pid = os.fork()
if pid == 0:
    os.close(master)
    os.setsid()
    os.dup2(slave, 0); os.dup2(slave, 1); os.dup2(slave, 2)
    os.close(slave)
    os.execve(tam, [tam, 'show', 'tam:search?query=pipelines#details'], env)
os.close(slave)
buf = b''
deadline = time.time() + 3
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.1)
    if r:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        if b'Results for pipelines' in buf:
            break
try:
    os.write(master, b'q')
except OSError:
    pass
try:
    os.waitpid(pid, 0)
except ChildProcessError:
    pass
os.close(master)
text = buf.decode('utf-8', 'replace')
plain = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]|\x1b\([A-Za-z0-9]', '', text)
assert 'Results for pipelines' in plain, text
assert 'pipelines#details' not in plain, text
PY
pass "B3: pager entry point handles tam:search fragment"

printf 'All tam command tests passed.\n'

python3 -B -m unittest -q tests.test_library_discovery
