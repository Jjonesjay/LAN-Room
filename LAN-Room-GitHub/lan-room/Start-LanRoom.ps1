<#
.SYNOPSIS
    Starts LAN Room, an educational browser-based PowerShell chat server.
.DESCRIPTION
    Hosts a shared-password chat for a small trusted network. By default, only
    the local computer is served. Use -EnableLan deliberately for LAN access.
    HTTP and local data are not encrypted. Do not expose this to the internet.
.PARAMETER Port
    Listening port. Default: 8090.
.PARAMETER EnableLan
    Explicitly enables wildcard HTTP listening for trusted LAN access.
.EXAMPLE
    .\Start-LanRoom.ps1
.EXAMPLE
    .\Start-LanRoom.ps1 -EnableLan -Port 8090
.NOTES
    Public demonstration edition. Windows PowerShell 5.1 or later.
    Passwords are prompted at launch and are not stored by the application.
#>
[CmdletBinding()]
param(
    [ValidateRange(1024,65535)][int]$Port = 8090,
    [switch]$EnableLan
)
$ErrorActionPreference = "Stop"

function Read-LaunchPassword([string]$Prompt) {
    $secure = Read-Host $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $value = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr); $secure.Dispose() }
    if ($value.Length -lt 12) { throw "Choose a password of at least 12 characters." }
    return $value
}
$ServerPassword = Read-LaunchPassword "Choose a new chat password"
$AdminPassword = Read-LaunchPassword "Choose a different administrator password"
if ($ServerPassword -ceq $AdminPassword) { throw "Use different passwords." }
$MaxFileBytes = 25MB
$MaxMessageChars = 8000
$MaxMessages = 1000
$DataFolder = Join-Path $PSScriptRoot "data"
$MessagesFile = Join-Path $DataFolder "messages.json"
$FilesFile = Join-Path $DataFolder "files.json"
$RoomsFile = Join-Path $DataFolder "rooms.json"
$ServerStart = Get-Date

New-Item -ItemType Directory -Force -Path $DataFolder | Out-Null

# ----- Persistent state -----
$messages = New-Object System.Collections.ArrayList
$files = New-Object System.Collections.ArrayList
$rooms = New-Object System.Collections.ArrayList
$users = @{}
$typing = @{}
$sessions = @{}
$adminSessions = @{}

function Load-JsonArray($Path) {
    if (-not (Test-Path $Path)) { return @() }
    try {
        $raw = Get-Content $Path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $data = $raw | ConvertFrom-Json
        if ($null -eq $data) { return @() }
        if ($data -is [array]) { return @($data) }
        return @($data)
    } catch {
        return @()
    }
}

foreach ($m in (Load-JsonArray $MessagesFile)) { [void]$messages.Add($m) }
foreach ($f in (Load-JsonArray $FilesFile)) { [void]$files.Add($f) }
foreach ($r in (Load-JsonArray $RoomsFile)) { [void]$rooms.Add($r) }

if ($rooms.Count -eq 0) {
    [void]$rooms.Add([PSCustomObject]@{name="General";created=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")})
    [void]$rooms.Add([PSCustomObject]@{name="Projects";created=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")})
    [void]$rooms.Add([PSCustomObject]@{name="Files";created=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")})
}

function Save-State {
    try { ConvertTo-Json -InputObject @($messages) -Depth 10 | Set-Content $MessagesFile -Encoding UTF8 } catch {}
    try { ConvertTo-Json -InputObject @($files) -Depth 10 | Set-Content $FilesFile -Encoding UTF8 } catch {}
    try { ConvertTo-Json -InputObject @($rooms) -Depth 10 | Set-Content $RoomsFile -Encoding UTF8 } catch {}
}

function Size-Text([long]$Bytes) {
    if ($Bytes -lt 1KB) { return "$Bytes B" }
    if ($Bytes -lt 1MB) { return ("{0:N1} KB" -f ($Bytes/1KB)) }
    if ($Bytes -lt 1GB) { return ("{0:N1} MB" -f ($Bytes/1MB)) }
    return ("{0:N2} GB" -f ($Bytes/1GB))
}

function Clean-Name($Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return "file" }
    $Name = [IO.Path]::GetFileName($Name)
    foreach ($char in [IO.Path]::GetInvalidFileNameChars()) {
        $Name = $Name.Replace([string]$char,"_")
    }
    if ($Name.Length -gt 150) { $Name = $Name.Substring(0,150) }
    if ([string]::IsNullOrWhiteSpace($Name)) { return "file" }
    return $Name
}

function Clean-User($Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return "Anonymous" }
    $Name = [string]$Name
    if ($Name.Length -gt 40) { $Name = $Name.Substring(0,40) }
    return $Name.Trim()
}

function Clean-Room($Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) { return "General" }
    $Name = ([string]$Name).Trim()
    $Name = $Name -replace '[^\w\- ]',''
    if ($Name.Length -gt 32) { $Name=$Name.Substring(0,32) }
    if ([string]::IsNullOrWhiteSpace($Name)) { return "General" }
    return $Name
}

function Add-Message($Name,$Text,$Type="message",$Room="General",$FileId="",$ReplyTo="") {
    [void]$messages.Add([PSCustomObject]@{
        id=[guid]::NewGuid().ToString()
        name=(Clean-User $Name)
        text=$Text
        type=$Type
        room=(Clean-Room $Room)
        fileId=$FileId
        replyTo=$ReplyTo
        time=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        edited=$false
    })
    while ($messages.Count -gt $MaxMessages) { $messages.RemoveAt(0) }
}

function Send-Json($Response,$Object,$Status=200) {
    $json = ConvertTo-Json -InputObject $Object -Depth 12 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $Response.StatusCode=$Status
    $Response.ContentType="application/json; charset=utf-8"
    $Response.ContentLength64=$bytes.Length
    $Response.Headers["Cache-Control"]="no-store"
    $Response.Headers["X-Content-Type-Options"]="nosniff"
    $Response.OutputStream.Write($bytes,0,$bytes.Length)
    $Response.Close()
}

function Send-Bytes($Response,[byte[]]$Bytes,$Type="application/octet-stream",$Status=200,$Disposition="") {
    $Response.StatusCode=$Status
    $Response.ContentType=$Type
    $Response.ContentLength64=$Bytes.Length
    $Response.Headers["Cache-Control"]="no-store"
    $Response.Headers["X-Content-Type-Options"]="nosniff"
    if ($Disposition) { $Response.Headers["Content-Disposition"]=$Disposition }
    if ($Bytes.Length -gt 0) { $Response.OutputStream.Write($Bytes,0,$Bytes.Length) }
    $Response.Close()
}

function Read-Body($Request) {
    $buffer = New-Object byte[] 4096
    $stream = New-Object IO.MemoryStream
    try {
        while (($count = $Request.InputStream.Read($buffer,0,$buffer.Length)) -gt 0) {
            if ($stream.Length + $count -gt 256KB) { throw "JSON request exceeds 256 KB." }
            $stream.Write($buffer,0,$count)
        }
        return [Text.Encoding]::UTF8.GetString($stream.ToArray())
    } finally { $stream.Dispose() }
}

function Get-BodyJson($Request) {
    $body=Read-Body $Request
    if ([string]::IsNullOrWhiteSpace($body)) { throw "Empty request." }
    return ($body | ConvertFrom-Json)
}

function New-Token {
    return [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
}

function Get-CookieValue($Request,$Name) {
    try {
        $cookie=$Request.Cookies[$Name]
        if($null -ne $cookie){ return [string]$cookie.Value }
    } catch {}
    return ""
}

function Is-Authenticated($Request) {
    $token=Get-CookieValue $Request "LANROOM_SESSION"
    if ([string]::IsNullOrWhiteSpace($token) -or -not $sessions.ContainsKey($token)) { return $false }
    if (((Get-Date) - $sessions[$token].created).TotalHours -ge 8) { $sessions.Remove($token); return $false }
    return $true
}

function Is-Admin($Request) {
    $token=Get-CookieValue $Request "LANROOM_ADMIN"
    if (-not (Is-Authenticated $Request)) { return $false }
    if ([string]::IsNullOrWhiteSpace($token) -or -not $adminSessions.ContainsKey($token)) { return $false }
    $regular = Get-CookieValue $Request "LANROOM_SESSION"
    return ($adminSessions[$token].session -ceq $regular)
}

function Require-Auth($Request,$Response) {
    if(Is-Authenticated $Request){ return $true }
    Send-Json $Response @{ok=$false;error="Login required."} 401
    return $false
}

function Require-Admin($Request,$Response) {
    if((Is-Authenticated $Request) -and (Is-Admin $Request)){ return $true }
    Send-Json $Response @{ok=$false;error="Administrator login required."} 403
    return $false
}

function Upload-File($Request,$Response) {
    if ($Request.ContentLength64 -lt 0) {
        Send-Json $Response @{ok=$false;error="Upload size could not be determined."} 411
        return
    }
    if ($Request.ContentLength64 -gt $MaxFileBytes) {
        Send-Json $Response @{ok=$false;error="File is larger than 25 MB."} 413
        return
    }

    $sender=Clean-User $Request.Headers["X-Chat-Name"]
    $room=Clean-Room $Request.Headers["X-Chat-Room"]
    $name=Clean-Name $Request.Headers["X-File-Name"]
    $mime=[string]$Request.Headers["X-File-Type"]
    if ([string]::IsNullOrWhiteSpace($mime)) { $mime="application/octet-stream" }

    $id=[guid]::NewGuid().ToString()
    $stored="$id.bin"
    $path=Join-Path $DataFolder $stored
    $input=$Request.InputStream
    $output=$null

    try {
        $output=New-Object IO.FileStream($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $buffer=New-Object byte[] (64KB)
        $total=0L

        while (($read=$input.Read($buffer,0,$buffer.Length)) -gt 0) {
            $total += $read
            if ($total -gt $MaxFileBytes) { throw "File is larger than 25 MB." }
            $output.Write($buffer,0,$read)
        }

        $output.Close();$output=$null

        [void]$files.Add([PSCustomObject]@{
            id=$id;name=$name;stored=$stored;size=$total
            sizeText=(Size-Text $total);type=$mime;sender=$sender;room=$room
            time=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        })

        Add-Message $sender "sent a file: $name" "file" $room $id ""
        Save-State
        Send-Json $Response @{ok=$true;id=$id;name=$name;size=$total;sizeText=(Size-Text $total)}
    }
    catch {
        if ($null -ne $output) { try {$output.Close()}catch{} }
        if (Test-Path $path) { Remove-Item $path -Force -ErrorAction SilentlyContinue }
        Send-Json $Response @{ok=$false;error="The request could not be completed."} 500
    }
    finally { try {$input.Close()}catch{} }
}

function Download-File($Request,$Response) {
    $id=$Request.QueryString["id"]
    $file=$files | Where-Object {$_.id -eq $id} | Select-Object -First 1
    if ($null -eq $file) { Send-Json $Response @{ok=$false;error="File not found."} 404;return }

    $path=Join-Path $DataFolder $file.stored
    if (-not (Test-Path $path)) { Send-Json $Response @{ok=$false;error="File is missing."} 404;return }

    try {
        $bytes=[IO.File]::ReadAllBytes($path)
        $safe=$file.name.Replace('"','')
        Send-Bytes $Response $bytes "application/octet-stream" 200 "attachment; filename=`"$safe`""
    } catch { Send-Json $Response @{ok=$false;error="Could not read file."} 500 }
}

function Preview-Text($Request,$Response) {
    $id=$Request.QueryString["id"]
    $file=$files | Where-Object {$_.id -eq $id} | Select-Object -First 1
    if ($null -eq $file) { Send-Json $Response @{ok=$false;error="File not found."} 404;return }

    $ext=[IO.Path]::GetExtension($file.name).ToLower()
    $allowed=@(".txt",".log",".csv",".json",".xml",".html",".htm",".css",".js",".ps1",".bat",".cmd",".py",".md")
    if ($allowed -notcontains $ext) {
        Send-Json $Response @{ok=$false;error="Text preview is not available for this file type."} 400
        return
    }

    $path=Join-Path $DataFolder $file.stored
    try {
        $text=[IO.File]::ReadAllText($path)
        if ($text.Length -gt 500000) { $text=$text.Substring(0,500000)+"`r`n`r`n[Preview truncated at 500,000 characters.]" }
        $page=@"
<!doctype html><html><head><meta charset="utf-8"><title>Preview - $([System.Net.WebUtility]::HtmlEncode($file.name))</title>
<style>body{margin:0;background:#090d13;color:#edf3fb;font-family:Segoe UI,Arial;padding:20px}h2{font-size:18px}pre{white-space:pre-wrap;word-break:break-word;background:#111923;border:1px solid #2b3a4d;border-radius:10px;padding:16px;overflow:auto}</style></head>
<body><h2>File: $([System.Net.WebUtility]::HtmlEncode($file.name))</h2><pre>$([System.Net.WebUtility]::HtmlEncode($text))</pre></body></html>
"@
        Send-Bytes $Response ([Text.Encoding]::UTF8.GetBytes($page)) "text/html; charset=utf-8"
    } catch { Send-Json $Response @{ok=$false;error="Could not preview file."} 500 }
}


# ----- Web UI -----
$html = @'
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>LAN Room</title>
<style>
:root{--bg:#080c12;--panel:#101721;--panel2:#141e2a;--line:#283649;--text:#eef4fb;--muted:#8e9caf;--blue:#0d9488;--green:#48dc7a;--red:#ef6262;--purple:#2563eb}
*{box-sizing:border-box}
html,body{height:100%;margin:0}
body{background:radial-gradient(circle at 55% -20%,#1b2940 0,#0b1018 38%,#070a0f 100%);color:var(--text);font-family:Segoe UI,Arial,sans-serif;overflow:hidden}
button,input,textarea,select{font:inherit}
button{border:1px solid #33435a;background:#182332;color:#eaf1f8;border-radius:8px;padding:9px 12px;cursor:pointer}
button:hover{background:#243349}
input,textarea,select{background:#0b1119;color:#eef4fb;border:1px solid #2c3b4f;border-radius:8px;padding:9px}
.app{height:100vh;display:grid;grid-template-columns:245px minmax(0,1fr) 275px;gap:12px;padding:12px}
.panel{background:rgba(13,19,28,.92);border:1px solid var(--line);border-radius:13px;box-shadow:0 12px 35px rgba(0,0,0,.24);min-height:0}
.left{padding:15px;overflow:auto}.brand{font-size:20px;font-weight:700}.sub{font-size:12px;color:var(--muted);margin-top:2px}
.section{border-top:1px solid var(--line);margin-top:14px;padding-top:14px}.section h3{font-size:12px;color:#76a9ff;margin:0 0 9px;text-transform:uppercase;letter-spacing:.7px}
.stat{display:flex;justify-content:space-between;padding:4px 0;font-size:12px;color:#b6c0cd}.room{padding:9px;border-radius:8px;cursor:pointer;color:#cbd5e1}.room:hover,.room.active{background:#1b2839;color:#fff}.online-dot{color:var(--green)}
.center{display:flex;flex-direction:column;min-width:0;min-height:0}
.topbar{height:58px;flex:0 0 auto;display:flex;align-items:center;padding:0 15px;gap:10px}.room-title{font-size:17px;font-weight:700;margin-right:auto}.topbar input{width:220px}
.messages{flex:1;min-height:0;overflow:auto;padding:15px 18px}
.msg{max-width:min(820px,88%);margin:0 0 12px;padding:10px 12px;background:linear-gradient(180deg,#151f2b,#111923);border:1px solid #29374a;border-radius:12px;box-shadow:0 5px 18px rgba(0,0,0,.14)}
.meta{display:flex;gap:9px;align-items:center;font-size:11px;color:var(--muted);margin-bottom:5px}.who{font-weight:700;color:#e5edfa}.edited{font-size:10px}
.body{white-space:pre-wrap;word-break:break-word;line-height:1.45}.code{background:#080d14;border:1px solid #29384b;border-radius:9px;padding:12px;overflow:auto;font-family:Consolas,monospace;font-size:13px}
.quote{border-left:3px solid #5777a5;padding:6px 9px;margin-bottom:7px;color:#9eacc0;background:#0d141d;border-radius:5px;font-size:12px}
.msg-actions{display:flex;gap:6px;margin-top:7px;opacity:.8}.msg-actions button{font-size:11px;padding:4px 7px}
.reacts{display:flex;gap:5px;margin-top:6px}.react{padding:3px 7px;font-size:11px;border-radius:12px;background:#172334}
.file-card{margin-top:7px;padding:10px;background:#101924;border:1px solid #2c3b4e;border-radius:9px}.file-name{font-weight:700;word-break:break-all}.file-meta{font-size:11px;color:var(--muted);margin:4px 0 8px}.preview-img{max-width:100%;max-height:280px;border-radius:7px;margin-top:8px}
.composer{flex:0 0 auto;padding:10px;border-top:1px solid var(--line);display:flex;gap:8px;align-items:flex-end}.composer textarea{flex:1;min-height:65px;max-height:180px;resize:vertical}.send{background:linear-gradient(135deg,var(--blue),var(--purple));border:0;font-weight:700}.reply{display:none;margin:8px 10px 0;padding:8px;border-left:3px solid var(--blue);background:#111a25;border-radius:7px;font-size:12px;color:#cbd5e1}
.right{padding:15px;overflow:auto}.searchbox{width:100%;margin-bottom:12px}.user{display:flex;align-items:center;gap:8px;padding:8px;border-radius:8px}.avatar{width:30px;height:30px;border-radius:50%;display:grid;place-items:center;background:#1c304b;border:1px solid #385a84}.small{font-size:11px;color:var(--muted)}.file-item{padding:9px;border:1px solid #29384a;border-radius:8px;margin-bottom:7px;background:#111923}.file-item strong{display:block;word-break:break-all;font-size:12px}
.admin{display:none}.admin.show{display:block}.danger{background:#382024;border-color:#71333b}.progress{display:none;margin:0 10px 8px}.progressbar{width:100%}
.modal{display:none;position:fixed;inset:0;background:rgba(0,0,0,.65);z-index:50;place-items:center}.login-screen{position:fixed;inset:0;background:radial-gradient(circle at 50% 20%,#18263a 0,#080c12 55%,#05070b 100%);z-index:100;display:grid;place-items:center}.login-box{width:min(420px,92vw);padding:28px;background:#101721;border:1px solid #33435a;border-radius:16px;box-shadow:0 20px 60px rgba(0,0,0,.45)}.login-box h1{margin:0 0 6px;font-size:25px}.login-box p{color:var(--muted);font-size:13px;margin:0 0 18px}.login-box input{width:100%;margin-bottom:10px}.login-box button{width:100%}.login-error{min-height:18px;color:#ff7b7b;font-size:12px;margin:8px 0}.modal.show{display:grid}.modalbox{width:min(650px,92vw);max-height:85vh;overflow:auto;background:#101721;border:1px solid #33435a;border-radius:13px;padding:18px}.modalbox h2{margin-top:0}
@media(max-width:1050px){.app{grid-template-columns:205px minmax(0,1fr)}.right{display:none}}
@media(max-width:700px){.app{grid-template-columns:1fr;grid-template-rows:minmax(130px,32vh) minmax(0,1fr);padding:5px}.left{display:block;overflow:auto}.topbar input{width:105px}.msg{max-width:96%}}
</style>
</head>
<body>
<div id="loginScreen" class="login-screen">
  <form class="login-box" id="loginForm" autocomplete="off">
    <h1>LAN ROOM</h1>
    <p>Enter the shared server password to continue.</p>
    <input id="loginPassword" type="password" autocomplete="off" autocapitalize="off" spellcheck="false" placeholder="Server password" autofocus>
    <div id="loginError" class="login-error"></div>
    <button id="loginButton" type="submit">Log In</button>
  </form>
</div>
<div class="app" id="app" style="display:none">
  <aside class="panel left">
    <div class="brand">LAN ROOM</div><div class="sub">Trusted-network workspace</div>
    <div class="section">
      <h3>Server</h3>
      <div class="stat"><span>Status</span><span id="serverStatus" class="online-dot">Online</span></div>
      <div class="stat"><span>Port</span><span id="port">-</span></div>
      <div class="stat"><span>Uptime</span><span id="uptime">0s</span></div>
      <div class="stat"><span>Messages</span><span id="messageCount">0</span></div>
      <div class="stat"><span>Files</span><span id="fileCount">0</span></div>
    </div>
    <div class="section"><h3>Rooms</h3><div id="rooms"></div><button onclick="newRoom()" style="width:100%;margin-top:7px">+ New Room</button></div>
    <div class="section"><h3>Your Name</h3><input id="name" maxlength="40" placeholder="Enter your name" style="width:100%"></div>
    <div class="section">
      <button onclick="openAdmin()" style="width:100%">Admin / Server</button>
      <button onclick="logout()" style="width:100%;margin-top:7px">Log Out</button>
      <button onclick="exportChat()" style="width:100%;margin-top:7px">Export Chat</button>
    </div>
  </aside>

  <main class="panel center">
    <div class="topbar">
      <div class="room-title"># <span id="roomTitle">General</span></div>
      <input id="search" placeholder="Search messages...">
      <button onclick="clearSearch()">Clear</button>
    </div>
    <div id="messages" class="messages"></div>
    <div id="reply" class="reply"></div>
    <div id="typing" class="small" style="padding:0 14px 4px"></div>
    <div id="progress" class="progress"><progress id="progressBar" class="progressbar" value="0" max="100"></progress><div id="progressText" class="small"></div></div>
    <div class="composer">
      <button onclick="fileInput.click()">[File]</button>
      <button onclick="codeMode()">[Code]</button>
      <textarea id="text" placeholder="Type a message..."></textarea>
      <button class="send" onclick="send()">Send</button>
      <input id="fileInput" type="file" style="display:none">
    </div>
  </main>

  <aside class="panel right">
    <input id="rightSearch" class="searchbox" placeholder="Filter room messages...">
    <div class="section" style="border-top:0;margin-top:0;padding-top:0"><h3>Online Users (<span id="onlineCount">0</span>)</h3><div id="users"></div></div>
    <div class="section"><h3>Shared Files</h3><div id="sharedFiles"></div></div>
  </aside>
</div>

<div id="adminModal" class="modal">
 <div class="modalbox">
  <h2>Server Dashboard</h2>
  <div id="adminStats"></div>
  <hr>
  <button onclick="adminClear()" class="danger">Clear Entire Chat</button>
  <button onclick="closeAdmin()">Close</button>
 </div>
</div>

<script>
let allMessages=[],allFiles=[],allRooms=[],currentRoom="General",replyTo=null,isCode=false;
let nameBox=document.getElementById("name"),textBox=document.getElementById("text"),messagesBox=document.getElementById("messages");
let searchBox=document.getElementById("search"),fileInput=document.getElementById("fileInput");
nameBox.value=localStorage.getItem("lanRoomName")||"";
nameBox.oninput=()=>{localStorage.setItem("lanRoomName",nameBox.value);presence()};
searchBox.oninput=render;
document.getElementById("rightSearch").oninput=render;
textBox.onkeydown=e=>{if(e.key==="Enter"&&e.ctrlKey){e.preventDefault();send()}};

async function initAuth(){
 try{
  let r=await fetch("/auth",{cache:"no-store"}),d=await r.json();
  if(d.authenticated){
   document.getElementById("loginScreen").style.display="none";
   document.getElementById("app").style.display="grid";
   update();presence();heartbeat();
  }
 }catch(e){}
}

async function login(e){
  if(e){e.preventDefault();}
 let pw=document.getElementById("loginPassword").value;
 let err=document.getElementById("loginError");err.textContent="";
 if(!pw){err.textContent="Enter the server password.";return}
 try{
  let r=await fetch("/login",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({password:pw})});
  let d=await r.json();
  if(!d.ok){err.textContent=d.error||"Login failed.";return}
  document.getElementById("loginPassword").value="";
  document.getElementById("loginScreen").style.display="none";
  document.getElementById("app").style.display="grid";
  update();presence();heartbeat();
 }catch(e){err.textContent="Could not connect to the server."}
}
async function logout(){
 try{await fetch("/logout",{method:"POST"})}catch(e){}
 localStorage.removeItem("lanRoomName");
 location.reload();
}
document.getElementById("loginForm").addEventListener("submit",login);
window.addEventListener("load",()=>{setTimeout(()=>document.getElementById("loginPassword").focus(),50)});

function esc(s){let d=document.createElement("div");d.textContent=s??"";return d.innerHTML}
function fmtUptime(sec){sec=Math.max(0,Math.floor(sec));let d=Math.floor(sec/86400);sec%=86400;let h=Math.floor(sec/3600);sec%=3600;let m=Math.floor(sec/60);sec%=60;return (d?d+"d ":"")+(h?h+"h ":"")+(m?m+"m ":"")+sec+"s"}
function nearBottom(){return messagesBox.scrollHeight-messagesBox.scrollTop-messagesBox.clientHeight<90}
function clearSearch(){searchBox.value="";document.getElementById("rightSearch").value="";render()}
function codeMode(){isCode=!isCode;textBox.placeholder=isCode?"Paste code here...":"Type a message...";textBox.style.fontFamily=isCode?"Consolas,monospace":"Segoe UI,Arial,sans-serif"}

async function update(){
 try{
  let r=await fetch("/api/state?room="+encodeURIComponent(currentRoom),{cache:"no-store"});
   if(r.status===401){location.reload();return}let d=await r.json();
  allMessages=d.messages||[];allFiles=d.files||[];allRooms=d.rooms||[];render();renderRooms();renderFiles();
  document.getElementById("serverStatus").textContent="Online";
  document.getElementById("port").textContent=d.port;
   document.getElementById("uptime").textContent=fmtUptime(d.uptime||0);
  document.getElementById("messageCount").textContent=d.messageCount??allMessages.length;
  document.getElementById("fileCount").textContent=d.fileCount??allFiles.length;
 }catch(e){document.getElementById("serverStatus").textContent="Disconnected"}
}

function renderRooms(){
 let box=document.getElementById("rooms");box.innerHTML="";
 allRooms.forEach(r=>{let d=document.createElement("div");d.className="room"+(r.name===currentRoom?" active":"");d.textContent="# "+r.name;d.onclick=()=>{currentRoom=r.name;document.getElementById("roomTitle").textContent=currentRoom;presence();update()};box.appendChild(d)})
}
function render(){
 let q=(searchBox.value+" "+document.getElementById("rightSearch").value).trim().toLowerCase(),stick=nearBottom();
 messagesBox.innerHTML="";
 allMessages.filter(m=>m.room===currentRoom).forEach(m=>{
  let f=m.fileId?allFiles.find(x=>x.id===m.fileId):null;
  let hay=(m.name+" "+m.text+" "+(f?f.name:"")).toLowerCase();if(q&&!hay.includes(q))return;
  let box=document.createElement("div");box.className="msg";
  let meta=document.createElement("div");meta.className="meta";
  let who=document.createElement("span");who.className="who";who.textContent=m.name;
  let tm=document.createElement("span");tm.textContent=m.time;
  meta.append(who,tm);if(m.edited){let ed=document.createElement("span");ed.className="edited";ed.textContent="edited";meta.append(ed)}box.appendChild(meta);
  if(m.replyTo){let rq=document.createElement("div");rq.className="quote";rq.textContent="\u21A9\uFE0F "+m.replyTo;box.appendChild(rq)}
  if(m.type==="file"&&f){
    let card=document.createElement("div");card.className="file-card";
    let fn=document.createElement("div");fn.className="file-name";fn.textContent="[File] "+f.name;
    let fm=document.createElement("div");fm.className="file-meta";fm.textContent=f.sizeText+" \u2022 "+f.type+" \u2022 "+f.sender;
    let acts=document.createElement("div");acts.className="msg-actions";


    if(/\.(txt|log|csv|json|xml|html?|css|js|ps1|bat|cmd|py|md)$/i.test(f.name)){let b=document.createElement("button");b.textContent="Text Preview";b.onclick=()=>window.open("/preview-text?id="+encodeURIComponent(f.id),"_blank");acts.appendChild(b)}
    let dl=document.createElement("button");dl.textContent="Download";dl.onclick=()=>location.href="/download?id="+encodeURIComponent(f.id);acts.appendChild(dl);
    card.append(fn,fm);

    card.appendChild(acts);box.appendChild(card);
  }else{
    let body=document.createElement(m.type==="code"?"pre":"div");body.className=m.type==="code"?"code":"body";body.textContent=m.text;box.appendChild(body);
  }
  let acts=document.createElement("div");acts.className="msg-actions";
  let rep=document.createElement("button");rep.textContent="Reply";rep.onclick=()=>startReply(m);acts.appendChild(rep);

  box.appendChild(acts);
  messagesBox.appendChild(box);
 });
 if(stick)messagesBox.scrollTop=messagesBox.scrollHeight;
}
function renderFiles(){
 let box=document.getElementById("sharedFiles");box.innerHTML="";
 allFiles.slice().reverse().slice(0,25).forEach(f=>{let d=document.createElement("div");d.className="file-item";d.innerHTML="<strong>"+esc(f.name)+"</strong><span class='small'>"+esc(f.sizeText)+" \u2022 "+esc(f.sender)+"</span>";d.onclick=()=>window.open("/download?id="+encodeURIComponent(f.id),"_blank");box.appendChild(d)})
}
function renderUsers(d){
 let box=document.getElementById("users");box.innerHTML="";
 (d||[]).forEach(u=>{let x=document.createElement("div");x.className="user";x.innerHTML="<div class='avatar'>"+esc((u.name||"?").charAt(0).toUpperCase())+"</div><div><b>"+esc(u.name)+"</b><div class='small'><span class='online-dot'>\u2022</span> "+esc(u.status||"Online")+"</div></div>";box.appendChild(x)})
 document.getElementById("onlineCount").textContent=(d||[]).length;
}
function startReply(m){replyTo=m.id;let r=document.getElementById("reply");r.style.display="block";r.textContent="Replying to "+m.name+": "+m.text.slice(0,120);textBox.focus()}
function cancelReply(){replyTo=null;document.getElementById("reply").style.display="none"}
async function send(){
 let name=nameBox.value.trim(),text=textBox.value;
 if(!name){alert("Enter your name first.");nameBox.focus();return}
 if(!text.trim())return;
 if(text.length>8000){alert("Message is larger than 8,000 characters.");return}
 try{
  let r=await fetch("/send",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({name:name,text:text,type:isCode?"code":"message",room:currentRoom,replyTo:replyTo||""})});
  let d=await r.json();if(!d.ok){alert(d.error||"Message failed.");return}
  textBox.value="";isCode=false;textBox.style.fontFamily="Segoe UI,Arial,sans-serif";cancelReply();await update();textBox.focus()
 }catch(e){alert("Could not connect to the server.")}
}
function uploadFile(file){
 let name=nameBox.value.trim();if(!name){alert("Enter your name first.");nameBox.focus();return}
 if(file.size>25*1024*1024){alert("Maximum file size is 25 MB.");return}
 let wrap=document.getElementById("progress"),p=document.getElementById("progressBar"),pt=document.getElementById("progressText");wrap.style.display="block";p.value=0;
 let xhr=new XMLHttpRequest();xhr.open("POST","/upload");xhr.setRequestHeader("X-Chat-Name",name);xhr.setRequestHeader("X-Chat-Room",currentRoom);xhr.setRequestHeader("X-File-Name",file.name);xhr.setRequestHeader("X-File-Type",file.type||"application/octet-stream");
 xhr.upload.onprogress=e=>{if(e.lengthComputable){p.value=Math.round(e.loaded/e.total*100);pt.textContent="Uploading "+file.name+" \u2014 "+p.value+"%"}};
 xhr.onload=async()=>{wrap.style.display="none";if(xhr.status>=200&&xhr.status<300){await update()}else{let d={};try{d=JSON.parse(xhr.responseText)}catch(e){}alert(d.error||"Upload failed.")}};
 xhr.onerror=()=>{wrap.style.display="none";alert("Upload failed.")};xhr.send(file)
}
fileInput.onchange=()=>{if(fileInput.files.length)uploadFile(fileInput.files[0]);fileInput.value=""};

async function presence(){
 let n=nameBox.value.trim();if(!n)return;
 fetch("/presence",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({name:n,room:currentRoom,status:"Online"})}).catch(()=>{})
}
async function heartbeat(){
 try{let r=await fetch("/api/status",{cache:"no-store"}),d=await r.json();renderUsers(d.online||[]);document.getElementById("uptime").textContent=fmtUptime(d.uptime||0)}catch(e){}
}
async function newRoom(){
 let a=await fetch("/auth",{cache:"no-store"}),auth=await a.json();if(!auth.admin){await openAdmin();return}
 let n=prompt("New room name:");if(!n)return;
 let r=await fetch("/room/create",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({name:n})});let d=await r.json();if(!d.ok){alert(d.error||"Could not create room.");return}allRooms=d.rooms||[];renderRooms()
}
async function openAdmin(){
 try{
  let a=await fetch("/auth",{cache:"no-store"}),ad=await a.json();
  if(!ad.admin){
   let pw=prompt("Administrator password:");
   if(pw===null)return;
   let r=await fetch("/admin/login",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({password:pw})});
   let d=await r.json();
   if(!d.ok){alert(d.error||"Admin login failed.");return}
  }
  let d=document.getElementById("adminModal");d.classList.add("show");
  document.getElementById("adminStats").innerHTML="<p>Use this panel for local server management.</p><p><b>Server:</b> Online</p><p><b>Room:</b> "+esc(currentRoom)+"</p><p><b>Messages:</b> "+allMessages.length+"</p><p><b>Files:</b> "+allFiles.length+"</p>";
 }catch(e){alert("Could not connect to the server.")}
}
function closeAdmin(){document.getElementById("adminModal").classList.remove("show")}
async function adminClear(){
 if(!confirm("Clear the entire server chat history?"))return;
 let r=await fetch("/clear",{method:"POST"}),d=await r.json();if(!d.ok)alert(d.error||"Failed.");await update();closeAdmin()
}
function exportChat(){
 let lines=allMessages.map(m=>"["+m.time+"] ["+m.room+"] "+m.name+": "+m.text);let blob=new Blob([lines.join("\r\n")],{type:"text/plain"}),a=document.createElement("a");a.href=URL.createObjectURL(blob);a.download="chat-export.txt";a.click();URL.revokeObjectURL(a.href)
}
initAuth();
setInterval(()=>{if(document.getElementById("app").style.display!=="none"){presence();heartbeat()}},5000);
setInterval(()=>{if(document.getElementById("app").style.display!=="none"){update()}},1500);
</script>
</body>
</html>
'@

$htmlBytes=[Text.Encoding]::UTF8.GetBytes($html)

# ----- HTTP server -----
$listener=New-Object System.Net.HttpListener
$prefix = if ($EnableLan) { "http://+:$Port/" } else { "http://localhost:$Port/" }
$listener.Prefixes.Add($prefix)

try {$listener.Start()}
catch {
    Write-Host ""
    Write-Host "Could not start the server." -ForegroundColor Red
    Write-Host "Try running PowerShell as Administrator."
    Write-Host $_.Exception.Message
    exit
}

Write-Host ""
Write-Host "============================================================"
Write-Host "                 LAN ROOM PRO SERVER"
Write-Host "============================================================"
Write-Host "Port: $Port"
Write-Host "Files: $DataFolder"
Write-Host "Max file size: 25 MB"
Write-Host "Max message size: 8,000 characters"
Write-Host ""
Write-Host "Run 'ipconfig' to find this PC's IPv4 address."
Write-Host "Local address: http://localhost:$Port/"
if ($EnableLan) { Write-Warning "LAN access enabled. HTTP is unencrypted. Use only a trusted private network." }
Write-Host ""
Write-Host "Keep this window open. Press Ctrl+C to stop."
Write-Host ""

while($listener.IsListening){
    try{$context=$listener.GetContext()}catch{break}
    $request=$context.Request;$response=$context.Response

    try{
        $path=$request.Url.AbsolutePath
        if ($request.HttpMethod -eq "POST") {
            $origin = $request.Headers["Origin"]
            $expected = $request.Url.GetLeftPart([UriPartial]::Authority)
            if ($origin -and $origin -cne $expected) {
                Send-Json $response @{ok=$false;error="Cross-origin request denied."} 403;continue
            }
            if ($request.Headers["Sec-Fetch-Site"] -eq "cross-site") {
                Send-Json $response @{ok=$false;error="Cross-site request denied."} 403;continue
            }
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/login"){
            $d=Get-BodyJson $request
            $pw=[string]$d.password
            if($pw -cne $ServerPassword){Start-Sleep -Milliseconds 500;Send-Json $response @{ok=$false;error="Incorrect server password."} 401;continue}
            $token=New-Token
            $sessions[$token]=[PSCustomObject]@{created=(Get-Date);lastSeen=(Get-Date)}
            $cookie=New-Object System.Net.Cookie("LANROOM_SESSION",$token,"/")
            $cookie.HttpOnly=$true
            $cookie.Path="/"
            $response.Cookies.Add($cookie)
            Send-Json $response @{ok=$true};continue
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/admin/login"){
            if(-not (Is-Authenticated $request)){Send-Json $response @{ok=$false;error="Login to the server first."} 401;continue}
            $d=Get-BodyJson $request
            $pw=[string]$d.password
            if($pw -cne $AdminPassword){Start-Sleep -Milliseconds 500;Send-Json $response @{ok=$false;error="Incorrect admin password."} 401;continue}
            $token=New-Token
            $adminSessions[$token]=[PSCustomObject]@{created=(Get-Date);session=(Get-CookieValue $request "LANROOM_SESSION")}
            $cookie=New-Object System.Net.Cookie("LANROOM_ADMIN",$token,"/")
            $cookie.HttpOnly=$true
            $cookie.Path="/"
            $response.Cookies.Add($cookie)
            Send-Json $response @{ok=$true};continue
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/logout"){
            $session=Get-CookieValue $request "LANROOM_SESSION"
            $admin=Get-CookieValue $request "LANROOM_ADMIN"
            if($session){$sessions.Remove($session)}
            if($admin){$adminSessions.Remove($admin)}
            $c1=New-Object System.Net.Cookie("LANROOM_SESSION","","/")
            $c1.Expires=(Get-Date).AddDays(-1)
            $response.Cookies.Add($c1)
            $c2=New-Object System.Net.Cookie("LANROOM_ADMIN","","/")
            $c2.Expires=(Get-Date).AddDays(-1)
            $response.Cookies.Add($c2)
            Send-Json $response @{ok=$true};continue
        }

        if($request.HttpMethod -eq "GET" -and $path -eq "/auth"){
            Send-Json $response @{authenticated=(Is-Authenticated $request);admin=(Is-Admin $request)};continue
        }

        if($request.HttpMethod -eq "GET" -and $path -eq "/"){
            Send-Bytes $response $htmlBytes "text/html; charset=utf-8";continue
        }

        if(-not (Require-Auth $request $response)){continue}

        if($request.HttpMethod -eq "GET" -and $path -eq "/api/state"){
            $room=Clean-Room $request.QueryString["room"]
            $roomMessages=@($messages | Where-Object {$_.room -eq $room})
            Send-Json $response @{
                messages=$roomMessages
                files=@($files)
                rooms=@($rooms)
                uptime=[int]((Get-Date)-$ServerStart).TotalSeconds
                port=$Port
                messageCount=$messages.Count
                fileCount=$files.Count
            };continue
        }

        if($request.HttpMethod -eq "GET" -and $path -eq "/api/status"){
            $now=Get-Date
            $online=@()
            foreach($key in @($users.Keys)){
                if(($now-$users[$key].lastSeen).TotalSeconds -lt 15){$online+= $users[$key]}
            }
            Send-Json $response @{
                online=$online
                userCount=$online.Count
                uptime=[int]((Get-Date)-$ServerStart).TotalSeconds
            };continue
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/presence"){
            $d=Get-BodyJson $request;$n=Clean-User $d.name
            $users[$n]=[PSCustomObject]@{name=$n;room=(Clean-Room $d.room);status=([string]$d.status);lastSeen=(Get-Date)}
            Send-Json $response @{ok=$true};continue
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/send"){
            $d=Get-BodyJson $request
            $name=Clean-User $d.name;$text=[string]$d.text;$room=Clean-Room $d.room
            if([string]::IsNullOrWhiteSpace($text)){throw "Message cannot be empty."}
            if($text.Length -gt $MaxMessageChars){throw "Message is larger than 8,000 characters."}
            $type=[string]$d.type;if($type -ne "code"){$type="message"}
            $reply=[string]$d.replyTo
            Add-Message $name $text $type $room "" $reply
            Save-State
            Send-Json $response @{ok=$true};continue
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/upload"){Upload-File $request $response;continue}
        if($request.HttpMethod -eq "GET" -and $path -eq "/download"){Download-File $request $response;continue}
        if($request.HttpMethod -eq "GET" -and $path -eq "/preview-text"){Preview-Text $request $response;continue}


        if($request.HttpMethod -eq "POST" -and $path -eq "/room/create"){
            if(-not (Require-Admin $request $response)){continue}
            $d=Get-BodyJson $request;$n=Clean-Room $d.name
            if($rooms.name -contains $n){throw "That room already exists."}
            [void]$rooms.Add([PSCustomObject]@{name=$n;created=(Get-Date).ToString("yyyy-MM-dd HH:mm:ss")})
            Save-State;Send-Json $response @{ok=$true;rooms=@($rooms)};continue
        }

        if($request.HttpMethod -eq "POST" -and $path -eq "/clear"){
            if(-not (Require-Admin $request $response)){continue}
            $messages.Clear();Save-State;Send-Json $response @{ok=$true};continue
        }

        Send-Json $response @{ok=$false;error="Not found."} 404
    }
    catch{
        try{Send-Json $response @{ok=$false;error="The request could not be completed."} 400}catch{}
    }
}

try{$listener.Stop();$listener.Close()}catch{}
Save-State
Write-Host "Server stopped."
