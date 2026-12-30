-- Proofs for scripts/java-maven-build.sh and the steps in action.yml that run it.
--
-- Each proof runs one phase of the script in a scratch project with a fake `mvn` first on PATH.
-- The fake records every command it's given, one argument per field, and the MAVEN_OPTS it saw,
-- then exits with $FAKE_MVN_EXIT (default 0).
--
-- BUILD_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- stub or a mutant).

local SCRIPT = os.getenv("BUILD_SCRIPT") or (prova.root .. "/scripts/java-maven-build.sh")
local D = "docs/design/build.md#"

local FAKE = [=[#!/usr/bin/env bash
( IFS=$'\037'; printf '%s\n' "$*" ) >> "$FAKE_LOG"
printf '%s\n' "${MAVEN_OPTS-<unset>}" >> "$FAKE_OPTS_LOG"
exit "${FAKE_MVN_EXIT:-0}"
]=]

local CHECKSTYLE_POM = [[<project>
  <build><plugins><plugin>
    <artifactId>maven-checkstyle-plugin</artifactId>
  </plugin></plugins></build>
</project>
]]

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function joined(list) return table.concat(list, " ") end

-- A scratch project with the fake mvn on PATH. opts.pom: pom.xml contents (nil: no pom.xml).
local function world(t, opts)
  opts = opts or {}
  local root = t:tempdir("world")
  local w = {
    root = root, repo = root .. "/repo", bin = root .. "/bin",
    log = root .. "/mvn.log", opts_log = root .. "/mvn-opts.log", env_file = root .. "/github_env",
  }
  fs.mkdir(w.repo)
  fs.mkdir(w.bin)
  fs.write(w.bin .. "/mvn", FAKE)
  shell.run({ "chmod", "+x", w.bin .. "/mvn" }, { check = true })
  fs.write(w.log, "")
  fs.write(w.opts_log, "")
  fs.write(w.env_file, "")
  if opts.pom then fs.write(w.repo .. "/pom.xml", opts.pom) end

  -- Run one phase. env: INPUT_* and FAKE_* overrides.
  function w.run(phase, env)
    local e = {
      PATH = w.bin .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      GITHUB_ENV = w.env_file,
      FAKE_LOG = w.log,
      FAKE_OPTS_LOG = w.opts_log,
    }
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.repo, env = e, merge_stderr = true, timeout = "30s" })
    return { code = r.code, log = r.stdout }
  end

  -- Every mvn command so far, each a list of its arguments.
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = split(l, "\31") end
    return out
  end

  function w.file(path, content)
    local full = w.repo .. "/" .. path
    local dir = full:match("^(.*)/[^/]*$")
    shell.run({ "mkdir", "-p", dir }, { check = true })
    fs.write(full, content or "")
  end

  return w
end

local function opts(covers)
  return { requires = { "bash" }, covers = covers }
end

local POM = "<project></project>\n"

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs each phase, in order, under its condition", opts({ D .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  local order = {}
  for phase in action:gmatch('scripts/java%-maven%-build%.sh" (%a+)') do order[#order + 1] = phase end
  t:expect(joined(order)):equals("options lint test build package artifacts")

  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end

  -- The step block that ends at `marker`.
  local function block(marker)
    local s = action:find(marker, 1, true)
    t:expect(s ~= nil, "found " .. marker):is_true()
    local start = 1
    for i in action:gmatch("()    %- name:") do
      if i < s then start = i end
    end
    local stop = action:find("\n    %- name:", s) or #action
    return action:sub(start, stop)
  end
  local function phase(p) return block('java-maven-build.sh" ' .. p) end

  t:expect(phase("options")):never():contains("if:")
  t:expect(phase("lint")):contains("if: inputs.run-lint == 'true'")
  t:expect(phase("test")):contains("if: inputs.run-test == 'true'")
  t:expect(phase("build")):contains("if: inputs.run-build == 'true'")
  t:expect(phase("package")):contains("if: inputs.run-package == 'true'")
  t:expect(phase("artifacts")):contains("if: inputs.run-build == 'true' && success()")

  t:expect(phase("options")):contains("INPUT_MAVEN_OPTIONS: ${{ inputs.maven-options }}")
  for _, p in ipairs({ "lint", "test", "build", "package" }) do
    local b = phase(p)
    local P = p:upper()
    t:expect(b, p .. " command"):contains("INPUT_" .. P .. "_COMMAND: ${{ inputs." .. p .. "-command }}")
    t:expect(b, p .. " args"):contains("INPUT_" .. P .. "_ARGS: ${{ inputs." .. p .. "-args }}")
  end

  -- The coverage upload sits between test and build, under its condition.
  local upload = block("uses: actions/upload-artifact@")
  t:expect(upload):contains("if: inputs.archive-coverage == 'true' && inputs.run-test == 'true'")
  t:expect(upload):contains("name: test-coverage-report")
  t:expect(upload):contains("path: ${{ inputs.coverage-path }}")
  local at = action:find("uses: actions/upload-artifact@", 1, true)
  t:expect(action:find('java-maven-build.sh" test', 1, true) < at, "upload after test"):is_true()
  t:expect(at < action:find('java-maven-build.sh" build', 1, true), "upload before build"):is_true()
end)

-- ── commands are command lines ───────────────────────────────────────────────────────────────

prova.test("command and args run as one shell command line", opts({ D .. "command-lines" }), function(t)
  local w = world(t, { pom = POM })
  local r = w.run("build", { INPUT_BUILD_COMMAND = "mvn clean compile", INPUT_BUILD_ARGS = '-Dname="a b" -DskipTests' })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.calls()[1]):equals({ "clean", "compile", "-Dname=a b", "-DskipTests" })
end)

prova.test("a command line can chain commands", opts({ D .. "command-lines" }), function(t)
  local w = world(t, { pom = POM })
  local r = w.run("package", { INPUT_PACKAGE_COMMAND = "mvn package", INPUT_PACKAGE_ARGS = "&& mvn verify" })
  t:expect(r.code, r.log):equals(0)
  local calls = w.calls()
  t:expect(#calls):equals(2)
  t:expect(joined(calls[1])):equals("package")
  t:expect(joined(calls[2])):equals("verify")
end)

prova.test("each phase runs its default command", opts({ D .. "default-commands" }), function(t)
  local w = world(t, { pom = CHECKSTYLE_POM })
  w.file("src/test/java/AppTest.java", "class AppTest {}\n")
  for _, p in ipairs({ "lint", "test", "build", "package" }) do
    local r = w.run(p, {})
    t:expect(r.code, p .. ": " .. r.log):equals(0)
  end
  local calls = w.calls()
  t:expect(#calls):equals(4)
  t:expect(joined(calls[1])):equals("checkstyle:check")
  t:expect(joined(calls[2])):equals("test")
  t:expect(joined(calls[3])):equals("compile")
  t:expect(joined(calls[4])):equals("package")
end)

prova.test("a command line that isn't valid shell fails with exit 2 before anything runs", opts({ D .. "invalid-command-line" }), function(t)
  local w = world(t)
  for _, case in ipairs({
    { phase = "build", env = { INPUT_BUILD_COMMAND = "", INPUT_BUILD_ARGS = "" } },
    { phase = "lint", env = { INPUT_LINT_COMMAND = "mvn checkstyle:check &&" } },
    { phase = "test", env = { INPUT_TEST_ARGS = "-Dx=1 # note" } },
    { phase = "package", env = { INPUT_PACKAGE_ARGS = "&& mvn verify", INPUT_PACKAGE_COMMAND = "" } },
  }) do
    -- No pom.xml: the step fails anyway, as the inline block failed to parse.
    local r = w.run(case.phase, case.env)
    t:expect(r.code, case.phase .. ": " .. r.log):equals(2)
    t:expect(r.log, case.phase):never():contains("Skipping")
  end
  t:expect(#w.calls(), "nothing ran"):equals(0)
end)

prova.test("the log line and checkstyle check never run an input", opts({ D .. "inputs-are-data-elsewhere" }), function(t)
  local w = world(t, { pom = POM })
  local marker = w.root .. "/pwned"
  local command = 'mvn checkstyle:check "$(touch ' .. marker .. ')"'
  local r = w.run("lint", { INPUT_LINT_COMMAND = command })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("Running command: " .. command)
  t:expect(r.log):contains("No checkstyle plugin configuration found")
  t:expect(fs.exists(marker), "an input ran as shell code"):is_false()
  t:expect(#w.calls()):equals(0)
end)

-- ── when a phase runs ────────────────────────────────────────────────────────────────────────

prova.test("without a pom.xml every phase skips", opts({ D .. "no-pom-skips" }), function(t)
  local w = world(t)
  w.file("src/test/java/AppTest.java", "class AppTest {}\n")
  for _, p in ipairs({ "lint", "test", "build", "package" }) do
    local r = w.run(p, { INPUT_LINT_COMMAND = "mvn spotbugs:check" })
    t:expect(r.code, p .. ": " .. r.log):equals(0)
    t:expect(r.log, p):contains("No pom.xml found. Skipping")
  end
  t:expect(#w.calls()):equals(0)
end)

prova.test("a checkstyle lint needs the plugin in pom.xml", opts({ D .. "checkstyle-needs-plugin" }), function(t)
  local w = world(t, { pom = POM })
  local r = w.run("lint", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("No checkstyle plugin configuration found in pom.xml. Skipping linting.")
  t:expect(#w.calls()):equals(0)

  fs.write(w.repo .. "/pom.xml", "<project><artifactId>checkstyle-maven-plugin</artifactId></project>\n")
  t:expect(w.run("lint", {}).code):equals(0)
  t:expect(#w.calls(), "the other plugin name counts too"):equals(1)
end)

prova.test("a lint command without checkstyle runs whenever there is a pom.xml", opts({ D .. "checkstyle-needs-plugin" }), function(t)
  local w = world(t, { pom = POM })
  local r = w.run("lint", { INPUT_LINT_COMMAND = "mvn spotbugs:check", INPUT_LINT_ARGS = "-Dx=1" })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.calls()[1]):equals({ "spotbugs:check", "-Dx=1" })
end)

prova.test("tests run only with test sources", opts({ D .. "tests-need-sources" }), function(t)
  local w = world(t, { pom = POM })
  local r = w.run("test", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("No test sources found. Skipping tests.")
  t:expect(#w.calls()):equals(0)

  w.file("module/src/it/FooTests.java", "class FooTests {}\n")
  t:expect(w.run("test", {}).code):equals(0)
  t:expect(#w.calls(), "a *Tests.java anywhere counts"):equals(1)
end)

prova.test("a src/test directory alone is test sources", opts({ D .. "tests-need-sources" }), function(t)
  local w = world(t, { pom = POM })
  shell.run({ "mkdir", "-p", w.repo .. "/src/test" }, { check = true })
  t:expect(w.run("test", {}).code):equals(0)
  t:expect(#w.calls()):equals(1)
end)

-- ── failure ──────────────────────────────────────────────────────────────────────────────────

prova.test("a failing command fails its step with an annotation and exit 1", opts({ D .. "failure-fails-the-step" }), function(t)
  local w = world(t, { pom = CHECKSTYLE_POM })
  w.file("src/test/java/AppTest.java", "class AppTest {}\n")
  for p, label in pairs({ lint = "Linting", test = "Tests", build = "Build", package = "Package" }) do
    local r = w.run(p, { FAKE_MVN_EXIT = "3" })
    t:expect(r.code, p .. ": " .. r.log):equals(1)
    t:expect(r.log, p):contains("::error::" .. label .. " failed. Please check the logs above for errors.")
  end
end)

-- ── the artifact listing ─────────────────────────────────────────────────────────────────────

prova.test("the listing names packaged artifacts and compiled classes", opts({ D .. "artifacts-listed" }), function(t)
  local w = world(t)
  w.file("target/app.jar")
  w.file("target/sub/web.war")
  w.file("target/notes.txt")
  shell.run({ "mkdir", "-p", w.repo .. "/target/classes" }, { check = true })
  local r = w.run("artifacts", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("target/app.jar")
  t:expect(r.log):contains("target/sub/web.war")
  t:expect(r.log):never():contains("notes.txt")
  t:expect(r.log):contains("Compiled classes available in target/classes/")
  t:expect(#w.calls()):equals(0)
end)

prova.test("the listing stops at 20 artifacts", opts({ D .. "artifacts-listed" }), function(t)
  local w = world(t)
  for i = 1, 25 do w.file("target/a" .. i .. ".jar") end
  local r = w.run("artifacts", {})
  t:expect(r.code, r.log):equals(0)
  local n = 0
  for _ in r.log:gmatch("%.jar") do n = n + 1 end
  t:expect(n):equals(20)
end)

prova.test("without target/ the listing says so", opts({ D .. "artifacts-listed" }), function(t)
  local w = world(t)
  local r = w.run("artifacts", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("No target directory found")
end)

-- ── maven options ────────────────────────────────────────────────────────────────────────────

prova.test("maven-options stays in its own step", opts({ D .. "maven-options-step-local" }), function(t)
  local w = world(t, { pom = POM })
  local r = w.run("options", { INPUT_MAVEN_OPTIONS = "-B -q" })
  t:expect(r.code, r.log):equals(0)
  t:expect(fs.read(w.env_file), "GITHUB_ENV"):equals("")
  t:expect(#w.calls(), "the options step runs no mvn"):equals(0)
  t:expect(w.run("build", {}).code):equals(0)
  t:expect(lines(fs.read(w.opts_log))[1], "MAVEN_OPTS the build saw"):equals("<unset>")
end)
