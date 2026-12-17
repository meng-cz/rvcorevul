# Include after coremark/Makefile. Only the GC image links the CRC checker.
$(BUILD)/verify.o: ../test/ooo/verify.c ../test/ooo/coremark.mk coremark.h baremetal/core_portme.h | $(BUILD)
	$(CC) $(CPPFLAGS) $(CFLAGS) -c $< -o $@

$(TARGET).elf: $(BUILD)/verify.o
$(TARGET).elf: private LDFLAGS += -Wl,--wrap=portable_fini $(BUILD)/verify.o
