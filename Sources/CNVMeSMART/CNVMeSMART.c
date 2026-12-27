#include "CNVMeSMART.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <stdlib.h>

// The interface is implemented by a plug-in that ships with macOS. Its header,
// NVMeSMARTLibExternal.h, is not in every SDK, so the parts used here are declared locally.

// AA0FA6F9-C2D6-457F-B10B-59A13253292F
#define SMART_USER_CLIENT_TYPE_ID                                                              \
    CFUUIDGetConstantUUIDWithBytes(NULL, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, \
                                   0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
// CCD1DB19-FD9A-4DAF-BF95-12454B230AB6
#define SMART_INTERFACE_ID                                                                     \
    CFUUIDGetConstantUUIDWithBytes(NULL, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, \
                                   0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)

typedef struct {
    IUNKNOWN_C_GUTS;
    UInt16 version;
    UInt16 revision;
    IOReturn (*SMARTReadData)(void *interface, void *data);
    IOReturn (*GetIdentifyData)(void *interface, void *data, uint32_t namespaceID);
    UInt64 reserved0;
    UInt64 reserved1;
    // numDWords is zero-based: 127 reads 512 bytes.
    IOReturn (*GetLogPage)(void *interface, void *data, uint32_t page, uint32_t numDWords);
    UInt64 reserved2[18];
} SMARTInterface;

struct NVMeSMARTConnection {
    IOCFPlugInInterface **plugIn;
    SMARTInterface **smart;
};

IOReturn NVMeSMARTOpen(io_service_t service, NVMeSMARTConnection **out) {
    *out = NULL;

    IOCFPlugInInterface **plugIn = NULL;
    SInt32 score = 0;
    IOReturn result = IOCreatePlugInInterfaceForService(service, SMART_USER_CLIENT_TYPE_ID,
                                                        kIOCFPlugInInterfaceID, &plugIn, &score);
    if (result != kIOReturnSuccess) return result;
    if (plugIn == NULL) return kIOReturnNoResources;

    SMARTInterface **smart = NULL;
    HRESULT query = (*plugIn)->QueryInterface(plugIn, CFUUIDGetUUIDBytes(SMART_INTERFACE_ID),
                                              (LPVOID *)&smart);
    if (query != S_OK || smart == NULL) {
        IODestroyPlugInInterface(plugIn);
        return kIOReturnUnsupported;
    }

    NVMeSMARTConnection *connection = malloc(sizeof(*connection));
    if (connection == NULL) {
        (*smart)->Release(smart);
        IODestroyPlugInInterface(plugIn);
        return kIOReturnNoMemory;
    }
    connection->plugIn = plugIn;
    connection->smart = smart;
    *out = connection;
    return kIOReturnSuccess;
}

void NVMeSMARTClose(NVMeSMARTConnection *connection) {
    (*connection->smart)->Release(connection->smart);
    IODestroyPlugInInterface(connection->plugIn);
    free(connection);
}

IOReturn NVMeSMARTReadHealth(NVMeSMARTConnection *connection, uint8_t *buffer512) {
    return (*connection->smart)->SMARTReadData(connection->smart, buffer512);
}

IOReturn NVMeSMARTIdentify(NVMeSMARTConnection *connection, uint32_t namespaceID,
                           uint8_t *buffer4096) {
    return (*connection->smart)->GetIdentifyData(connection->smart, buffer4096, namespaceID);
}

IOReturn NVMeSMARTReadLog(NVMeSMARTConnection *connection, uint8_t page, uint8_t *buffer,
                          uint32_t length) {
    if (length == 0 || length % 4 != 0) return kIOReturnBadArgument;
    return (*connection->smart)->GetLogPage(connection->smart, buffer, page, length / 4 - 1);
}
