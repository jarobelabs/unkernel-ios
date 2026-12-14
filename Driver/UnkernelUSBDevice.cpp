// SPDX-License-Identifier: GPL-2.0-or-later

#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>

#include "UKLog.h"
#include "UnkernelUSBDevice.h"

kern_return_t IMPL(UnkernelUSBDevice, Start) {
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;

    IOUSBHostDevice *device = OSDynamicCast(IOUSBHostDevice, provider);
    ret = device ? device->Open(this, 0, 0) : kIOReturnUnsupported;
    if (ret == kIOReturnSuccess) {
        // Configuration 1, the only one these chips have; true = register the
        // interfaces for matching.
        ret = device->SetConfiguration(1, true);
        (void)device->Close(this, 0);
    }
    if (ret != kIOReturnSuccess) {
        UKLogError("configuring the device failed: %{public}#x", ret);
        (void)Stop(provider, SUPERDISPATCH);
    }
    return ret;
}
