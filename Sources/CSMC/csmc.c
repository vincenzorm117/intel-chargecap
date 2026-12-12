#include "csmc.h"

#include <string.h>

// Selector of the AppleSMC user client's single struct method.
#define KERNEL_INDEX_SMC 2

// Commands carried in SMCParamStruct.data8.
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_INDEX 8
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
    uint8_t major;
    uint8_t minor;
    uint8_t build;
    uint8_t reserved;
    uint16_t release;
} smc_vers;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} smc_plimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} smc_keyinfo;

typedef struct {
    uint32_t key;
    smc_vers vers;
    smc_plimit pLimitData;
    smc_keyinfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} smc_param;

_Static_assert(sizeof(smc_param) == 80, "SMCParamStruct must be 80 bytes");

static kern_return_t call(io_connect_t conn, smc_param *in, smc_param *out) {
    size_t out_size = sizeof(*out);
    return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sizeof(*in),
                                     out, &out_size);
}

kern_return_t csmc_open(io_connect_t *conn) {
    io_service_t service =
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, conn);
    IOObjectRelease(service);
    return kr;
}

void csmc_close(io_connect_t conn) {
    if (conn) IOServiceClose(conn);
}

kern_return_t csmc_key_info(io_connect_t conn, uint32_t key,
                            uint32_t *data_size, uint32_t *data_type,
                            uint8_t *smc_result) {
    smc_param in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.data8 = SMC_CMD_READ_KEYINFO;

    kern_return_t kr = call(conn, &in, &out);
    if (kr != KERN_SUCCESS) return kr;
    *smc_result = out.result;
    if (out.result == 0) {
        *data_size = out.keyInfo.dataSize;
        *data_type = out.keyInfo.dataType;
    }
    return KERN_SUCCESS;
}

kern_return_t csmc_read(io_connect_t conn, uint32_t key, csmc_value *value,
                        uint8_t *smc_result) {
    memset(value, 0, sizeof(*value));
    kern_return_t kr = csmc_key_info(conn, key, &value->dataSize,
                                     &value->dataType, smc_result);
    if (kr != KERN_SUCCESS || *smc_result != 0) return kr;

    smc_param in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.keyInfo.dataSize = value->dataSize;
    in.data8 = SMC_CMD_READ_BYTES;

    kr = call(conn, &in, &out);
    if (kr != KERN_SUCCESS) return kr;
    *smc_result = out.result;
    if (out.result == 0) {
        uint32_t n = value->dataSize > 32 ? 32 : value->dataSize;
        memcpy(value->bytes, out.bytes, n);
    }
    return KERN_SUCCESS;
}

kern_return_t csmc_write(io_connect_t conn, uint32_t key,
                         const uint8_t *bytes, uint32_t size,
                         uint8_t *smc_result) {
    if (size > 32) return kIOReturnBadArgument;

    smc_param in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.key = key;
    in.keyInfo.dataSize = size;
    in.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(in.bytes, bytes, size);

    kern_return_t kr = call(conn, &in, &out);
    if (kr != KERN_SUCCESS) return kr;
    *smc_result = out.result;
    return KERN_SUCCESS;
}

kern_return_t csmc_key_at_index(io_connect_t conn, uint32_t index,
                                uint32_t *key, uint8_t *smc_result) {
    smc_param in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.data8 = SMC_CMD_READ_INDEX;
    in.data32 = index;

    kern_return_t kr = call(conn, &in, &out);
    if (kr != KERN_SUCCESS) return kr;
    *smc_result = out.result;
    if (out.result == 0) *key = out.key;
    return KERN_SUCCESS;
}
