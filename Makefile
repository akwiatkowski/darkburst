# SPDX-License-Identifier: GPL-3.0-or-later
# darkburst build and batch-processing targets.
#
#   make shim          compile the LibRaw C layer (needed by everything else)
#   make test          run the test suite
#   make hhhr          repair, render, and write the batch review for every shot in $(HHHR_IN)
#   make hhhr-repair   only the repaired DNGs (no darktable needed)
#   make hhhr-list     show which shots were found
#   make -j2 hhhr      allow two jobs at once (each renderer also has its own thread limit)
#
# Shots are found as $(HHHR_IN)/<set>/<NAME>.ORF with a matching <NAME>.ORI next to it
# (an optional <NAME>.ORF.xmp darktable edit is applied to all renders). Results go to
# output/hhhr/<set>/<NAME>/. Changing any file in src/ or the repair script reprocesses
# every shot; adding a shot processes only that one. `make -B hhhr` forces everything.
#
# Written for the GNU Make 3.81 that ships with macOS.

LIBRAW_PREFIX := $(shell brew --prefix libraw)
BUILD_DIR     := build
SHIM          := $(BUILD_DIR)/libdarkburst_raw.dylib
JULIA         := mise exec -- julia --project=.

# Raw shots live in the shared input store, not in the repo (hundreds of MB, never
# committed). Override per run: `make hhhr HHHR_IN=/path/to/shots`. Must be a real
# directory, not a symlink: darktable-cli refuses to export symlinked inputs.
HHHR_IN       ?= $(HOME)/projects/llm/input/photo/hhhr
HHHR_OUT      := output/hhhr
# Code a repair result depends on: change any of it and every shot is recomputed.
REPAIR_CODE   := $(wildcard src/*.jl) bin/hhhr_repair.jl Project.toml $(SHIM)

# $(HHHR_IN)/<set>/<NAME>.ORF  →  stem <set>/<NAME>  →  output/hhhr/<set>/<NAME>/
HHHR_STEMS    := $(patsubst $(HHHR_IN)/%.ORF,%,$(wildcard $(HHHR_IN)/*/*.ORF))
HHHR_STATS    := $(HHHR_STEMS:%=$(HHHR_OUT)/%/stats.tsv)
HHHR_COMPARE  := $(HHHR_STEMS:%=$(HHHR_OUT)/%/compare_center.jpg)
HHHR_SUMMARY  := $(HHHR_OUT)/summary.tsv

.PHONY: all shim test clean hhhr hhhr-repair hhhr-list hhhr-clean FORCE
.DELETE_ON_ERROR:

all: shim

shim: $(SHIM)

# libraw_r is the thread-safe LibRaw build.
$(SHIM): csrc/darkburst_raw.c csrc/darkburst_raw.h
	mkdir -p $(BUILD_DIR)
	clang -O2 -Wall -Wextra -Werror -std=c11 -dynamiclib \
		-I$(LIBRAW_PREFIX)/include -L$(LIBRAW_PREFIX)/lib -lraw_r \
		-o $@ csrc/darkburst_raw.c

test: shim
	$(JULIA) -e 'using Pkg; Pkg.test()'

clean:
	rm -rf $(BUILD_DIR)

# ---- Olympus/OM handheld high-res repair, batch ----------------------------------------

hhhr: $(HHHR_COMPARE) $(HHHR_STATS)
	@mkdir -p "$(HHHR_OUT)"
	$(JULIA) bin/hhhr_report.jl "$(HHHR_SUMMARY)" $(HHHR_STATS)
	@column -t -s "$$(printf '\t')" "$(HHHR_SUMMARY)"

hhhr-repair: $(HHHR_STATS)

hhhr-list:
	@$(if $(HHHR_STEMS),printf '%s\n' $(HHHR_STEMS),echo "no shots found in $(HHHR_IN)/<set>/<NAME>.ORF")

# Removes only generated results, never the input photos.
hhhr-clean:
	rm -rf $(HHHR_OUT)

# Keep every generated file: renders are only reached through pattern rules, and Make
# would otherwise delete them as "intermediate" files after building the comparisons.
.SECONDARY:

# Secondary expansion lets prerequisites use the stem ($$*), e.g. to find an optional XMP.
.SECONDEXPANSION:

# stats.tsv marks completion, but a missing output must invalidate it independently.
$(HHHR_OUT)/%/stats.tsv: $(HHHR_IN)/%.ORF $(HHHR_IN)/%.ORI $(REPAIR_CODE) \
	$$(if $$(and $$(wildcard $$(@D)/$$(notdir $$*)_repaired.dng),$$(wildcard $$(@D)/overview_mask.png),$$(wildcard $$(@D)/crop_hhhr.png),$$(wildcard $$(@D)/crop_ori.png),$$(wildcard $$(@D)/crop_repaired.png)),,FORCE)
	@mkdir -p $(@D)
	@rm -f $@
	$(JULIA) bin/hhhr_repair.jl $(HHHR_IN)/$*.ORF $(HHHR_IN)/$*.ORI $(@D) > $(@D)/repair.log 2>&1 \
		|| { echo "repair failed for $*, see $(@D)/repair.log" >&2; tail -5 $(@D)/repair.log >&2; exit 1; }
	@echo "repaired $*: $$(tail -1 $@ | cut -f8)% masked"

# Renders, all with the same edit: the shot's own XMP if present, darktable defaults otherwise.
XMP_OF = $$(wildcard $(HHHR_IN)/$$*.ORF.xmp)

$(HHHR_OUT)/%/render_hhhr.jpg: $(HHHR_IN)/%.ORF $(XMP_OF) bin/render.sh
	@mkdir -p $(@D)
	bin/render.sh $< $@ $(wildcard $(HHHR_IN)/$*.ORF.xmp)

$(HHHR_OUT)/%/render_single.jpg: $(HHHR_IN)/%.ORI $(XMP_OF) bin/render.sh
	@mkdir -p $(@D)
	bin/render.sh $< $@ $(wildcard $(HHHR_IN)/$*.ORF.xmp)

$(HHHR_OUT)/%/render_repaired.jpg: $(HHHR_OUT)/%/stats.tsv $(XMP_OF) bin/render.sh
	bin/render.sh $(@D)/$(notdir $*)_repaired.dng $@ $(wildcard $(HHHR_IN)/$*.ORF.xmp)

$(HHHR_OUT)/%/compare_center.jpg: $(HHHR_OUT)/%/render_single.jpg $(HHHR_OUT)/%/render_hhhr.jpg \
		$(HHHR_OUT)/%/render_repaired.jpg bin/compare.sh $$(if $$(wildcard $$(@D)/compare_full.jpg),,FORCE)
	bin/compare.sh $(@D)

FORCE:
