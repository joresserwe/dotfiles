Option Explicit

Dim distro, distroArg, shell, fso, tempDir, pausePath, logPath, rc
distro = "Ubuntu"
If WScript.Arguments.Count >= 2 And LCase(WScript.Arguments(0)) = "-distro" Then
  distro = WScript.Arguments(1)
ElseIf WScript.Arguments.Count >= 1 Then
  distro = WScript.Arguments(0)
End If
If InStr(distro, " ") > 0 Then
  distroArg = """" & distro & """"
Else
  distroArg = distro
End If

Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
tempDir = shell.ExpandEnvironmentStrings("%TEMP%")
pausePath = fso.BuildPath(tempDir, "wsl-keepalive.pause")
logPath = fso.BuildPath(tempDir, "wsl-keepalive.log")

Sub WriteLog(msg)
  On Error Resume Next
  Dim dt, ts, stream
  dt = Now
  ts = Year(dt) & "-" & Right("0" & Month(dt), 2) & "-" & Right("0" & Day(dt), 2) & " " & _
       Right("0" & Hour(dt), 2) & ":" & Right("0" & Minute(dt), 2) & ":" & Right("0" & Second(dt), 2)
  Set stream = fso.OpenTextFile(logPath, 8, True)
  If Err.Number = 0 Then
    stream.WriteLine ts & " " & msg
    stream.Close
  End If
  Err.Clear
End Sub

Function IsPaused()
  On Error Resume Next
  IsPaused = False
  If fso.FileExists(pausePath) Then
    Dim ageMin
    ageMin = DateDiff("n", fso.GetFile(pausePath).DateLastModified, Now)
    If Err.Number <> 0 Then
      Err.Clear
      Exit Function
    End If
    If ageMin < 75 Then
      IsPaused = True
    Else
      fso.DeleteFile pausePath, True
      Err.Clear
    End If
  End If
End Function

Do
  If IsPaused() Then
    WScript.Sleep 30000
  Else
    WriteLog "start " & distro
    On Error Resume Next
    rc = shell.Run("wsl.exe -d " & distroArg & " --exec sleep infinity", 0, True)
    If Err.Number <> 0 Then
      rc = -1
      Err.Clear
    End If
    On Error GoTo 0
    WriteLog "exit " & rc
    WScript.Sleep 5000
  End If
Loop
