# Churn's apps

Apple TV, iPhone, iPad and Mac (Swift, `App`), what they share (`Packages/ChurnKit`), sharing films from a Mac
(`MacServer`), and Fire TV (Kotlin, `FireTV`). The server and web page are in `malpern/churn`; a change that needs
both is reviewed whole before either ships, server first.

## Commits

Commit tested work on a branch and open a pull request against `main`. Merge and ship once every required check
passes. Never commit to `main` directly, bypass a failing check, or force push.

## Check a change

```bash
Scripts/lint.sh        # seconds, no build: new problems only
Scripts/test.sh unit   # what the apps share
Scripts/test.sh phone  # or tv, mac, firetv
```

On Micah's Macs, run every build and test through `build-slot`.

Then use it, in every app it reaches, always on the demo: a Churn held in memory, with nothing real behind it. A
Debug build in a simulator opens on it by itself. **The Mac app does not: without `CHURN_DEMO=1` it reaches the
real, live server.** Fire TV's switch is in `FireTV/README.md`. **`TESTING.md` is the map**: which flows exist in each app, the test that reaches each
one, and what only a person can check. Those tests show which buttons to press. Add a new flow to that map with
its test. Never touch a real Apple TV; use the simulator.

Some of the demo's settings, given as environment variables at launch. `grep -rhoE 'CHURN_DEMO[A-Z_]*' App | sort -u` lists the rest:

| Setting | Shows |
| --- | --- |
| `CHURN_DEMO=1` | The demo. Required for the Mac app |
| `CHURN_DEMO_IMAGES=0` | No posters, for tests that must stay offline. Leave it out when you look at a screen |
| `CHURN_DEMO_ADMIN=1` | What an administrator sees |
| `CHURN_DEMO_ARRIVALS=1` | Apple TV: downloads in every state |

Say in the pull request what you tried, on which devices, and what you could not. Include a picture of any
screen that changed. A fix brings a test that fails without it: take the fix out once and watch it fail.

## When a mistake repeats, add a check

First make it impossible (a type, a better function), then a lint rule in `.swiftlint.yml` or
`.swiftlint-tests.yml`, then a test. Write it here only if none of those can catch it. Fire TV's own lint already
fails on any warning. Problems older than a rule are in the two baseline files: never add to them. Changing a
listed line brings its problem back as new: fix it then. After fixing some, run `Scripts/lint.sh fixed`.

## Reviews

Two signed reviews in a row with important findings stop the next one. Get one fresh agent to read the whole
change, fix everything together, and record it as `churn.md` in the shared agent notes describes.
