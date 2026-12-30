@ECHO OFF
REM Saves the DF folder in DF_PATH.txt: the folder given as an argument, or else the one picked in a dialog.
SETLOCAL
REM Passed on as a variable: in a quoted argument, a backslash at the end of the path would escape the closing quote.
REM Set without quotes, since the path can have its own, as in "C:\Program Files"\DF. The command below removes them.
REM An "&" outside quotes cuts the path short. Then the "*" is missing at the end, and the command refuses the path.
SET DF_FOLDER=%*
IF DEFINED DF_FOLDER SET DF_FOLDER=%**
REM DF_PATH.txt gets the console's encoding, which SET /P reads it with, and forward slashes, so that "C:\" does not
REM escape the closing quote in the cmake command of the generate scripts.
powershell -NoProfile -Command ^
    "$ErrorActionPreference = 'Stop';" ^
    "if ($env:DF_FOLDER -match '[^*]$') { throw 'Put quotes around the folder.' }" ^
    "$path = $env:DF_FOLDER -replace '\x22|^ +| *\*$';" ^
    "if (-not $path) { $path = (New-Object -ComObject Shell.Application).BrowseForFolder(0, 'Select your DF folder', 1).Self.Path }" ^
    "elseif ((Get-Item -Force -LiteralPath $path -ErrorAction Ignore) -is [IO.DirectoryInfo]) { $path = Convert-Path -LiteralPath $path }" ^
    "else { throw 'Not a folder: ' + $path }" ^
    "if ($path) {" ^
    "    $line = $path.Replace('\', '/') + [Environment]::NewLine;" ^
    "    $bytes = [Console]::OutputEncoding.GetBytes($line);" ^
    "    if (-not [Console]::OutputEncoding.GetString($bytes).Equals($line)) { throw 'The console code page cannot show this path: ' + $path }" ^
    "    [IO.File]::WriteAllBytes('DF_PATH.txt', $bytes)" ^
    "} elseif (Test-Path DF_PATH.txt) { Remove-Item -Force DF_PATH.txt }"
REM Keeps the error readable when this window was opened by a double click.
IF ERRORLEVEL 1 IF NOT DEFINED DF_FOLDER PAUSE
REM Makes "set_df_path.bat && ..." stop after an error: without CALL, && only looks at the last command in this file.
cmd /c exit %ERRORLEVEL%
