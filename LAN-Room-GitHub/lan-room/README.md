# LAN Room - Project overview

A browser-based PowerShell chat server for a small trusted network.

## Purpose

LAN Room is a self-contained Windows PowerShell demonstration of local browser messaging. It starts an HTTP listener, serves a built-in HTML/CSS/JavaScript interface, and stores message history and file metadata in local JSON files. No external package installation, account provider, or cloud database is required. The project is intended for learning, experimentation and small trusted groups, not public Internet deployment.

## Features

Shared-password login; room-based messages; code formatting and replies; active-user indicators; message search and current-room text export; file upload and download (25 MB per file); escaped text previews; separate administrator authentication for creating rooms and clearing chat history. A responsive layout provides access to the navigation area on small screens.

## Quick start

Run the script in Windows PowerShell 5.1 or later, choose two different new passwords of at least 12 characters, and visit the localhost address displayed in the terminal. Keep the PowerShell process running.

```powershell
.\Start-LanRoom.ps1
# Optional: select another listening port
.\Start-LanRoom.ps1 -Port 8090
```

## Repository structure

Start-LanRoom.ps1 contains the server and browser application. README.md explains the project. The docs directory contains installation, architecture, security and testing guides. The .gitignore excludes runtime data, local environment files and logs. The data directory is created at launch and must never be committed.

## Scope and status

This public demonstration is an adapted edition of a personal LAN chat project. It deliberately omits spreadsheet automation, inline attachment opening, reactions and message editing/deletion. The default port is 8090 and the default listener is localhost. Source sanitization and JavaScript syntax checks were performed; live Windows testing has not been completed. No license has been selected; decide on distribution terms before publishing.

## Documentation

See docs/INSTALLATION.md, docs/ARCHITECTURE.md, docs/SECURITY.md and docs/TESTING.md for operational guidance. HTTP traffic and stored data are unencrypted; use only on a trusted private network.

