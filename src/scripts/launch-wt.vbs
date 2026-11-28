Dim tool, target, fso, ps1, cmd, shell
If WScript.Arguments.Count < 1 Then WScript.Quit 1
tool = WScript.Arguments(0)
target = ""
If WScript.Arguments.Count >= 2 Then target = WScript.Arguments(1)

If Right(target, 1) = "\" Then target = target & "."
target = Replace(target, """", "")

Set fso = CreateObject("Scripting.FileSystemObject")
ps1 = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "launch-wt.ps1")
cmd = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & ps1 & """ -Tool " & tool & " -Target """ & target & """"

Set shell = CreateObject("WScript.Shell")
shell.Run cmd, 0, False
