#include "CIOKitBridge.h"

#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>
#include <string.h>

typedef uint32_t io_object_t;
typedef io_object_t io_registry_entry_t;
typedef io_object_t io_iterator_t;
typedef char io_name_t[128];

typedef io_registry_entry_t (*fn_IORegistryGetRootEntry)(mach_port_t mainPort);
typedef kern_return_t (*fn_IORegistryEntryGetChildIterator)(io_registry_entry_t entry, const char *plane, io_iterator_t *iterator);
typedef kern_return_t (*fn_IORegistryEntryGetNameInPlane)(io_registry_entry_t entry, const char *plane, io_name_t name);
typedef kern_return_t (*fn_IORegistryEntryGetName)(io_registry_entry_t entry, io_name_t name);
typedef kern_return_t (*fn_IORegistryEntryCreateCFProperties)(io_registry_entry_t entry, CFMutableDictionaryRef *properties, CFAllocatorRef allocator, uint32_t options);
typedef kern_return_t (*fn_IORegistryEntryGetRegistryEntryID)(io_registry_entry_t entry, uint64_t *entryID);
typedef kern_return_t (*fn_IOObjectGetClass)(io_object_t object, io_name_t className);
typedef io_object_t (*fn_IOIteratorNext)(io_iterator_t iterator);
typedef kern_return_t (*fn_IOObjectRelease)(io_object_t object);

typedef struct {
    bool loaded;
    fn_IORegistryGetRootEntry getRootEntry;
    fn_IORegistryEntryGetChildIterator getChildIterator;
    fn_IORegistryEntryGetNameInPlane getNameInPlane;
    fn_IORegistryEntryGetName getName;
    fn_IORegistryEntryCreateCFProperties createCFProperties;
    fn_IORegistryEntryGetRegistryEntryID getRegistryEntryID;
    fn_IOObjectGetClass getClass;
    fn_IOIteratorNext iteratorNext;
    fn_IOObjectRelease objectRelease;
} IOKitSymbols;

static IOKitSymbols g_iokit;
static pthread_once_t g_iokit_once = PTHREAD_ONCE_INIT;

static void load_iokit_once(void) {
    void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!handle) {
        handle = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_LAZY);
    }
    if (!handle) {
        return;
    }

    g_iokit.getRootEntry = (fn_IORegistryGetRootEntry)dlsym(handle, "IORegistryGetRootEntry");
    g_iokit.getChildIterator = (fn_IORegistryEntryGetChildIterator)dlsym(handle, "IORegistryEntryGetChildIterator");
    g_iokit.getNameInPlane = (fn_IORegistryEntryGetNameInPlane)dlsym(handle, "IORegistryEntryGetNameInPlane");
    g_iokit.getName = (fn_IORegistryEntryGetName)dlsym(handle, "IORegistryEntryGetName");
    g_iokit.createCFProperties = (fn_IORegistryEntryCreateCFProperties)dlsym(handle, "IORegistryEntryCreateCFProperties");
    g_iokit.getRegistryEntryID = (fn_IORegistryEntryGetRegistryEntryID)dlsym(handle, "IORegistryEntryGetRegistryEntryID");
    g_iokit.getClass = (fn_IOObjectGetClass)dlsym(handle, "IOObjectGetClass");
    g_iokit.iteratorNext = (fn_IOIteratorNext)dlsym(handle, "IOIteratorNext");
    g_iokit.objectRelease = (fn_IOObjectRelease)dlsym(handle, "IOObjectRelease");

    g_iokit.loaded = g_iokit.getRootEntry &&
                     g_iokit.getChildIterator &&
                     g_iokit.getName &&
                     g_iokit.createCFProperties &&
                     g_iokit.iteratorNext &&
                     g_iokit.objectRelease;
}

bool iodump_iokit_is_available(void) {
    pthread_once(&g_iokit_once, load_iokit_once);
    return g_iokit.loaded;
}

static const char *const kDeviceTreePlane = "IODeviceTree";
static const uint32_t kMaxDepth = 64;

static CFMutableDictionaryRef build_entry_dictionary(
    io_registry_entry_t entry,
    uint32_t depth,
    uint32_t *nodeCount,
    uint32_t *propertyReadFailures
) {
    CFMutableDictionaryRef dict = NULL;
    kern_return_t kr = g_iokit.createCFProperties(entry, &dict, kCFAllocatorDefault, 0);
    if (kr != KERN_SUCCESS || !dict) {
        if (propertyReadFailures) {
            (*propertyReadFailures)++;
        }
        dict = CFDictionaryCreateMutable(
            kCFAllocatorDefault,
            0,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks
        );
        if (!dict) {
            return NULL;
        }
    }

    if (nodeCount) {
        (*nodeCount)++;
    }

    io_name_t nameBuf;
    memset(nameBuf, 0, sizeof(nameBuf));
    kern_return_t nameKR = KERN_FAILURE;
    if (g_iokit.getNameInPlane) {
        nameKR = g_iokit.getNameInPlane(entry, kDeviceTreePlane, nameBuf);
    }
    if (nameKR != KERN_SUCCESS || nameBuf[0] == '\0') {
        nameKR = g_iokit.getName(entry, nameBuf);
    }
    if (nameKR == KERN_SUCCESS) {
        CFStringRef nameStr = CFStringCreateWithCString(kCFAllocatorDefault, nameBuf, kCFStringEncodingUTF8);
        if (nameStr) {
            CFDictionarySetValue(dict, CFSTR("IORegistryEntryName"), nameStr);
            CFRelease(nameStr);
        }
    }

    if (g_iokit.getRegistryEntryID) {
        uint64_t entryID = 0;
        if (g_iokit.getRegistryEntryID(entry, &entryID) == KERN_SUCCESS) {
            int64_t signedID = (int64_t)entryID;
            CFNumberRef idNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &signedID);
            if (idNum) {
                CFDictionarySetValue(dict, CFSTR("IORegistryEntryID"), idNum);
                CFRelease(idNum);
            }
        }
    }

    if (g_iokit.getClass) {
        io_name_t classBuf;
        memset(classBuf, 0, sizeof(classBuf));
        if (g_iokit.getClass(entry, classBuf) == KERN_SUCCESS && classBuf[0] != '\0') {
            CFStringRef classStr = CFStringCreateWithCString(kCFAllocatorDefault, classBuf, kCFStringEncodingUTF8);
            if (classStr) {
                CFDictionarySetValue(dict, CFSTR("IOObjectClass"), classStr);
                CFRelease(classStr);
            }
        }
    }

    if (depth < kMaxDepth) {
        io_iterator_t childIter = 0;
        if (g_iokit.getChildIterator(entry, kDeviceTreePlane, &childIter) == KERN_SUCCESS && childIter != 0) {
            CFMutableArrayRef children = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
            if (children) {
                io_registry_entry_t child = 0;
                while ((child = g_iokit.iteratorNext(childIter)) != 0) {
                    CFMutableDictionaryRef childDict = build_entry_dictionary(
                        child,
                        depth + 1,
                        nodeCount,
                        propertyReadFailures
                    );
                    g_iokit.objectRelease(child);
                    if (childDict) {
                        CFArrayAppendValue(children, childDict);
                        CFRelease(childDict);
                    }
                }
                if (CFArrayGetCount(children) > 0) {
                    CFDictionarySetValue(dict, CFSTR("IORegistryEntryChildren"), children);
                }
                CFRelease(children);
            }
            g_iokit.objectRelease(childIter);
        }
    }

    return dict;
}

IODumpRegistryResult iodump_capture_device_tree(void) {
    IODumpRegistryResult result;
    memset(&result, 0, sizeof(result));

    if (!iodump_iokit_is_available()) {
        result.errorCode = KERN_NOT_SUPPORTED;
        return result;
    }

    io_registry_entry_t root = g_iokit.getRootEntry(0);
    if (root == 0) {
        result.errorCode = KERN_FAILURE;
        return result;
    }

    result.rootEntry = build_entry_dictionary(
        root,
        0,
        &result.nodeCount,
        &result.propertyReadFailures
    );
    g_iokit.objectRelease(root);

    if (!result.rootEntry) {
        result.errorCode = KERN_NO_SPACE;
    }
    return result;
}
