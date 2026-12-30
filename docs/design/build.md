# Build

This document specifies what `java-maven-build` does with its inputs: the commands it runs, when
it skips them, and how it fails. The logic is `scripts/java-maven-build.sh`, one phase per step of
`action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/build.prova.lua`. The proofs run the script in a scratch project with a fake `mvn` on
`PATH` that records every command it's given and exits as the proof asks.

One step is delegated and not proven here: `actions/upload-artifact` archives `coverage-path` as
`test-coverage-report`. Whether a real `mvn` builds your project is your project's business; these
proofs pin down the commands the action runs and the conditions it runs them under.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs the phases in this order: options, lint when `run-lint` is `true`, test when
`run-test` is `true`, the coverage upload when `archive-coverage` and `run-test` are both `true`,
build when `run-build` is `true`, package when `run-package` is `true`, and the artifact listing
when `run-build` is `true` and every earlier step succeeded. Each bash step hands the inputs it
reads to the script through `INPUT_*` environment variables and interpolates none into its `run`
line.

## Commands are command lines

<!-- claim: command-lines -->
Each phase runs `COMMAND ARGS`, its `*-command` input followed by its `*-args` input, as one shell
command line, the same as it would run typed into a shell. Quotes in either input group words into
one argument, and `&&` or `|` chain commands, as they did when the step interpolated the inputs
into its script.

<!-- claim: default-commands -->
Without inputs, lint runs `mvn checkstyle:check`, test runs `mvn test`, build runs `mvn compile`,
and package runs `mvn package`, each with no further arguments.

<!-- claim: invalid-command-line -->
A command line that isn't valid shell, such as an empty one, one ending in `&&`, or one whose
trailing `# comment` swallows the rest of the line, fails the step with exit code 2 before the
phase looks for `pom.xml` or runs anything. This is how the step failed when bash parsed the
interpolated inputs as part of its script.

<!-- claim: inputs-are-data-elsewhere -->
Outside that command line, an input is data: the `Running command:` log line and the checkstyle
check read the inputs as text, so quotes or `$(...)` in an input are printed or matched as written
and never run there.

Before the logic moved into a script, the inputs were interpolated into those lines too, so the log
line printed `-Dx="a b"` as `-Dx=a b`, and a `$(...)` in `lint-command` ran in the log line and the
checkstyle check as well as in the command line.

## When a phase runs

<!-- claim: no-pom-skips -->
Lint, test, build and package each run nothing when there is no `pom.xml` in the working
directory. The step logs `No pom.xml found. Skipping ...` and succeeds.

<!-- claim: checkstyle-needs-plugin -->
When `lint-command` contains `checkstyle`, lint runs only if `pom.xml` mentions
`maven-checkstyle-plugin` or `checkstyle-maven-plugin`; otherwise it logs that no checkstyle
plugin configuration was found and succeeds. A lint command without `checkstyle` runs whenever
there is a `pom.xml`.

<!-- claim: tests-need-sources -->
Test runs only when there is a `src/test` directory or a file named `*Test.java` or `*Tests.java`
anywhere under the working directory. Otherwise it logs `No test sources found. Skipping tests.`
and succeeds.

## Failure

<!-- claim: failure-fails-the-step -->
When a phase's command exits non-zero, the step writes an `::error::` annotation naming the phase
(`Linting failed`, `Tests failed`, `Build failed`, `Package failed`) and fails with exit code 1,
whatever code the command returned.

## The artifact listing

<!-- claim: artifacts-listed -->
The artifact listing prints up to 20 `.jar`, `.war` and `.ear` files under `target/`, and notes
`target/classes/` when it exists. Without a `target/` directory it logs `No target directory found`.
It runs no command and never fails the step.

## Maven options

<!-- claim: maven-options-step-local -->
The options step exports `MAVEN_OPTS` as `maven-options` in its own shell only. It writes nothing
to `GITHUB_ENV`, so no later step, and no Maven command the action runs, sees `maven-options`.

This is the action's behaviour today, recorded so a change to it is deliberate. Note that
`MAVEN_OPTS` holds JVM options; the default `-B -q` are `mvn` arguments, and the JVM would refuse
them if the variable did reach Maven.
