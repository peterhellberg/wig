# Wig compiler build, install, cross-build and tests.

ZIG ?= zig
WZL ?= wzl
OPTIMIZE ?= ReleaseFast
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
WIG ?= ./zig-out/bin/wig

WII_TARGET ?= powerpc-netbsd.11.0
WII_CPU ?= 750
WII_PREFIX ?= $(CURDIR)/zig-out/wii

.PHONY: all build install wii test clean fmt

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
	$(WIG) check examples/tour.wig; \
	$(WIG) check examples/wig-test.wig; \
	$(WIG) init "$$tmp/init-demo" >/dev/null 2>&1; \
	test -f "$$tmp/init-demo.wig"; \
	$(WIG) check "$$tmp/init-demo.wig"; \
	$(WIG) builtins | grep -q '^wex\.pal('; \
	$(WIG) examples/wig-test.wig -o "$$tmp/wig-test.wasm"; \
	$(WIG) examples/tour.wig -o "$$tmp/tour.wasm"; \
	if command -v wasm-validate >/dev/null 2>&1; then \
		wasm-validate "$$tmp/wig-test.wasm"; \
		wasm-validate "$$tmp/tour.wasm"; \
	fi; \
	if command -v wasm-interp >/dev/null 2>&1; then \
		out=$$(wasm-interp "$$tmp/wig-test.wasm" --run-all-exports); \
		echo "$$out" | grep -q 'test_add() => i32:5'; \
		echo "$$out" | grep -q 'test_fact() => i32:120'; \
		echo "$$out" | grep -q 'test_sum() => i32:31'; \
		echo "$$out" | grep -q 'test_logic() => i32:1'; \
	fi; \
	echo "wig tests passed"

fmt:
	$(WZL) -w
	$(ZIG) fmt build.zig src/*.zig

clean:
	rm -rf zig-out .zig-cache
