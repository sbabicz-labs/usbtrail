#pragma once

#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>

typedef struct {
    uint8_t address;
    uint8_t type;
    uint16_t maxPacket;
    uint8_t interval;
} USBTrailEndpoint;

// Read cached descriptors for this alternate setting. No interface open, claim or USB request.
static inline size_t usbtrailEndpoints(io_service_t service, uint8_t alternate,
                                      USBTrailEndpoint *out, size_t capacity) {
    IOCFPlugInInterface **plugin = NULL;
    IOUSBInterfaceInterface190 **interface = NULL;
    SInt32 score = 0;
    IOReturn status = IOCreatePlugInInterfaceForService(service, kIOUSBInterfaceUserClientTypeID,
                                                       kIOCFPlugInInterfaceID, &plugin, &score);
    if (status != kIOReturnSuccess || !plugin) return 0;
    HRESULT result = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID190),
                                              (LPVOID *)&interface);
    (*plugin)->Release(plugin);
    if (result != S_OK || !interface) return 0;
    size_t count = 0;
    for (uint8_t number = 1; number < 16; ++number) {
        for (uint8_t direction = 0; direction <= 1 && count < capacity; ++direction) {
            USBTrailEndpoint endpoint = {0};
            status = (*interface)->GetEndpointProperties(interface, alternate, number, direction,
                                                         &endpoint.type, &endpoint.maxPacket, &endpoint.interval);
            if (status == kIOReturnSuccess && endpoint.maxPacket && endpoint.type <= 3) {
                endpoint.address = number | (direction << 7);
                out[count++] = endpoint;
            }
        }
    }
    (*interface)->Release(interface);
    return count;
}
