.DEFAULT_GOAL := offline-check
.DELETE_ON_ERROR:
SHELL := /bin/bash
SEED ?= 2725
HOURS ?= 8
STAGE ?= offline
SAN ?= address,undefined
comma := ,
CC := clang
B := build/release
BASE := -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter -fvisibility=hidden
CFLAGS := $(BASE) -O3
SWIFTFLAGS := -warnings-as-errors -module-cache-path build/cache/modules -O
SUITE := offline
TESTS := DriverHost IPC Retire Recovery OfflineHarness DriftMatrix RoutePolicy
ifneq ($(filter sanitize,$(MAKECMDGOALS)),)
ifneq ($(words $(MAKECMDGOALS)),1)
$(error Invoke sanitize on its own)
endif
ifeq ($(SAN),thread)
SUITE := thread
SANFLAGS := -DDA_THREADS_ONLY
else ifeq ($(SAN),address,undefined)
SUITE := asan-ubsan
else
$(error Choose address,undefined or thread)
endif
B := build/$(SUITE)
CFLAGS := $(BASE) -O1 -g -fno-omit-frame-pointer -fsanitize=$(SAN) -fno-sanitize-recover=all $(SANFLAGS)
SWIFTFLAGS += -g -sanitize=$(firstword $(subst $(comma), ,$(SAN)))
endif
ifneq ($(SUITE),thread)
TESTS += EndToEnd
endif
BINS := $(addprefix $(B)/,$(TESTS))
HEADERS := $(wildcard Shared/*.h Engine/*.h Tools/OfflineHarness/*.h)
COMMON := Shared/Ring.c Shared/RealtimeStats.c Engine/Gain.c
DSP := $(COMMON) Engine/Render.c Engine/RateAdapter.c Tools/OfflineHarness/NullSink.c
DRIVER := Driver/DellAudio.c Driver/DriverLink.c Shared/Ring.c Shared/Clock.c Engine/Gain.c
DRIVER_HEADERS := Driver/DellAudio.h Driver/DriverLink.h Shared/Clock.h Shared/Protocol.h Engine/Engine.h
BUNDLE := $(B)/DellAudio.driver/Contents
PLUGIN := $(BUNDLE)/MacOS/DellAudio
HOST_FILES := Tests/DriverHost/main.c Tests/Test.h $(DRIVER) $(DRIVER_HEADERS)
IPC_FILES := Tests/IPC/main.c Tests/Test.h Shared/Session.c Shared/Session.h Shared/Protocol.h Shared/Ring.c Tools/OfflineHarness/NullSink.c Tools/OfflineHarness/NullSink.h
RETIRE_FILES := Tests/IPC/Retire.c Tests/Test.h Shared/Ring.c Shared/Clock.c Shared/Clock.h Shared/Protocol.h Driver/DriverLink.c Driver/DriverLink.h
CHAIN_FILES := Tests/IPC/EndToEnd.c Tests/Test.h $(sort $(DSP) $(DRIVER) $(DRIVER_HEADERS) $(HEADERS))
RECOVERY_FILES := Tests/Engine/Recovery.c Shared/Session.c Tests/Test.h Engine/Drift.c $(DSP) $(HEADERS)
ENGINE_FILES := Tools/OfflineHarness/main.c Tests/Test.h Engine/Drift.c $(DSP) $(HEADERS)
ROUTE_FILES := Service/RoutePolicy.swift Service/StateStore.swift Tests/RoutePolicy/Tests.swift
MATRIX_FILES := Tools/OfflineHarness/Matrix.c Engine/Drift.c $(DSP) $(HEADERS)
SOAK_FILES := Tests/Soak/main.c $(DSP) $(HEADERS)
SOURCES := $(sort $(HOST_FILES) $(IPC_FILES) $(RETIRE_FILES) $(CHAIN_FILES) $(RECOVERY_FILES) $(ENGINE_FILES) $(MATRIX_FILES) $(ROUTE_FILES) $(SOAK_FILES))
SCRIPTS := Makefile Driver/Info.plist Vendor/AppleNullAudio/SHA256SUMS Scripts/run.py Scripts/source.py Scripts/check-boundaries.py Scripts/suite.py

.PHONY: offline-check response sanitize source-check audit drift-matrix offline-soak report compare-varispeed
build:
	mkdir -m 700 $@
$(B): | build
	mkdir -p $@ build/cache

source-check:
	python3 Scripts/source.py

$(PLUGIN): $(DRIVER) $(DRIVER_HEADERS) Driver/Info.plist Vendor/AppleNullAudio/LICENSE.txt | build
	mkdir -p $(BUNDLE)/{MacOS,Resources}
	plutil -lint Driver/Info.plist
	cp Driver/Info.plist $(BUNDLE)/
	cp Vendor/AppleNullAudio/LICENSE.txt $(BUNDLE)/Resources/
	$(CC) $(CFLAGS) -bundle $(DRIVER) -framework CoreFoundation -o $@
	python3 Scripts/check-boundaries.py $(DRIVER) $(DRIVER_HEADERS) $@

$(B)/DriverHost: $(HOST_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -framework CoreFoundation -o $@
$(B)/EndToEnd: $(CHAIN_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -framework CoreFoundation -o $@
$(B)/IPC: $(IPC_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -o $@
$(B)/Retire: $(RETIRE_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -o $@
$(B)/Recovery: $(RECOVERY_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -o $@
$(B)/OfflineHarness: $(ENGINE_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -o $@
$(B)/DriftMatrix: $(MATRIX_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -o $@
$(B)/OfflineSoak: $(SOAK_FILES) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -o $@
$(B)/RoutePolicy: $(ROUTE_FILES) | $(B)
	swiftc $(SWIFTFLAGS) $(ROUTE_FILES) -o $@

audit: source-check $(BINS) $(PLUGIN) $(B)/OfflineSoak
	python3 Scripts/check-boundaries.py $(SOURCES) $(PLUGIN) $(BINS) $(B)/OfflineSoak

offline-check: audit
	SOURCES="$(SOURCES) $(SCRIPTS) $(PLUGIN) $(BINS) $(B)/OfflineSoak" python3 Scripts/run.py $(SUITE) $(SEED) 2100 Scripts/suite.py $(SUITE) $(B) $(SEED)

response: $(B)/OfflineHarness
	python3 Scripts/check-boundaries.py $(ENGINE_FILES) $<
	$< --response

sanitize: source-check $(BINS)
	python3 Scripts/check-boundaries.py $(SOURCES) $(BINS)
	SOURCES="$(SOURCES) $(SCRIPTS) $(BINS)" python3 Scripts/run.py $(SUITE) $(SEED) 2100 Scripts/suite.py $(SUITE) $(B) $(SEED)

drift-matrix: $(B)/DriftMatrix
	python3 Scripts/check-boundaries.py $(MATRIX_FILES) $<
	SOURCES="$(MATRIX_FILES)" python3 Scripts/run.py drift $(SEED) 14400 $< $(SEED) 1

offline-soak: $(B)/OfflineSoak
	python3 Scripts/check-boundaries.py $(SOAK_FILES) $<
	SOURCES="$(SOAK_FILES)" python3 Scripts/run.py soak $(SEED) 90000 $< $(HOURS) $(SEED)

report:
	python3 Scripts/report.py $(STAGE) $(SEED)

# Optional manual-pull experiment. The rejected converter is not a dependency of the suite.
APPLE_SRC := Tests/Engine/AppleVarispeed.c $(filter-out Engine/RateAdapter.c,$(ENGINE_FILES))
$(B)/AppleComparison: $(APPLE_SRC) | $(B)
	$(CC) $(CFLAGS) $(filter %.c,$^) -framework AudioToolbox -o $@
compare-varispeed: $(B)/AppleComparison
	python3 Scripts/check-boundaries.py $(APPLE_SRC) $<
	SOURCES="$(APPLE_SRC)" python3 Scripts/run.py apple-experiment $(SEED) 300 $< $(SEED)

# No installation, activation, device I/O or route mutation from a make target.
.PHONY: package-local preflight live-inspect daily-check local-check
package-local:
	/usr/bin/python3 Scripts/package-local.py
preflight live-inspect:
	/usr/bin/python3 -B Scripts/daily.py preflight
daily-check:
	/usr/bin/python3 Scripts/package-local.py --fixture
local-check: package-local
	/usr/bin/python3 Scripts/live-check.py

.PHONY: package-installer release-dry-run
package-installer:
	uv run --no-project --python 3.12 --with pyinstaller==6.19.0 python -B Scripts/package-installer.py
release-dry-run:
	/usr/bin/python3 -B Scripts/release.py --dry-run

.PHONY: update-check
update-check: | build
	swiftc $(SWIFTFLAGS) Daily/Build.swift Daily/MacUpdate.swift Daily/UpdateFeed.swift Daily/Updates.swift Tests/Daily/UpdateTests.swift -o build/UpdateTests
	build/UpdateTests
