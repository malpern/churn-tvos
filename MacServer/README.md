# Churn for Mac, with sharing

The Mac app, built from the same sources as the TestFlight one, plus a server
it can run itself for people who have never heard of Docker. Sharing stays off
until someone chooses it, so people with a server elsewhere never see it. Apple
doesn't allow this in the App Store, so this build updates itself with Sparkle.

**How it works.** The app runs a small Linux machine with Apple's
Virtualization framework. Linux runs the same Churn server as everywhere else.

- `server.json` names the exact server this version of the app carries. Updating
  the app updates the server: there is nothing else to keep in step. To move to
  a newer server, change that file.
- Linux sees the films, and two small folders for messages. Nothing else.
- Other devices reach Churn's own port through the app, and no other.
- Everything but the films is in `~/Library/Application Support/Churn/Sharing`.
- Before an update the app copies the data (instant on APFS). If the new server
  doesn't come up, it puts the copy back and carries on with the old one.

**Installing and removing.** Opened from anywhere but Applications, it offers
to move itself there. Churn ▸ Uninstall Churn… removes the app, the server,
sign-ins and caches, and never the films. An app dragged to the Trash leaves its
data, so putting it back carries on where it was.

**Folders.** `Sources/ChurnServerKit` is the engine, `App` the windows, `Guest`
what runs inside Linux, `Sources/EngineTrial` the engine without windows.

**Build and test.**

    swift test --parallel
    CHURN_PIECES=<folder with churn> Scripts/build.sh Debug

The `churn` program and image come from the `mac-server` artifact of the
"dashboard image" workflow in malpern/churn, on pushes to `deploy/**`.

To try a build beside a real one, set `CHURN_SERVER_HOME`, `CHURN_FILMS` and
`CHURN_PORT`. A Mac in a virtual machine can't run Linux inside it: there, in
Debug builds, `CHURN_STAND_IN=host:port` sends everything to a Churn elsewhere.

The setup's film clip (`App/Film/city.mp4`) isn't in the repository. Without it
the setup shows a plain dark room.

**Not built yet:** the VPN steps and fetching new films.
