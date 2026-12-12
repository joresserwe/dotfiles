#Requires AutoHotkey v2.0
#NoTrayIcon

if A_Args.Length < 1 || A_Args[1] = ""
    ExitApp(1)

target := A_Args[1]
dir := DirExist(target) ? target : ""
if dir = "" {
    SplitPath(RTrim(target, "\/"), , &parent)
    if parent ~= "^[A-Za-z]:$"
        parent .= "\"
    if parent != "" && DirExist(parent)
        dir := parent
}
if dir = ""
    ExitApp(1)

f := FileOpen(A_Temp "\open-yazi-target.txt", "w", "UTF-8-RAW")
f.Write(dir)
f.Close()

wt := EnvGet("LOCALAPPDATA") "\Microsoft\WindowsApps\wt.exe"
Run('"' wt '" -w new -f nt -p Terminal wsl.exe -d Ubuntu --cd ~ -e .local/bin/yazi-target')
