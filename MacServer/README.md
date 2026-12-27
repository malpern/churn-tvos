# Churn Server for Mac

A menu bar app that runs Churn's server at home, for people who have never
heard of Docker. It asks for a films folder, a name and a password.

**How it works.** The app runs a small Linux machine with Apple's
Virtualization framework. Linux runs the same Churn server as everywhere else.

- `server.json` names the exact server this version of the app carries. Updating
  the app updates the server: there is nothing else to keep in step. To move to
  a newer server, change that file.
- Linux sees the films, and two small folders for messages. Nothing else.
- Other devices reach Churn's own port through the app, and no other.
- Everything but the films is in `~/Library/Application Support/Churn Server`.
- Before an update the app copies the data (instant on APFS). If the new server
  doesn't come up, it puts the copy back and carries on with the old one.

**Folders.** `Sources/ChurnServerKit` is the engine, `App` the windows, `Guest`
what runs inside Linux, `Sources/EngineTrial` the engine without windows.

**Build and test.**

    swift test --parallel
    CHURN_PIECES=<folder with churn> Scripts/build.sh Debug

The `churn` program and image come from the `mac-server` artifact of the
"dashboard image" workflow in malpern/churn, on pushes to `deploy/**`.

To try a build beside a real one, set `CHURN_SERVER_HOME`, `CHURN_FILMS` and
`CHURN_PORT`. In Debug builds `CHURN_DEMO_STEP=3`, `4` or `5` opens a later setup
page with a pretend server (`CHURN_DEMO_PROBLEM=1` shows a failure).

**Not built yet:** the VPN steps and fetching new films, the "Get Churn" page for
phones, release and update signing.
