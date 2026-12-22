#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$PWD/build/smoke"
app="$PWD/build/Sim/Build/Products/Release-iphonesimulator/Leaflow.app"
bundle=com.leaflow.app
test -s "$app/Frameworks/LegadoCoreEngine.framework/lib/legado-core-all.jar"
mkdir -p "$dir"
udid=''
fixture_pid=''
ui_log_pid=''
cleanup() {
  if [[ -n "$ui_log_pid" ]]; then kill "$ui_log_pid" 2>/dev/null || true; fi
  if [[ -n "$fixture_pid" ]]; then kill "$fixture_pid" 2>/dev/null || true; fi
  if [[ -n "$udid" ]]; then xcrun simctl shutdown "$udid" || true; fi
}
trap cleanup EXIT

# CoreSimulator inherits SIMCTL_CHILD_* when its service/device boots. Removing
# the shell variable only just before xcodebuild does not undo that inheritance.
if [[ ${LEAFLOW_UI_FLOW:-0} == 1 ]]; then
  unset SIMCTL_CHILD_LEAFLOW_SMOKE_BASE
fi

# Warm the real interpreter and start the fixture before CoreSimulator's first
# boot consumes the runner. The previous 20s readiness window was insufficient.
fixture_python=$(python3 -c 'import sys; print(sys.executable)')
: > "$dir/fixture-url.txt"
"$fixture_python" -u scripts/ci-rule-fixture.py "$dir/fixture-url.txt" > "$dir/fixture.log" 2>&1 &
fixture_pid=$!
for i in {1..90}; do
  [[ -s "$dir/fixture-url.txt" ]] && break
  if ! kill -0 "$fixture_pid" 2>/dev/null; then
    cat "$dir/fixture.log"
    echo 'Fixture server exited before readiness; application launch not attempted.'
    exit 1
  fi
  sleep 1
done
if [[ ! -s "$dir/fixture-url.txt" ]]; then
  cat "$dir/fixture.log"
  echo 'Fixture server readiness timed out after 90s; application launch not attempted.'
  exit 1
fi
fixture_base=$(cat "$dir/fixture-url.txt")
if [[ ${LEAFLOW_UI_FLOW:-0} != 1 ]]; then
  export SIMCTL_CHILD_LEAFLOW_SMOKE_BASE="$fixture_base"
fi
if ! curl --noproxy '*' --retry 2 --max-time 5 -fsS "$fixture_base/health" > "$dir/fixture-health.html"; then
  cat "$dir/fixture.log"
  echo 'Fixture HTTP health check failed; application launch not attempted.'
  exit 1
fi
echo "Fixture ready: $fixture_base"

install_legacy() (
  set -e
  mount=$(mktemp -d)
  dmg="$RUNNER_TEMP/ios15.dmg"
  # Apple CDN occasionally resets long legacy-runtime downloads on hosted
  # runners. Retry connection resets as well as HTTP failures instead of
  # converting a transient download failure into a false UI-test failure.
  curl --max-time 450 --retry 4 --retry-delay 10 --retry-max-time 1800 --retry-all-errors \
    -fLsS -o "$dmg" https://devimages-cdn.apple.com/downloads/xcode/simulators/com.apple.pkg.iPhoneSimulatorSDK15_2-15.2.1.1643410298.dmg
  hdiutil attach -nobrowse -readonly -mountpoint "$mount" "$dmg"
  trap 'hdiutil detach "$mount" || true' EXIT
  pkg=$(find "$mount" -name '*.pkg' -maxdepth 2 -print -quit)
  test -n "$pkg"
  pkgutil --check-signature "$pkg"
  # The legacy package has a relative install location. New macOS installers
  # refuse to unpack it at /. Install only its runtime in CoreSimulator's path.
  extracted="$RUNNER_TEMP/leaflow-runtime"
  pkgutil --expand-full "$pkg" "$extracted"
  runtime=$(find "$extracted" -type d -name '*.simruntime' -print -quit)
  if [[ -z "$runtime" ]]; then
    runtime=$(find "$extracted" -type d -name Payload -print -quit)
  fi
  test -d "$runtime/Contents/Resources/RuntimeRoot"
  destination='/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 15.2.simruntime'
  sudo mkdir -p "$(dirname "$destination")"
  sudo mv "$runtime" "$destination"
  xcrun simctl list runtimes
  xcrun simctl runtime list
)

# Linux-free, code-signed Apple runtimes boot under Xcode 26, but the first
# boot after registration sometimes waits indefinitely for SpringBoard. Retry
# with a clean device before declaring the runtime unavailable.
boot_ios15() {
  local runtime="$1"
  local candidate attempt
  for attempt in 1 2 3; do
    echo "iOS 15 runtime boot attempt $attempt"
    candidate=$(xcrun simctl create "LeaflowTest$attempt" com.apple.CoreSimulator.SimDeviceType.iPhone-13 "$runtime") || return 1
    if xcrun simctl boot "$candidate" 2>/dev/null || true; then :; fi
    if python3 -c 'import subprocess,sys;subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"],timeout=420,check=True)' "$candidate"; then
      udid="$candidate"
      echo "$runtime" > "$dir/runtime.txt"
      echo "$udid" > "$dir/udid.txt"
      return 0
    fi
    xcrun simctl shutdown "$candidate" 2>/dev/null || true
    xcrun simctl delete "$candidate" 2>/dev/null || true
  done
  return 1
}

prewarm_ui_app() {
  local output pid attempt
  output=$(SIMCTL_CHILD_LEAFLOW_UI_DIAGNOSTICS=1 \
    xcrun simctl launch --terminate-running-process "$udid" "$bundle") || return 1
  printf 'UI prewarm launch: %s\n' "$output"
  pid=$(printf '%s\n' "$output" | awk -F': ' '/com\.leaflow\.app:/ {print $NF; exit}')
  [[ "$pid" =~ ^[0-9]+$ ]] || { echo 'UI prewarm did not return an app process id.'; return 1; }
  for attempt in {1..240}; do
    local ready=1
    for marker in shelf responsive jvm-ready; do
      if [[ ! -f "$container/tmp/leaflow-$marker" || $(cat "$container/tmp/leaflow-$marker") != "$pid" ]]; then
        ready=0
        break
      fi
    done
    if [[ $ready == 1 ]]; then
      echo "UI prewarm complete for app pid $pid."
      xcrun simctl terminate "$udid" "$bundle" || true
      return 0
    fi
    sleep 1
  done
  echo 'UI prewarm failed to reach shelf/responsive/JVM-ready probes.'
  xcrun simctl spawn "$udid" log show --last 3m --style compact --predicate 'process == "Leaflow"' \
    > "$dir/ui-prewarm-device.log" || true
  return 1
}

if ! xcrun simctl list runtimes | grep -q 'iOS 15\.'; then
  set +e
  install_legacy > "$dir/legacy-install.log" 2>&1
  result=$?
  set -e
  echo "iOS 15.2 installer status $result"
  tail -12 "$dir/legacy-install.log"
fi
xcrun simctl list runtimes | tee "$dir/runtime-after-install.txt"
xcrun simctl list -j runtimes | python3 -c 'import json,sys
items=[r for r in json.load(sys.stdin)["runtimes"] if r["identifier"].split(".")[-1].startswith("iOS-") and r["isAvailable"] and int(r["version"].split(".")[0])>=15]
for r in sorted(items,key=lambda r: tuple(map(int,r["version"].split(".")))): print(r["identifier"])' > "$dir/candidates.txt"
udid=''
while read -r runtime; do
  [[ "$runtime" == *.iOS-15-* ]] || continue
  echo "Trying $runtime"
  if boot_ios15 "$runtime"; then break; fi
done < "$dir/candidates.txt"
test -n "$udid" || { echo 'No bootable iOS 15 simulator. Legacy launch not tested.'; exit 1; }
echo "Testing $runtime on $udid" | tee -a "$dir/runtime.txt"
xcrun simctl install "$udid" "$app"
container=$(xcrun simctl get_app_container "$udid" "$bundle" data)
if ! kill -0 "$fixture_pid" 2>/dev/null; then
  cat "$dir/fixture.log"
  echo 'Fixture server died during simulator boot; application launch not attempted.'
  exit 1
fi

if [[ ${LEAFLOW_UI_FLOW:-0} == 1 ]]; then
  # Xcode forwards TEST_RUNNER_* to the UI runner after removing that prefix.
  # The application launches normally: no direct-RPC smoke or data seeding.
  unset SIMCTL_CHILD_LEAFLOW_SMOKE_BASE
  export TEST_RUNNER_LEAFLOW_UI_FIXTURE_URL="$fixture_base"
  # Test-only import actions feed prepared user documents into the production
  # LocalBookImportView; no database records are pre-seeded and user Files
  # sharing remains disabled in the shipping app plist.
  python3 scripts/prepare-ui-local-books.py "$container/Documents"
  echo 'Prepared local TXT and EPUB fixtures in the simulator app sandbox.'
  xcrun simctl spawn "$udid" log stream --style compact --level debug \
    --predicate 'process == "Leaflow" OR process CONTAINS[c] "LeaflowUITests" OR process == "xctestd" OR process == "testmanagerd"' \
    > "$dir/ui-device.log" 2>&1 &
  ui_log_pid=$!
  # The first XCTest launch after installing iOS 15 can race SpringBoard's
  # LaunchServices registration and the app's first JVM boot. Warm that exact
  # installed app once, wait for its own responsiveness/JVM probes, then
  # terminate it before XCTest. This creates no imported records and removes
  # cold launch latency from the first real UI query.
  prewarm_ui_app || exit 1
  set +e
  python3 - "$udid" "$dir" <<'PY'
import os, subprocess, sys
udid, directory = sys.argv[1:]
command = [
    'xcodebuild', 'test-without-building', '-project', 'Leaflow.xcodeproj',
    '-scheme', 'LeaflowUIFlow', '-configuration', 'Release',
    '-destination', 'platform=iOS Simulator,id=' + udid,
    '-derivedDataPath', 'build/Sim', '-resultBundlePath', directory + '/UIFlow.xcresult',
    '-parallel-testing-enabled', 'NO', '-test-timeouts-enabled', 'YES',
    '-default-test-execution-time-allowance', '1800',
    '-maximum-test-execution-time-allowance', '2100',
]
filters = [value.strip() for value in os.environ.get('LEAFLOW_UI_TEST_FILTER', '').split(',') if value.strip()]
command.extend('-only-testing:' + value for value in filters)
if filters:
    print('Running focused XCTest selection:', ', '.join(filters), flush=True)
try:
    result = subprocess.run(command, timeout=4800)
    raise SystemExit(result.returncode)
except subprocess.TimeoutExpired:
    print('UI workflow timed out; not a passing user-flow test.', flush=True)
    raise SystemExit(124)
PY
  ui_result=$?
  set -e
  kill "$ui_log_pid" 2>/dev/null || true
  wait "$ui_log_pid" 2>/dev/null || true
  ui_log_pid=''
  if [[ $ui_result -ne 0 && -d "$dir/UIFlow.xcresult" ]]; then
    if python3 - "$dir/UIFlow.xcresult" <<'PY'
import json, subprocess, sys
try:
    output = subprocess.check_output(
        ['xcrun', 'xcresulttool', 'get', 'test-results', 'summary', '--path', sys.argv[1]],
        text=True,
    )
    summary = json.loads(output)
except Exception:
    raise SystemExit(1)
failures = summary.get('testFailures', [])
is_runner_handshake = (
    int(summary.get('totalTestCount', -1)) == 1
    and int(summary.get('passedTests', -1)) == 0
    and len(failures) == 1
    and 'runner hung before establishing connection' in failures[0].get('failureText', '').lower()
)
raise SystemExit(0 if is_runner_handshake else 1)
PY
    then
        echo 'iOS 15 XCTest runner did not establish its initial connection; retrying once with a fresh simulator and a fresh test bundle.'
        mv "$dir/UIFlow.xcresult" "$dir/UIFlow-handshake-attempt.xcresult"
        xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
        xcrun simctl shutdown "$udid" 2>/dev/null || true
        xcrun simctl delete "$udid" 2>/dev/null || true
        if ! boot_ios15 "$runtime"; then
          echo 'Fresh iOS 15 simulator could not be prepared for the handshake-only retry.'
          ui_result=1
        else
          echo "Retrying the full suite on fresh iOS 15 simulator $udid."
          xcrun simctl install "$udid" "$app"
          container=$(xcrun simctl get_app_container "$udid" "$bundle" data)
          python3 scripts/prepare-ui-local-books.py "$container/Documents"
          retry_output=$(SIMCTL_CHILD_LEAFLOW_UI_DIAGNOSTICS=1 \
            xcrun simctl launch --terminate-running-process "$udid" "$bundle") || retry_output=''
          printf 'UI retry prewarm launch: %s\n' "$retry_output"
          retry_pid=$(printf '%s\n' "$retry_output" | awk -F': ' '/com\.leaflow\.app:/ {print $NF; exit}')
          if [[ "$retry_pid" =~ ^[0-9]+$ ]]; then
            retry_prewarm_ready() {
              for marker in shelf responsive jvm-ready; do
                [[ -f "$container/tmp/leaflow-$marker" ]] || return 1
                [[ $(cat "$container/tmp/leaflow-$marker") == "$retry_pid" ]] || return 1
              done
              return 0
            }
            for i in {1..240}; do
              retry_prewarm_ready && break
              sleep 1
            done
            if retry_prewarm_ready; then
              xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
              set +e
              python3 - "$udid" "$dir" <<'PY'
import os, subprocess, sys
udid, directory = sys.argv[1:]
command = [
    'xcodebuild', 'test-without-building', '-project', 'Leaflow.xcodeproj',
    '-scheme', 'LeaflowUIFlow', '-configuration', 'Release',
    '-destination', 'platform=iOS Simulator,id=' + udid,
    '-derivedDataPath', 'build/Sim', '-resultBundlePath', directory + '/UIFlow.xcresult',
    '-parallel-testing-enabled', 'NO', '-test-timeouts-enabled', 'YES',
    '-default-test-execution-time-allowance', '1800',
    '-maximum-test-execution-time-allowance', '2100',
]
filters = [value.strip() for value in os.environ.get('LEAFLOW_UI_TEST_FILTER', '').split(',') if value.strip()]
command.extend('-only-testing:' + value for value in filters)
if filters:
    print('Retrying focused XCTest selection:', ', '.join(filters), flush=True)
try:
    result = subprocess.run(command, timeout=4800)
    raise SystemExit(result.returncode)
except subprocess.TimeoutExpired:
    print('Fresh-simulator iOS 15 XCTest retry timed out; not a passing user-flow test.', flush=True)
    raise SystemExit(124)
PY
              retry_result=$?
              set -e
              if [[ $retry_result -eq 0 ]]; then
                echo 'iOS 15 fresh-simulator retry passed the full user-flow suite.'
                ui_result=0
              else
                echo "iOS 15 fresh-simulator retry failed with exit $retry_result."
                ui_result=$retry_result
              fi
            else
              echo 'Fresh-simulator prewarm did not reach shelf/responsive/JVM-ready probes.'
              ui_result=1
            fi
          else
            echo 'Fresh-simulator retry launch did not return an app process id.'
            ui_result=1
          fi
        fi
      fi
  fi
  if [[ -f "$dir/fixture.log" ]]; then
    set +e
    python3 - "$dir/fixture.log" "$dir/ui-fixture-routes.json" "$ui_result" "${LEAFLOW_UI_TEST_FILTER:-}" <<'PY'
import json, re, sys
from pathlib import Path

log, report, result = Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3])
selected = [value.strip().split('/')[-1] for value in sys.argv[4].split(',') if value.strip()]
routes = {}
for line in log.read_text(errors='replace').splitlines():
    match = re.search(r'"GET ([^ ]+) HTTP/1\.1" (\d{3})', line)
    if match:
        path = match.group(1).split('?', 1)[0]
        routes.setdefault(path, []).append(int(match.group(2)))
full_required = ['/sources.json', '/search', '/book', '/toc', '/chapter/1', '/chapter/2', '/tts-source.json', '/tts']
per_test = {
    'test01URLImportSearchReadAndRelaunch': ['/sources.json', '/search', '/book', '/toc', '/chapter/1', '/chapter/2'],
    'test03PrimaryTabsAndBookshelfPresentation': ['/sources.json', '/search', '/book'],
    'test04SettingsFeatureEntrySmoke': ['/tts-source.json'],
    'test05SourceEnableDisableKeepsImportedConfiguration': ['/sources.json'],
    'test06BookshelfGroupAssignmentAndFiltering': ['/sources.json', '/search', '/book'],
    'test08HttpTtsPlayerUsesLoopbackSynthesis': ['/sources.json', '/search', '/book', '/toc', '/chapter/1', '/chapter/2', '/tts-source.json', '/tts'],
    'test10DeleteNetworkBookFromBookshelfEditMode': ['/sources.json', '/search', '/book'],
}
required = sorted(set(path for name in selected for path in per_test.get(name, []))) if selected else full_required
if selected and not required:
    # A selected flow that never uses fixture HTTP endpoints needs only the server health check.
    required = []
missing = [path for path in required if 200 not in routes.get(path, [])]
evidence = {'selectedTests': selected, 'routes': routes, 'requiredHTTP200': required, 'missingHTTP200': missing}
report.write_text(json.dumps(evidence, indent=2) + '\n', encoding='utf-8')
print('UI fixture route evidence:', json.dumps(evidence, sort_keys=True), flush=True)
if result == 0 and missing:
    print('UI TEST FAILURE: XCTest passed but required real UI fixture routes are missing.', flush=True)
    raise SystemExit(1)
PY
    route_result=$?
    set -e
    if [[ $route_result -ne 0 ]]; then ui_result=$route_result; fi
  fi
  if [[ $ui_result -ne 0 && -z ${LEAFLOW_UI_TEST_FILTER:-} ]]; then
    # A newer simulator distinguishes an iOS 15 runner handshake issue from
    # an app/UI failure. This diagnostic can never turn the iOS 15 run green.
    diagnostic_runtime=$(xcrun simctl list -j runtimes | python3 -c 'import json,sys
runtimes=json.load(sys.stdin)["runtimes"]
print(next((r["identifier"] for r in runtimes if r["isAvailable"] and r["version"].startswith("18.5")), ""))')
    if [[ -n "$diagnostic_runtime" ]]; then
      diagnostic_udid=$(xcrun simctl create LeaflowXCTestDiagnostic com.apple.CoreSimulator.SimDeviceType.iPhone-13 "$diagnostic_runtime")
      xcrun simctl boot "$diagnostic_udid" 2>/dev/null || true
      if python3 -c 'import subprocess,sys;subprocess.run(["xcrun","simctl","bootstatus",sys.argv[1],"-b"],timeout=420,check=True)' "$diagnostic_udid"; then
        xcrun simctl install "$diagnostic_udid" "$app"
        diagnostic_container=$(xcrun simctl get_app_container "$diagnostic_udid" "$bundle" data)
        python3 scripts/prepare-ui-local-books.py "$diagnostic_container/Documents"
        xcrun simctl spawn "$diagnostic_udid" log stream --style compact --level debug \
          --predicate 'process == "Leaflow" OR process CONTAINS[c] "LeaflowUITests" OR process == "xctestd" OR process == "testmanagerd"' \
          > "$dir/ui-ios18-device.log" 2>&1 &
        diagnostic_log_pid=$!
        set +e
        python3 - "$diagnostic_udid" "$dir" <<'PY'
import subprocess, sys
udid, directory = sys.argv[1:]
command = [
    'xcodebuild', 'test-without-building', '-project', 'Leaflow.xcodeproj',
    '-scheme', 'LeaflowUIFlow', '-configuration', 'Release',
    '-destination', 'platform=iOS Simulator,id=' + udid,
    '-derivedDataPath', 'build/Sim', '-resultBundlePath', directory + '/UIFlow-iOS18-diagnostic.xcresult',
    '-parallel-testing-enabled', 'NO', '-test-timeouts-enabled', 'YES',
    '-default-test-execution-time-allowance', '1500',
    '-maximum-test-execution-time-allowance', '1800',
]
try:
    result = subprocess.run(command, timeout=2400)
    raise SystemExit(result.returncode)
except subprocess.TimeoutExpired:
    print('iOS 18 XCTest diagnostic timed out; not an iOS 15 pass.', flush=True)
    raise SystemExit(124)
PY
        diagnostic_result=$?
        set -e
        kill "$diagnostic_log_pid" 2>/dev/null || true
        wait "$diagnostic_log_pid" 2>/dev/null || true
        python3 - "$diagnostic_udid" "$dir" "$diagnostic_result" <<'PY'
import json, re, sys
from pathlib import Path

udid, directory, result = sys.argv[1], Path(sys.argv[2]), int(sys.argv[3])
routes = {}
for line in (directory / 'fixture.log').read_text(errors='replace').splitlines():
    match = re.search(r'"GET ([^ ]+) HTTP/1\.1" (\d{3})', line)
    if match:
        path = match.group(1).split('?', 1)[0]
        routes.setdefault(path, []).append(int(match.group(2)))
evidence = {'diagnosticOS': '18.5', 'resultCode': result, 'routes': routes,
            'required': ['/sources.json', '/search', '/book', '/toc', '/chapter/1', '/chapter/2', '/tts-source.json', '/tts']}
(directory / 'ui-ios18-diagnostic.json').write_text(json.dumps(evidence, indent=2) + '\n', encoding='utf-8')
print('iOS 18-only runner diagnostic, not iOS 15 acceptance:', json.dumps(evidence, sort_keys=True), flush=True)
PY
        find "$HOME/Library/Logs/DiagnosticReports" -name '*Leaflow*' -type f -exec cp {} "$dir/" \; || true
        find "$HOME/Library/Developer/CoreSimulator/Devices/$diagnostic_udid/data" \
          -type f \( -name 'hs_err_pid*' -o -name 'java_error_in_Leaflow*' \) \
          -exec cp {} "$dir/" \; || true
        xcrun xcresulttool get test-results summary \
          --path "$dir/UIFlow-iOS18-diagnostic.xcresult" \
          > "$dir/UIFlow-iOS18-diagnostic-summary.json" || true
        xcrun xcresulttool export attachments \
          --path "$dir/UIFlow-iOS18-diagnostic.xcresult" \
          --output-path "$dir/UIFlow-iOS18-diagnostic-attachments" || true
      else
        echo "Unable to boot iOS 18.5 diagnostic simulator $diagnostic_udid" | tee "$dir/ui-ios18-diagnostic.log"
      fi
      xcrun simctl shutdown "$diagnostic_udid" || true
      xcrun simctl delete "$diagnostic_udid" || true
    else
      echo 'iOS 18.5 runtime unavailable; no newer-runtime XCTest handshake diagnostic ran.' \
        | tee "$dir/ui-ios18-diagnostic.log"
    fi
  elif [[ $ui_result -ne 0 ]]; then
    echo 'Focused XCTest failed; skipping the broad iOS 18.5 suite diagnostic to preserve a fast, actionable result.'
  fi
  find "$HOME/Library/Logs/DiagnosticReports" -name '*Leaflow*' -type f -exec cp {} "$dir/" \; || true
  find "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data" \
    -type f \( -name 'hs_err_pid*' -o -name 'java_error_in_Leaflow*' \) -exec cp {} "$dir/" \; || true
  xcrun simctl io "$udid" screenshot "$dir/ui-final.png" || true
  echo "UI workflow exit $ui_result on $runtime" | tee -a "$GITHUB_STEP_SUMMARY"
  exit "$ui_result"
fi

for pass in 1 2; do
  pid=$(xcrun simctl launch --stdout="$dir/out-$pass.log" --stderr="$dir/err-$pass.log" "$udid" "$bundle" | awk '/com.leaflow.app:/ {print $NF}')
  [[ "$pid" =~ ^[0-9]+$ ]]
  echo "Launch $pass pid $pid"
  reached() { [[ -f "$container/tmp/leaflow-$1" && $(cat "$container/tmp/leaflow-$1") == "$pid" ]]; }
  for i in {1..240}; do
    if ! kill -0 "$pid" 2>/dev/null || reached jvm-failed || reached rules-failed; then break; fi
    if reached shelf && reached responsive && reached jvm-ready && reached rules-ready; then break; fi
    sleep 1
  done
  sleep 3
  xcrun simctl io "$udid" screenshot "$dir/screen-$pass.png" || true
  for mark in init services shelf responsive jvm-start jvm-ready jvm-failed rhino-ready search-ready toc-ready content-ready rules-ready rules-failed; do
    if reached "$mark"; then echo "Launch $pass $mark"; fi
  done
  if ! kill -0 "$pid" 2>/dev/null || ! reached responsive || ! reached shelf || ! reached jvm-ready || ! reached rules-ready; then
    xcrun simctl spawn "$udid" log show --last 2m --style compact --predicate 'process == "Leaflow"' > "$dir/device.log" || true
    find "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data" "$RUNNER_TEMP" \
      -type f \( -name 'hs_err_pid*' -o -name 'java_error_in_Leaflow*' \) \
      -exec cp {} "$dir/" \; || true
    find "$HOME/Library/Logs/DiagnosticReports" -name 'Leaflow*' -type f -exec cp {} "$dir/" \; || true
    for fatal in "$dir"/hs_err_pid*; do
      [[ -f "$fatal" ]] && head -100 "$fatal"
    done
    head -35 "$dir/out-$pass.log" || true
    head -25 "$dir/err-$pass.log" || true
    echo "Launch $pass failed on $runtime"
    # The official launch has already failed. Preserve it before an independent
    # bounded rerun, stopping at the first native fault rather than VM reporting.
    python3 scripts/ci-native-fault.py "$udid" "$bundle" "$dir" "$pass" || true
    exit 1
  fi
  xcrun simctl terminate "$udid" "$bundle"
  echo "PASS launch $pass on $runtime" | tee -a "$GITHUB_STEP_SUMMARY"
done
