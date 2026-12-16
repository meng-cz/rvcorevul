CROSS ?= riscv64-unknown-elf-
PYTHON ?= python3
CC := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
READELF := $(CROSS)readelf

PORT := baremetal
BUILD := build
TARGET := $(BUILD)/coremark
ARCH := -march=rv64im -mabi=lp64 -mno-relax
CPPFLAGS := -I. -I$(PORT) -DPERFORMANCE_RUN=1 -DITERATIONS=10 -DTOTAL_DATA_SIZE=2000
CFLAGS := $(ARCH) -O2 -std=c99 -ffreestanding -fno-builtin -fno-stack-protector \
          -fno-delete-null-pointer-checks -fno-pic -fno-pie -ffunction-sections \
          -fdata-sections -mcmodel=medany -msmall-data-limit=0 -Wall -Wextra
LDFLAGS := $(ARCH) -nostdlib -nostartfiles -nodefaultlibs -static -no-pie \
           -Wl,-T,$(PORT)/link.ld,-Map,$(TARGET).map,--gc-sections,--build-id=none

CORE_NAMES := core_list_join core_main core_matrix core_state core_util
OBJECTS := $(addprefix $(BUILD)/,start.o core_portme.o runtime.o $(addsuffix .o,$(CORE_NAMES)))
vpath %.c $(PORT)

.PHONY: all check-isa inspect
all: $(TARGET).bin check-isa

$(BUILD):
	mkdir -p $@

$(BUILD)/%.o: %.c Makefile | $(BUILD)
	$(CC) $(CPPFLAGS) $(CFLAGS) -MMD -MP -c $< -o $@

$(BUILD)/start.o: $(PORT)/start.S Makefile | $(BUILD)
	$(CC) $(ARCH) -mcmodel=medany -c $< -o $@

$(TARGET).elf: $(OBJECTS) $(PORT)/link.ld Makefile
	$(CC) $(LDFLAGS) $(OBJECTS) -o $@

$(TARGET).bin: $(TARGET).elf
	$(OBJCOPY) -O binary $< $@

check-isa: $(TARGET).elf
	$(PYTHON) $(PORT)/check_isa.py $(OBJDUMP) $<

inspect: check-isa
	$(READELF) -h -l -A $(TARGET).elf
	$(OBJDUMP) -d -M no-aliases,numeric $(TARGET).elf

-include $(OBJECTS:.o=.d)
