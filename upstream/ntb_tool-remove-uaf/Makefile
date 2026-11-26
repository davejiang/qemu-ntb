# Builds drivers/ntb/test/ntb_tool.c with fix.diff applied, out of tree,
# to test the fix against the unmodified kernel selftest (tests/p5-ntb_tool-uaf.sh).
KSRC ?= $(abspath ../../third_party/src/linux-7.3.6)
KDIR ?= $(abspath ../../third_party/build/linux)

all: build/ntb_tool.c
	$(MAKE) -C $(KDIR) M=$(CURDIR)/build modules

build/ntb_tool.c: fix.diff
	mkdir -p build
	cp $(KSRC)/drivers/ntb/test/ntb_tool.c build/ntb_tool.c
	patch -s build/ntb_tool.c < fix.diff

clean:
	rm -f build/ntb_tool.c
	$(MAKE) -C $(KDIR) M=$(CURDIR)/build clean
