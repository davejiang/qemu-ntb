# The guest kernel's build tree, or the module build kit of a prebuilt
# bundle (scripts/get-prebuilt.sh) when there is no tree.
KTREE := $(abspath ../../third_party/build/linux)
KDIR ?= $(if $(wildcard $(KTREE)/Makefile),$(KTREE),$(abspath ../../third_party/kbuild))

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
