# LAN Room - Security & privacy

Threat model, public-release hygiene and limitations of the demonstration.

## Security boundary

LAN Room is a teaching example for a trusted local network. It is not end-to-end encrypted or production-ready. Plain HTTP exposes credentials, cookies, chat content and attachments to interception by parties able to observe traffic. The default localhost listener minimizes accidental network exposure. Explicit -EnableLan enables access beyond the host and should be used only after reviewing the network.

## Credential handling

No personal passwords or host addresses are embedded in the distribution. Fresh passwords are requested using masked terminal input, checked for minimum length and kept in process memory. They are not written to the JSON data files or printed in the console. This is not a secure credential vault, and process memory can still contain plaintext credentials.

## Authorization and identity

Session cookies are HttpOnly and the administrator token is tied to a regular session. Cross-origin browser POST checks and an incorrect-password delay reduce some common risks. These are limited safeguards, not a comprehensive security audit or rate-limiting system. All authenticated users can access room data and shared attachments; display names are not verified identities. Do not use the server for sensitive or confidential communication.

## Attachment handling

Uploaded file names are cleaned and bytes are stored under generated identifiers. Downloads use an attachment disposition and generic MIME type instead of inline rendering. Text previews HTML-escape their contents. Office automation and inline image previews are omitted to reduce attack surface. Uploads are not scanned for malware; users must not open untrusted files. A per-file size limit does not prevent total disk exhaustion.

## Before publishing

Inspect every staged file and the complete Git history for credentials, addresses, tokens, user names, private hostnames and personal chat contents. Commit only the source and documentation. Confirm .gitignore includes data/, environment files and logs. If a secret was ever exposed, removing it from the current file is insufficient: rotate it and review repository history. Choose an appropriate license if you intend others to reuse the project.

## Future improvements

Use HTTPS and strong per-user authentication, access control by room, durable atomic persistence, storage quotas, robust rate limits, structured audit events and automated security tests before considering wider deployment. These improvements are proposed, not implemented in this edition.

