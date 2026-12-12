// Minimal access to the Apple System Management Controller (SMC) through the
// AppleSMC IOKit user client. Kept in C so SMCParamStruct has exactly the
// 80-byte layout the kernel expects.
#ifndef CSMC_H
#define CSMC_H

#include <stdint.h>
#include <IOKit/IOKitLib.h>

// One SMC value: its size and four-character type (e.g. 'ui8 ') and raw bytes.
typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t bytes[32];
} csmc_value;

// Every call returns an IOKit kern_return_t. When that is KERN_SUCCESS, the
// SMC's own result code is stored in *smc_result (0 = OK, 0x84 = no such key).

kern_return_t csmc_open(io_connect_t *conn);
void csmc_close(io_connect_t conn);

kern_return_t csmc_key_info(io_connect_t conn, uint32_t key,
                            uint32_t *data_size, uint32_t *data_type,
                            uint8_t *smc_result);

kern_return_t csmc_read(io_connect_t conn, uint32_t key, csmc_value *out,
                        uint8_t *smc_result);

// Writing needs root; otherwise IOKit returns kIOReturnNotPrivileged.
kern_return_t csmc_write(io_connect_t conn, uint32_t key,
                         const uint8_t *bytes, uint32_t size,
                         uint8_t *smc_result);

// Returns the name of the key at index (0 ..< value of '#KEY').
kern_return_t csmc_key_at_index(io_connect_t conn, uint32_t index,
                                uint32_t *key, uint8_t *smc_result);

#endif
