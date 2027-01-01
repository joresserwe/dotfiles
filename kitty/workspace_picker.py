import os
import re
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path

from kitty.constants import cache_dir
from kitty.fast_data_types import wcswidth
from kitty.utils import which

DIM, RESET = "\033[38;2;127;132;156m", "\033[0m"
CLAUDE_LABELS = {"attention": "\033[31m● Needs input", "working": "\033[34m● Working", "done": "\033[32m● Done"}
APP_NAMES = {"codex": "Codex", "claude": "Claude", "nvim": "Neovim"}
FOOTER = "↩ open  / search  ⇥ tabs  ⌃O new  ⌃R rename  ⌃X close  ⌃Y preview"

UI = r"""
K='j,k,h,l,ㅓ,ㅏ,ㅗ,ㅣ,i,/,1,2,3,4,5,6,7,8,9'
page=${FZF_PROMPT%% *}
load() { printf %s "reload-sync(v=list l=$1; . \"\$D/ui\")+first"; }
go() { echo "rebind($K)+change-prompt($1 )+clear-query+$(load "$1")"; }
search() {
  printf %s "unbind($K)+change-prompt($page / )"
  [ "$page" = Tabs ] || printf %s "+$(load all)"
}
case $v in
  list) while [ ! -e "$D/$l" ]; do sleep 0.01; done; cat "$D/$l" ;;
  search) search ;;
  change) case $FZF_PROMPT in */*) ;; *) [ -z "$FZF_QUERY" ] || search ;; esac ;;
  sessions) go Sessions ;;
  tabs) go Tabs ;;
  switch) if [ "$page" = Tabs ]; then go Sessions; else go Tabs; fi ;;
  esc) case $FZF_PROMPT in */*) go "$page" ;; *) echo abort ;; esac ;;
  jump) [ "${FZF_MATCH_COUNT:-0}" -lt "$n" ] || echo "pos($n)+print(open)+accept" ;;
  create) if [ "${FZF_MATCH_COUNT:-0}" = 0 ]; then echo "become(printf '%s\nnew\n\n' {q})"; else echo "print(open)+accept"; fi ;;
  new) echo "become(printf '%s\nnew\n\n' {q})" ;;
  close)
    case $FZF_LIST_LABEL in
      *again*) echo "print(close)+accept" ;;
      *) [ "${FZF_MATCH_COUNT:-0}" = 0 ] || echo "change-list-label( Press ⌃X again to close )" ;;
    esac ;;
  preview) if [ -s "$P" ]; then : > "$P"; else echo 1 > "$P"; fi ;;
  show) if [ -f "$D/$i" ]; then cat "$D/$i"; else ls -p "$p"; fi ;;
esac
"""


def clean(text):
    return re.sub(r"[\x00-\x1f\x7f-\x9f]+", " ", text).strip()


def column(text, width):
    if wcswidth(text) > width:
        while wcswidth(text) > width - 1:
            text = text[:-1]
        text += "…"
    return text + " " * (width - wcswidth(text))


def app_name(tab):
    program = tab["program"].lstrip("-")
    return APP_NAMES.get(program, program)


def tab_title(tab):
    return tab["title"] or " · ".join(filter(None, (app_name(tab), Path(tab["directory"]).name)))


def session_rows(data):
    rows = []
    for name in data["names"]:
        if name == data["current"]:
            continue
        tabs = [tab for tab in data["tabs"] if tab["workspace"] == name]
        preview = []
        for tab in tabs:
            preview += [f"▸ {tab_title(tab)}  ·  {tab['directory']}", *("    " + line for line in tab["preview"][-4:]), ""]
        rows.append({"title": name, "detail": " · ".join(dict.fromkeys(map(app_name, tabs))),
                     "badge": f"{len(tabs)} tab" + "s" * (len(tabs) != 1), "preview": preview, "session": name,
                     "open": {"action": "switch", "name": name}, "close": {"action": "close-workspace", "name": name}})
    return rows


def saved_rows(data):
    return [{"title": name, "detail": "Closed, ↩ restores it", "badge": "saved", "preview": ["Closed session. ↩ restores it."],
             "open": {"action": "restore", "name": name}, "close": {"action": "delete", "name": name}}
            for name in data["saved"]]


def tab_rows(data):
    return [{"title": tab_title(tab), "detail": tab["directory"], "preview": tab["preview"], "session": tab["workspace"],
             "badge": " ".join(filter(None, (tab["workspace"], CLAUDE_LABELS.get(tab["claude"])))),
             "open": {"action": "tab", "name": tab["id"]}, "close": {"action": "close-tab", "name": tab["id"]}}
            for tab in data["tabs"]]


def folder_rows(cwd):
    paths = []
    if zoxide := which("zoxide"):
        try:
            listed = subprocess.run([zoxide, "query", "--list"], capture_output=True, text=True, timeout=1)
            paths = listed.stdout.splitlines()[:60]
        except (OSError, subprocess.SubprocessError):
            pass
    home = str(Path.home())
    try:
        with os.scandir(cwd or home) as entries:
            paths += sorted(e.path for e in entries if e.is_dir() and not e.name.startswith("."))[:60]
    except OSError:
        pass
    return [{"title": Path(path).name, "badge": "folder", "path": path,
             "detail": "~" + path[len(home):] if path == home or path.startswith(home + "/") else path,
             "open": {"action": "new", "name": Path(path).name, "path": path}}
            for path in dict.fromkeys(paths) if Path(path).name]


def write_rows(directory, name, rows, first, columns, numbered=True):
    inner = int(columns * 0.88) - 12
    badges = max((wcswidth(re.sub(r"\033\[\d+m", "", row["badge"])) for row in rows), default=0)
    title = max(10, min(30, (inner - badges) * 2 // 5))
    detail = max(8, min(60, inner - badges - title - 6))
    lines = []
    for position, row in enumerate(rows):
        key = str(first + position)
        if "preview" in row:
            (directory / key).write_text("\n".join(re.sub(r"[\x00-\x08\x0a-\x1f\x7f-\x9f]", "", line) for line in row["preview"]))
        number = str(position + 1) if numbered and position < 9 else " "
        lines.append(f"{key}\t{clean(row.get('path', ''))}\t{DIM}{number}{RESET} {column(clean(row['title']), title)}  "
                     f"{DIM}{column(clean(row['detail']), detail)}  {row['badge']}{RESET}\t{row.get('session', '')}\t{row['open']['action']}\n")
    partial = directory / (name + ".partial")
    partial.write_text("".join(lines))
    partial.rename(directory / name)


def fzf_base():
    return [which("fzf") or "fzf", "--print-query", "--layout=reverse", "--style=full", "--border=rounded", "--info=hidden",
            "--margin=30%,25%", "--color=pointer:#cba6f7,prompt:#cba6f7,border:#585b70"]


def ask(prompt, launch, done, items=(), value=""):
    directory = Path(tempfile.mkdtemp(prefix="kitty-picker-"))
    source, answer = directory / "items", directory / "answer"
    source.write_text("".join(item + "\n" for item in items))
    command = [*fzf_base(), "--pointer=▌", f"--prompt={prompt} ", f"--query={value}"]

    def finish(*_):
        try:
            lines = answer.read_text().split("\n") if answer.exists() else []
        finally:
            shutil.rmtree(directory, ignore_errors=True)
        reply = (lines[1] if len(lines) > 2 else "") if items else (lines[0].strip() if lines else "")
        if reply:
            done(reply)

    launch(["/bin/sh", "-c", f"export FZF_DEFAULT_OPTS= FZF_DEFAULT_OPTS_FILE=; "
            f"{shlex.join(command)} < {shlex.quote(str(source))} > {shlex.quote(str(answer))}"], finish)


def list_command(directory, page, index):
    preview = Path(cache_dir()) / "workspace-picker-preview"

    def ui(verb, action="transform"):
        return f'{action}:v={verb}; . "$D/ui"'

    binds = {
        "j,ㅓ": "down", "k,ㅏ": "up", "h,ㅗ,ctrl-b": ui("sessions"), "l,ㅣ,ctrl-w": ui("tabs"), "tab": ui("switch"),
        "/,i": ui("search"), "change": ui("change"), "esc": ui("esc"), "enter": ui("create"), "ctrl-o": ui("new"),
        "ctrl-r": "print(rename)+accept", "ctrl-x": ui("close"), "focus": "change-list-label()",
        "ctrl-y": "toggle-preview+" + ui("preview", "execute-silent"),
        "ctrl-d": "preview-half-page-down", "ctrl-u": "preview-half-page-up", "load": f"pos({index + 1})+unbind(load)",
        **{str(n): ui(f"jump n={n}") for n in range(1, 10)},
    }
    hidden = "" if preview.exists() and preview.stat().st_size else ",hidden"
    choose = [*fzf_base(), "--ansi", "--delimiter=\t", "--with-nth=3", "--tiebreak=begin,index", "--with-shell=/bin/sh -c",
              "--margin=12%,6%", "--pointer=▌", f"--prompt={page} ", "--ghost=type to find closed sessions and folders",
              f"--footer={FOOTER}", "--color=list-label:red,footer:#7f849c,pointer:#cba6f7,prompt:#cba6f7,border:#585b70",
              '--preview=v=show i={1} p={2}; . "$D/ui"', "--preview-window=down,45%,follow" + hidden,
              *(f"--bind={keys}:{action}" for keys, action in binds.items())]
    exports = {"D": directory, "P": preview, "FZF_DEFAULT_OPTS": "", "FZF_DEFAULT_OPTS_FILE": ""}
    return ["/bin/sh", "-c", f"""
export {shlex.join(f"{key}={value}" for key, value in exports.items())}
{shlex.join(choose)} < "$D/{page}" > "$D/picked"
{{ read -r query; read -r verb; IFS= read -r row; }} < "$D/picked"
session=$(printf %s "$row" | cut -f4)
case $verb in
  new) [ -n "$query" ] || {shlex.join(fzf_base())} --prompt="New session " < /dev/null > "$D/name" ;;
  rename)
    hint=
    [ "$(printf %s "$row" | cut -f5)" != tab ] || hint="An open session: moves only this tab"
    [ -z "$session" ] || {shlex.join(fzf_base())} --footer="$hint" --prompt="Rename $session to " --query="$session" < /dev/null > "$D/name" ;;
esac
[ $? != 130 ] || : > "$D/name"
"""]


def picked(directory, rows):
    try:
        query, verb, line = (directory / "picked").read_text().split("\n")[:3]
    except (OSError, ValueError):
        return None
    asked = directory / "name"
    name = asked.read_text().split("\n")[0].strip() if asked.exists() else query.strip()
    if verb == "new":
        return {"action": "new", "name": name} if name else None
    if "\t" not in line:
        return None
    row = rows[int(line.split("\t")[0])]
    if verb == "rename":
        source = row.get("session")
        tab = row["open"]["name"] if row["open"]["action"] == "tab" else None
        return {"action": "rename", "name": name, "source": source, "tab": tab} if source and name else None
    if verb == "close":
        page = "Tabs" if row["open"]["action"] == "tab" else "Sessions"
        return {**row["close"], "page": page} if "close" in row else None
    return row["open"]


def pick(data, columns, launch, done):
    directory = Path(tempfile.mkdtemp(prefix="kitty-picker-"))
    sessions, tabs = session_rows(data), tab_rows(data)
    write_rows(directory, "Sessions", sessions, 0, columns)
    write_rows(directory, "Tabs", tabs, len(sessions), columns)
    (directory / "ui").write_text(UI)
    rows = sessions + tabs

    def finish(*_):
        try:
            result = picked(directory, rows)
        finally:
            shutil.rmtree(directory, ignore_errors=True)
        if result:
            done(result)

    launch(list_command(directory, data["page"] or "Sessions", data["index"]), finish)
    found = sessions + saved_rows(data) + folder_rows(data["cwd"])
    write_rows(directory, "all", found, len(rows), columns, numbered=False)
    rows += found
