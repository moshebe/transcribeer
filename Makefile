GITHUB_USER  = moshebe
APP_ENTITLEMENTS = gui/Transcribeer.entitlements.plist
# Code signing identity. Defaults to a local self-signed cert "Transcribeer Dev"
# so TCC permissions (microphone, system audio recording) persist across rebuilds.
# Create once via Keychain Access → Certificate Assistant → Create a Certificate
# (Name: "Transcribeer Dev", Identity Type: Self Signed Root, Type: Code Signing).
# Override to "-" for ad-hoc, or to a Developer ID for release builds.
CODESIGN_IDENTITY ?= Transcribeer Dev
# Resolve to ad-hoc if the configured identity is missing from the keychain, so
# `make dev` still works on fresh clones. All codesign calls use this resolved
# value; the unresolved CODESIGN_IDENTITY is only used for the warning message.
EFFECTIVE_IDENTITY := $(shell security find-identity -v -p codesigning 2>/dev/null | grep -q '"$(CODESIGN_IDENTITY)"' && printf '%s' '$(CODESIGN_IDENTITY)' || printf '%s' '-')

PLIST_LABEL  = com.transcribeer.dev
PLIST_PATH   = $(HOME)/Library/LaunchAgents/$(PLIST_LABEL).plist
LOG_DIR      = $(HOME)/.transcribeer/log
PROJECT_DIR  = $(CURDIR)

APP_BUNDLE   = $(PROJECT_DIR)/gui/.build/Transcribeer.app
APP_CONTENTS = $(APP_BUNDLE)/Contents
APP_MACOS    = $(APP_CONTENTS)/MacOS
APP_RESOURCES = $(APP_CONTENTS)/Resources
# Stamp file touched after a successful bundle assemble+sign. Used to skip the
# whole cp/codesign/agent-restart dance when nothing actually changed.
# Lives outside the bundle so the bundle signature does not have to seal a
# foreign file.
APP_STAMP    = $(PROJECT_DIR)/gui/.build/.build-dev.stamp
# Backup of the unsigned release binary as it was when last bundled. We compare
# the freshly-built release binary against this — not against the bundle binary,
# which codesign rewrites in place — to decide whether a rebuild is needed.
# Lives outside the bundle for the same reason as APP_STAMP: in Contents/MacOS
# codesign would treat it as nested code, and it has no signature of its own
# (SIGN_BUNDLE runs without --deep), so signing the bundle would fail.
APP_UNSIGNED_BACKUP = $(PROJECT_DIR)/gui/.build/TranscribeerApp.unsigned
# Read-only MCP server (gui target TranscribeerMCP). It ships next to the app
# binary, so a brew/DMG install has it at
# /Applications/Transcribeer.app/Contents/MacOS/transcribeer-mcp. Nothing
# starts it: an AI assistant runs it after the user adds it there.
MCP_BINARY   = transcribeer-mcp
MCP_IDENTIFIER = com.transcribeer.mcp
MCP_UNSIGNED_BACKUP = $(PROJECT_DIR)/gui/.build/$(MCP_BINARY).unsigned
# Sign inside-out: the MCP server first with its own identifier and no
# entitlements (it reads files only), then the bundle. The bundle step has no
# --deep, so it keeps the server's signature instead of giving it the app's
# entitlements (microphone, calendars, JIT). Each step falls back to signing
# without the hardened runtime, like before.
SIGN_MCP = codesign --force --sign "$(EFFECTIVE_IDENTITY)" --identifier $(MCP_IDENTIFIER) --options runtime $(APP_MACOS)/$(MCP_BINARY) 2>/dev/null || \
	  codesign --force --sign "$(EFFECTIVE_IDENTITY)" --identifier $(MCP_IDENTIFIER) $(APP_MACOS)/$(MCP_BINARY)
SIGN_BUNDLE = codesign --force --sign "$(EFFECTIVE_IDENTITY)" --entitlements $(APP_ENTITLEMENTS) --options runtime $(APP_BUNDLE) 2>/dev/null || \
	  codesign --force --sign "$(EFFECTIVE_IDENTITY)" --entitlements $(APP_ENTITLEMENTS) $(APP_BUNDLE)

# SwiftPM resource bundles (e.g. swift-transformers_Hub.bundle, which WhisperKit
# needs to load a tokenizer). Each module's generated `Bundle.module` accessor
# looks in Contents/Resources and calls fatalError when the bundle is missing,
# so they must ship inside the .app.
SPM_BUNDLES_DIR = gui/.build/release
COPY_SPM_BUNDLES = for b in $(SPM_BUNDLES_DIR)/*.bundle; do \
		[ -d "$$b" ] || continue; \
		rm -rf "$(APP_RESOURCES)/$${b\#\#*/}"; \
		ditto "$$b" "$(APP_RESOURCES)/$${b\#\#*/}"; \
	done
# tinyasr is Apache-2.0: its license text ships with the binary that links it.
TINYASR_LICENSE = gui/Vendor/TinyASR.xcframework/LICENSE
COPY_TINYASR_LICENSE = mkdir -p "$(APP_RESOURCES)/Licenses" \
	&& cp $(TINYASR_LICENSE) "$(APP_RESOURCES)/Licenses/tinyasr-LICENSE.txt"

# App icon: build Contents/Resources/AppIcon.icns from assets/logo.png when the
# logo is newer than the icon (or the icon is missing). Info.plist names it in
# CFBundleIconFile, the Dock badge code loads it, and make-dmg.sh uses it as the
# volume icon. build-dev and build-release both run it, so the release bundle
# gets the same icon as the dev bundle.
APP_ICON_SOURCE = assets/logo.png
APP_ICON = $(APP_RESOURCES)/AppIcon.icns
INSTALL_APP_ICON = if [ -f $(APP_ICON_SOURCE) ] && [ $(APP_ICON_SOURCE) -nt $(APP_ICON) ]; then \
		iconset_root="$$(mktemp -d /tmp/transcribeer-iconset.XXXXXX)"; \
		iconset_dir="$$iconset_root/AppIcon.iconset"; \
		mkdir -p "$$iconset_dir"; \
		for spec in 16:16x16 32:16x16@2x 32:32x32 64:32x32@2x 128:128x128 \
			256:128x128@2x 256:256x256 512:256x256@2x 512:512x512 1024:512x512@2x; do \
			sips -z "$${spec%%:*}" "$${spec%%:*}" $(APP_ICON_SOURCE) \
				--out "$$iconset_dir/icon_$${spec\#*:}.png" >/dev/null; \
		done; \
		rm -f $(APP_ICON); \
		iconutil --convert icns --output $(APP_ICON) "$$iconset_dir"; \
		rm -rf "$$iconset_root"; \
	fi
SPM_BUNDLES_PRESENT = for b in $(SPM_BUNDLES_DIR)/*.bundle; do \
		[ ! -d "$$b" ] || [ -d "$(APP_RESOURCES)/$${b\#\#*/}" ] || exit 1; \
	done

# Side-by-side dev variant: distinct bundle id so it can run alongside a
# normally-installed Transcribeer without conflicting over the menu bar slot
# or the launch-agent socket. MenuBarIcon shows a small orange "D" badge at
# runtime when it detects this suffix.
DEV_VARIANT_BUNDLE   = $(PROJECT_DIR)/gui/.build/Transcribeer-dev.app
DEV_VARIANT_BUNDLE_ID = com.transcribeer.menubar.dev
DEV_VARIANT_NAME     = Transcribeer (dev)

# Copy (see spotlight-link below) into ~/Applications so Spotlight
# (Cmd+Space) and the Login Items picker can find the dev build by name,
# same as a brew/DMG install would land in /Applications. ~/Applications
# needs no sudo/admin-group write access and is indexed by Spotlight by
# default even when the repo's own dev tree is excluded.
SPOTLIGHT_APP_DIR    = $(HOME)/Applications
SPOTLIGHT_APP_LINK   = $(SPOTLIGHT_APP_DIR)/Transcribeer.app
LSREGISTER = /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister

# Override with: make obsidian-plugin OBSIDIAN_VAULT=/path/to/your/vault
OBSIDIAN_VAULT ?= $(HOME)/Library/Mobile Documents/com~apple~CloudDocs/$(shell id -un)
OBSIDIAN_PLUGIN_DIR = $(OBSIDIAN_VAULT)/.obsidian/plugins/transcribeer

.PHONY: gui gui-build gui-build-release build-dev build-release build-dev-variant gui-dev-variant logs help dev dev-uninstall dev-restart start stop open spotlight-link obsidian-plugin lint lint-fix lint-strict clean reset-mac-permissions sign check-identity setup-dev-cert verify-capture e2e tinyasr dmg release

help:
	@echo "dev targets:"
	@echo "  make dev            install locally + register as launch agent"
	@echo "                      (also links the app into ~/Applications for Spotlight)"
	@echo "  make dev-uninstall  unload agent + remove plist + remove ~/Applications link"
	@echo "  make dev-restart    restart the launch agent"
	@echo "  make start          ensure the dev agent is loaded and running (no rebuild)"
	@echo "                      (also links the app into ~/Applications for Spotlight)"
	@echo "  make open           focus the running app (or launch it if not running)"
	@echo "  make stop           stop the running dev agent process (keeps plist)"
	@echo "  make spotlight-link link the built app into ~/Applications for Spotlight"
	@echo "  make build-dev          build Swift GUI as .app bundle (with DEV badge)"
	@echo "  make build-release      build Swift GUI as .app bundle (no DEV badge)"
	@echo "  make gui                build + launch .app bundle (with DEV badge)"
	@echo "  make gui-build          build Swift binary only (no bundle, with DEV badge)"
	@echo "  make gui-build-release  build Swift binary only (no bundle, no DEV badge)"
	@echo "  make build-dev-variant  build a side-by-side 'dev' bundle that runs alongside a main install"
	@echo "  make gui-dev-variant    build-dev-variant + launch"
	@echo "  make reset-mac-permissions  kill processes + reset mic/system-audio TCC entries"
	@echo "  make sign           resign app bundle with CODESIGN_IDENTITY"
	@echo "  make check-identity validate CODESIGN_IDENTITY exists in keychain"
	@echo "  make setup-dev-cert create local self-signed code signing cert (idempotent)"
	@echo "  make logs           stream transcribeer process logs"
	@echo "  make obsidian-plugin  build + install Obsidian plugin into vault"
	@echo "  make lint           run swiftlint (requires: brew install swiftlint)"
	@echo "  make lint-fix       auto-fix swiftlint-correctable violations"
	@echo "  make lint-strict    run swiftlint with --strict (warnings fail)"
	@echo "  make e2e             end-to-end gates: session format contracts, pipeline against a mock"
	@echo "                       OpenAI server, speech fixtures through the app's transcription code"
	@echo "                       (downloads $(E2E_MODEL) and the TinyASR models once)"
	@echo "  make tinyasr         build the tinyasr static library (needs cargo; other targets run it)"
	@echo "  make verify-capture  manual real-audio pipeline check (needs built .app + TCC)"
	@echo "  make dmg             build release .app then package as dist/Transcribeer-<version>.dmg"
	@echo "  make release VERSION=x.y.z  tag + push, then start the Release workflow (gh)"


# ── lint ──────────────────────────────────────────────────────────────────────
lint:
	@command -v swiftlint >/dev/null || { echo "swiftlint not installed. Run: brew install swiftlint"; exit 1; }
	swiftlint lint --config $(PROJECT_DIR)/.swiftlint.yml

lint-fix:
	@command -v swiftlint >/dev/null || { echo "swiftlint not installed. Run: brew install swiftlint"; exit 1; }
	swiftlint lint --fix --config $(PROJECT_DIR)/.swiftlint.yml

lint-strict:
	@command -v swiftlint >/dev/null || { echo "swiftlint not installed. Run: brew install swiftlint"; exit 1; }
	swiftlint lint --strict --config $(PROJECT_DIR)/.swiftlint.yml

# ── e2e (no API keys, no TCC, no audio hardware) ──────────────────────────────
# 1. Contract tests (SessionFormatContractTests, also part of `swift test`):
#    pinned session folders in tests/e2e/sessions still load, and the writers
#    still produce their shape.
# 2. Pipeline gate (PipelineE2ETests, also part of `swift test`): a session
#    folder through PipelineRunner.processSession against a local mock of the
#    OpenAI API (cloud transcription + summary), then the files on disk.
# 3. MCP server (TranscribeerMCPTests, also part of `swift test`): the session
#    reader on the pinned sessions, the protocol in-process, and the built
#    transcribeer-mcp binary over pipes.
# 4. Speech fixture gate: tests/e2e/fixtures through DualSourceTranscriber with
#    a small WhisperKit model, fails when a fixture's WER is above its maxWER.
#    The model lands in ~/.transcribeer/models (the app's cache) on first run.
# 5. The same fixtures through TinyASRTranscriber: once with each fixture's
#    language, once with automatic language detection.
E2E_MODEL ?= openai_whisper-tiny

e2e: tinyasr
	cd gui && swift test --filter 'TranscribeerE2ETests|SessionFormatContractTests|PipelineE2ETests|TranscribeerMCPTests'
	cd gui && swift run TranscribeerE2E --fixtures ../tests/e2e/fixtures --model "$(E2E_MODEL)"
	cd gui && swift run TranscribeerE2E --fixtures ../tests/e2e/fixtures --engine tinyasr
	cd gui && swift run TranscribeerE2E --fixtures ../tests/e2e/fixtures --engine tinyasr --language auto

# ── tinyasr static library ────────────────────────────────────────────────────
# gui/Package.swift links gui/Vendor/TinyASR.xcframework, which is not in git.
# The script builds it from a pinned commit and does nothing when it is current.
tinyasr:
	@bash $(PROJECT_DIR)/scripts/build-tinyasr.sh

# ── verify capture (manual E2E, needs built .app + TCC) ────────────────────
verify-capture:
	@bash $(PROJECT_DIR)/scripts/verify-capture.sh

# ── clean ─────────────────────────────────────────────────────────────────────
clean:
	rm -rf gui/.build capture/.build
	rm -f $(APP_STAMP)
	@echo "✓ build caches cleared"

# ── dev install + launch agent ────────────────────────────────────────────────
define PLIST_CONTENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$(PLIST_LABEL)</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(APP_MACOS)/TranscribeerApp</string>
    <string>--background</string>
  </array>
  <key>WorkingDirectory</key>
  <string>$(PROJECT_DIR)</string>
  <key>RunAtLoad</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$(LOG_DIR)/transcribeer.log</string>
  <key>StandardErrorPath</key>
  <string>$(LOG_DIR)/transcribeer.log</string>
  <key>LimitLoadToSessionType</key>
  <array>
    <string>Aqua</string>
    <string>Background</string>
    <string>LoginWindow</string>
    <string>StandardIO</string>
    <string>System</string>
  </array>
</dict>
</plist>
endef
export PLIST_CONTENT

# ── codesign helpers ────────────────────────────────────────────────────────────────────
# setup-dev-cert: create the "Transcribeer Dev" self-signed code signing cert
# in the login keychain and trust it for code signing. Idempotent.
setup-dev-cert:
	@set -e; \
	if [ "$(CODESIGN_IDENTITY)" = "-" ]; then \
	  echo "→ CODESIGN_IDENTITY=- (ad-hoc); skipping cert setup"; exit 0; \
	fi; \
	case "$(CODESIGN_IDENTITY)" in \
	  Apple*|"Developer ID"*|"Mac Developer"*) \
	    echo "→ CODESIGN_IDENTITY='$(CODESIGN_IDENTITY)' is an Apple-issued identity; skipping self-signed cert setup"; exit 0;; \
	esac; \
	if security find-identity -v -p codesigning | grep -q '"$(CODESIGN_IDENTITY)"'; then \
	  echo "✓ $(CODESIGN_IDENTITY) already installed"; \
	  exit 0; \
	fi; \
	echo "→ creating self-signed code signing cert '$(CODESIGN_IDENTITY)'"; \
	WORK=$$(mktemp -d); \
	trap "rm -rf $$WORK" EXIT; \
	printf '%s\n' \
	  '[ req ]' \
	  'distinguished_name = req_dn' \
	  'x509_extensions    = v3_ca' \
	  'prompt             = no' \
	  '' \
	  '[ req_dn ]' \
	  'CN = $(CODESIGN_IDENTITY)' \
	  '' \
	  '[ v3_ca ]' \
	  'basicConstraints     = critical, CA:FALSE' \
	  'keyUsage             = critical, digitalSignature' \
	  'extendedKeyUsage     = critical, codeSigning' \
	  'subjectKeyIdentifier = hash' > $$WORK/cert.cnf; \
	openssl req -x509 -newkey rsa:2048 -nodes \
	  -keyout $$WORK/key.pem -out $$WORK/cert.pem \
	  -days 3650 -config $$WORK/cert.cnf 2>/dev/null; \
	openssl pkcs12 -export -legacy \
	  -out $$WORK/cert.p12 -inkey $$WORK/key.pem -in $$WORK/cert.pem \
	  -name "$(CODESIGN_IDENTITY)" -passout pass:tmp; \
	security import $$WORK/cert.p12 -k $$HOME/Library/Keychains/login.keychain-db \
	  -P tmp -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productsign; \
	security add-trusted-cert -p codeSign -k $$HOME/Library/Keychains/login.keychain-db $$WORK/cert.pem; \
	echo "✓ cert installed:"; \
	security find-identity -v -p codesigning | grep "$(CODESIGN_IDENTITY)" | sed 's/^/    /'


# check-identity: verify $(CODESIGN_IDENTITY) is usable. Ad-hoc ("-") always
# ok; named identity must exist in the login keychain.
check-identity:
	@if [ "$(EFFECTIVE_IDENTITY)" = "-" ] && [ "$(CODESIGN_IDENTITY)" != "-" ]; then \
		echo "⚠  codesign identity '$(CODESIGN_IDENTITY)' not found in keychain — falling back to ad-hoc."; \
		echo "   macOS will re-prompt for mic/screen permissions after every rebuild."; \
		echo "   To fix: Keychain Access → Certificate Assistant → Create a Certificate"; \
		echo "           Name: $(CODESIGN_IDENTITY)  Identity Type: Self Signed Root  Type: Code Signing"; \
	elif [ "$(EFFECTIVE_IDENTITY)" = "-" ]; then \
		echo "⚠  using ad-hoc signing — macOS will re-prompt for permissions after every rebuild."; \
	else \
		echo "✓ codesign identity: $(EFFECTIVE_IDENTITY)"; \
	fi

# sign: (re)sign existing app bundle with $(CODESIGN_IDENTITY) without
# rebuilding. Useful after changing CODESIGN_IDENTITY or when a prior build
# used ad-hoc.
sign: check-identity
	@if [ -d $(APP_BUNDLE) ]; then \
		echo "→ signing $(APP_BUNDLE)"; \
		if [ -f $(APP_MACOS)/$(MCP_BINARY) ]; then $(SIGN_MCP); fi; \
		$(SIGN_BUNDLE); \
	else \
		echo "→ skip app bundle (not built)"; \
	fi
	@echo "✓ signed. Current state:"
	@[ -d $(APP_BUNDLE) ] && codesign -dv $(APP_BUNDLE) 2>&1 | grep -E 'Authority|Signature|Identifier' | sed 's/^/    app-bundle:  /' || true

# `make dev` stops the running agent BEFORE re-codesigning the bundle so
# launchd can't try to relaunch into a half-signed binary ("Launch Constraint
# Violation" / CODESIGNING). The binary inside the bundle is then swapped via
# atomic rename in `build-dev` so even a still-running instance survives the
# replace cleanly until launchctl kickstart restarts it below.
#
# To avoid restarting (and thus dropping the menubar) on no-op runs, we record
# $(APP_STAMP)'s mtime before invoking build-dev. If the stamp didn't move,
# nothing was rebuilt and we leave the running agent alone.
dev: setup-dev-cert
	@mkdir -p $(LOG_DIR)
	@: "Reference file captures the stamp's mtime before build-dev runs."; \
	: "Using touch -r + test -nt is portable across BSD and GNU coreutils,"; \
	: "unlike stat -f %m (BSD) vs stat -c %Y (GNU) which diverge on this box."; \
	ref=$$(mktemp -t transcribeer-stamp-ref.XXXXXX); \
	trap 'rm -f $$ref' EXIT; \
	if [ -f $(APP_STAMP) ]; then touch -r $(APP_STAMP) $$ref; else : > $$ref; fi; \
	agent_running=0; \
	if launchctl list $(PLIST_LABEL) >/dev/null 2>&1; then agent_running=1; fi; \
	$(MAKE) --no-print-directory build-dev || exit $$?; \
	$(MAKE) --no-print-directory spotlight-link; \
	if [ -f $(APP_STAMP) ] && [ ! $(APP_STAMP) -nt $$ref ] && [ $$agent_running -eq 1 ]; then \
		echo "✓ no rebuild needed — leaving running agent alone"; \
		echo "  logs: $(LOG_DIR)/transcribeer.log"; \
		exit 0; \
	fi; \
	if [ $$agent_running -eq 1 ]; then \
		launchctl kill SIGTERM gui/$$(id -u)/$(PLIST_LABEL) 2>/dev/null || true; \
		while launchctl list $(PLIST_LABEL) 2>/dev/null | grep -q '"PID" ='; do sleep 0.1; done; \
		launchctl kickstart gui/$$(id -u)/$(PLIST_LABEL); \
		echo "✓ transcribeer restarted (TCC preserved)"; \
	else \
		echo "$$PLIST_CONTENT" > $(PLIST_PATH); \
		launchctl bootstrap gui/$$(id -u) $(PLIST_PATH); \
		echo "✓ transcribeer dev agent installed and running"; \
	fi; \
	echo "  logs: $(LOG_DIR)/transcribeer.log"

dev-uninstall:
	@launchctl bootout gui/$$(id -u)/$(PLIST_LABEL) 2>/dev/null || true
	@rm -f $(PLIST_PATH)
	@if [ -f $(SPOTLIGHT_APP_LINK).managed ]; then \
		rm -rf $(SPOTLIGHT_APP_LINK) $(SPOTLIGHT_APP_LINK).managed; \
		echo "✓ removed $(SPOTLIGHT_APP_LINK)"; \
	fi
	@echo "✓ transcribeer dev agent removed"

dev-restart:
	@launchctl kickstart -k gui/$$(id -u)/$(PLIST_LABEL)
	@echo "✓ transcribeer dev agent restarted"

# start: ensure the dev agent is loaded AND its process is actually running.
# Useful when the agent is loaded but the process was killed manually — the
# plist has no KeepAlive, so launchd won't relaunch it on its own. `make dev`
# short-circuits in that state because it only checks whether the agent is
# loaded, not whether the process is alive.
start:
	@mkdir -p $(LOG_DIR)
	@if [ ! -d $(APP_BUNDLE) ]; then \
		echo "✗ app bundle missing: $(APP_BUNDLE) — run 'make dev' first"; exit 1; \
	fi
	@if ! launchctl list $(PLIST_LABEL) >/dev/null 2>&1; then \
		echo "$$PLIST_CONTENT" > $(PLIST_PATH); \
		launchctl bootstrap gui/$$(id -u) $(PLIST_PATH); \
		echo "✓ transcribeer dev agent installed and running"; \
	elif launchctl list $(PLIST_LABEL) 2>/dev/null | grep -q '"PID" ='; then \
		echo "✓ transcribeer already running"; \
	else \
		launchctl kickstart gui/$$(id -u)/$(PLIST_LABEL); \
		echo "✓ transcribeer started"; \
	fi
	@$(MAKE) --no-print-directory spotlight-link
	@echo "  logs: $(LOG_DIR)/transcribeer.log"

stop:
	@if launchctl list $(PLIST_LABEL) 2>/dev/null | grep -q '"PID" ='; then \
		launchctl kill SIGTERM gui/$$(id -u)/$(PLIST_LABEL) 2>/dev/null || true; \
		while launchctl list $(PLIST_LABEL) 2>/dev/null | grep -q '"PID" ='; do sleep 0.1; done; \
		echo "✓ transcribeer stopped (agent still loaded; 'make start' to relaunch)"; \
	else \
		echo "✓ transcribeer not running"; \
	fi

# open: focus the app if already running, otherwise launch it.
# Uses `open -b` (bundle id) so macOS activates the existing instance rather
# than spawning a second one. Falls back to opening the bundle path directly
# if the bundle id lookup fails.
open:
	@if [ ! -d $(APP_BUNDLE) ]; then \
		echo "✗ app bundle missing: $(APP_BUNDLE) — run 'make dev' first"; exit 1; \
	fi
	@open -b com.transcribeer.menubar $(APP_BUNDLE) 2>/dev/null || open $(APP_BUNDLE)
	@echo "✓ transcribeer opened"

# spotlight-link: copy (not symlink) the built dev bundle into ~/Applications
# so Spotlight (Cmd+Space) and the Login Items file picker can find it by
# name, the same way a brew/DMG install lands in /Applications.
#
# Must be a real copy, not a symlink: many dev setups exclude ~/dev (or the
# whole home-dev tree) from Spotlight indexing to avoid churning through
# every repo's build artifacts. A symlink's target still resolves into that
# excluded tree — Spotlight has to read Contents/Info.plist to classify
# something as an app bundle, and that file would still live under the
# excluded path — so it never gets indexed. Copying the bytes into
# ~/Applications sidesteps the exclusion entirely.
#
# A marker file *next to* the bundle (Transcribeer.app.managed, not inside
# it) identifies a copy we made, so re-runs know it's safe to refresh and
# dev-uninstall knows it's safe to delete — without ever touching a real,
# unrelated app that happens to live at the same path. The marker must live
# outside the bundle: any extra file added inside Contents/ invalidates the
# code signature under `codesign --verify --strict` (sealed resource
# mismatch), even though the app still runs fine unsigned-check-wise.
#
# Swap via rm+mv (not an in-place overwrite) so a copy the user already
# launched from ~/Applications keeps running against its old, now-unlinked
# inode instead of crashing on a half-rewritten binary — same reasoning as
# the atomic rename in build-dev.
spotlight-link:
	@if [ ! -d $(APP_BUNDLE) ]; then \
		echo "✗ app bundle missing: $(APP_BUNDLE) — run 'make dev' first"; exit 1; \
	fi
	@mkdir -p $(SPOTLIGHT_APP_DIR)
	@if [ -e $(SPOTLIGHT_APP_LINK) ] && [ ! -f $(SPOTLIGHT_APP_LINK).managed ]; then \
		echo "⚠  $(SPOTLIGHT_APP_LINK) exists and isn't a copy we manage — leaving it alone"; \
	elif cmp -s $(APP_MACOS)/TranscribeerApp $(SPOTLIGHT_APP_LINK)/Contents/MacOS/TranscribeerApp 2>/dev/null \
	     && cmp -s $(APP_MACOS)/$(MCP_BINARY) $(SPOTLIGHT_APP_LINK)/Contents/MacOS/$(MCP_BINARY) 2>/dev/null \
	     && cmp -s $(APP_CONTENTS)/Info.plist $(SPOTLIGHT_APP_LINK)/Contents/Info.plist 2>/dev/null; then \
		: ; \
	else \
		rm -rf $(SPOTLIGHT_APP_LINK).new; \
		ditto $(APP_BUNDLE) $(SPOTLIGHT_APP_LINK).new; \
		rm -rf $(SPOTLIGHT_APP_LINK); \
		mv $(SPOTLIGHT_APP_LINK).new $(SPOTLIGHT_APP_LINK); \
		touch $(SPOTLIGHT_APP_LINK).managed; \
		echo "✓ copied $(APP_BUNDLE) -> $(SPOTLIGHT_APP_LINK)"; \
	fi
	@mdimport $(SPOTLIGHT_APP_LINK) >/dev/null 2>&1 || true
	@$(LSREGISTER) -f $(SPOTLIGHT_APP_LINK) >/dev/null 2>&1 || true

# ── Swift native GUI ──────────────────────────────────────────────────────────
# gui-build: compile with DEV_BUILD flag (used by make dev / make gui).
# gui-build-release: compile without DEV_BUILD flag (production binary, no badge).
gui-build: tinyasr
	cd gui && swift build -c release -q -Xswiftc -DDEV_BUILD
	@echo "✓ gui binary: gui/.build/release/TranscribeerApp (+ $(MCP_BINARY))"

gui-build-release: tinyasr
	cd gui && swift build -c release -q
	@echo "✓ gui binary (release): gui/.build/release/TranscribeerApp (+ $(MCP_BINARY))"

# build-dev is incremental: a no-op `swift build` paired with an unsigned
# release binary that matches APP_UNSIGNED_BACKUP byte-for-byte skips the
# whole cp + icon + codesign dance. We compare against APP_UNSIGNED_BACKUP
# rather than the in-bundle binary because codesign rewrites the latter in
# place, so the unsigned release output and the signed bundle copy would
# never match. Earlier versions kept that backup inside Contents/MacOS/ and
# signed the bundle with --deep, which failed with errSecInternalComponent on
# the foreign Mach-O sibling; it now lives next to APP_STAMP, outside the
# bundle, and the bundle is signed without --deep (see SIGN_BUNDLE).
build-dev: gui-build
	@if [ -f $(APP_STAMP) ] && [ -d $(APP_BUNDLE) ] \
		&& cmp -s gui/.build/release/TranscribeerApp $(APP_UNSIGNED_BACKUP) \
		&& cmp -s gui/.build/release/$(MCP_BINARY) $(MCP_UNSIGNED_BACKUP) \
		&& [ -f $(APP_MACOS)/$(MCP_BINARY) ] \
		&& cmp -s gui/Info.plist $(APP_CONTENTS)/Info.plist \
		&& ( $(SPM_BUNDLES_PRESENT) ) \
		&& [ ! $(APP_ENTITLEMENTS) -nt $(APP_STAMP) ] \
		&& { [ ! -f assets/logo.png ] || [ ! assets/logo.png -nt $(APP_STAMP) ]; }; then \
		echo "✓ app bundle up to date: $(APP_BUNDLE)"; \
		exit 0; \
	fi; \
	set -e; \
	: "Drop the stamp before the bundle or the .unsigned copies change and"; \
	: "touch it only after both signing steps pass. Otherwise a failed"; \
	: "codesign leaves the old stamp next to fresh .unsigned copies, and the"; \
	: "next run reports an unsigned bundle as up to date."; \
	rm -f $(APP_STAMP); \
	mkdir -p $(APP_MACOS) $(APP_RESOURCES); \
	rm -f $(APP_MACOS)/TranscribeerApp.unsigned; \
	: "Atomic replace: copy to a sibling then rename(2). The running app's"; \
	: "mmap keeps the old inode alive (unaffected) while the new file gets"; \
	: "a fresh inode. In-place cp would mutate the live inode's pages and"; \
	: "the kernel would kill the running process with CODESIGNING / Invalid"; \
	: "Page on the next cold code-page fault."; \
	if ! cmp -s gui/.build/release/TranscribeerApp $(APP_UNSIGNED_BACKUP) 2>/dev/null; then \
		cp gui/.build/release/TranscribeerApp $(APP_MACOS)/TranscribeerApp.new; \
		mv -f $(APP_MACOS)/TranscribeerApp.new $(APP_MACOS)/TranscribeerApp; \
		cp gui/.build/release/TranscribeerApp $(APP_UNSIGNED_BACKUP); \
	fi; \
	if ! cmp -s gui/.build/release/$(MCP_BINARY) $(MCP_UNSIGNED_BACKUP) 2>/dev/null \
		|| [ ! -f $(APP_MACOS)/$(MCP_BINARY) ]; then \
		cp gui/.build/release/$(MCP_BINARY) $(APP_MACOS)/$(MCP_BINARY).new; \
		mv -f $(APP_MACOS)/$(MCP_BINARY).new $(APP_MACOS)/$(MCP_BINARY); \
		cp gui/.build/release/$(MCP_BINARY) $(MCP_UNSIGNED_BACKUP); \
	fi; \
	cmp -s gui/Info.plist $(APP_CONTENTS)/Info.plist || \
		cp gui/Info.plist $(APP_CONTENTS)/Info.plist; \
	$(INSTALL_APP_ICON); \
	$(COPY_SPM_BUNDLES); \
	$(COPY_TINYASR_LICENSE); \
	$(SIGN_MCP); \
	$(SIGN_BUNDLE); \
	touch $(APP_STAMP); \
	echo "✓ app bundle: $(APP_BUNDLE) (signed: $(EFFECTIVE_IDENTITY))"

gui: build-dev spotlight-link
	open $(APP_BUNDLE)

# build-release: compile without -DDEV_BUILD, then assemble + sign the bundle.
# Use this when you want to run the production binary (no DEV badge).
build-release: gui-build-release
	@set -e; \
	rm -f $(APP_STAMP); \
	mkdir -p $(APP_MACOS) $(APP_RESOURCES); \
	cp gui/.build/release/TranscribeerApp $(APP_MACOS)/TranscribeerApp.new; \
	mv -f $(APP_MACOS)/TranscribeerApp.new $(APP_MACOS)/TranscribeerApp; \
	cp gui/.build/release/TranscribeerApp $(APP_UNSIGNED_BACKUP); \
	cp gui/.build/release/$(MCP_BINARY) $(APP_MACOS)/$(MCP_BINARY).new; \
	mv -f $(APP_MACOS)/$(MCP_BINARY).new $(APP_MACOS)/$(MCP_BINARY); \
	cp gui/.build/release/$(MCP_BINARY) $(MCP_UNSIGNED_BACKUP); \
	cmp -s gui/Info.plist $(APP_CONTENTS)/Info.plist || cp gui/Info.plist $(APP_CONTENTS)/Info.plist; \
	$(INSTALL_APP_ICON); \
	$(COPY_SPM_BUNDLES); \
	$(COPY_TINYASR_LICENSE); \
	$(SIGN_MCP); \
	$(SIGN_BUNDLE); \
	touch $(APP_STAMP); \
	echo "✓ app bundle (release, no DEV badge): $(APP_BUNDLE)"

# ── side-by-side dev variant ──────────────────────────────────────────────────
# Rebuilds the main bundle first (so binary + icon are fresh),
# then copies it to Transcribeer-dev.app and rewrites the Info.plist to use a
# distinct bundle id and display name. Ad-hoc re-signed because any Info.plist
# change invalidates the bundle's existing signature.
#
# The resulting bundle can run at the same time as a normally-installed
# Transcribeer: the two have different bundle ids, so macOS treats them as
# separate applications in the menu bar, the Dock, and the app switcher.
# MenuBarIcon detects the .dev suffix at runtime and overlays an orange "D"
# badge so the two menu bar icons are visually distinguishable.
build-dev-variant: build-dev
	@rm -rf $(DEV_VARIANT_BUNDLE)
	@cp -R $(APP_BUNDLE) $(DEV_VARIANT_BUNDLE)
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $(DEV_VARIANT_BUNDLE_ID)" \
	  $(DEV_VARIANT_BUNDLE)/Contents/Info.plist
	@/usr/libexec/PlistBuddy -c "Set :CFBundleName $(DEV_VARIANT_NAME)" \
	  $(DEV_VARIANT_BUNDLE)/Contents/Info.plist
	@/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $(DEV_VARIANT_NAME)" \
	  $(DEV_VARIANT_BUNDLE)/Contents/Info.plist 2>/dev/null || \
	 /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $(DEV_VARIANT_NAME)" \
	  $(DEV_VARIANT_BUNDLE)/Contents/Info.plist
	@# Drop LSUIElement so the dev variant also shows a Dock icon + Cmd+Tab entry.
	@# Main stays menubar-only (moshebe's design); dev gets a second surface so
	@# reviewers can find and use the window UI without fighting the menubar.
	@/usr/libexec/PlistBuddy -c "Delete :LSUIElement" \
	  $(DEV_VARIANT_BUNDLE)/Contents/Info.plist 2>/dev/null || true
	@# Same certificate as build-dev: macOS keeps the microphone, calendar and
	@# Accessibility permissions from one build to the next. Not --deep, so
	@# transcribeer-mcp keeps its own signature.
	@$(subst $(APP_BUNDLE),$(DEV_VARIANT_BUNDLE),$(SIGN_BUNDLE))
	@echo "✓ dev variant: $(DEV_VARIANT_BUNDLE)"
	@echo "  bundle id: $(DEV_VARIANT_BUNDLE_ID) — runs alongside a main install"

gui-dev-variant: build-dev-variant
	open -n $(DEV_VARIANT_BUNDLE)

# ── reset macOS TCC permissions ──────────────────────────────────────────────
# Use when macOS is confused about mic/screen-recording grants after ad-hoc
# signature changes. Kills running instances, clears TCC entries for the app
# bundle ID, then you can relaunch to re-prompt.
reset-mac-permissions:
	@echo "→ killing running instances"
	-pkill -f TranscribeerApp 2>/dev/null || true
	@echo "→ resetting user-level TCC (Microphone, SystemAudioRecording, SystemPolicyAllFiles)"
	-@for svc in Microphone SystemAudioRecording SystemPolicyAllFiles; do \
		tccutil reset $$svc com.transcribeer.menubar 2>/dev/null || true; \
	done
	@echo "→ resetting system-level TCC (Accessibility, ListenEvent, PostEvent) — needs sudo"
	-@for svc in Accessibility ListenEvent PostEvent; do \
		sudo tccutil reset $$svc com.transcribeer.menubar 2>/dev/null || true; \
	done
	@echo "✓ done. Relaunch with: make gui"

# ── logs ──────────────────────────────────────────────────────────────────────
logs:
	log stream --predicate 'process == "TranscribeerApp"' --level debug

# ── Obsidian plugin ───────────────────────────────────────────────────────────
obsidian-plugin:
	cd obsidian-plugin && npm install --silent && npm run build
	mkdir -p "$(OBSIDIAN_PLUGIN_DIR)"
	cp obsidian-plugin/main.js "$(OBSIDIAN_PLUGIN_DIR)/"
	cp obsidian-plugin/manifest.json "$(OBSIDIAN_PLUGIN_DIR)/"
	@echo "✓ Obsidian plugin installed → $(OBSIDIAN_PLUGIN_DIR)"
	@echo "  Reload Obsidian and enable the plugin in Settings → Community plugins"

# ── DMG packaging ─────────────────────────────────────────────────────────────
# Builds the release .app then calls scripts/make-dmg.sh.
# Output: dist/Transcribeer-<version>.dmg
dmg: build-release
	@bash $(PROJECT_DIR)/scripts/make-dmg.sh

# ── Release ───────────────────────────────────────────────────────────────────
# Tags HEAD, pushes the tag, then starts .github/workflows/release.yml with
# `gh workflow run`. The workflow has only a workflow_dispatch trigger: a tag
# push alone does not start it (the push trigger was removed on purpose, see
# commit d39a1cb). The workflow:
#   - builds the release .app + DMG from the tag on macos-latest
#   - attaches the DMG to the GitHub Release
#   - opens a Cask update PR against moshebe/homebrew-pkg
#     (needs the HOMEBREW_TAP_TOKEN repository secret)
#
# Needs an authenticated gh CLI; it is checked before the tag is created.
# If the dispatch fails after the push, start it by hand:
#   gh workflow run release.yml -f tag=vX.Y.Z
#
# Usage: make release VERSION=0.2.0
release:
	@if [ -z "$(VERSION)" ]; then echo "Usage: make release VERSION=x.y.z"; exit 1; fi
	@if git tag | grep -q "^v$(VERSION)$$"; then echo "ERROR: tag v$(VERSION) already exists"; exit 1; fi
	@command -v gh >/dev/null || { echo "ERROR: gh not installed (brew install gh); it starts the release workflow"; exit 1; }
	@gh auth status >/dev/null 2>&1 || { echo "ERROR: gh is not logged in. Run: gh auth login"; exit 1; }
	git tag -a "v$(VERSION)" -m "Release v$(VERSION)"
	git push origin "v$(VERSION)"
	gh workflow run release.yml -f tag="v$(VERSION)"
	@echo "✓ pushed tag v$(VERSION) and started the Release workflow (gh run list --workflow release.yml)"
