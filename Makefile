# Wig compiler build, install, cross-build, test and release.

ZIG ?= zig
WZL ?= wzl
OPTIMIZE ?= ReleaseFast
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
WIG ?= ./zig-out/bin/wig

WII_TARGET ?= powerpc-netbsd.11.0
WII_CPU ?= 750
WII_PREFIX ?= $(CURDIR)/zig-out/wii

RELEASE_DIR ?= release
STAGING_DIR := $(RELEASE_DIR)/staging
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
LINUX_ARCH ?= $(shell uname -m)
WINDOWS_TAG ?= amd64
MACOS_TAG ?= aarch64
WII_TAG ?= netbsd-powerpc

WEB_DIR ?= web
WEB_PUBLIC := $(WEB_DIR)/public
UNKERNEL_DISTRO_URL ?= https://github.com/pithings/unkernel/releases/latest/download/alpine.erofs

# Every archive carries the binary, documentation and Wig examples.
define stage_release
	@cp README.md LICENSE "$(1)/"
	@mkdir -p "$(1)/docs" "$(1)/examples"
	@cp docs/WIG.md "$(1)/docs/"
	@cp examples/*.wig "$(1)/examples/"
endef

.PHONY: all build install wii test clean fmt
.PHONY: release release-linux release-wii release-windows release-macos
.PHONY: web web-dev web-assets web-deps

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE)

install: build
	install -d "$(DESTDIR)$(BINDIR)"
	install -m 755 zig-out/bin/wig "$(DESTDIR)$(BINDIR)/wig"

# Cross-compiled binary for NetBSD on the Wii, at zig-out/wii/bin/wig.
wii:
	$(ZIG) build \
		-Dtarget=$(WII_TARGET) \
		-Dcpu=$(WII_CPU) \
		-Doptimize=ReleaseFast \
		--prefix "$(WII_PREFIX)"

test: build
	$(ZIG) build test
	@set -eu; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	$(WIG) check examples/bounce.wig; \
	$(WIG) check examples/ember_moth.wig; \
	$(WIG) check examples/extern.wig; \
	$(WIG) check examples/tour.wig; \
	$(WIG) check examples/smoke.wig; \
	! $(WIG) >/dev/null 2>&1; \
	$(WIG) --help >/dev/null 2>&1; \
	$(WIG) init "$$tmp/init-demo" >/dev/null 2>&1; \
	test -f "$$tmp/init-demo.wig"; \
	$(WIG) check "$$tmp/init-demo.wig"; \
	$(WIG) builtins | grep -q '^wex\.pal('; \
	$(WIG) examples/smoke.wig -o "$$tmp/smoke.wasm"; \
	$(WIG) examples/tour.wig -o "$$tmp/tour.wasm"; \
	if command -v wasm-validate >/dev/null 2>&1; then \
		wasm-validate "$$tmp/smoke.wasm"; \
		wasm-validate "$$tmp/tour.wasm"; \
	fi; \
	if command -v wasm-interp >/dev/null 2>&1; then \
		out=$$(wasm-interp "$$tmp/smoke.wasm" -r add -a "i32:2" -a "i32:3"); \
		echo "$$out" | grep -q 'add(i32:2, i32:3) => i32:5'; \
		out=$$(wasm-interp "$$tmp/smoke.wasm" -r fact -a "i32:5"); \
		echo "$$out" | grep -q 'fact(i32:5) => i32:120'; \
		out=$$(wasm-interp "$$tmp/smoke.wasm" -r sum -a "i32:20"); \
		echo "$$out" | grep -q 'sum(i32:20) => i32:210'; \
		out=$$(wasm-interp "$$tmp/smoke.wasm" -r sum_control_flow -a "i32:20"); \
		echo "$$out" | grep -q 'sum_control_flow(i32:20) => i32:31'; \
		out=$$(wasm-interp "$$tmp/smoke.wasm" -r between -a "i32:5" -a "i32:1" -a "i32:10"); \
		echo "$$out" | grep -q 'between(i32:5, i32:1, i32:10) => i32:1'; \
	fi; \
	echo "wig tests passed"

fmt:
	$(WZL) -w
	$(ZIG) fmt build.zig src/*.zig

clean:
	rm -rf zig-out .zig-cache $(RELEASE_DIR) $(WEB_DIR)/dist
	rm -rf $(WEB_PUBLIC)/tools $(WEB_PUBLIC)/distros $(WEB_PUBLIC)/examples $(WEB_PUBLIC)/docs


web-deps:
	cd $(WEB_DIR) && npm ci --no-audit --no-fund

# The Linux guest image, an aarch64 Wig binary to run inside it, examples and
# docs that the Vite dev server and production build both serve.
web-assets: web-deps
	@mkdir -p "$(WEB_PUBLIC)/tools" "$(WEB_PUBLIC)/distros" "$(WEB_PUBLIC)/examples" "$(WEB_PUBLIC)/docs"
	$(ZIG) build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseFast -Dstrip=true \
		--prefix "$(CURDIR)/$(WEB_PUBLIC)/tools"
	@test -f "$(WEB_PUBLIC)/distros/alpine.erofs" || { \
		if command -v curl >/dev/null 2>&1; then \
			curl -L --fail -o "$(WEB_PUBLIC)/distros/alpine.erofs" "$(UNKERNEL_DISTRO_URL)"; \
		elif command -v wget >/dev/null 2>&1; then \
			wget -O "$(WEB_PUBLIC)/distros/alpine.erofs" "$(UNKERNEL_DISTRO_URL)"; \
		else \
			echo "need curl or wget to download alpine.erofs"; exit 1; \
		fi; \
	}
	@cp examples/*.wig "$(WEB_PUBLIC)/examples/"
	@cp docs/WIG.md "$(WEB_PUBLIC)/docs/"

# Build the browser playground.
web: web-assets
	cd $(WEB_DIR) && npm run build

# Run the browser playground locally with Vite.
web-dev: web-assets
	cd $(WEB_DIR) && npm run dev

release-linux:
	@echo "==> Linux release"
	@mkdir -p "$(STAGING_DIR)/linux-$(LINUX_ARCH)/wig-$(VERSION)"
	$(ZIG) build -Doptimize=ReleaseFast \
		--prefix "$(CURDIR)/$(STAGING_DIR)/linux-$(LINUX_ARCH)/wig-$(VERSION)"
	$(call stage_release,$(STAGING_DIR)/linux-$(LINUX_ARCH)/wig-$(VERSION))
	@tar -czf "$(RELEASE_DIR)/wig-$(VERSION)-linux-$(LINUX_ARCH).tar.gz" \
		-C "$(STAGING_DIR)/linux-$(LINUX_ARCH)" "wig-$(VERSION)"
	@echo "==> $(RELEASE_DIR)/wig-$(VERSION)-linux-$(LINUX_ARCH).tar.gz"

release-wii:
	@echo "==> NetBSD/powerpc release"
	@mkdir -p "$(STAGING_DIR)/wii/wig-$(VERSION)"
	$(ZIG) build \
		-Dtarget=$(WII_TARGET) \
		-Dcpu=$(WII_CPU) \
		-Doptimize=ReleaseFast \
		--prefix "$(CURDIR)/$(STAGING_DIR)/wii/wig-$(VERSION)"
	$(call stage_release,$(STAGING_DIR)/wii/wig-$(VERSION))
	@tar -czf "$(RELEASE_DIR)/wig-$(VERSION)-$(WII_TAG).tar.gz" \
		-C "$(STAGING_DIR)/wii" "wig-$(VERSION)"
	@echo "==> $(RELEASE_DIR)/wig-$(VERSION)-$(WII_TAG).tar.gz"

release-windows:
	@echo "==> Windows release"
	@mkdir -p "$(STAGING_DIR)/windows-$(WINDOWS_TAG)/wig-$(VERSION)"
	$(ZIG) build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseFast \
		--prefix "$(CURDIR)/$(STAGING_DIR)/windows-$(WINDOWS_TAG)/wig-$(VERSION)"
	@find "$(STAGING_DIR)/windows-$(WINDOWS_TAG)" -name "*.pdb" -delete
	$(call stage_release,$(STAGING_DIR)/windows-$(WINDOWS_TAG)/wig-$(VERSION))
	@(cd "$(STAGING_DIR)/windows-$(WINDOWS_TAG)" && \
		zip -qr "$(CURDIR)/$(RELEASE_DIR)/wig-$(VERSION)-windows-$(WINDOWS_TAG).zip" "wig-$(VERSION)")
	@echo "==> $(RELEASE_DIR)/wig-$(VERSION)-windows-$(WINDOWS_TAG).zip"

release-macos:
	@echo "==> macOS release"
	@mkdir -p "$(STAGING_DIR)/macos-$(MACOS_TAG)/wig-$(VERSION)"
	$(ZIG) build -Dtarget=aarch64-macos -Doptimize=ReleaseFast \
		--prefix "$(CURDIR)/$(STAGING_DIR)/macos-$(MACOS_TAG)/wig-$(VERSION)"
	$(call stage_release,$(STAGING_DIR)/macos-$(MACOS_TAG)/wig-$(VERSION))
	@tar -czf "$(RELEASE_DIR)/wig-$(VERSION)-macos-$(MACOS_TAG).tar.gz" \
		-C "$(STAGING_DIR)/macos-$(MACOS_TAG)" "wig-$(VERSION)"
	@echo "==> $(RELEASE_DIR)/wig-$(VERSION)-macos-$(MACOS_TAG).tar.gz"

release: release-linux release-wii release-windows release-macos
	@echo ""
	@echo "Release archives:"
	@ls -lh $(RELEASE_DIR)/*.tar.gz $(RELEASE_DIR)/*.zip 2>/dev/null
