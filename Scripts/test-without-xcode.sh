#!/bin/bash
# Runs Decanter's tests on a Mac with only the Command Line Tools (no Xcode).
#
# The tests use Swift Testing, whose macros (@Test, #expect) need a compiler plugin that only Xcode
# includes. So this turns them into ordinary functions: #expect becomes verify(), #require becomes
# unwrap(), and a generated main.swift calls every test in turn. The app's interface files are left
# out, since the tests don't use them.
set -euo pipefail
cd "$(dirname "$0")/.."

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/decanter-tests.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

TESTS="$SCRATCH/Tests.swift"
grep -v -e '^import Testing' -e '^@testable import' Tests/DecanterTests/DecanterTests.swift |
  sed -e 's/^@Suite struct /struct /' -e 's/@Test func /func /' \
      -e 's/#expect(/verify(/g' -e 's/#require(/unwrap(/g' -e 's/Issue\.record(/fail(/g' > "$TESTS"

cat > "$SCRATCH/Harness.swift" <<'SWIFT'
import Foundation

/// The test being run and how many checks have failed so far (tests run one after another).
nonisolated(unsafe) var testName = ""
nonisolated(unsafe) var failed = 0

func fail(_ message: String) {
    failed += 1
    print("    ✖ \(testName): \(message)")
}

func verify(_ condition: Bool, line: Int = #line) {
    if !condition { fail("check on line \(line) failed") }
}

struct MissingValue: Error {}

func unwrap<T>(_ value: T?, line: Int = #line) throws -> T {
    if let value { return value }
    fail("value on line \(line) was nil")
    throw MissingValue()
}

func test(_ name: String, _ body: () async throws -> Void) async {
    testName = name
    let failedBefore = failed
    do { try await body() } catch { fail("threw \(error)") }
    print("\(failed == failedBefore ? "✔" : "✖") \(name)")
}
SWIFT

# One call per test: "struct Suite" starts a suite, and each "    func name()" in it is a test.
{
  echo 'import Foundation'
  awk '
    /^struct [A-Za-z0-9_]+/ { suite = $2; next }
    /^    func [A-Za-z0-9_]+\(\)/ {
      test = $2; sub(/\(.*/, "", test)
      print "await test(\"" suite "." test "\") { try await " suite "()." test "() }"
    }' "$TESTS"
  echo 'print(failed == 0 ? "All tests passed." : "\(failed) failure(s).")'
  echo 'exit(failed == 0 ? 0 : 1)'
} > "$SCRATCH/main.swift"

APP_SOURCES=()
for file in Sources/Decanter/*.swift; do
  case "$(basename "$file")" in *Views.swift|AppModel.swift|Theme.swift) ;; *) APP_SOURCES+=("$file") ;; esac
done
swiftc -module-name DecanterTestRun -o "$SCRATCH/tests" "${APP_SOURCES[@]}" "$TESTS" "$SCRATCH/Harness.swift" "$SCRATCH/main.swift"
TMPDIR="$SCRATCH" "$SCRATCH/tests"
