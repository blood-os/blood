#pragma once
#include "ui_linux.h"
#if defined(UI_LINUX_WGPU_NATIVE_HEADERS)
#include <wgpu-native/webgpu.h>
#include <wgpu-native/wgpu.h>
#else
#include <webgpu/webgpu.h>
#include <webgpu/wgpu.h>
#endif
