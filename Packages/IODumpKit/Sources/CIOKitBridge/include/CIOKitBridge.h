#ifndef CIOKIT_BRIDGE_H
#define CIOKIT_BRIDGE_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    CFDictionaryRef _Nullable rootEntry;
    uint32_t nodeCount;
    uint32_t propertyReadFailures;
    int32_t errorCode;
} IODumpRegistryResult;

/// Captures the full IODeviceTree plane rooted at the IOKit root entry.
/// The returned `rootEntry` (if non-NULL) is owned by the caller (+1 retain)
/// and mirrors the dictionary layout of `ioreg -a -l -p IODeviceTree`.
IODumpRegistryResult iodump_capture_device_tree(void);

/// Returns true if IOKit.framework and its registry symbols can be loaded.
bool iodump_iokit_is_available(void);

#ifdef __cplusplus
}
#endif

#endif /* CIOKIT_BRIDGE_H */
