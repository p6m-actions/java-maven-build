#!/usr/bin/env bash
# The logic of p6m-actions/java-maven-build, one phase per invocation:
#
#   java-maven-build.sh options | lint | test | build | package | artifacts
#
# action.yml runs each phase as its own step. Inputs arrive as INPUT_* environment variables, never
# interpolated into the script:
#
#   INPUT_MAVEN_OPTIONS     maven-options (default "-B -q")
#   INPUT_LINT_COMMAND      lint-command (default "mvn checkstyle:check")
#   INPUT_LINT_ARGS         lint-args
#   INPUT_TEST_COMMAND      test-command (default "mvn test")
#   INPUT_TEST_ARGS         test-args
#   INPUT_BUILD_COMMAND     build-command (default "mvn compile")
#   INPUT_BUILD_ARGS        build-args
#   INPUT_PACKAGE_COMMAND   package-command (default "mvn package")
#   INPUT_PACKAGE_ARGS      package-args
#
# The *-command and *-args inputs are shell command lines by design: "COMMAND ARGS" runs as the
# shell would run it typed on one line, as it did when action.yml interpolated them into the step.
# A default applies only when the variable is unset, so an input set to "" stays empty, as it did
# (and an empty command line fails the step; see require_valid).
#
# GitHub runs a `shell: bash` step with `bash -e -o pipefail`; the script sets the same, so every
# command behaves as it did inline. The specification is docs/design/build.md.
set -eo pipefail

maven_options="${INPUT_MAVEN_OPTIONS--B -q}"
lint_command="${INPUT_LINT_COMMAND-mvn checkstyle:check}"
lint_args="${INPUT_LINT_ARGS-}"
test_command="${INPUT_TEST_COMMAND-mvn test}"
test_args="${INPUT_TEST_ARGS-}"
build_command="${INPUT_BUILD_COMMAND-mvn compile}"
build_args="${INPUT_BUILD_ARGS-}"
package_command="${INPUT_PACKAGE_COMMAND-mvn package}"
package_args="${INPUT_PACKAGE_ARGS-}"

phase="${1:-}"

# Inline, the step's `if pom.xml ... fi` block held "COMMAND ARGS || { ... }", and bash parses a
# block whole before running it: a command line that isn't valid shell (an empty one, a dangling
# `&&`, a trailing `# comment` that swallows the `|| {`) failed the step with exit 2 before the
# block ran, pom.xml or not. Parse the same construct here to fail the same way.
require_valid() {
  bash -n -c "$1 || {
  :
}" || exit 2
}

# Run "COMMAND ARGS" as a shell command line; on failure, annotate and fail the step.
run_or_fail() {
  local what="$1" command_line="$2"
  eval "$command_line" || {
    echo "::error::$what failed. Please check the logs above for errors."
    exit 1
  }
}

case "$phase" in
  options)
    # Exported into this step's shell only: nothing here reaches a later step.
    export MAVEN_OPTS="$maven_options"
    ;;

  lint)
    echo "::group::Running Lint"
    echo "Running command: $lint_command $lint_args"
    require_valid "$lint_command $lint_args"

    # Check if pom.xml exists
    if [ -f "pom.xml" ]; then
      # Check if using checkstyle plugin and it's configured
      if [[ "$lint_command" == *"checkstyle"* ]]; then
        if grep -q "maven-checkstyle-plugin\|checkstyle-maven-plugin" pom.xml; then
          run_or_fail "Linting" "$lint_command $lint_args"
        else
          echo "No checkstyle plugin configuration found in pom.xml. Skipping linting."
        fi
      else
        run_or_fail "Linting" "$lint_command $lint_args"
      fi
    else
      echo "No pom.xml found. Skipping linting."
    fi
    echo "::endgroup::"
    ;;

  test)
    echo "::group::Running Tests"
    echo "Running command: $test_command $test_args"
    require_valid "$test_command $test_args"

    # Check if pom.xml exists
    if [ -f "pom.xml" ]; then
      # Check if test sources exist
      if [ -d "src/test" ] || find . -name "*Test.java" -o -name "*Tests.java" | grep -q .; then
        run_or_fail "Tests" "$test_command $test_args"
      else
        echo "No test sources found. Skipping tests."
      fi
    else
      echo "No pom.xml found. Skipping tests."
    fi
    echo "::endgroup::"
    ;;

  build)
    echo "::group::Running Build"
    echo "Running command: $build_command $build_args"
    require_valid "$build_command $build_args"

    # Check if pom.xml exists
    if [ -f "pom.xml" ]; then
      run_or_fail "Build" "$build_command $build_args"
    else
      echo "No pom.xml found. Skipping build."
    fi
    echo "::endgroup::"
    ;;

  package)
    echo "::group::Running Package"
    echo "Running command: $package_command $package_args"
    require_valid "$package_command $package_args"

    # Check if pom.xml exists
    if [ -f "pom.xml" ]; then
      run_or_fail "Package" "$package_command $package_args"
    else
      echo "No pom.xml found. Skipping package."
    fi
    echo "::endgroup::"
    ;;

  artifacts)
    echo "::group::Built Artifacts"
    if [ -d "target" ]; then
      echo "Built artifacts in target/:"
      find target -name "*.jar" -o -name "*.war" -o -name "*.ear" 2>/dev/null | head -20 || echo "No packaged artifacts found"
      if [ -d "target/classes" ]; then
        echo "Compiled classes available in target/classes/"
      fi
    else
      echo "No target directory found"
    fi
    echo "::endgroup::"
    ;;

  *)
    echo "usage: java-maven-build.sh options|lint|test|build|package|artifacts" >&2
    exit 2
    ;;
esac
