TP      := ../third_party/install
LIBDIR  := $(TP)/lib/x86_64-linux-gnu
CFLAGS  ?= -O2 -g
CFLAGS  += -std=gnu11 -Wall -Wextra -Wno-unused-parameter -I../include -I$(TP)/include
LDFLAGS += -L$(LIBDIR) -Wl,-rpath,$(abspath $(LIBDIR))
LDLIBS  += -lvfio-user

ntbd: ntbd.c ../include/qntb_hw.h
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS) $(LDLIBS)

clean:
	rm -f ntbd

.PHONY: clean
