# LAN Room - Test plan & troubleshooting

A repeatable validation checklist for a clean Windows test instance.

## Validation status

The adapted script was checked for original credential tokens and numeric IP-address literals, and the embedded JavaScript was extracted and passed Node.js syntax checking. A Windows PowerShell runtime was not available in the authoring environment. The following functional tests are proposed and must be executed on a separate Windows test instance before any wider deployment. No live test results are claimed.

## Test 01 - Startup and configuration

Launch without -EnableLan; choose two new passwords. Expected: the console reports localhost and the requested port, creates an empty data directory, and does not print passwords. Repeat using a different port. Verify the local URL opens and the previous private chat project is unaffected.

## Test 02 - Session controls

In a fresh browser profile, try a wrong password, then the correct password. Expected: invalid login is rejected and the valid login opens the app. Open another private browser session and verify that data endpoints require login. Confirm an ordinary chat user cannot clear history or create rooms without administrator authentication; verify logout and restart invalidate sessions.

## Test 03 - Messaging and persistence

Sign in using two browser profiles and different display names. Send a short message in General, try a reply and code-mode message, filter by a search term, and export the current room. Expected: both clients see matching messages; export includes current-room records. Restart the test server and check that history reloads.

## Test 04 - Attachments and limits

Upload a harmless small text file, preview its escaped content and download it. Compare its checksum with the original. Try an oversized file and a message longer than 8,000 characters. Expected: limits are enforced; the attachment is downloaded rather than executed inline. Never use sensitive files for this test.

## Test 05 - Administrator and network

Authenticate as administrator, create a test room and verify it appears. In a disposable instance only, clear test history and confirm removal. Optionally enable LAN listening after firewall review; verify an approved test client connects and unintended networks cannot reach the service. Test on a narrow mobile viewport.

## Troubleshooting

If startup fails, check for a port collision or URL reservation permission issue; do not automatically elevate. If the page loads but messages fail, verify the session and inspect the browser developer console. If messages do not persist, check write permission and free disk space. If LAN clients fail to connect, verify the listener mode and private-network firewall scope. Record evidence for every test before calling it passed.

