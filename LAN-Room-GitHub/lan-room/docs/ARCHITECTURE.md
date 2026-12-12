# LAN Room - Architecture & API

How the embedded browser client, PowerShell listener and storage layer work together.

## System design

A single PowerShell process uses System.Net.HttpListener to accept requests. An embedded HTML page supplies the browser interface and JavaScript uses fetch and XMLHttpRequest for chat operations. The server checks authentication and routes each request to a PowerShell function. Requests are handled sequentially; there is no WebSocket or database service.

```text
Browser client
    | HTTP requests / JSON / file bytes
    v
HttpListener -> route handler -> session checks
    |                         |
    v                         v
In-memory state          data/ (JSON + uploads)
```

## Authentication model

POST /login creates an in-memory session and an HttpOnly cookie when the shared chat password is correct. POST /admin/login requires an existing chat session and creates a separate administrator token bound to that session. Session lifetime is limited to eight hours. Logout removes current tokens. Restarting the process clears session state.

## API reference

GET / returns the embedded interface; GET /auth reports session status; POST /login and /logout manage chat sessions; POST /admin/login grants administrator access. Authenticated GET /api/state returns room messages and shared metadata; GET /api/status reports presence and uptime; POST /presence updates display-name presence; POST /send submits a message. POST /upload accepts file bytes, GET /download serves an attachment, and GET /preview-text renders escaped text. POST /room/create and POST /clear require administrator authorization.

## Persistence

The messages.json array records message IDs, sender display names, room names, body text, message type, reply references and timestamps. files.json indexes uploaded files stored under generated identifiers; rooms.json tracks rooms. The server retains up to 1,000 messages. Shared file records and file bytes are not automatically pruned. Files are saved locally as plain data, not encrypted storage.

## Limits and trade-offs

The public edition limits messages to 8,000 characters, JSON bodies to 256 KB, and each upload to 25 MB. Polling refreshes messages roughly every 1.5 seconds, while presence refreshes about every five seconds. Sequential handling and JSON rewrites are simple but not designed for high traffic or large datasets. The current implementation does not offer verified user identity, private room access or atomic database transactions.

