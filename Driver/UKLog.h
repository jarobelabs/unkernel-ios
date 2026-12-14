// SPDX-License-Identifier: GPL-2.0-or-later
//
// DriverKit logging. Its os/log.h has only os_log, so errors are marked in the
// text. No serial data is ever logged.

#pragma once

#include <os/log.h>

#define UKLog(format, ...) os_log(OS_LOG_DEFAULT, "UnkernelUSB: " format, ##__VA_ARGS__)
#define UKLogError(format, ...) os_log(OS_LOG_DEFAULT, "UnkernelUSB error: " format, ##__VA_ARGS__)
