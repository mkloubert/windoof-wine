/*
 * WinDoof
 * Copyright (C) 2026  Marcel Joachim Kloubert
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

/*
 * kkprobe LOADER
 *
 * Small Vulkan check for verify-kosmickrisp.sh. LOADER is the path of the
 * bundled libvulkan.1.dylib. The caller sets VK_DRIVER_FILES to the
 * KosmicKrisp ICD file, so the loader loads only our driver.
 *
 * It loads the loader with dlopen() and checks the instance extensions Wine
 * and DXVK need to present:
 *   VK_KHR_surface, and VK_EXT_metal_surface or VK_MVK_macos_surface
 * Then it creates an instance like Wine does: without portability
 * enumeration (CrossOver's win32u never asks for portability drivers, so a
 * driver that is only found that way is useless for Wine). It lists the
 * devices and checks what DXVK needs on each:
 *   fillModeNonSolid, geometryShader   (VkPhysicalDeviceFeatures)
 *   depthClipEnable                    (VK_EXT_depth_clip_enable)
 *   VK_KHR_swapchain                   (device extension)
 *
 * Exit codes:
 *   0  at least one device, the instance extensions are there, and every
 *      device has all features and VK_KHR_swapchain
 *   1  a feature or an extension is missing, or another error
 *   2  no Vulkan device
 *   3  the loader or the instance could not be set up
 *
 * No Vulkan headers are needed: the few types and values are written here by
 * hand, with the names prefixed by kp_/KP_. They are copied from
 * vulkan_core.h of Vulkan-Headers vulkan-sdk-1.4.363.0 (commit
 * 6802bb4733b63ed5efd3adb308a6c885ef180ea1). The sizes and offsets were
 * compared with the real headers (x86_64, LP64).
 *
 * CHECK: on the Mac, KosmicKrisp reports all features and extensions at the pinned
 * Mesa commit (fillModeNonSolid needs patches/mesa/0001-...).
 */

#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* --- Vulkan declarations (by hand) --- */

typedef int32_t kp_result;   /* VkResult */
typedef uint32_t kp_bool32;  /* VkBool32 */
typedef struct kp_instance_t *kp_instance;  /* VkInstance */
typedef struct kp_phys_t *kp_phys;          /* VkPhysicalDevice */
typedef void (*kp_void_fn)(void);           /* PFN_vkVoidFunction */

#define KP_SUCCESS 0
#define KP_INCOMPLETE 5
#define KP_ERROR_INCOMPATIBLE_DRIVER (-9)

#define KP_STRUCTURE_TYPE_APPLICATION_INFO 0
#define KP_STRUCTURE_TYPE_INSTANCE_CREATE_INFO 1
#define KP_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 1000059000
#define KP_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT 1000102000

#define KP_DEPTH_CLIP_ENABLE_EXT "VK_EXT_depth_clip_enable"
#define KP_SURFACE_EXT "VK_KHR_surface"
#define KP_METAL_SURFACE_EXT "VK_EXT_metal_surface"
#define KP_MACOS_SURFACE_EXT "VK_MVK_macos_surface"
#define KP_SWAPCHAIN_EXT "VK_KHR_swapchain"

/* VK_MAKE_API_VERSION(variant, major, minor, patch) */
#define KP_API_VERSION(major, minor) (((uint32_t)(major) << 22) | ((uint32_t)(minor) << 12))
#define KP_API_MAJOR(v) (((uint32_t)(v) >> 22) & 0x7Fu)
#define KP_API_MINOR(v) (((uint32_t)(v) >> 12) & 0x3FFu)

#define KP_MAX_EXTENSION_NAME_SIZE 256
#define KP_MAX_PHYSICAL_DEVICE_NAME_SIZE 256

/* VkApplicationInfo */
typedef struct {
  int32_t sType;
  const void *pNext;
  const char *pApplicationName;
  uint32_t applicationVersion;
  const char *pEngineName;
  uint32_t engineVersion;
  uint32_t apiVersion;
} kp_application_info;

/* VkInstanceCreateInfo */
typedef struct {
  int32_t sType;
  const void *pNext;
  uint32_t flags;
  const kp_application_info *pApplicationInfo;
  uint32_t enabledLayerCount;
  const char *const *ppEnabledLayerNames;
  uint32_t enabledExtensionCount;
  const char *const *ppEnabledExtensionNames;
} kp_instance_create_info;

/* VkExtensionProperties */
typedef struct {
  char extensionName[KP_MAX_EXTENSION_NAME_SIZE];
  uint32_t specVersion;
} kp_extension_properties;

/*
 * VkPhysicalDeviceProperties: only the first fields are named. The rest
 * (pipelineCacheUUID, limits, sparseProperties) is kept as bytes, so the
 * size is the same as the real struct (824 bytes, 8-byte aligned).
 */
#define KP_PROPS_SIZE 824
typedef struct {
  uint32_t apiVersion;
  uint32_t driverVersion;
  uint32_t vendorID;
  uint32_t deviceID;
  int32_t deviceType;
  char deviceName[KP_MAX_PHYSICAL_DEVICE_NAME_SIZE];
  uint8_t rest[KP_PROPS_SIZE - 20 - KP_MAX_PHYSICAL_DEVICE_NAME_SIZE];
  uint64_t align; /* only for the alignment; the real struct has VkDeviceSize */
} kp_props_storage;

/* VkPhysicalDeviceFeatures: 55 VkBool32 in this order. */
#define KP_FEATURE_COUNT 55
#define KP_FEATURE_GEOMETRY_SHADER 4
#define KP_FEATURE_FILL_MODE_NON_SOLID 13
typedef struct {
  kp_bool32 f[KP_FEATURE_COUNT];
} kp_features;

/* VkPhysicalDeviceFeatures2 */
typedef struct {
  int32_t sType;
  void *pNext;
  kp_features features;
} kp_features2;

/* VkPhysicalDeviceDepthClipEnableFeaturesEXT */
typedef struct {
  int32_t sType;
  void *pNext;
  kp_bool32 depthClipEnable;
} kp_depth_clip_features;

_Static_assert(offsetof(kp_props_storage, deviceName) == 20, "deviceName offset");
_Static_assert(offsetof(kp_props_storage, align) == KP_PROPS_SIZE, "props size");
_Static_assert(sizeof(kp_features) == 220, "features size");
_Static_assert(sizeof(kp_features2) == 240, "features2 size");

/* Function types (VKAPI_CALL is empty on macOS). */
typedef kp_void_fn (*kp_get_instance_proc_addr_fn)(kp_instance, const char *);
typedef kp_result (*kp_enum_instance_ext_fn)(const char *, uint32_t *, kp_extension_properties *);
typedef kp_result (*kp_create_instance_fn)(const kp_instance_create_info *, const void *, kp_instance *);
typedef void (*kp_destroy_instance_fn)(kp_instance, const void *);
typedef kp_result (*kp_enum_phys_fn)(kp_instance, uint32_t *, kp_phys *);
typedef void (*kp_get_props_fn)(kp_phys, void *);
typedef void (*kp_get_features_fn)(kp_phys, kp_features *);
typedef void (*kp_get_features2_fn)(kp_phys, kp_features2 *);
typedef kp_result (*kp_enum_device_ext_fn)(kp_phys, const char *, uint32_t *, kp_extension_properties *);

/* --- probe --- */

#define MAX_ITEMS 512

static kp_extension_properties exts[MAX_ITEMS];

/* has_instance_ext: is NAME in the loader's instance extension list? */
static int has_instance_ext(kp_enum_instance_ext_fn enum_ext, const char *name) {
  uint32_t n = MAX_ITEMS;
  kp_result r = enum_ext(NULL, &n, exts);
  if (r != KP_SUCCESS && r != KP_INCOMPLETE) {
    return 0;
  }
  for (uint32_t i = 0; i < n; i++) {
    if (strcmp(exts[i].extensionName, name) == 0) {
      return 1;
    }
  }
  return 0;
}

/* has_device_ext: is NAME in the device extension list? */
static int has_device_ext(kp_enum_device_ext_fn enum_ext, kp_phys dev, const char *name) {
  uint32_t n = MAX_ITEMS;
  kp_result r = enum_ext(dev, NULL, &n, exts);
  if (r != KP_SUCCESS && r != KP_INCOMPLETE) {
    return 0;
  }
  for (uint32_t i = 0; i < n; i++) {
    if (strcmp(exts[i].extensionName, name) == 0) {
      return 1;
    }
  }
  return 0;
}

static void report(const char *what, int ok, int *bad) {
  if (ok) {
    printf("ok: %s\n", what);
  } else {
    printf("FAIL: %s\n", what);
    *bad = 1;
  }
}

int main(int argc, char **argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: %s /path/to/libvulkan.1.dylib\n", argv[0]);
    return 1;
  }
  setvbuf(stdout, NULL, _IONBF, 0);

  void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) {
    printf("FAIL: cannot load the Vulkan loader: %s\n", dlerror());
    return 3;
  }
  kp_get_instance_proc_addr_fn gipa =
      (kp_get_instance_proc_addr_fn)dlsym(lib, "vkGetInstanceProcAddr");
  if (gipa == NULL) {
    printf("FAIL: the loader has no vkGetInstanceProcAddr\n");
    return 3;
  }
  kp_enum_instance_ext_fn enum_inst_ext =
      (kp_enum_instance_ext_fn)gipa(NULL, "vkEnumerateInstanceExtensionProperties");
  kp_create_instance_fn create_instance = (kp_create_instance_fn)gipa(NULL, "vkCreateInstance");
  if (enum_inst_ext == NULL || create_instance == NULL) {
    printf("FAIL: the loader has no vkCreateInstance\n");
    return 3;
  }

  kp_application_info app;
  memset(&app, 0, sizeof(app));
  app.sType = KP_STRUCTURE_TYPE_APPLICATION_INFO;
  app.pApplicationName = "kkprobe";
  app.pEngineName = "windoof";
  /* 1.1: vkGetPhysicalDeviceFeatures2 is core there. */
  app.apiVersion = KP_API_VERSION(1, 1);

  /*
   * Instance extensions for presenting. Wine's win32u needs VK_KHR_surface
   * and a macOS surface extension; DXVK gets its surfaces through Wine.
   */
  int bad = 0;
  report(KP_SURFACE_EXT, has_instance_ext(enum_inst_ext, KP_SURFACE_EXT), &bad);
  report(KP_METAL_SURFACE_EXT " or " KP_MACOS_SURFACE_EXT,
         has_instance_ext(enum_inst_ext, KP_METAL_SURFACE_EXT) ||
             has_instance_ext(enum_inst_ext, KP_MACOS_SURFACE_EXT),
         &bad);

  /*
   * Create the instance like Wine does: no portability enumeration flag and
   * no VK_KHR_portability_enumeration. A driver that the loader only lists
   * for portability apps is not seen by Wine either.
   */
  kp_instance_create_info ci;
  memset(&ci, 0, sizeof(ci));
  ci.sType = KP_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
  ci.pApplicationInfo = &app;
  kp_instance inst = NULL;
  kp_result r = create_instance(&ci, NULL, &inst);
  if (r == KP_ERROR_INCOMPATIBLE_DRIVER) {
    /* The loader found no driver it could use: same as no device. */
    printf("no Vulkan device (is there a Metal device in this session?)\n");
    printf("(Wine does not ask for portability drivers either.)\n");
    printf("vkCreateInstance: VK_ERROR_INCOMPATIBLE_DRIVER (the loader found no usable driver)\n");
    return 2;
  }
  if (r != KP_SUCCESS || inst == NULL) {
    printf("FAIL: vkCreateInstance returned %d\n", (int)r);
    return 3;
  }
  printf("instance: ok (no portability enumeration, like Wine)\n");

  kp_destroy_instance_fn destroy_instance = (kp_destroy_instance_fn)gipa(inst, "vkDestroyInstance");
  kp_enum_phys_fn enum_phys = (kp_enum_phys_fn)gipa(inst, "vkEnumeratePhysicalDevices");
  kp_get_props_fn get_props = (kp_get_props_fn)gipa(inst, "vkGetPhysicalDeviceProperties");
  kp_get_features_fn get_features = (kp_get_features_fn)gipa(inst, "vkGetPhysicalDeviceFeatures");
  kp_get_features2_fn get_features2 = (kp_get_features2_fn)gipa(inst, "vkGetPhysicalDeviceFeatures2");
  kp_enum_device_ext_fn enum_dev_ext =
      (kp_enum_device_ext_fn)gipa(inst, "vkEnumerateDeviceExtensionProperties");
  if (destroy_instance == NULL || enum_phys == NULL || get_props == NULL || get_features == NULL ||
      get_features2 == NULL || enum_dev_ext == NULL) {
    printf("FAIL: the loader is missing a Vulkan 1.1 instance function\n");
    return 3;
  }

  kp_phys devs[16];
  uint32_t count = 16;
  r = enum_phys(inst, &count, devs);
  if ((r != KP_SUCCESS && r != KP_INCOMPLETE) || count == 0) {
    printf("no Vulkan device (is there a Metal device in this session?)\n");
    printf("(Wine does not ask for portability drivers either.)\n");
    printf("vkEnumeratePhysicalDevices: result %d, %u devices\n", (int)r, count);
    destroy_instance(inst, NULL);
    return 2;
  }

  for (uint32_t i = 0; i < count; i++) {
    kp_props_storage props;
    memset(&props, 0, sizeof(props));
    get_props(devs[i], &props);
    props.deviceName[KP_MAX_PHYSICAL_DEVICE_NAME_SIZE - 1] = '\0';
    printf("device %u: %s (Vulkan %u.%u)\n", i, props.deviceName, KP_API_MAJOR(props.apiVersion),
           KP_API_MINOR(props.apiVersion));

    kp_features feats;
    memset(&feats, 0, sizeof(feats));
    get_features(devs[i], &feats);
    report("fillModeNonSolid", feats.f[KP_FEATURE_FILL_MODE_NON_SOLID] != 0, &bad);
    report("geometryShader", feats.f[KP_FEATURE_GEOMETRY_SHADER] != 0, &bad);

    /* depthClipEnable: the device must list the extension and set the feature. */
    int clip = 0;
    if (props.apiVersion < KP_API_VERSION(1, 1)) {
      printf("note: the device is older than Vulkan 1.1, no vkGetPhysicalDeviceFeatures2\n");
    } else if (!has_device_ext(enum_dev_ext, devs[i], KP_DEPTH_CLIP_ENABLE_EXT)) {
      printf("note: the device does not list %s\n", KP_DEPTH_CLIP_ENABLE_EXT);
    } else {
      kp_depth_clip_features dc;
      memset(&dc, 0, sizeof(dc));
      dc.sType = KP_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT;
      kp_features2 f2;
      memset(&f2, 0, sizeof(f2));
      f2.sType = KP_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
      f2.pNext = &dc;
      get_features2(devs[i], &f2);
      clip = dc.depthClipEnable != 0;
    }
    report("depthClipEnable", clip, &bad);

    /* DXVK presents through a swapchain. */
    report(KP_SWAPCHAIN_EXT, has_device_ext(enum_dev_ext, devs[i], KP_SWAPCHAIN_EXT), &bad);
  }

  destroy_instance(inst, NULL);
  if (bad) {
    printf("result: a feature or an extension that Wine or DXVK needs is missing\n");
    return 1;
  }
  printf("result: all features and extensions are there\n");
  return 0;
}
