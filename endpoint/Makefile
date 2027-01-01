# Isolated from the app and CLI. No install, run, entitlement or signing targets.
OUT ?= ../build/endpoint
CONTENTS := $(OUT)/LightningExecLab.app/Contents
CC := xcrun --sdk macosx clang
FLAGS := -mmacosx-version-min=14.0 -std=c11 -O2 -Wall -Wextra -Werror

.PHONY: check host
check: host $(OUT)/policy-test
	"$(OUT)/policy-test"

host: $(CONTENTS)/MacOS/LightningExecLab $(CONTENTS)/Info.plist

$(OUT) $(CONTENTS) $(CONTENTS)/MacOS:
	mkdir -p "$@"

$(CONTENTS)/Info.plist: Info.plist | $(CONTENTS)
	plutil -lint "$<"
	cp "$<" "$@"

$(CONTENTS)/MacOS/LightningExecLab: host.c client.c client.h policy.c policy.h reviewed.h | $(CONTENTS)/MacOS
	$(CC) $(FLAGS) -fblocks -D_DARWIN_C_SOURCE host.c client.c policy.c -lEndpointSecurity \
		-framework Security -framework CoreFoundation -o "$@"

# Pure test process. It does not link EndpointSecurity or the client.
$(OUT)/policy-test: test_policy.c policy.c policy.h reviewed.h | $(OUT)
	$(CC) $(FLAGS) policy.c test_policy.c -o "$@"
