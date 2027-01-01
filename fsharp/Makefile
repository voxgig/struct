.PHONY: inspect build test bench lint clean reset audit publish

export DOTNET_CLI_TELEMETRY_OPTOUT := 1
export DOTNET_NOLOGO := 1

inspect:
	@echo ".NET SDK version:"
	@dotnet --version

build:
	dotnet build src -v q

# The corpus runner is voxgig/omni: $OMNI_HOME, or a checkout beside this
# repository. `make test ONLY=getpath` runs the tests whose name holds that text.
test:
	dotnet build test -v q
	dotnet test/bin/Debug/net8.0/structtest.dll $(ONLY)

# Cross-port performance harness (JSON contract; see build/bench/README.md).
# The build reports to stderr, so stdout holds the JSON line alone.
bench:
	@dotnet build -c Release bench -v q -o bench/out 1>&2
	@dotnet bench/out/bench.dll

# The compiler is the linter: each project turns its warnings into errors.
# It reports a warning only on a file it compiles, hence --no-incremental.
lint:
	dotnet build src -v q --no-incremental
	dotnet build bench -v q --no-incremental

clean:
	rm -rf src/bin src/obj test/bin test/obj bench/bin bench/obj bench/out

reset: clean

# Supply-chain: fail on any NuGet dependency with a known vulnerability.
audit:
	dotnet restore src >/dev/null
	@out=$$(dotnet list src package --vulnerable --include-transitive 2>&1); \
	echo "$$out"; \
	if echo "$$out" | grep -q "has the following vulnerable packages"; then exit 1; fi

# Release: publish to NuGet, then tag fsharp/vX.Y.Z (version from the fsproj).
# Needs NuGet auth (NUGET_API_KEY env var).
VERSION := $(shell grep -m1 "<Version>" src/Struct.fsproj | sed -E "s/.*<Version>([^<]+)<.*/\1/")
TAG := fsharp/v$(VERSION)
# (The literal keeps the legacy AQL name: it must match the boru vault's dryRunFiller constant.)
BORU_DRY_RUN_FILLER := AQL-DRY-RUN-FILLER-NOT-A-REAL-SECRET
publish: test
	@if git rev-parse -q --verify "refs/tags/$(TAG)" >/dev/null; then \
	  echo "tag $(TAG) already exists — bump the fsproj first"; exit 1; fi
	@set -e; \
	token="$${GITHUB_TOKEN:-$$GH_TOKEN}"; \
	if [ "$$token" = "$(BORU_DRY_RUN_FILLER)" ]; then \
	  echo "[dry-run] boru filler token detected: would publish package and tag $(TAG); nothing pushed."; \
	  exit 0; \
	fi; \
	dotnet pack -c Release src; \
	dotnet nuget push src/bin/Release/Voxgig.Struct.FSharp.$(VERSION).nupkg --source https://api.nuget.org/v3/index.json --api-key $$NUGET_API_KEY; \
	git tag -a "$(TAG)" -m "fsharp v$(VERSION)"; \
	if [ -n "$$token" ]; then \
	  hdr="AUTHORIZATION: basic $$(printf 'x-access-token:%s' "$$token" | base64 | tr -d '\n')"; \
	  git -c http.extraheader="$$hdr" push https://github.com/voxgig/struct.git "$(TAG)"; \
	else \
	  git push origin "$(TAG)"; \
	fi; \
	echo "Published package + tag $(TAG)."
