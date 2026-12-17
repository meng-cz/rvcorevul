// Keep the stock RV64IM binary intact. The RV64GC build checks the same
// 2 KiB performance-seed CRCs as core_main.c before signaling completion.
#include <stddef.h>
#include "coremark.h"

void __real_portable_fini(core_portable *port);

void __wrap_portable_fini(core_portable *port) {
    const core_results *result = (const core_results *)((const char *)port -
                                                       offsetof(core_results, port));
    if (result->crclist != 0xe714 || result->crcmatrix != 0x1fd7 ||
        result->crcstate != 0x8e3a || result->err != 0 || result->iterations != 10) {
        __asm__ volatile ("ebreak");
    }
    __real_portable_fini(port);
}
