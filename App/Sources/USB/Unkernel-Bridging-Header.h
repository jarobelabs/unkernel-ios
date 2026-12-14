// SPDX-License-Identifier: GPL-2.0-or-later
//
// The structures shared with the USB driver and, in driver builds, IOKit:
// the iOS SDK ships IOKit's headers but no Swift module for them.

#include "../../../Driver/Shared/UnkernelUSBABI.h"

#if defined(UK_DRIVERKIT)
#include <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR
#include <IOKit/IOKitLib.h>
#endif
#endif
