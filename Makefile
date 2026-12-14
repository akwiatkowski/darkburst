# darkburst build helpers. Julia code needs the LibRaw shim compiled first.

LIBRAW_PREFIX := $(shell brew --prefix libraw)
BUILD_DIR     := build
SHIM          := $(BUILD_DIR)/libdarkburst_raw.dylib

.PHONY: all shim test clean

all: shim

shim: $(SHIM)

# libraw_r is the thread-safe LibRaw build; we will load frames in parallel later.
$(SHIM): csrc/darkburst_raw.c csrc/darkburst_raw.h
	mkdir -p $(BUILD_DIR)
	clang -O2 -Wall -Wextra -Werror -std=c11 -dynamiclib \
		-I$(LIBRAW_PREFIX)/include -L$(LIBRAW_PREFIX)/lib -lraw_r \
		-o $@ csrc/darkburst_raw.c

test: shim
	mise exec -- julia --project=. -e 'using Pkg; Pkg.test()'

clean:
	rm -rf $(BUILD_DIR)
