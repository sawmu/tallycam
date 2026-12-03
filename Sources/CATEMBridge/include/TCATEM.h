#pragma once
#include <CoreFoundation/CoreFoundation.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TCATEMSession TCATEMSession;
typedef enum {
    TCATEMOK, TCATEMUnavailable, TCATEMTransport, TCATEMIncompatible,
    TCATEMTimeout, TCATEMInventory
} TCATEMStatus;

// Session methods must be called serially. Runtime probing does not connect to a switcher.
bool TCATEMRuntimeAvailable(void);
TCATEMSession *TCATEMOpen(CFStringRef address, TCATEMStatus *status);
CFDataRef TCATEMCopySnapshot(TCATEMSession *session, TCATEMStatus *status) CF_RETURNS_RETAINED;
void TCATEMClose(TCATEMSession *session);
#ifdef __cplusplus
}
#endif
