#ifndef CNVMESMART_H
#define CNVMESMART_H

#include <IOKit/IOKitLib.h>
#include <stdint.h>

/// Read-only access to an NVMe drive through the SMART user client in Apple's NVMe driver.
/// Nothing here writes to the drive.
typedef struct NVMeSMARTConnection NVMeSMARTConnection;

/// `service` must be the registry entry that has the "NVMe SMART Capable" property.
/// On success, close the connection with NVMeSMARTClose.
IOReturn NVMeSMARTOpen(io_service_t service, NVMeSMARTConnection *_Nullable *_Nonnull out);
void NVMeSMARTClose(NVMeSMARTConnection *_Nonnull connection);

/// Reads the 512-byte SMART / Health Information log.
IOReturn NVMeSMARTReadHealth(NVMeSMARTConnection *_Nonnull connection, uint8_t *_Nonnull buffer512);

/// Reads a 4096-byte Identify structure. Namespace 0 means the controller.
IOReturn NVMeSMARTIdentify(NVMeSMARTConnection *_Nonnull connection, uint32_t namespaceID,
                           uint8_t *_Nonnull buffer4096);

/// Reads `length` bytes of a log page. `length` must be a non-zero multiple of 4.
IOReturn NVMeSMARTReadLog(NVMeSMARTConnection *_Nonnull connection, uint8_t page,
                          uint8_t *_Nonnull buffer, uint32_t length);

#endif
