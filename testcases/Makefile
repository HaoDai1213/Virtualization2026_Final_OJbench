# 所有測資一律 g++ -O2 -static，同一份二進位檔放進 Docker image 與 Firecracker rootfs。
CXX      ?= g++
CXXFLAGS ?= -O2 -std=c++17 -Wall -Wextra
LDFLAGS  ?= -static

BUILD := build
TESTS := t0_cpu t1_syscall t2_lazy t3_fill t4_pagecache
BINS  := $(addprefix $(BUILD)/,$(TESTS) ojrun)

.PHONY: all clean check
all: $(BINS)

$(BUILD):
	mkdir -p $@

$(BUILD)/%: src/%.cpp src/report.h src/common.hpp | $(BUILD)
	$(CXX) $(CXXFLAGS) -o $@ $< $(LDFLAGS)

# 確認全部都是靜態連結
check: all
	@for f in $(BINS); do \
	  if file $$f | grep -q 'statically linked\|static-pie'; then echo "ok    $$f"; \
	  else echo "NOT STATIC  $$f"; exit 1; fi; done

clean:
	rm -rf $(BUILD)
