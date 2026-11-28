# Testing

There is one way to run the tests: `scripts/test.sh`. Developers run it locally and GitHub Actions runs it in CI, so both use the same scheme, test targets, simulator and build settings.

## Running the tests

```bash
brew install xcodegen
scripts/test.sh          # unit tests (BrickSweepTests) - what pull requests run
scripts/test.sh ui       # UI tests (BrickSweepUITests)
scripts/test.sh all      # both
```

The script generates `BrickSweep.xcodeproj` with XcodeGen first, so there is no need to run `xcodegen generate` beforehand. It exits non-zero if the build or any test fails.

## The contract

| | Value |
|-|-|
| Xcode | 27.2 (build 27B52) |
| Scheme | `BrickSweep` |
| Test targets | `BrickSweepTests` (unit), `BrickSweepUITests` (UI) |
| Destination | `platform=iOS Simulator,name=iPhone 18 Pro Max,OS=27.2` |
| Derived data | `build/DerivedData` |
| Result bundle | `build/TestResults/<scope>-<UTC timestamp>.xcresult` |
| Raw log | Same path as the result bundle, ending `.log` |
| Results and coverage | Same path, ending `-summary.json` (pass/fail counts and failures) and `-coverage.json` (the app's coverage, see [Coverage](#coverage)) |
| Simulator | One device for everything in this repo, tests and App Store screenshots alike. The script boots it, and shuts it down afterwards if it wasn't already running. Runs on the same simulator take turns: a second run waits for the first to finish, so it can't shut the device down mid-run |
| Signing | Off (`CODE_SIGNING_ALLOWED=NO`); simulator builds don't need it and CI has no identity |
| CI runner | GitHub-hosted `xcode-27` image, which has Xcode 27.2 and the iPhone 18 Pro Max on iOS 27.2 |

`build/` is gitignored. Each run writes a new result bundle because `xcodebuild` won't overwrite one, so old bundles collect in `build/TestResults/` until you delete them.

Console output goes through `xcbeautify` when it is installed (CI has it). `xcbeautify` doesn't show all Swift Testing output, so the script also saves the raw `xcodebuild` output as the `.log` file. It finishes with a summary: pass, fail and skip counts from the result bundle, which cover Swift Testing and XCTest alike (for example `Tests: 123 passed, 0 failed, 0 skipped (Passed)`), the app's coverage (`Coverage: 15.7% of lines, 26.0% of functions in the app`), then whether the run succeeded. In GitHub Actions it also writes that summary to the run's summary page.

Open a result bundle in Xcode to see failures, logs and attachments:

```bash
open build/TestResults/unit-20261123-164835.xcresult
```

## When tests fail

The script collects what's needed to diagnose a failure without rerunning it, in a `-diagnostics` folder beside the result bundle:

| File | Contents |
|-|-|
| `failures.md` | A table of each failed test: its target, identifier and failure message. If no test failed, the build did, and this lists the build errors instead |
| `attachments/` | Screen recordings and screenshots that failed UI tests kept (`manifest.json` maps them to tests) |
| `simulator.log` | Errors and faults that the app and the UI test runner logged in the simulator during the run |
| `crashes/` | Crash reports for the app written during the run, if any |

The failure table is also printed at the end of the run and, in GitHub Actions, added to the run's summary page. There, `xcbeautify` also turns each failure into an annotation on the run and on the pull request's changes.

Coverage is recorded on every run, pass or fail.

## Coverage

`scripts/coverage.sh` turns a result bundle's coverage into a summary and reports it. Only the app's own code counts: files under `BrickSweep/` in the `BrickSweep.app` target. That leaves out the test targets and anything generated into derived data or pulled in from packages, the same way on every run. The summary has line and function coverage (a function counts once it has run at all) for the app and for each folder under `BrickSweep/` (`API`, `App`, `Models`, `Services`, `Utilities`, `ViewModels`, `Views`).

Unit tests run inside the app, which would normally draw its real screens from whatever the simulator has saved and add that to the coverage. While it hosts unit tests (`BRICKSWEEP_UNIT_TEST=1`, set in the scheme's test action in `project.yml`), the app instead shows nothing, keeps its collection in memory and leaves StoreKit alone, so unit test coverage counts only what the tests run and is the same locally and in CI. Views show almost no coverage because only the UI tests drive them, and pull requests run only the unit tests. The per-folder figures keep that from hiding how well the logic layers are covered.

### In CI

After the unit tests pass, CI compares their coverage with main's:

- The run's summary page gets a table of coverage by folder, with the change in percentage points against main and, beneath it, the last ten runs on main.
- The headline (for example `15.7% of lines (+0.3), 26.0% of functions (0.0), against main at 4ae86e8`) becomes an annotation on the run and the pull request. It's a warning if line or function coverage fell by 0.1 points or more, and a notice otherwise.
- Coverage never fails the check: there's no threshold yet (see below), and if GitHub can't provide main's coverage or the report can't be made, the run warns and carries on. The coverage steps also have `continue-on-error`, so even an unexpected failure in them leaves the check to the tests.

Every push to `main` whose tests pass and whose coverage can be reported uploads its summary as a `coverage-summary` artifact, kept for 90 days. A run, pull request or push, downloads the last ten of those from runs on `main` that started before it, in the order the runs started. Pushes to `main` run side by side and can finish in any order, but they start in the order they were pushed, so the newest push is always the baseline and none drops out of the trend. A push still running when another run starts isn't in that run's comparison yet. If no run on `main` has uploaded coverage in the last 90 days, reports say there's no baseline until the next push to `main`.

### Locally

```bash
scripts/test.sh
scripts/coverage.sh report build/TestResults/unit-20261128-223024-coverage.json
```

prints the same table, without changes unless you pass a history file as a second argument: one summary per line, oldest first (a run's summary is in its `coverage-summary` artifact, `gh run download <run id> --name coverage-summary`). `scripts/coverage.sh summary <result bundle>` writes the summary JSON for any result bundle.

`scripts/coverage-test.sh` tests the history and report logic, including runs on `main` finishing out of order and GitHub failing to provide coverage, against a stand-in for the GitHub CLI. It needs only bash and jq, and CI runs it before reporting coverage.

### Thresholds later

The first baseline, from the unit tests on this change:

| Folder | Lines | Functions |
|-|-:|-:|
| API | 29.2% | 27.3% |
| App | 30.3% | 40.0% |
| Models | 76.1% | 68.3% |
| Services | 92.3% | 89.8% |
| Utilities | 30.7% | 50.0% |
| ViewModels | 66.2% | 58.7% |
| Views | 0.3% | 1.2% |
| **All** | 15.7% | 26.0% |

A single app-wide threshold would mostly measure how much view code there is. When thresholds are wanted, set them per folder on the logic layers, `Models`, `Services`, `ViewModels` and `API`, each a couple of points below its current line coverage, and raise them as tests are added (the open test epics will move `API` and `Models` most). Leave `App`, `Utilities` and `Views` without one until the UI tests run in CI and their coverage is merged in. Fail a pull request only when a folder drops below its threshold, not on any drop, so small refactors don't block.

## Continuous integration

`.github/workflows/tests.yml` runs `scripts/test.sh unit` on every pull request and on every push to `main`. It:

- uses the `xcode-27` runner and the shared `.github/actions/setup-toolchain` action, which selects Xcode 27.2 with `DEVELOPER_DIR` (the image defaults to 27.1) and installs a pinned XcodeGen release (2.44.1) after checking its SHA-256
- needs no secrets; the unit tests use mock clients and stores and make no network calls. Its token can read the repository and the Actions artifacts, to fetch main's coverage history
- fails the check if the project won't generate, the build fails or any test fails
- reports coverage against main's on the run's summary page and as an annotation, see [Coverage](#coverage)
- uploads `build/TestResults` (result bundle, raw log, summary, coverage and diagnostics) and `build/DerivedData/Logs` as the `unit-test-results` artifact when a run fails

A newer push to a pull request cancels the run already going for it. Every push to `main` gets its own run that is never cancelled, so each commit on `main` is tested even when several land within one run.

### Artifact retention

Test result artifacts are kept for 14 days (`retention-days: 14` in both workflows), well under the repository's default of 90, and then deleted by GitHub. Each push to `main` also uploads a `coverage-summary` artifact of a few kilobytes, kept for 90 days as the coverage baseline. The unit-test workflow uploads only when a run fails. A failing unit run uploads about 2 MB. A failing UI run uploads around 65 MB, most of it what Xcode keeps in the result bundle for a failed UI test (screen recordings and its own diagnostics). Download a run's artifact from its page, or with `gh run download <run id>`.

To bump XcodeGen, update `XCODEGEN_VERSION` and `XCODEGEN_SHA256` in `.github/actions/setup-toolchain/action.yml` together (`shasum -a 256 xcodegen.zip` on the release's `xcodegen.zip`).

## Remote test runs

`.github/workflows/remote-tests.yml` runs `scripts/test.sh` on demand. Start it from the Actions tab (**Remote tests** > **Run workflow**), or from any machine with the GitHub CLI or REST API, with no SSH access to a Mac needed.

| Input | Default | Passed to the script as |
|-|-|-|
| `ref` | `main` | The branch, tag or commit that is checked out and tested |
| `scope` | `unit` | Its argument: `unit`, `ui` or `all` |
| `simulator_name` | `iPhone 18 Pro Max` | `SIMULATOR_NAME` |
| `simulator_os` | `27.2` | `SIMULATOR_OS` |
| `verbose` | `false` | `VERBOSE=1`: raw `xcodebuild` output in the job log instead of `xcbeautify`'s |
| `request_id` | empty | Not passed; it's added to the run name so a caller can find its run |

The run name shows the scope, ref and request ID (`Remote tests: ui on main nightly-42`), and the run's summary page lists every input, the commit tested and the test summary. Results are uploaded as the `test-results-<scope>` artifact on every run, pass or fail, and kept for 14 days. The artifact holds `build/TestResults` (result bundle, raw log, summary, coverage and, on failure, diagnostics) and `build/DerivedData/Logs`.

A ref older than `scripts/test.sh` and the shared toolchain action can't be tested this way; the run fails straight away and says so.

### From the GitHub CLI

The caller needs a token with **Actions: read and write** on this repository (a fine-grained personal access token works; export it as `GH_TOKEN`).

```bash
# Start a run. The CLI prints the new run's URL.
gh workflow run remote-tests.yml --repo iamboliver/brick-sweep \
  -f ref=my-branch -f scope=ui -f request_id=nightly-42

# Find it by request ID, then wait for it. --exit-status makes watch fail if the tests fail.
run_id=$(gh run list --repo iamboliver/brick-sweep --workflow remote-tests.yml \
  --json databaseId,displayTitle --jq '.[] | select(.displayTitle | endswith("nightly-42")) | .databaseId' | head -1)
gh run watch "$run_id" --repo iamboliver/brick-sweep --exit-status

# Check its status at any time, and download the results.
gh run view "$run_id" --repo iamboliver/brick-sweep --json status,conclusion
gh run download "$run_id" --repo iamboliver/brick-sweep --dir results
```

### From the REST API

```bash
curl -fsS -X POST \
  -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  https://api.github.com/repos/iamboliver/brick-sweep/actions/workflows/remote-tests.yml/dispatches \
  -d '{"ref": "main", "inputs": {"ref": "my-branch", "scope": "ui", "request_id": "nightly-42"}}'
```

The top-level `"ref"` is the branch whose copy of the workflow file runs; keep it `main`. `inputs.ref` is the code that gets tested. Poll `GET /repos/iamboliver/brick-sweep/actions/workflows/remote-tests.yml/runs` and match `display_title` on the request ID to find the run. Then use `GET .../actions/runs/{id}` for status and `GET .../actions/runs/{id}/artifacts` for the results.

## Overrides

Set these environment variables to change the defaults:

| Variable | Default | Use |
|-|-|-|
| `SIMULATOR_NAME` | `iPhone 18 Pro Max` | Run on another device |
| `SIMULATOR_OS` | `27.2` | Run on another iOS runtime |
| `DERIVED_DATA_PATH` | `build/DerivedData` | Share a build cache |
| `RESULT_BUNDLE_PATH` | timestamped, see above | Write the result bundle to a fixed path (CI does this so it can upload it) |
| `VERBOSE` | `0` | `1` prints raw `xcodebuild` output instead of `xcbeautify`'s |
| `KEEP_SIMULATOR` | `0` | `1` leaves the simulator running afterwards, which saves the boot when running the tests repeatedly |

```bash
KEEP_SIMULATOR=1 scripts/test.sh ui
```

Please stick to the default simulator rather than booting others; several running simulators slow the machine down badly.

## When the environment is wrong

The script checks the toolchain before building and says what to fix:

- **No `xcodegen` or `xcodebuild`**: it fails and says what to install.
- **Different Xcode selected**: it warns, then carries on, since a newer Xcode often works. Switch with `sudo xcode-select -s /Applications/Xcode_27.2.app` or set `DEVELOPER_DIR` for one run.
- **Simulator missing**: it fails, lists the iPhone simulators you do have, and gives the `xcrun simctl create` command for the right device, plus where to install the iOS runtime (Xcode > Settings > Components) if that's missing too.

## Updating the toolchain

When moving to a new Xcode, change `REQUIRED_XCODE` and the default simulator in `scripts/test.sh`, the runner image in both workflows, the Xcode selected in `.github/actions/setup-toolchain/action.yml`, the `simulator_os`/`simulator_name` defaults in `remote-tests.yml`, and the table above, in the same pull request. Check that the runner image has the new Xcode and simulator first; GitHub lists what each image contains in [actions/runner-images](https://github.com/actions/runner-images/tree/main/images/macos).
