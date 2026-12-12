# LAN Room - Installation & configuration

Start, configure and stop a local instance without exposing private credentials.

## Requirements

Windows with PowerShell 5.1 or later; a current browser; permission to write to the extracted project directory; an available TCP port. Windows HTTP.sys URL reservations may require administrator approval. No changes to firewall settings are performed automatically. Use a separate test directory, rather than an existing chat installation.

## 1. Run a local test

Extract the repository into a directory that you own. Open PowerShell in that directory and review Start-LanRoom.ps1 before running it. If Windows blocks a downloaded file, confirm the source is trusted and use Unblock-File on that individual file only if appropriate. Do not disable execution policy system-wide.

```powershell
Get-Help .\Start-LanRoom.ps1 -Full
.\Start-LanRoom.ps1
```

## 2. Choose credentials

The terminal requests a fresh chat password and a separate administrator password. Both must contain at least 12 characters and must differ. They are held in process memory, not saved in project files. A restart prompts for new credentials again. Use unique test passwords, never production or personal-account passwords.

## 3. Open the browser

Visit http://localhost:8090/ on the same computer. Sign in with the chat password, enter a display name, select a room, and send a harmless test message. Use the administrator password only when opening administrator functions. If port 8090 is busy, pass a different unused port.

```powershell
.\Start-LanRoom.ps1 -Port 8091
```

## 4. Optional trusted LAN use

Only after successful local testing, start a separate instance with -EnableLan to intentionally use the wildcard listener. The operator must verify authorization, HTTP.sys permissions, and a narrowly scoped Windows Firewall rule for a trusted private network. Other approved users can open http://<host-name>:8090/ (substitute the actual host name locally). Do not enable router port forwarding or expose the server on a public interface.

```powershell
.\Start-LanRoom.ps1 -EnableLan -Port 8090
```

## 5. Stop and preserve data

Press Ctrl+C in the console. The data directory contains messages.json, files.json, rooms.json and uploaded binary files. Back it up only after stopping the service. Do not copy these files into a public repository. For a clean test, use a new extracted copy with no runtime data.

