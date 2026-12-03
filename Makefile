PREFIX ?= /usr/local
SWIFTC = sh scripts/with-xcode.sh /usr/bin/xcrun swiftc
RESOLVER = .build/XcodeResolverScript.swift
SWIFTFLAGS = -O -warnings-as-errors -target $(shell uname -m)-apple-macosx13.0
COMMON = $(wildcard Sources/*/*.swift) $(RESOLVER)
SOURCES = Sources/main.swift $(COMMON)
BRIDGE = -import-objc-header Sources/Bridge/SimulatorBridge.h

rex-native-sim: $(SOURCES) $(wildcard Sources/Bridge/*.h) Makefile
	$(SWIFTC) $(SWIFTFLAGS) $(BRIDGE) $(SOURCES) -o $@

# Embed the build-time resolver so a standalone executable uses the same lookup.
$(RESOLVER): scripts/with-xcode.sh Makefile
	@mkdir -p "$(@D)"
	@{ echo 'let xcodeResolverScript = #"""'; cat "$<"; echo '"""#'; } > "$@.tmp" && mv "$@.tmp" "$@"

test: rex-native-sim
	$(SWIFTC) $(SWIFTFLAGS) $(BRIDGE) $(COMMON) $(wildcard tests/*.swift) -o layout-test
	./layout-test
	@rm -f layout-test

clean:
	rm -f rex-native-sim layout-test $(RESOLVER)

install: rex-native-sim
	install -d "$(PREFIX)/bin" "$(PREFIX)/share/rex-native-sim"
	install -m 755 rex-native-sim scripts/rex-native-sim-setup "$(PREFIX)/bin/"
	install -m 644 lua/rex-native-sim/init.lua scripts/update.py LICENSE ThirdPartyNotices.txt "$(PREFIX)/share/rex-native-sim/"
	@if [ -n "$$DEVELOPER_DIR" ]; then sh scripts/with-xcode.sh > "$(PREFIX)/share/rex-native-sim/developer-dir"; fi

package:
	sh scripts/package.sh

.PHONY: clean test install package
