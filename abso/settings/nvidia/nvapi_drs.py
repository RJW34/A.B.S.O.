"""NVAPI DRS (Driver Settings) integration for safe NVIDIA profile management.

This module provides direct access to NVIDIA's DRS API via ctypes, allowing
safe modification of individual per-game driver settings without wiping
the entire profile database (which NPI's import does).

Key capabilities:
- Create/modify per-game profiles
- Set G-Sync, Low Latency Mode, V-Sync, frame cap per-application
- Read current settings
- All changes are non-destructive (only modifies targeted settings)

Reference: NVAPI SDK documentation
"""

from __future__ import annotations

import ctypes
import logging
import os
from ctypes import (
    POINTER,
    Structure,
    byref,
    c_char,
    c_int,
    c_uint,
    c_uint8,
    c_uint16,
    c_uint32,
    c_void_p,
    c_wchar_p,
)
from dataclasses import dataclass
from enum import IntEnum
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)

# =============================================================================
# NVAPI Constants
# =============================================================================

NVAPI_MAX_PHYSICAL_GPUS = 64
NVAPI_SHORT_STRING_MAX = 64
NVAPI_LONG_STRING_MAX = 256
NVAPI_UNICODE_STRING_MAX = 2048
NVAPI_SETTING_MAX_VALUES = 100

# DRS-specific constants
NVDRS_GLOBAL_PROFILE_NAME = "Base Profile"


class NvAPIStatus(IntEnum):
    """NVAPI return status codes."""
    OK = 0
    ERROR = -1
    LIBRARY_NOT_FOUND = -2
    NO_IMPLEMENTATION = -3
    API_NOT_INITIALIZED = -4
    INVALID_ARGUMENT = -5
    NVIDIA_DEVICE_NOT_FOUND = -6
    END_ENUMERATION = -7
    INVALID_HANDLE = -8
    INCOMPATIBLE_STRUCT_VERSION = -9
    HANDLE_INVALIDATED = -10
    OPENGL_CONTEXT_NOT_CURRENT = -11
    INVALID_POINTER = -14
    NO_GL_EXPERT = -12
    INSTRUMENTATION_DISABLED = -13
    NO_GL_NSIGHT = -15
    EXPECTED_LOGICAL_GPU_HANDLE = -100
    EXPECTED_PHYSICAL_GPU_HANDLE = -101
    EXPECTED_DISPLAY_HANDLE = -102
    INVALID_COMBINATION = -103
    NOT_SUPPORTED = -104
    PORTID_NOT_FOUND = -105
    EXPECTED_UNATTACHED_DISPLAY_HANDLE = -106
    INVALID_PERF_LEVEL = -107
    DEVICE_BUSY = -108
    NV_PERSIST_FILE_NOT_FOUND = -109
    PERSIST_DATA_NOT_FOUND = -110
    EXPECTED_TV_DISPLAY = -111
    EXPECTED_TV_DISPLAY_ON_DCONNECTOR = -112
    NO_ACTIVE_SLI_TOPOLOGY = -113
    SLI_RENDERING_MODE_NOTALLOWED = -114
    EXPECTED_DIGITAL_FLAT_PANEL = -115
    ARGUMENT_EXCEED_MAX_SIZE = -116
    DEVICE_SWITCHING_NOT_ALLOWED = -117
    TESTING_CLOCKS_NOT_SUPPORTED = -118
    UNKNOWN_UNDERSCAN_CONFIG = -119
    TIMEOUT_RECONFIGURING_GPU_TOPO = -120
    DATA_NOT_FOUND = -121
    EXPECTED_ANALOG_DISPLAY = -122
    NO_VIDLINK = -123
    REQUIRES_REBOOT = -124
    INVALID_HYBRID_MODE = -125
    MIXED_TARGET_TYPES = -126
    SYSWOW64_NOT_SUPPORTED = -127
    IMPLICIT_SET_GPU_TOPOLOGY_CHANGE_NOT_ALLOWED = -128
    REQUEST_USER_TO_CLOSE_NON_MIGRATABLE_APPS = -129
    OUT_OF_MEMORY = -130
    WAS_STILL_DRAWING = -131
    FILE_NOT_FOUND = -132
    TOO_MANY_UNIQUE_STATE_OBJECTS = -133
    INVALID_CALL = -134
    D3D10_1_LIBRARY_NOT_FOUND = -135
    FUNCTION_NOT_FOUND = -136
    INVALID_USER_PRIVILEGE = -137
    EXPECTED_NON_PRIMARY_DISPLAY_HANDLE = -138
    EXPECTED_COMPUTE_GPU_HANDLE = -139
    STEREO_NOT_INITIALIZED = -140
    STEREO_REGISTRY_ACCESS_FAILED = -141
    STEREO_REGISTRY_PROFILE_TYPE_NOT_SUPPORTED = -142
    STEREO_REGISTRY_VALUE_NOT_SUPPORTED = -143
    STEREO_NOT_ENABLED = -144
    STEREO_NOT_TURNED_ON = -145
    STEREO_INVALID_DEVICE_INTERFACE = -146
    STEREO_PARAMETER_OUT_OF_RANGE = -147
    STEREO_FRUSTUM_ADJUST_MODE_NOT_SUPPORTED = -148
    TOPO_NOT_POSSIBLE = -149
    MODE_CHANGE_FAILED = -150
    D3D11_LIBRARY_NOT_FOUND = -151
    INVALID_ADDRESS = -152
    STRING_TOO_SMALL = -153
    MATCHING_DEVICE_NOT_FOUND = -154
    DRIVER_RUNNING = -155
    DRIVER_NOTRUNNING = -156
    ERROR_DRIVER_RELOAD_REQUIRED = -157
    SET_NOT_ALLOWED = -158
    ADVANCED_DISPLAY_TOPOLOGY_REQUIRED = -159
    SETTING_NOT_FOUND = -160
    SETTING_SIZE_TOO_LARGE = -161
    TOO_MANY_SETTINGS_IN_PROFILE = -162
    PROFILE_NOT_FOUND = -163
    PROFILE_NAME_IN_USE = -164
    PROFILE_NAME_EMPTY = -165
    EXECUTABLE_NOT_FOUND = -166
    EXECUTABLE_ALREADY_IN_USE = -167
    DATATYPE_MISMATCH = -168
    PROFILE_REMOVED = -169
    UNREGISTERED_RESOURCE = -170
    ID_OUT_OF_RANGE = -171
    DISPLAYCONFIG_VALIDATION_FAILED = -172
    DPMST_CHANGED = -173
    INSUFFICIENT_BUFFER = -174
    ACCESS_DENIED = -175
    MOSAIC_NOT_ACTIVE = -176
    SHARE_RESOURCE_RELOCATED = -177
    REQUEST_USER_TO_DISABLE_DWM = -178
    D3D_DEVICE_LOST = -179
    INVALID_CONFIGURATION = -180
    STEREO_HANDSHAKE_NOT_DONE = -181
    EXECUTABLE_PATH_IS_AMBIGUOUS = -182
    DEFAULT_STEREO_PROFILE_IS_NOT_DEFINED = -183
    DEFAULT_STEREO_PROFILE_DOES_NOT_EXIST = -184
    CLUSTER_ALREADY_EXISTS = -185
    DPMST_DISPLAY_ID_EXPECTED = -186
    INVALID_DISPLAY_ID = -187
    STREAM_IS_OUT_OF_SYNC = -188
    INCOMPATIBLE_AUDIO_DRIVER = -189
    VALUE_ALREADY_SET = -190
    TIMEOUT = -191
    GPU_WORKSTATION_FEATURE_INCOMPLETE = -192
    STEREO_INIT_ACTIVATION_NOT_DONE = -193
    SYNC_NOT_ACTIVE = -194
    SYNC_MASTER_NOT_FOUND = -195
    INVALID_SYNC_TOPOLOGY = -196
    ECID_SIGN_ALGO_UNSUPPORTED = -197
    ECID_KEY_VERIFICATION_FAILED = -198
    FIRMWARE_OUT_OF_DATE = -199
    FIRMWARE_REVISION_NOT_SUPPORTED = -200


class NvDRSSettingType(IntEnum):
    """DRS setting data types."""
    DWORD = 0
    BINARY = 1
    STRING = 2
    WSTRING = 3


class NvDRSSettingLocation(IntEnum):
    """DRS setting location."""
    CURRENT_PROFILE = 0
    GLOBAL_PROFILE = 1
    BASE_PROFILE = 2
    DEFAULT_PROFILE = 3


# =============================================================================
# NVAPI Structures
# =============================================================================

class NvAPI_ShortString(Structure):
    """Short string buffer."""
    _fields_ = [("value", c_char * NVAPI_SHORT_STRING_MAX)]


# NvAPI_UnicodeString is an array of uint16, not wchar
NvAPI_UnicodeString = c_uint16 * NVAPI_UNICODE_STRING_MAX


def MAKE_NVAPI_VERSION(struct: type, version: int) -> int:
    """Create NVAPI version field value."""
    return ctypes.sizeof(struct) | (version << 16)


class NVDRS_GPU_SUPPORT(Structure):
    """GPU support flags."""
    _fields_ = [("geforce", c_uint32, 1),
                ("quadro", c_uint32, 1),
                ("nvs", c_uint32, 1),
                ("reserved", c_uint32, 29)]


class NVDRS_BINARY_SETTING(Structure):
    """Binary setting value."""
    _fields_ = [
        ("valueLength", c_uint32),
        ("valueData", c_uint8 * 4096),
    ]


class NVDRS_SETTING_VALUE(ctypes.Union):
    """Setting value union."""
    _fields_ = [
        ("u32Value", c_uint32),
        ("binaryValue", NVDRS_BINARY_SETTING),
        ("wszValue", NvAPI_UnicodeString),
    ]


class NVDRS_SETTING(Structure):
    """DRS setting structure."""
    _fields_ = [
        ("version", c_uint32),
        ("settingName", NvAPI_UnicodeString),
        ("settingId", c_uint32),
        ("settingType", c_int),
        ("settingLocation", c_int),
        ("isCurrentPredefined", c_uint32),
        ("isPredefinedValid", c_uint32),
        ("predefinedValue", NVDRS_SETTING_VALUE),
        ("currentValue", NVDRS_SETTING_VALUE),
    ]


NVDRS_SETTING_VER = MAKE_NVAPI_VERSION(NVDRS_SETTING, 1)


class NVDRS_APPLICATION_V4(Structure):
    """DRS application structure (version 4), matching NVIDIA nvapi.h.

    The two flags share one DWORD with the reserved bits. The exact layout
    matters because the structure size is part of the NVAPI version token.
    """
    _fields_ = [
        ("version", c_uint32),
        ("isPredefined", c_uint32),
        ("appName", NvAPI_UnicodeString),
        ("userFriendlyName", NvAPI_UnicodeString),
        ("launcher", NvAPI_UnicodeString),
        ("fileInFolder", NvAPI_UnicodeString),
        ("isMetro", c_uint32, 1),
        ("isCommandLine", c_uint32, 1),
        ("reserved", c_uint32, 30),
        ("commandLine", NvAPI_UnicodeString),
    ]


NVDRS_APPLICATION_VER4 = MAKE_NVAPI_VERSION(NVDRS_APPLICATION_V4, 4)


# Try earlier versions if V4 doesn't work
class NVDRS_APPLICATION_V3(Structure):
    """DRS application structure (version 3)."""
    _fields_ = [
        ("version", c_uint32),
        ("isPredefined", c_uint32),
        ("appName", NvAPI_UnicodeString),
        ("userFriendlyName", NvAPI_UnicodeString),
        ("launcher", NvAPI_UnicodeString),
        ("fileInFolder", NvAPI_UnicodeString),
        ("isMetro", c_uint32, 1),
        ("isCommandLine", c_uint32, 1),
        ("reserved", c_uint32, 30),
    ]


NVDRS_APPLICATION_VER3 = MAKE_NVAPI_VERSION(NVDRS_APPLICATION_V3, 3)


class NVDRS_APPLICATION_V2(Structure):
    """DRS application structure (version 2)."""
    _fields_ = [
        ("version", c_uint32),
        ("isPredefined", c_uint32),
        ("appName", NvAPI_UnicodeString),
        ("userFriendlyName", NvAPI_UnicodeString),
        ("launcher", NvAPI_UnicodeString),
        ("fileInFolder", NvAPI_UnicodeString),
    ]


NVDRS_APPLICATION_VER2 = MAKE_NVAPI_VERSION(NVDRS_APPLICATION_V2, 2)


class NVDRS_APPLICATION_V1(Structure):
    """DRS application structure (version 1)."""
    _fields_ = [
        ("version", c_uint32),
        ("isPredefined", c_uint32),
        ("appName", NvAPI_UnicodeString),
        ("userFriendlyName", NvAPI_UnicodeString),
        ("launcher", NvAPI_UnicodeString),
    ]


NVDRS_APPLICATION_VER1 = MAKE_NVAPI_VERSION(NVDRS_APPLICATION_V1, 1)


class NVDRS_PROFILE(Structure):
    """DRS profile structure."""
    _fields_ = [
        ("version", c_uint32),
        ("profileName", NvAPI_UnicodeString),
        ("gpuSupport", NVDRS_GPU_SUPPORT),
        ("isPredefined", c_uint32),
        ("numOfApps", c_uint32),
        ("numOfSettings", c_uint32),
    ]


NVDRS_PROFILE_VER = MAKE_NVAPI_VERSION(NVDRS_PROFILE, 1)


def _str_to_nvapi_unicode(s: str, arr: NvAPI_UnicodeString) -> None:
    """Convert Python string to NvAPI_UnicodeString array."""
    encoded = s.encode("utf-16-le")
    for i, byte_pair in enumerate(range(0, min(len(encoded), (NVAPI_UNICODE_STRING_MAX - 1) * 2), 2)):
        arr[i] = encoded[byte_pair] | (encoded[byte_pair + 1] << 8)
    # Null terminate
    arr[min(len(encoded) // 2, NVAPI_UNICODE_STRING_MAX - 1)] = 0


def _nvapi_unicode_to_str(arr: NvAPI_UnicodeString) -> str:
    """Convert NvAPI_UnicodeString array to Python string."""
    chars = []
    for val in arr:
        if val == 0:
            break
        chars.append(chr(val))
    return "".join(chars)


# =============================================================================
# NVAPI Function Signatures
# =============================================================================

# Handle types
NvDRSSessionHandle = c_void_p
NvDRSProfileHandle = c_void_p


# =============================================================================
# NVAPI DRS Wrapper Class
# =============================================================================

@dataclass
class NVAPISetting:
    """Represents an NVIDIA driver setting."""
    setting_id: int
    name: str
    value: int | str | bytes
    setting_type: NvDRSSettingType = NvDRSSettingType.DWORD


class NVAPIError(Exception):
    """NVAPI operation error."""
    def __init__(self, message: str, status: int | None = None):
        self.status = status
        if status is None:
            self.status_name = "UNKNOWN"
        else:
            try:
                self.status_name = NvAPIStatus(status).name
            except ValueError:
                self.status_name = f"UNKNOWN({status})"
        super().__init__(f"{message} (Status: {self.status_name}, Code: {status})")


class NVAPIDRS:
    """NVAPI DRS (Driver Settings) interface.

    Provides safe, non-destructive access to NVIDIA driver settings.
    Unlike NPI import, this modifies only the targeted settings.
    """

    def __init__(self):
        """Initialize NVAPI DRS interface."""
        self._nvapi: ctypes.CDLL | None = None
        self._session: NvDRSSessionHandle | None = None
        self._initialized = False
        self._interface_table: dict[str, Any] = {}
        self._dirty = False

    def _find_nvapi_dll(self) -> Path | None:
        """Find nvapi64.dll location."""
        # Check System32 first (most common)
        system32 = Path(os.environ.get("SYSTEMROOT", r"C:\Windows")) / "System32"
        nvapi_path = system32 / "nvapi64.dll"
        if nvapi_path.exists():
            return nvapi_path

        # Check driver store
        driver_store = Path(os.environ.get("SYSTEMROOT", r"C:\Windows")) / "System32" / "DriverStore" / "FileRepository"
        if driver_store.exists():
            for folder in driver_store.iterdir():
                if folder.is_dir() and folder.name.startswith("nv"):
                    nvapi_candidate = folder / "nvapi64.dll"
                    if nvapi_candidate.exists():
                        return nvapi_candidate

        return None

    def _query_interface(self, interface_id: int) -> c_void_p:
        """Query NVAPI interface by ID.

        NVAPI uses a query interface pattern where you pass an interface ID
        and get back a function pointer. The nvapi_QueryInterface function
        is the only exported function from nvapi64.dll.
        """
        if not self._nvapi:
            raise NVAPIError("NVAPI not loaded")

        if not hasattr(self, "_query_interface_func"):
            # Get nvapi_QueryInterface by name (it's the only export)
            self._query_interface_func = self._nvapi.nvapi_QueryInterface
            self._query_interface_func.restype = c_void_p
            self._query_interface_func.argtypes = [c_uint]

        ptr = self._query_interface_func(interface_id)
        if not ptr:
            raise NVAPIError(f"Interface 0x{interface_id:08X} not found", NvAPIStatus.FUNCTION_NOT_FOUND)
        return ptr

    def _get_function(self, name: str, interface_id: int, restype, argtypes) -> Any:
        """Get and cache an NVAPI function."""
        if name in self._interface_table:
            return self._interface_table[name]

        ptr = self._query_interface(interface_id)
        func_type = ctypes.CFUNCTYPE(restype, *argtypes)
        func = func_type(ptr)
        self._interface_table[name] = func
        return func

    def initialize(self) -> bool:
        """Initialize NVAPI.

        Returns:
            True if initialization succeeded.

        Raises:
            NVAPIError: If NVAPI cannot be loaded or initialized.
        """
        if self._initialized:
            return True

        # Find and load nvapi64.dll
        nvapi_path = self._find_nvapi_dll()
        if not nvapi_path:
            raise NVAPIError("nvapi64.dll not found", NvAPIStatus.LIBRARY_NOT_FOUND)

        try:
            self._nvapi = ctypes.WinDLL(str(nvapi_path))
        except OSError as e:
            raise NVAPIError(
                f"Failed to load nvapi64.dll: {e}", NvAPIStatus.LIBRARY_NOT_FOUND
            ) from e

        # NvAPI_Initialize - interface ID 0x0150E828
        try:
            init_func = self._get_function(
                "NvAPI_Initialize",
                0x0150E828,
                c_int,
                []
            )
            status = init_func()
            if status != NvAPIStatus.OK:
                raise NVAPIError("NvAPI_Initialize failed", status)
        except Exception as e:
            raise NVAPIError(f"Failed to initialize NVAPI: {e}") from e

        self._initialized = True
        logger.info("NVAPI initialized successfully")
        return True

    def create_session(self) -> None:
        """Create a DRS session.

        Must be called before any DRS operations.
        """
        if not self._initialized:
            self.initialize()

        if self._session:
            return  # Already have a session

        # NvAPI_DRS_CreateSession - interface ID 0x0694D52E
        create_session = self._get_function(
            "NvAPI_DRS_CreateSession",
            0x0694D52E,
            c_int,
            [POINTER(NvDRSSessionHandle)]
        )

        session = NvDRSSessionHandle()
        status = create_session(byref(session))
        if status != NvAPIStatus.OK:
            raise NVAPIError("Failed to create DRS session", status)

        self._session = session
        self._dirty = False
        logger.debug("DRS session created")

    def load_settings(self) -> None:
        """Load current driver settings into the session."""
        if not self._session:
            self.create_session()

        # NvAPI_DRS_LoadSettings - interface ID 0x375DBD6B
        load_settings = self._get_function(
            "NvAPI_DRS_LoadSettings",
            0x375DBD6B,
            c_int,
            [NvDRSSessionHandle]
        )

        status = load_settings(self._session)
        if status != NvAPIStatus.OK:
            raise NVAPIError("Failed to load DRS settings", status)

        self._dirty = False
        logger.debug("DRS settings loaded")

    def save_settings(self) -> None:
        """Save modified settings back to the driver."""
        if not self._session:
            raise NVAPIError("No active DRS session")
        if not self._dirty:
            return

        # NvAPI_DRS_SaveSettings - interface ID 0xFCBC7E14
        save_settings = self._get_function(
            "NvAPI_DRS_SaveSettings",
            0xFCBC7E14,
            c_int,
            [NvDRSSessionHandle]
        )

        status = save_settings(self._session)
        if status != NvAPIStatus.OK:
            raise NVAPIError("Failed to save DRS settings", status)

        self._dirty = False
        logger.info("DRS settings saved")

    def destroy_session(self) -> None:
        """Destroy the DRS session and clean up."""
        if not self._session:
            self._dirty = False
            return

        # NvAPI_DRS_DestroySession - interface ID 0xDAD9CFF8
        try:
            destroy_session = self._get_function(
                "NvAPI_DRS_DestroySession",
                0xDAD9CFF8,
                c_int,
                [NvDRSSessionHandle]
            )
            status = destroy_session(self._session)
        finally:
            # Never reuse an invalid/possibly destroyed handle or carry its
            # pending writes into the next independent context.
            self._session = None
            self._dirty = False

        if status != NvAPIStatus.OK:
            logger.warning(f"DRS session destroy returned status {status}")
        else:
            logger.debug("DRS session destroyed")

    def find_profile_by_name(self, profile_name: str) -> NvDRSProfileHandle | None:
        """Find a profile by name.

        Args:
            profile_name: Name of the profile to find.

        Returns:
            Profile handle or None if not found.
        """
        if not self._session:
            self.create_session()
            self.load_settings()

        # NvAPI_DRS_FindProfileByName - interface ID 0x7E4A9A0B
        find_profile = self._get_function(
            "NvAPI_DRS_FindProfileByName",
            0x7E4A9A0B,
            c_int,
            [NvDRSSessionHandle, c_wchar_p, POINTER(NvDRSProfileHandle)]
        )

        profile_handle = NvDRSProfileHandle()
        status = find_profile(self._session, profile_name, byref(profile_handle))

        if status == NvAPIStatus.PROFILE_NOT_FOUND:
            return None
        elif status != NvAPIStatus.OK:
            raise NVAPIError(f"Failed to find profile '{profile_name}'", status)

        return profile_handle

    def get_profile_name(self, profile_handle: NvDRSProfileHandle) -> str | None:
        """Resolve a profile handle back to its current display name."""
        if not self._session:
            self.create_session()
            self.load_settings()

        get_profile_info = self._get_function(
            "NvAPI_DRS_GetProfileInfo",
            0x61CD6FD6,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, POINTER(NVDRS_PROFILE)]
        )

        profile_info = NVDRS_PROFILE()
        profile_info.version = NVDRS_PROFILE_VER
        status = get_profile_info(self._session, profile_handle, byref(profile_info))
        if status == NvAPIStatus.OK:
            return _nvapi_unicode_to_str(profile_info.profileName)
        if status in {NvAPIStatus.PROFILE_NOT_FOUND, NvAPIStatus.INVALID_HANDLE}:
            return None
        raise NVAPIError("Failed to get profile name", status)

    def get_application_info(
        self,
        profile_handle: NvDRSProfileHandle,
        app_name: str,
    ) -> dict[str, Any] | None:
        """Get exact application membership info for a specific profile."""
        if not self._session:
            self.create_session()
            self.load_settings()

        get_application = self._get_function(
            "NvAPI_DRS_GetApplicationInfo",
            0xED1F8C69,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, c_wchar_p, c_void_p]
        )

        app_structs = [
            (NVDRS_APPLICATION_V4, NVDRS_APPLICATION_VER4),
            (NVDRS_APPLICATION_V3, NVDRS_APPLICATION_VER3),
            (NVDRS_APPLICATION_V2, NVDRS_APPLICATION_VER2),
            (NVDRS_APPLICATION_V1, NVDRS_APPLICATION_VER1),
        ]

        for app_class, app_version in app_structs:
            app_info = app_class()
            app_info.version = app_version
            status = get_application(self._session, profile_handle, app_name, byref(app_info))

            if status == NvAPIStatus.OK:
                return {
                    "app_name": _nvapi_unicode_to_str(app_info.appName),
                    "user_friendly_name": _nvapi_unicode_to_str(app_info.userFriendlyName),
                }
            if status in {
                NvAPIStatus.EXECUTABLE_NOT_FOUND,
                NvAPIStatus.PROFILE_NOT_FOUND,
                NvAPIStatus.INVALID_HANDLE,
            }:
                return None
            if status == NvAPIStatus.INCOMPATIBLE_STRUCT_VERSION:
                continue
            raise NVAPIError(f"Failed to get application info for '{app_name}'", status)

        return None

    def find_application_owner(self, app_name: str) -> dict[str, Any] | None:
        """Resolve which NVIDIA profile currently owns an executable binding."""
        if not self._session:
            self.create_session()
            self.load_settings()

        find_application = self._get_function(
            "NvAPI_DRS_FindApplicationByName",
            0xEEE566B2,
            c_int,
            [NvDRSSessionHandle, c_wchar_p, POINTER(NvDRSProfileHandle), c_void_p]
        )

        app_structs = [
            (NVDRS_APPLICATION_V4, NVDRS_APPLICATION_VER4),
            (NVDRS_APPLICATION_V3, NVDRS_APPLICATION_VER3),
            (NVDRS_APPLICATION_V2, NVDRS_APPLICATION_VER2),
            (NVDRS_APPLICATION_V1, NVDRS_APPLICATION_VER1),
        ]

        for app_class, app_version in app_structs:
            profile_handle = NvDRSProfileHandle()
            app_info = app_class()
            app_info.version = app_version
            status = find_application(self._session, app_name, byref(profile_handle), byref(app_info))

            if status == NvAPIStatus.OK:
                return {
                    "profile_handle": profile_handle,
                    "profile_name": self.get_profile_name(profile_handle),
                    "app_name": _nvapi_unicode_to_str(app_info.appName),
                    "user_friendly_name": _nvapi_unicode_to_str(app_info.userFriendlyName),
                }
            if status in {
                NvAPIStatus.EXECUTABLE_NOT_FOUND,
                NvAPIStatus.PROFILE_NOT_FOUND,
                NvAPIStatus.DATA_NOT_FOUND,
            }:
                return None
            if status == NvAPIStatus.INCOMPATIBLE_STRUCT_VERSION:
                continue
            raise NVAPIError(f"Failed to locate application owner for '{app_name}'", status)

        return None

    def get_base_profile(self) -> NvDRSProfileHandle:
        """Get the base (global) profile handle.

        Returns:
            Handle to the base profile.
        """
        if not self._session:
            self.create_session()
            self.load_settings()

        # NvAPI_DRS_GetBaseProfile - interface ID 0xDA8466A0
        get_base = self._get_function(
            "NvAPI_DRS_GetBaseProfile",
            0xDA8466A0,
            c_int,
            [NvDRSSessionHandle, POINTER(NvDRSProfileHandle)]
        )

        profile_handle = NvDRSProfileHandle()
        status = get_base(self._session, byref(profile_handle))

        if status != NvAPIStatus.OK:
            raise NVAPIError("Failed to get base profile", status)

        return profile_handle

    def enumerate_profiles(self) -> list[dict[str, Any]]:
        """Enumerate all profiles in the system.

        Returns:
            List of profile info dicts with 'name', 'handle', 'is_predefined', 'num_apps'.
        """
        if not self._session:
            self.create_session()
            self.load_settings()

        # NvAPI_DRS_EnumProfiles - interface ID 0xBC371EE0
        enum_profiles = self._get_function(
            "NvAPI_DRS_EnumProfiles",
            0xBC371EE0,
            c_int,
            [NvDRSSessionHandle, c_uint32, POINTER(NvDRSProfileHandle)]
        )

        # NvAPI_DRS_GetProfileInfo - interface ID 0x61CD6FD6
        get_profile_info = self._get_function(
            "NvAPI_DRS_GetProfileInfo",
            0x61CD6FD6,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, POINTER(NVDRS_PROFILE)]
        )

        profiles = []
        index = 0

        while True:
            profile_handle = NvDRSProfileHandle()
            status = enum_profiles(self._session, index, byref(profile_handle))

            if status == NvAPIStatus.END_ENUMERATION:
                break
            elif status != NvAPIStatus.OK:
                logger.debug(f"Profile enumeration stopped at index {index}: status {status}")
                break

            # Get profile info
            profile_info = NVDRS_PROFILE()
            profile_info.version = NVDRS_PROFILE_VER
            info_status = get_profile_info(self._session, profile_handle, byref(profile_info))

            if info_status == NvAPIStatus.OK:
                name = _nvapi_unicode_to_str(profile_info.profileName)
                profiles.append({
                    "name": name,
                    "handle": profile_handle,
                    "is_predefined": bool(profile_info.isPredefined),
                    "num_apps": profile_info.numOfApps,
                })

            index += 1

        return profiles

    def delete_profile(self, profile_handle: NvDRSProfileHandle) -> bool:
        """Delete a profile.

        Args:
            profile_handle: Handle to the profile to delete.

        Returns:
            True if deleted successfully.

        Note:
            Cannot delete predefined (NVIDIA system) profiles.
        """
        if not self._session:
            self.create_session()
            self.load_settings()

        # NvAPI_DRS_DeleteProfile - interface ID 0x17093206
        delete_profile = self._get_function(
            "NvAPI_DRS_DeleteProfile",
            0x17093206,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle]
        )

        status = delete_profile(self._session, profile_handle)

        if status == NvAPIStatus.OK:
            self._dirty = True
            return True
        elif status == NvAPIStatus.PROFILE_NOT_FOUND:
            logger.warning("Profile not found for deletion")
            return False
        else:
            logger.error(f"Failed to delete profile: status {status}")
            return False

    def create_profile(self, profile_name: str) -> NvDRSProfileHandle:
        """Create a new profile.

        Args:
            profile_name: Name for the new profile.

        Returns:
            Handle to the created profile.
        """
        if not self._session:
            self.create_session()
            self.load_settings()

        # NvAPI_DRS_CreateProfile - interface ID 0xCC176068
        create_profile = self._get_function(
            "NvAPI_DRS_CreateProfile",
            0xCC176068,
            c_int,
            [NvDRSSessionHandle, POINTER(NVDRS_PROFILE), POINTER(NvDRSProfileHandle)]
        )

        profile_info = NVDRS_PROFILE()
        profile_info.version = NVDRS_PROFILE_VER
        _str_to_nvapi_unicode(profile_name, profile_info.profileName)
        profile_info.gpuSupport.geforce = 1
        profile_info.gpuSupport.quadro = 1
        profile_info.isPredefined = 0

        profile_handle = NvDRSProfileHandle()
        status = create_profile(self._session, byref(profile_info), byref(profile_handle))

        if status == NvAPIStatus.PROFILE_NAME_IN_USE:
            # Profile already exists, find it instead
            return self.find_profile_by_name(profile_name)
        elif status != NvAPIStatus.OK:
            raise NVAPIError(f"Failed to create profile '{profile_name}'", status)

        self._dirty = True
        logger.info(f"Created profile: {profile_name}")
        return profile_handle

    def add_application_to_profile(
        self,
        profile_handle: NvDRSProfileHandle,
        app_name: str,
        friendly_name: str | None = None
    ) -> None:
        """Add an application (executable) to a profile.

        Args:
            profile_handle: Handle to the profile.
            app_name: Executable name (e.g., "game.exe").
            friendly_name: Optional display name.
        """
        if not self._session:
            raise NVAPIError("No active DRS session")

        if not hasattr(self, "_app_binding_statuses"):
            self._app_binding_statuses = {}

        # NvAPI_DRS_CreateApplication - interface ID 0x4347A9DE
        create_app = self._get_function(
            "NvAPI_DRS_CreateApplication",
            0x4347A9DE,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, c_void_p]  # Use c_void_p for flexibility
        )

        # Try different application structure versions (newest first)
        app_structs = [
            (NVDRS_APPLICATION_V4, NVDRS_APPLICATION_VER4),
            (NVDRS_APPLICATION_V3, NVDRS_APPLICATION_VER3),
            (NVDRS_APPLICATION_V2, NVDRS_APPLICATION_VER2),
            (NVDRS_APPLICATION_V1, NVDRS_APPLICATION_VER1),
        ]

        for app_class, app_version in app_structs:
            app_info = app_class()
            app_info.version = app_version
            _str_to_nvapi_unicode(app_name, app_info.appName)
            _str_to_nvapi_unicode(friendly_name or app_name, app_info.userFriendlyName)
            app_info.isPredefined = 0

            # Set additional fields if they exist
            if hasattr(app_info, 'launcher'):
                _str_to_nvapi_unicode("", app_info.launcher)
            if hasattr(app_info, 'fileInFolder'):
                _str_to_nvapi_unicode("", app_info.fileInFolder)
            if hasattr(app_info, 'isMetro'):
                app_info.isMetro = 0
            if hasattr(app_info, 'isCommandLine'):
                app_info.isCommandLine = 0
            if hasattr(app_info, 'commandLine'):
                _str_to_nvapi_unicode("", app_info.commandLine)

            status = create_app(self._session, profile_handle, byref(app_info))

            if status == NvAPIStatus.OK:
                self._dirty = True
                self._app_binding_statuses[app_name] = "created"
                logger.info(f"Added application to profile: {app_name} (using V{app_version >> 16})")
                return
            elif status == NvAPIStatus.EXECUTABLE_ALREADY_IN_USE:
                self._app_binding_statuses[app_name] = "already_in_use"
                logger.debug(f"Application {app_name} already in a profile")
                return
            elif status == NvAPIStatus.INCOMPATIBLE_STRUCT_VERSION:
                continue  # Try older version
            else:
                raise NVAPIError(f"Failed to add application '{app_name}'", status)

        # All versions failed - this can happen with newer drivers
        # Log at debug level - the higher-level code handles the fallback
        logger.debug(
            f"NVAPI app binding failed for '{app_name}' (driver struct version mismatch). "
            f"Falling back to NPI or manual instructions."
        )
        self._app_binding_statuses[app_name] = "unavailable"
        # Store the failure for reporting
        if not hasattr(self, '_app_binding_failures'):
            self._app_binding_failures = []
        self._app_binding_failures.append(app_name)

    def get_setting(
        self,
        profile_handle: NvDRSProfileHandle,
        setting_id: int
    ) -> int | None:
        """Get a DWORD setting value from a profile.

        Args:
            profile_handle: Handle to the profile.
            setting_id: The setting ID to read.

        Returns:
            Setting value or None if not set.
        """
        if not self._session:
            raise NVAPIError("No active DRS session")

        # NvAPI_DRS_GetSetting - interface ID 0x73BF8338
        get_setting = self._get_function(
            "NvAPI_DRS_GetSetting",
            0x73BF8338,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, c_uint32, POINTER(NVDRS_SETTING)]
        )

        setting = NVDRS_SETTING()
        setting.version = NVDRS_SETTING_VER

        status = get_setting(self._session, profile_handle, setting_id, byref(setting))

        if status == NvAPIStatus.SETTING_NOT_FOUND:
            return None
        elif status != NvAPIStatus.OK:
            raise NVAPIError(f"Failed to get setting 0x{setting_id:08X}", status)

        return setting.currentValue.u32Value

    def set_setting(
        self,
        profile_handle: NvDRSProfileHandle,
        setting_id: int,
        value: int
    ) -> None:
        """Set a DWORD setting value in a profile.

        Args:
            profile_handle: Handle to the profile.
            setting_id: The setting ID to modify.
            value: The new value to set.
        """
        if not self._session:
            raise NVAPIError("No active DRS session")

        # NvAPI_DRS_SetSetting - interface ID 0x577DD202
        set_setting = self._get_function(
            "NvAPI_DRS_SetSetting",
            0x577DD202,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, POINTER(NVDRS_SETTING)]
        )

        setting = NVDRS_SETTING()
        setting.version = NVDRS_SETTING_VER
        setting.settingId = setting_id
        setting.settingType = NvDRSSettingType.DWORD
        setting.currentValue.u32Value = value

        status = set_setting(self._session, profile_handle, byref(setting))

        if status != NvAPIStatus.OK:
            raise NVAPIError(f"Failed to set setting 0x{setting_id:08X} = {value}", status)

        self._dirty = True
        logger.debug(f"Set setting 0x{setting_id:08X} = {value}")

    def delete_setting(
        self,
        profile_handle: NvDRSProfileHandle,
        setting_id: int
    ) -> None:
        """Delete a setting from a profile (revert to default).

        Args:
            profile_handle: Handle to the profile.
            setting_id: The setting ID to delete.
        """
        if not self._session:
            raise NVAPIError("No active DRS session")

        # NvAPI_DRS_DeleteProfileSetting - interface ID 0xE4A26362
        delete_setting = self._get_function(
            "NvAPI_DRS_DeleteProfileSetting",
            0xE4A26362,
            c_int,
            [NvDRSSessionHandle, NvDRSProfileHandle, c_uint32]
        )

        status = delete_setting(self._session, profile_handle, setting_id)

        if status == NvAPIStatus.SETTING_NOT_FOUND:
            return  # Already not set
        elif status != NvAPIStatus.OK:
            raise NVAPIError(f"Failed to delete setting 0x{setting_id:08X}", status)

        self._dirty = True
        logger.debug(f"Deleted setting 0x{setting_id:08X}")

    def unload(self) -> None:
        """Unload NVAPI and clean up all resources."""
        if self._session:
            self.destroy_session()

        if self._initialized and self._nvapi:
            # NvAPI_Unload - interface ID 0xD22BDD7E
            try:
                unload = self._get_function(
                    "NvAPI_Unload",
                    0xD22BDD7E,
                    c_int,
                    []
                )
                unload()
            except Exception as e:
                logger.debug(f"NVAPI unload error (non-critical): {e}")

        self._initialized = False
        self._nvapi = None
        self._interface_table.clear()
        logger.debug("NVAPI unloaded")

    def __enter__(self):
        """Context manager entry."""
        try:
            self.initialize()
            self.create_session()
            self.load_settings()
        except BaseException:
            # __exit__ is not called when entry fails. Release any session
            # already created, preserving the original initialization error.
            try:
                self.destroy_session()
            except Exception as e:
                logger.warning(f"Failed to clean up DRS session: {e}")
            try:
                self.unload()
            except Exception as e:
                logger.debug(f"Failed to unload NVAPI after init error: {e}")
            raise
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        """Context manager exit."""
        save_error: Exception | None = None
        if exc_type is None and self._dirty:
            # Reads must never commit the loaded database: verification and
            # detection share this context with callers that modify settings.
            try:
                self.save_settings()
            except Exception as e:
                logger.error(f"Failed to save settings: {e}")
                save_error = e
        try:
            self.destroy_session()
        except Exception as e:
            if exc_type is None and save_error is None:
                save_error = e
            else:
                logger.warning(f"Failed to clean up DRS session: {e}")
        finally:
            try:
                self.unload()
            except Exception as e:
                logger.debug(f"Failed to unload NVAPI on exit: {e}")
        if save_error is not None:
            raise save_error
        return False


# =============================================================================
# High-Level DRS Manager
# =============================================================================

class DRSProfileManager:
    """High-level interface for managing NVIDIA driver profiles.

    This class provides a simple API for common operations like
    setting G-Sync, Low Latency Mode, V-Sync, etc. for specific games.
    """

    # Setting IDs - verified against NVIDIA nvapi/NvApiDriverSettings.h
    # https://github.com/NVIDIA/nvapi
    SETTING_IDS = {
        # V-Sync and frame control
        "vsync_mode": 0x00A879CF,           # VSYNCMODE_ID
        "vsync_tear_control": 0x005A375C,   # VSYNCTEARCONTROL_ID
        "frame_rate_limiter": 0x10835002,   # FRL_FPS_ID (v1 and v3 use same ID)
        "frame_rate_limiter_v3": 0x10835002, # FRL_FPS_ID

        # Queue depth is public SDK state. ULL and its control-panel mirror
        # are private driver controls documented by Profile Inspector's
        # CustomSettingNames.xml; unavailable reads require manual confirmation.
        "low_latency_mode": 0x0005F543,     # ULL control-panel state (0/1/2)
        "prerendered_frames": 0x007BA09E,   # PRERENDERLIMIT_ID (frame count)
        "ultra_low_latency": 0x10835000,    # ULL scheduling enabled (0/1)

        # G-Sync / VRR
        "vrr_app_override": 0x10A879CF,     # VRR_APP_OVERRIDE_ID
        "vrr_app_override_request_state": 0x10A879AC,  # VRR_APP_OVERRIDE_REQUEST_STATE_ID
        "vrr_mode": 0x1194F158,             # VRR_MODE_ID (Enable G-SYNC globally)
        "vrr_request_state": 0x1094F1F7,    # VRRREQUESTSTATE_ID
        "vrr_requested_state": 0x1094F1F7,  # VRRREQUESTSTATE_ID (backwards-compat alias)
        "vsync_vrr_control": 0x10A879CE,    # VSYNCVRRCONTROL_ID

        # Power management
        "power_management": 0x1057EB71,     # PREFERRED_PSTATE_ID
        "preferred_pstate": 0x1057EB71,     # PREFERRED_PSTATE_ID (alias)

        # Threading
        "threaded_optimization": 0x20C1221E, # OGL_THREAD_CONTROL_ID

        # Shader cache
        "shader_cache": 0x00198FFF,         # PS_SHADERDISKCACHE_ID

        # Triple buffering
        "triple_buffering": 0x20FDD1F9,     # OGL_TRIPLE_BUFFER_ID
    }

    # Setting value mappings
    VSYNC_VALUES = {
        # NvApiDriverSettings.h: EValues_VSYNCMODE
        "off": 0x08416747,           # VSYNCMODE_FORCEOFF
        "on": 0x47814940,            # VSYNCMODE_FORCEON
        "use_3d_app": 0x60925292,    # VSYNCMODE_PASSIVE
        "passive": 0x60925292,       # VSYNCMODE_PASSIVE
        "adaptive": 0x47814940,      # FORCEON plus adaptive tear control
        "adaptive_half": 0x32610244, # VSYNCMODE_FLIPINTERVAL2
        "fast": 0x18888888,          # VSYNCMODE_VIRTUAL (Fast Sync in Inspector)
    }

    LOW_LATENCY_VALUES = {
        "off": 0x00000000,
        "on": 0x00000001,
        "ultra": 0x00000002,
    }

    LOW_LATENCY_ALIASES = frozenset({"low_latency_mode", "llm"})

    VSYNC_COMPANION_TEAR = {"on": "disable", "adaptive": "enable", "adaptive_half": "enable", "fast": "disable"}

    @staticmethod
    def _settings_in_write_order(settings: dict[str, Any]) -> list[tuple[str, Any]]:
        """An explicit tear-control value overrides the mode's companion.

        Apply it last so JSON/YAML key order cannot change the final state.
        """
        return sorted(settings.items(), key=lambda item: item[0] == "vsync_tear_control")

    @classmethod
    def low_latency_native_settings(cls, value: Any) -> dict[str, int | None]:
        """Expand a mode into scheduling state, queue depth, and the UI mirror.

        Measured 2026-12-18 by setting each mode in the NVIDIA App for a
        throwaway program entry and exporting the driver profiles with NPI:
        Off = (mirror 0, queue 0, ULL 0), On = (1, 1, 0), Ultra = (2, 1, 1).
        The mirror (0x0005F543) and ULL (0x10835000) are private: NvAPI
        SetSetting refuses both (SETTING_NOT_FOUND), and NPI imports are
        disabled because they wipe every profile, so only the NVIDIA App can
        write them. The queue depth (PRERENDERLIMIT) is public and is the one
        part computa can set itself.
        https://github.com/Orbmu2k/nvidiaProfileInspector/blob/master/nvidiaProfileInspector/CustomSettingNames.xml
        """
        if value is None or str(value).lower() == "default":
            mode = None
        elif isinstance(value, str) and value.lower() in cls.LOW_LATENCY_VALUES:
            mode = cls.LOW_LATENCY_VALUES[value.lower()]
        else:
            try:
                mode = int(value, 0) if isinstance(value, str) else int(value)
            except (TypeError, ValueError) as exc:
                raise ValueError("Low Latency Mode must be off/on/ultra/default") from exc
            if mode not in (0, 1, 2) or (not isinstance(value, str) and value != mode):
                raise ValueError("Low Latency Mode must be off/on/ultra/default")
        return {
            "ultra_low_latency": None if mode is None else int(mode == 2),
            "prerendered_frames": None if mode is None else int(mode != 0),
            "low_latency_mode": mode,
        }

    @classmethod
    def low_latency_manual_step(cls, value: Any) -> dict[str, Any]:
        mode = cls.low_latency_native_settings(value)["low_latency_mode"]
        label = {0: "Off", 1: "On", 2: "Ultra", None: "Default"}[mode]
        return {
            "key": "low_latency_mode",
            "label": "NVIDIA driver Low Latency Mode",
            "current": None,
            "current_label": "Private driver controls unavailable",
            "expected": value,
            "expected_label": label,
            "satisfied": None,
            "instruction": (
                f"computa sets the driver's pre-rendered frame queue itself, but "
                f"only the NVIDIA App can write the rest of Low Latency Mode ({label}). Open NVIDIA App > "
                "Graphics > Program Settings, pick this game's entry and set Low Latency Mode to "
                f"{label}. It only affects DirectX 11 and older games; Vulkan and Direct3D 12 games "
                "ignore it."
            ),
        }

    def _record_setting_apply(
        self, drs: NVAPIDRS, profile: NvDRSProfileHandle,
        setting_name: str, value: Any, results: dict[str, Any],
    ) -> None:
        pending = self._apply_single_setting(drs, profile, setting_name, value)
        if pending:
            results.setdefault("manual_steps", []).append(self.low_latency_manual_step(value))
        else:
            results["settings_applied"][setting_name] = value

    VRR_OVERRIDE_VALUES = {
        "allow": 0x00000000,       # Enable G-Sync
        "force_off": 0x00000001,   # Force G-Sync OFF
        "disallow": 0x00000002,    # Disallow VRR
        "ulmb": 0x00000003,        # Use ULMB instead
        "fixed_refresh": 0x00000004,  # Fixed refresh
    }

    VRR_MODE_VALUES = {
        "off": 0x00000000,                       # VRR_MODE_DISABLED
        "disabled": 0x00000000,                  # VRR_MODE_DISABLED
        "on": 0x00000001,                        # VRR_MODE_FULLSCREEN_ONLY
        "enabled": 0x00000001,                   # VRR_MODE_FULLSCREEN_ONLY
        "fullscreen": 0x00000001,                # VRR_MODE_FULLSCREEN_ONLY
        "fullscreen_only": 0x00000001,           # VRR_MODE_FULLSCREEN_ONLY
        "fullscreen_and_windowed": 0x00000002,   # VRR_MODE_FULLSCREEN_AND_WINDOWED
        "windowed": 0x00000002,                  # VRR_MODE_FULLSCREEN_AND_WINDOWED
    }

    POWER_MGMT_VALUES = {
        "adaptive": 0x00000000,
        "prefer_max_performance": 0x00000001,
        "driver_controlled": 0x00000002,
    }

    THREADED_OPT_VALUES = {
        "auto": 0x00000000,
        "on": 0x00000001,
        "off": 0x00000002,
    }

    SHADER_CACHE_VALUES = {
        # PS_SHADERDISKCACHE_ID is a boolean, not the separate global cache
        # size control (PS_SHADERDISKCACHE_MAX_SIZE_ID, 0x00AC8497).
        "off": 0x00000000,
        "on": 0x00000001,
    }

    TRIPLE_BUFFER_VALUES = {
        "off": 0x00000000,
        "on": 0x00000001,
    }

    VSYNC_TEAR_CONTROL_VALUES = {
        # NvApiDriverSettings.h: EValues_VSYNCTEARCONTROL
        "disable": 0x96861077,  # VSYNCTEARCONTROL_DISABLE
        "off": 0x96861077,      # VSYNCTEARCONTROL_DISABLE
        "enable": 0x99941284,   # VSYNCTEARCONTROL_ENABLE
        "on": 0x99941284,       # VSYNCTEARCONTROL_ENABLE
    }

    def __init__(self):
        """Initialize the profile manager."""
        self._drs = NVAPIDRS()

    @staticmethod
    def _get_profile_num_apps(drs: NVAPIDRS, profile_name: str) -> int | None:
        """Get application count for a profile by name."""
        try:
            for info in drs.enumerate_profiles():
                if info.get("name") == profile_name:
                    return int(info.get("num_apps", 0))
        except Exception:
            return None
        return None

    @staticmethod
    def _build_profile_index(drs: NVAPIDRS) -> dict[str, dict[str, Any]]:
        """Enumerate profiles once and index them by name."""
        try:
            return {
                str(info.get("name")): info
                for info in drs.enumerate_profiles()
                if info.get("name")
            }
        except Exception:
            return {}

    @staticmethod
    def _profile_name_matches(left: str | None, right: str | None) -> bool:
        """Return whether two DRS profile names should be treated as the same family."""
        if left is None or right is None:
            return False
        return str(left).casefold() == str(right).casefold()

    @classmethod
    def _matching_profile_infos(
        cls,
        profile_index: dict[str, dict[str, Any]],
        profile_name: str,
    ) -> list[dict[str, Any]]:
        """Return exact and case-insensitive matches for a driver profile name.

        NVIDIA's predefined database is not capitalization-stable across all
        titles and driver branches (for example, "Counter-strike 2" vs
        "Counter-Strike 2"). Prefer exact matches first, then same-name
        matches with the driver's actual casing.
        """
        matches: list[dict[str, Any]] = []
        exact = profile_index.get(profile_name)
        if exact:
            matches.append(exact)

        for name, info in profile_index.items():
            if name == profile_name:
                continue
            if cls._profile_name_matches(name, profile_name):
                matches.append(info)

        return matches

    @staticmethod
    def _profile_app_count(profile_info: dict[str, Any] | None) -> int:
        if not profile_info:
            return 0
        try:
            return int(profile_info.get("num_apps", 0))
        except (TypeError, ValueError):
            return 0

    @staticmethod
    def _is_predefined_profile(profile_info: dict[str, Any] | None) -> bool:
        """Return whether a profile comes from NVIDIA's predefined database."""
        return bool(profile_info and profile_info.get("is_predefined"))

    @classmethod
    def _should_trust_predefined_profile(
        cls,
        profile_info: dict[str, Any] | None,
        *,
        profile_name_was_explicit: bool,
        existing_profile_num_apps: int,
        profile_num_apps: int | None,
        conflicting_executables: dict[str, str],
    ) -> bool:
        """Allow strict reuse of predefined NVIDIA profiles when no conflict is visible."""
        return (
            profile_name_was_explicit
            and cls._is_predefined_profile(profile_info)
            and existing_profile_num_apps > 0
            and (profile_num_apps or 0) > 0
            and not conflicting_executables
        )

    @staticmethod
    def _reset_binding_tracking(drs: NVAPIDRS) -> None:
        """Reset temporary binding tracking attached to the DRS wrapper."""
        drs._app_binding_failures = []
        drs._app_binding_statuses = {}

    @staticmethod
    def _get_binding_status(drs: NVAPIDRS, app_name: str) -> str | None:
        """Get the tracked binding status for a specific executable."""
        statuses = getattr(drs, "_app_binding_statuses", {})
        if isinstance(statuses, dict):
            return statuses.get(app_name)
        return None

    @staticmethod
    def _get_application_owner_profile_name(
        drs: NVAPIDRS,
        app_name: str,
    ) -> str | None:
        """Resolve the current driver-profile owner for an executable."""
        try:
            owner = drs.find_application_owner(app_name)
        except Exception:
            return None

        if isinstance(owner, dict):
            profile_name = owner.get("profile_name")
            if profile_name:
                return str(profile_name)
        return None

    @staticmethod
    def _profile_contains_application(
        drs: NVAPIDRS,
        profile_handle: NvDRSProfileHandle,
        app_name: str,
    ) -> bool:
        """Check whether a profile explicitly contains an executable."""
        try:
            return drs.get_application_info(profile_handle, app_name) is not None
        except Exception:
            return False

    @classmethod
    def _select_profile_target(
        cls,
        drs: NVAPIDRS,
        requested_profile_name: str,
        profile_aliases: list[str] | None,
    ) -> tuple[str, int, str | None]:
        """Choose the safest existing profile to update for an application.

        Preference order:
        1. Requested profile when it already exists and is bound.
        2. Bound case-insensitive match for the requested profile.
        3. First bound legacy alias profile (also case-insensitive).
        4. Requested profile (existing but unbound, or to be created).
        """
        profile_index = cls._build_profile_index(drs)
        requested_matches = cls._matching_profile_infos(profile_index, requested_profile_name)
        requested_info = profile_index.get(requested_profile_name)
        requested_num_apps = cls._profile_app_count(requested_info)

        if requested_info and requested_num_apps > 0:
            return requested_profile_name, requested_num_apps, None

        for info in requested_matches:
            actual_name = str(info.get("name") or "")
            actual_num_apps = cls._profile_app_count(info)
            if actual_name == requested_profile_name or actual_num_apps <= 0:
                continue
            return (
                actual_name,
                actual_num_apps,
                (
                    f"Reusing existing bound NVIDIA profile '{actual_name}' "
                    f"instead of unbound requested profile '{requested_profile_name}'."
                ),
            )

        for alias in profile_aliases or []:
            if not alias or alias == requested_profile_name:
                continue

            for alias_info in cls._matching_profile_infos(profile_index, alias):
                alias_num_apps = cls._profile_app_count(alias_info)
                if alias_num_apps <= 0:
                    continue
                alias_name = str(alias_info.get("name") or alias)
                return (
                    alias_name,
                    alias_num_apps,
                    (
                        f"Reusing existing bound NVIDIA profile '{alias_name}' "
                        f"instead of unbound requested profile '{requested_profile_name}'."
                    ),
                )

        return requested_profile_name, requested_num_apps, None

    def apply_settings_to_app(
        self,
        app_executable: str,
        settings: dict[str, Any],
        profile_name: str | None = None,
        profile_aliases: list[str] | None = None,
    ) -> dict[str, Any]:
        """Apply NVIDIA settings to a specific application.

        Args:
            app_executable: The executable name (e.g., "game.exe").
            settings: Dictionary of setting names to values.
            profile_name: Optional custom profile name. If None, uses
                         "ABSO - {app_name}" format.
            profile_aliases: Optional ordered list of legacy/custom profile
                         names that may already be safely bound to this app.

        Returns:
            Dictionary with results of each setting change.

        Example:
            manager.apply_settings_to_app(
                "Rivals2.exe",
                {
                    "vsync": "on",
                    "low_latency_mode": "on",
                    "vrr_app_override": "allow",
                    "power_management": "prefer_max_performance",
                }
            )
        """
        profile_name_was_explicit = profile_name is not None
        if profile_name is None:
            app_base = app_executable.rsplit(".", 1)[0]
            profile_name = f"ABSO - {app_base}"

        requested_profile_name = profile_name
        results = {
            "profile_name": profile_name,
            "requested_profile_name": requested_profile_name,
            "app_executable": app_executable,
            "settings_applied": {},
            "errors": [],
        }

        try:
            with self._drs as drs:
                profile_index = self._build_profile_index(drs)
                selected_profile_name, existing_profile_num_apps, selection_note = (
                    self._select_profile_target(drs, requested_profile_name, profile_aliases)
                )
                selected_from_alias = selected_profile_name != requested_profile_name
                selected_profile_info = profile_index.get(selected_profile_name)
                results["profile_name"] = selected_profile_name
                if selection_note:
                    results["profile_selection_note"] = selection_note

                profile = drs.find_profile_by_name(selected_profile_name)
                if not profile:
                    profile = drs.create_profile(selected_profile_name)
                    results["profile_created"] = True
                else:
                    results["profile_created"] = False

                self._reset_binding_tracking(drs)
                drs.add_application_to_profile(profile, app_executable)
                binding_status = self._get_binding_status(drs, app_executable)

                profile_num_apps = self._get_profile_num_apps(drs, selected_profile_name)
                if profile_num_apps == 0 and app_executable not in drs._app_binding_failures:
                    drs._app_binding_failures.append(app_executable)

                owner_profile_name = self._get_application_owner_profile_name(
                    drs,
                    app_executable,
                )
                on_selected_profile = self._profile_contains_application(
                    drs,
                    profile,
                    app_executable,
                )
                if on_selected_profile and not owner_profile_name:
                    owner_profile_name = selected_profile_name

                if owner_profile_name:
                    results["app_binding_owner_profile"] = owner_profile_name

                if owner_profile_name == selected_profile_name:
                    results["app_bound"] = True
                    results["app_binding_exact"] = True
                    if binding_status == "created":
                        results["app_binding_state"] = "created"
                    elif binding_status == "already_in_use":
                        results["app_binding_state"] = "existing_binding_confirmed"
                        results["app_binding_note"] = (
                            f"'{app_executable}' was already associated with NVIDIA profile "
                            f"'{selected_profile_name}'. ABSO confirmed that membership and updated "
                            "the existing profile in place."
                        )
                    else:
                        results["app_binding_state"] = "confirmed"
                elif owner_profile_name:
                    results["app_bound"] = False
                    results["app_binding_exact"] = False
                    results["app_binding_state"] = "bound_elsewhere"
                    results["app_binding_failures"] = [app_executable]
                    results["app_binding_note"] = (
                        f"'{app_executable}' is currently owned by NVIDIA profile "
                        f"'{owner_profile_name}', not '{selected_profile_name}'. "
                        "ABSO will not count this as a successful binding."
                    )
                    results["manual_instructions"] = self.get_manual_binding_instructions(
                        selected_profile_name,
                        app_executable,
                    )
                elif self._should_trust_predefined_profile(
                    selected_profile_info,
                    profile_name_was_explicit=profile_name_was_explicit,
                    existing_profile_num_apps=existing_profile_num_apps,
                    profile_num_apps=profile_num_apps,
                    conflicting_executables={},
                ):
                    results["app_bound"] = True
                    results["app_binding_exact"] = False
                    results["app_binding_safe"] = True
                    results["app_binding_state"] = "predefined_profile_trusted"
                    results["app_binding_note"] = (
                        f"NVIDIA predefined profile '{selected_profile_name}' already exists and has "
                        f"bound applications. NVAPI could not enumerate exact ownership for "
                        f"'{app_executable}', but ABSO found no conflicting owner and updated the "
                        "predefined profile in place."
                    )
                elif drs._app_binding_failures:
                    if selected_from_alias and existing_profile_num_apps > 0 and (profile_num_apps or 0) > 0:
                        results["app_bound"] = True
                        results["app_binding_exact"] = False
                        results["app_binding_state"] = "reused_family_profile"
                        results["app_binding_note"] = (
                            f"Reused existing bound NVIDIA profile '{selected_profile_name}', but NVAPI could not "
                            f"prove '{app_executable}' is currently attached to it. ABSO verified writes on that "
                            "driver profile only."
                        )
                        drs._app_binding_failures = []
                    elif (
                        profile_name_was_explicit
                        and not results["profile_created"]
                        and existing_profile_num_apps > 0
                        and (profile_num_apps or 0) > 0
                    ):
                        results["app_bound"] = True
                        results["app_binding_exact"] = False
                        results["app_binding_state"] = "existing_profile_unverified"
                        results["app_binding_note"] = (
                            f"Profile '{selected_profile_name}' already exists and has bound applications, but "
                            f"NVAPI could not prove '{app_executable}' belongs to it. ABSO verified driver "
                            "settings on that profile only."
                        )
                        drs._app_binding_failures = []
                    else:
                        results["app_bound"] = False
                        results["app_binding_exact"] = False
                        results["app_binding_state"] = "manual_required"
                        results["app_binding_failures"] = list(drs._app_binding_failures)
                        results["app_binding_note"] = (
                            f"Profile '{selected_profile_name}' created with all settings configured. "
                            f"Automatic app binding unavailable on this driver version. "
                            f"To activate: run Nvidia Profile Inspector as admin > select "
                            f"'{selected_profile_name}' > 'Application name' section > green + > "
                            f"add '{app_executable}' > Apply changes. "
                            f"(NVIDIA Control Panel was retired in driver 610.47; the NVIDIA App's "
                            f"Graphics > Program Settings has no named-profile picker, so it cannot "
                            f"complete this binding.)"
                        )
                        results["manual_instructions"] = self.get_manual_binding_instructions(
                            selected_profile_name, app_executable
                        )
                else:
                    results["app_bound"] = True
                    results["app_binding_exact"] = bool(on_selected_profile)
                    results["app_binding_state"] = "confirmed" if on_selected_profile else "profile_only"

                if results.get("app_binding_state") != "bound_elsewhere":
                    for setting_name, value in self._settings_in_write_order(settings):
                        try:
                            self._record_setting_apply(drs, profile, setting_name, value, results)
                        except Exception as e:
                            results["errors"].append({
                                "setting": setting_name,
                                "error": str(e),
                            })
                            logger.error(f"Failed to apply {setting_name}: {e}")
                else:
                    logger.warning(
                        "Skipping NVIDIA writes for %s because it is bound to a different profile",
                        app_executable,
                    )

        except Exception as e:
            results["fatal_error"] = str(e)
            logger.error(f"Failed to apply settings: {e}")
            raise

        return results

    def probe_profile_binding(
        self,
        app_executables: list[str],
        profile_name: str | None = None,
        profile_aliases: list[str] | None = None,
    ) -> dict[str, Any]:
        """Inspect whether executables are already owned by the target profile.

        This is a read-only preflight used by strict profiles that refuse to
        touch NVIDIA state unless exact executable ownership can be proven.
        """
        executables = [str(exe).strip() for exe in app_executables if str(exe).strip()]
        if not executables:
            return {
                "app_binding_exact": False,
                "app_binding_note": "No executables were provided for NVIDIA binding verification.",
            }

        profile_name_was_explicit = profile_name is not None
        if profile_name is None:
            app_base = executables[0].rsplit(".", 1)[0]
            profile_name = f"ABSO - {app_base}"

        requested_profile_name = str(profile_name)
        results: dict[str, Any] = {
            "profile_name": requested_profile_name,
            "requested_profile_name": requested_profile_name,
            "app_binding_exact": False,
            "app_binding_state": "unverified",
        }

        try:
            with self._drs as drs:
                profile_index = self._build_profile_index(drs)
                selected_profile_name, existing_profile_num_apps, selection_note = (
                    self._select_profile_target(drs, requested_profile_name, profile_aliases)
                )
                selected_from_alias = selected_profile_name != requested_profile_name
                selected_profile_info = profile_index.get(selected_profile_name)
                results["profile_name"] = selected_profile_name
                if selection_note:
                    results["profile_selection_note"] = selection_note

                profile = drs.find_profile_by_name(selected_profile_name)
                if not profile:
                    owner_profile_names = {
                        exe: self._get_application_owner_profile_name(drs, exe)
                        for exe in executables
                    }
                    conflicting_owner_profiles = {
                        exe: owner
                        for exe, owner in owner_profile_names.items()
                        if owner and owner != selected_profile_name
                    }
                    if owner_profile_names:
                        results["app_binding_owner_profiles"] = {
                            exe: owner for exe, owner in owner_profile_names.items() if owner
                        }
                    if conflicting_owner_profiles:
                        results["app_binding_state"] = "bound_elsewhere"
                        results["app_binding_conflicts"] = conflicting_owner_profiles
                        conflicts = ", ".join(
                            f"{exe} -> {owner}"
                            for exe, owner in conflicting_owner_profiles.items()
                        )
                        results["app_binding_note"] = (
                            f"NVIDIA profile '{selected_profile_name}' does not exist yet, "
                            f"and requested executable ownership conflicts were found: {conflicts}."
                        )
                        return results

                    results["app_binding_state"] = "profile_missing"
                    results["app_binding_safe"] = True
                    results["app_binding_note"] = (
                        f"NVIDIA profile '{selected_profile_name}' does not exist yet. "
                        "No requested executable is currently owned by another NVIDIA profile, "
                        "so ABSO can create and bind it during apply."
                    )
                    return results

                owner_profile_names = {
                    exe: self._get_application_owner_profile_name(drs, exe)
                    for exe in executables
                }
                on_selected_profile = {
                    exe: self._profile_contains_application(drs, profile, exe)
                    for exe in executables
                }
                for exe, contained in on_selected_profile.items():
                    if contained and not owner_profile_names.get(exe):
                        owner_profile_names[exe] = selected_profile_name

                results["app_binding_owner_profiles"] = {
                    exe: owner for exe, owner in owner_profile_names.items() if owner
                }

                exact_executables = [
                    exe for exe, owner in owner_profile_names.items()
                    if owner == selected_profile_name
                ]
                conflicting_executables = {
                    exe: owner
                    for exe, owner in owner_profile_names.items()
                    if owner and owner != selected_profile_name
                }

                if len(exact_executables) == len(executables):
                    results["app_binding_exact"] = True
                    results["app_binding_safe"] = True
                    results["app_binding_state"] = "confirmed"
                    results["app_binding_note"] = (
                        f"ABSO confirmed exact NVIDIA ownership for profile '{selected_profile_name}'."
                    )
                    return results

                if conflicting_executables:
                    conflict_summary = ", ".join(
                        f"{exe} -> {owner}"
                        for exe, owner in sorted(conflicting_executables.items())
                    )
                    results["app_binding_state"] = "bound_elsewhere"
                    results["app_binding_note"] = (
                        f"One or more executables are currently owned by different NVIDIA profiles "
                        f"({conflict_summary}), not '{selected_profile_name}'."
                    )
                    return results

                profile_num_apps = self._get_profile_num_apps(drs, selected_profile_name)
                if self._should_trust_predefined_profile(
                    selected_profile_info,
                    profile_name_was_explicit=profile_name_was_explicit,
                    existing_profile_num_apps=existing_profile_num_apps,
                    profile_num_apps=profile_num_apps,
                    conflicting_executables=conflicting_executables,
                ):
                    results["app_binding_safe"] = True
                    results["app_binding_state"] = "predefined_profile_trusted"
                    results["app_binding_note"] = (
                        f"NVIDIA predefined profile '{selected_profile_name}' already exists and has "
                        "bound applications. NVAPI could not enumerate exact ownership for every "
                        "requested executable, but ABSO found no conflicting owner."
                    )
                    return results

                if selected_from_alias and existing_profile_num_apps > 0 and (profile_num_apps or 0) > 0:
                    results["app_binding_state"] = "reused_family_profile"
                    results["app_binding_note"] = (
                        f"Reused existing bound NVIDIA profile '{selected_profile_name}', but NVAPI could not "
                        "prove every executable is currently attached to it."
                    )
                    return results

                if profile_name_was_explicit and existing_profile_num_apps > 0 and (profile_num_apps or 0) > 0:
                    results["app_binding_state"] = "existing_profile_unverified"
                    results["app_binding_note"] = (
                        f"Profile '{selected_profile_name}' already exists and has bound applications, but "
                        "NVAPI could not prove every executable belongs to it."
                    )
                    return results

                results["app_binding_state"] = "manual_required"
                results["app_binding_note"] = (
                    f"ABSO could not prove that {', '.join(executables)} already belong to NVIDIA profile "
                    f"'{selected_profile_name}'."
                )
                return results
        except Exception as e:
            logger.error("Failed to probe NVIDIA profile binding: %s", e)
            results["app_binding_state"] = "probe_failed"
            results["app_binding_note"] = f"Failed to probe NVIDIA binding state: {e}"
            return results

    def apply_settings_to_profile(
        self,
        app_executables: list[str],
        settings: dict[str, Any],
        profile_name: str,
        profile_aliases: list[str] | None = None,
    ) -> dict[str, Any]:
        """Apply NVIDIA settings to a profile and bind multiple executables.

        This creates (or reuses) a single profile, applies settings once,
        and binds all provided executables to that profile.

        Args:
            app_executables: List of executable names.
            settings: Dictionary of setting names to values.
            profile_name: Profile name to create/use.
            profile_aliases: Optional ordered list of legacy/custom profile
                names that may already be safely bound to these executables.

        Returns:
            Dictionary with results of each setting change and binding status.
        """
        results = {
            "profile_name": profile_name,
            "requested_profile_name": profile_name,
            "executables": app_executables,
            "settings_applied": {},
            "errors": [],
        }

        if not app_executables:
            results["errors"].append({"setting": "executables", "error": "No executables provided"})
            return results

        try:
            with self._drs as drs:
                profile_index = self._build_profile_index(drs)
                selected_profile_name, existing_profile_num_apps, selection_note = (
                    self._select_profile_target(drs, profile_name, profile_aliases)
                )
                selected_from_alias = selected_profile_name != profile_name
                selected_profile_info = profile_index.get(selected_profile_name)
                results["profile_name"] = selected_profile_name
                if selection_note:
                    results["profile_selection_note"] = selection_note

                profile = drs.find_profile_by_name(selected_profile_name)
                if not profile:
                    profile = drs.create_profile(selected_profile_name)
                    results["profile_created"] = True
                else:
                    results["profile_created"] = False

                self._reset_binding_tracking(drs)
                for exe in app_executables:
                    drs.add_application_to_profile(profile, exe)
                binding_statuses = {
                    exe: self._get_binding_status(drs, exe)
                    for exe in app_executables
                }

                profile_num_apps = self._get_profile_num_apps(drs, selected_profile_name)
                if profile_num_apps == 0 and not drs._app_binding_failures:
                    drs._app_binding_failures.extend(app_executables)

                owner_profile_names = {
                    exe: self._get_application_owner_profile_name(drs, exe)
                    for exe in app_executables
                }
                on_selected_profile = {
                    exe: self._profile_contains_application(drs, profile, exe)
                    for exe in app_executables
                }
                for exe, contained in on_selected_profile.items():
                    if contained and not owner_profile_names.get(exe):
                        owner_profile_names[exe] = selected_profile_name

                results["app_binding_owner_profiles"] = {
                    exe: owner
                    for exe, owner in owner_profile_names.items()
                    if owner
                }

                exact_executables = [
                    exe for exe, owner in owner_profile_names.items()
                    if owner == selected_profile_name
                ]
                conflicting_executables = {
                    exe: owner
                    for exe, owner in owner_profile_names.items()
                    if owner and owner != selected_profile_name
                }

                if len(exact_executables) == len(app_executables):
                    results["app_bound"] = True
                    results["app_binding_exact"] = True
                    if any(status == "created" for status in binding_statuses.values()):
                        results["app_binding_state"] = "created"
                    elif any(status == "already_in_use" for status in binding_statuses.values()):
                        results["app_binding_state"] = "existing_binding_confirmed"
                        results["app_binding_note"] = (
                            f"One or more executables were already associated with NVIDIA profile "
                            f"'{selected_profile_name}'. ABSO confirmed that membership and updated "
                            "the existing profile in place."
                        )
                    else:
                        results["app_binding_state"] = "confirmed"
                elif conflicting_executables:
                    results["app_bound"] = False
                    results["app_binding_exact"] = False
                    results["app_binding_state"] = "bound_elsewhere"
                    results["app_binding_failures"] = sorted(conflicting_executables)
                    conflict_summary = ", ".join(
                        f"{exe} -> {owner}"
                        for exe, owner in sorted(conflicting_executables.items())
                    )
                    results["app_binding_note"] = (
                        f"One or more executables are currently owned by different NVIDIA profiles "
                        f"({conflict_summary}), not '{selected_profile_name}'. ABSO will not count this "
                        "as a successful binding."
                    )
                    first_failed = sorted(conflicting_executables)[0]
                    results["manual_instructions"] = self.get_manual_binding_instructions(
                        selected_profile_name,
                        first_failed,
                    )
                elif self._should_trust_predefined_profile(
                    selected_profile_info,
                    profile_name_was_explicit=True,
                    existing_profile_num_apps=existing_profile_num_apps,
                    profile_num_apps=profile_num_apps,
                    conflicting_executables=conflicting_executables,
                ):
                    results["app_bound"] = True
                    results["app_binding_exact"] = False
                    results["app_binding_safe"] = True
                    results["app_binding_state"] = "predefined_profile_trusted"
                    results["app_binding_note"] = (
                        f"NVIDIA predefined profile '{selected_profile_name}' already exists and has "
                        "bound applications. NVAPI could not enumerate exact ownership for every "
                        "requested executable, but ABSO found no conflicting owner and updated the "
                        "predefined profile in place."
                    )
                elif drs._app_binding_failures:
                    if selected_from_alias and existing_profile_num_apps > 0 and (profile_num_apps or 0) > 0:
                        results["app_bound"] = True
                        results["app_binding_exact"] = False
                        results["app_binding_state"] = "reused_family_profile"
                        results["app_binding_note"] = (
                            f"Reused existing bound NVIDIA profile '{selected_profile_name}', but NVAPI could not "
                            "prove every executable is currently attached to it. ABSO verified writes on that "
                            "driver profile only."
                        )
                        drs._app_binding_failures = []
                    elif not results["profile_created"] and existing_profile_num_apps > 0 and (profile_num_apps or 0) > 0:
                        results["app_bound"] = True
                        results["app_binding_exact"] = False
                        results["app_binding_state"] = "existing_profile_unverified"
                        results["app_binding_note"] = (
                            f"Profile '{selected_profile_name}' already exists and has bound applications, but "
                            "NVAPI could not prove every executable belongs to it. ABSO verified driver settings "
                            "on that profile only."
                        )
                        drs._app_binding_failures = []
                    else:
                        results["app_bound"] = False
                        results["app_binding_exact"] = False
                        results["app_binding_state"] = "manual_required"
                        results["app_binding_failures"] = list(drs._app_binding_failures)
                        first_failed = drs._app_binding_failures[0]
                        results["app_binding_note"] = (
                            f"Profile '{selected_profile_name}' created with all settings configured. "
                            f"Automatic app binding unavailable on this driver version. "
                            f"To activate: run Nvidia Profile Inspector as admin > select "
                            f"'{selected_profile_name}' > 'Application name' section > green + > "
                            f"add the executables > Apply changes. "
                            f"(NVIDIA Control Panel was retired in driver 610.47; the NVIDIA App's "
                            f"Graphics > Program Settings has no named-profile picker, so it cannot "
                            f"complete this binding.)"
                        )
                        results["manual_instructions"] = self.get_manual_binding_instructions(
                            selected_profile_name, first_failed
                        )
                else:
                    results["app_bound"] = True
                    results["app_binding_exact"] = False
                    results["app_binding_state"] = "profile_only"

                if results.get("app_binding_state") != "bound_elsewhere":
                    for setting_name, value in self._settings_in_write_order(settings):
                        try:
                            self._record_setting_apply(drs, profile, setting_name, value, results)
                        except Exception as e:
                            results["errors"].append({
                                "setting": setting_name,
                                "error": str(e),
                            })
                            logger.error(f"Failed to apply {setting_name}: {e}")
                else:
                    logger.warning(
                        "Skipping NVIDIA writes for profile %s because one or more executables are bound elsewhere",
                        selected_profile_name,
                    )

        except Exception as e:
            results["fatal_error"] = str(e)
            logger.error(f"Failed to apply settings: {e}")
            raise

        return results

    def apply_settings_to_global(self, settings: dict[str, Any]) -> dict[str, Any]:
        """Apply NVIDIA settings to the global/base profile.

        Args:
            settings: Dictionary of setting names to values.

        Returns:
            Dictionary with settings_applied and errors.
        """
        results = {
            "profile_name": NVDRS_GLOBAL_PROFILE_NAME,
            "settings_applied": {},
            "errors": [],
        }

        if not settings:
            return results

        try:
            with self._drs as drs:
                global_profile = drs.get_base_profile()

                for setting_name, value in self._settings_in_write_order(settings):
                    try:
                        self._record_setting_apply(drs, global_profile, setting_name, value, results)
                    except Exception as e:
                        results["errors"].append({
                            "setting": setting_name,
                            "error": str(e),
                        })
                        logger.error(f"Failed to apply global setting {setting_name}: {e}")

        except Exception as e:
            results["fatal_error"] = str(e)
            logger.error(f"Failed to apply global settings: {e}")
            raise

        return results

    def _apply_single_setting(
        self,
        drs: NVAPIDRS,
        profile: NvDRSProfileHandle,
        setting_name: str,
        value: Any
    ) -> list[str]:
        """Apply a setting, returning private controls needing manual setup."""
        sync_mode = str(value).lower()
        if setting_name.lower() in ("vsync", "v_sync", "vsync_mode") and sync_mode in self.VSYNC_COMPANION_TEAR:
            drs.set_setting(profile, self.SETTING_IDS["vsync_mode"], self.VSYNC_VALUES[sync_mode])
            drs.set_setting(
                profile, self.SETTING_IDS["vsync_tear_control"],
                self.VSYNC_TEAR_CONTROL_VALUES[self.VSYNC_COMPANION_TEAR[sync_mode]],
            )
            return []
        if setting_name.lower() in self.LOW_LATENCY_ALIASES:
            pending = []
            for name, native_value in self.low_latency_native_settings(value).items():
                setting_id = self.SETTING_IDS[name]
                if name != "prerendered_frames":
                    try:
                        readable = drs.get_setting(profile, setting_id)
                    except NVAPIError:
                        readable = None
                    if readable is None:
                        pending.append(name)
                        continue
                if native_value is None:
                    drs.delete_setting(profile, setting_id)
                else:
                    drs.set_setting(profile, setting_id, native_value)
            return pending
        # Map setting name to ID and value
        setting_id, numeric_value = self._resolve_setting(setting_name, value)

        if numeric_value is None:
            # Delete the setting (revert to default)
            drs.delete_setting(profile, setting_id)
        else:
            drs.set_setting(profile, setting_id, numeric_value)
        return []

    def _resolve_setting(self, setting_name: str, value: Any) -> tuple[int, int | None]:
        """Resolve a setting name and value to ID and numeric value.

        Args:
            setting_name: The setting name (e.g., "vsync", "low_latency_mode").
            value: The value (can be string like "on" or numeric).

        Returns:
            Tuple of (setting_id, numeric_value). numeric_value is None if
            the setting should be deleted.
        """
        # Normalize setting name
        name_lower = setting_name.lower().replace("-", "_").replace(" ", "_")
        if name_lower == "nvidia_reflex":
            raise ValueError("NVIDIA Reflex is an in-game setting; enable it in the game's options, not through driver Low Latency Mode")

        # Handle special cases and aliases
        setting_map = {
            "vsync": ("vsync_mode", self.VSYNC_VALUES),
            "v_sync": ("vsync_mode", self.VSYNC_VALUES),
            "vsync_mode": ("vsync_mode", self.VSYNC_VALUES),
            "low_latency_mode": ("low_latency_mode", self.LOW_LATENCY_VALUES),
            "llm": ("low_latency_mode", self.LOW_LATENCY_VALUES),
            "vrr_app_override": ("vrr_app_override", self.VRR_OVERRIDE_VALUES),
            "vrr_app_override_request_state": ("vrr_app_override_request_state", self.VRR_OVERRIDE_VALUES),
            "gsync": ("vrr_app_override", self.VRR_OVERRIDE_VALUES),
            "g_sync": ("vrr_app_override", self.VRR_OVERRIDE_VALUES),
            "vrr_mode": ("vrr_mode", self.VRR_MODE_VALUES),
            "global_vrr_mode": ("vrr_mode", self.VRR_MODE_VALUES),
            "global_gsync_mode": ("vrr_mode", self.VRR_MODE_VALUES),
            "global_gsync": ("vrr_mode", self.VRR_MODE_VALUES),
            "vrr_request_state": ("vrr_request_state", self.VRR_MODE_VALUES),
            "vrr_requested_state": ("vrr_request_state", self.VRR_MODE_VALUES),
            "power_management": ("power_management", self.POWER_MGMT_VALUES),
            "power_management_mode": ("power_management", self.POWER_MGMT_VALUES),
            "threaded_optimization": ("threaded_optimization", self.THREADED_OPT_VALUES),
            "shader_cache": ("shader_cache", self.SHADER_CACHE_VALUES),
            "triple_buffering": ("triple_buffering", self.TRIPLE_BUFFER_VALUES),
            # Frame rate limiter - accepts FPS value or "off"
            "max_frame_rate": ("frame_rate_limiter_v3", {"off": 0, "disabled": 0}),
            "frame_rate_limit": ("frame_rate_limiter_v3", {"off": 0, "disabled": 0}),
            "fps_cap": ("frame_rate_limiter_v3", {"off": 0, "disabled": 0}),
            "vsync_tear_control": ("vsync_tear_control", self.VSYNC_TEAR_CONTROL_VALUES),
            "vsync_vrr_control": ("vsync_vrr_control", {"disable": 0, "off": 0, "enable": 1, "on": 1}),
        }

        if name_lower in setting_map:
            canonical_name, value_map = setting_map[name_lower]
        else:
            # Try direct lookup
            canonical_name = name_lower
            value_map = None

        # Get setting ID
        if canonical_name not in self.SETTING_IDS:
            raise ValueError(f"Unknown setting: {setting_name}")
        setting_id = self.SETTING_IDS[canonical_name]

        # Handle "default" or None value
        if value is None or (isinstance(value, str) and value.lower() == "default"):
            return setting_id, None

        if canonical_name == "shader_cache":
            # Never treat the old, invalid enum 2 (or a size in MiB) as
            # enabled. Changing a game's profile must not silently change
            # the global disk budget either.
            shader_value = value.lower() if isinstance(value, str) else value
            if shader_value not in ("on", "off", "0", "1", "0x0", "0x1", 0, 1):
                raise ValueError(
                    "shader_cache accepts on/off/default, not a cache size. "
                    "Configure Shader Cache Size separately in NVIDIA's global settings; "
                    "per-game unlimited is not supported."
                )

        # Convert value to numeric
        if isinstance(value, int):
            numeric_value = value
        elif isinstance(value, str):
            value_lower = value.lower()
            if value_map and value_lower in value_map:
                numeric_value = value_map[value_lower]
            else:
                # Try parsing as hex or int
                try:
                    if value_lower.startswith("0x"):
                        numeric_value = int(value_lower, 16)
                    else:
                        numeric_value = int(value_lower)
                except ValueError as e:
                    raise ValueError(
                        f"Invalid value '{value}' for setting '{setting_name}'"
                    ) from e
        else:
            raise ValueError(f"Unsupported value type for setting '{setting_name}': {type(value)}")

        return setting_id, numeric_value

    def get_app_settings(
        self,
        app_executable: str | None = None,
        profile_name: str | None = None,
    ) -> dict[str, Any]:
        """Get current NVIDIA settings for an application/profile.

        Args:
            app_executable: The executable name.
            profile_name: Optional explicit profile name. When provided, this
                profile is read directly.

        Returns:
            Dictionary of current settings.
        """
        results = {}

        try:
            with self._drs as drs:
                profile = None
                selected_profile_name = None

                if profile_name:
                    profile = drs.find_profile_by_name(profile_name)
                    selected_profile_name = profile_name
                    if not profile:
                        return {
                            "_profile": profile_name,
                            "_error": f"NVIDIA profile '{profile_name}' was not found.",
                        }

                # Look for profile containing this app
                # For now, try ABSO profile first when no explicit profile was requested.
                if not profile and app_executable:
                    app_base = app_executable.rsplit(".", 1)[0]
                    selected_profile_name = f"ABSO - {app_base}"
                    profile = drs.find_profile_by_name(selected_profile_name)

                if not profile:
                    # Check global profile
                    profile = drs.get_base_profile()
                    results["_profile"] = "Base Profile"
                else:
                    results["_profile"] = selected_profile_name

                # Read key settings
                for name, setting_id in self.SETTING_IDS.items():
                    try:
                        value = drs.get_setting(profile, setting_id)
                        if value is not None:
                            results[name] = value
                    except Exception:
                        pass  # Setting not available

        except Exception as e:
            results["_error"] = str(e)

        return results

    def set_gsync_for_app(self, app_executable: str, enabled: bool) -> dict[str, Any]:
        """Enable or disable G-Sync for a specific application.

        Args:
            app_executable: The executable name.
            enabled: True to enable G-Sync, False to disable.

        Returns:
            Results dictionary.
        """
        return self.apply_settings_to_app(
            app_executable,
            {"vrr_app_override": "allow" if enabled else "force_off"}
        )

    def set_low_latency_for_app(
        self,
        app_executable: str,
        mode: str = "on"
    ) -> dict[str, Any]:
        """Set Low Latency Mode for a specific application.

        Args:
            app_executable: The executable name.
            mode: "off", "on", or "ultra".

        Returns:
            Results dictionary.
        """
        return self.apply_settings_to_app(
            app_executable,
            {"low_latency_mode": mode}
        )

    def list_profiles(
        self,
        include_predefined: bool = False,
        include_empty: bool = True,
    ) -> list[dict[str, Any]]:
        """List all NVIDIA profiles.

        Args:
            include_predefined: Include NVIDIA's predefined system profiles.
            include_empty: Include profiles with no applications assigned.

        Returns:
            List of profile info dicts.
        """
        with self._drs as drs:
            all_profiles = drs.enumerate_profiles()

        # Filter
        result = []
        for p in all_profiles:
            if not include_predefined and p.get("is_predefined"):
                continue
            if not include_empty and p.get("num_apps", 0) == 0:
                continue
            result.append(p)

        return result

    def delete_profiles_by_name(
        self,
        names: list[str],
        dry_run: bool = False,
    ) -> dict[str, Any]:
        """Delete profiles by name.

        Args:
            names: List of profile names to delete.
            dry_run: If True, don't actually delete, just report what would be deleted.

        Returns:
            Dict with 'deleted', 'skipped', 'errors' lists.
        """
        result = {
            "deleted": [],
            "skipped": [],
            "errors": [],
            "dry_run": dry_run,
        }

        # Protected profiles that should never be deleted
        protected_prefixes = [
            "Base Profile",
            "NVIDIA",
            "_GLOBAL_DRIVER_PROFILE",
        ]

        with self._drs as drs:
            for name in names:
                # Check if protected
                is_protected = any(name.startswith(p) for p in protected_prefixes)
                if is_protected:
                    result["skipped"].append({"name": name, "reason": "protected system profile"})
                    continue

                # Find the profile
                try:
                    profile = drs.find_profile_by_name(name)
                    if not profile:
                        result["errors"].append({"name": name, "error": "not found"})
                        continue

                    if dry_run:
                        result["deleted"].append(name)
                    else:
                        if drs.delete_profile(profile):
                            result["deleted"].append(name)
                            logger.info(f"Deleted profile: {name}")
                        else:
                            result["errors"].append({"name": name, "error": "delete failed"})

                except Exception as e:
                    result["errors"].append({"name": name, "error": str(e)})

            # Save if we actually deleted anything
            if not dry_run and result["deleted"]:
                drs.save_settings()

        return result

    def cleanup_unused_profiles(
        self,
        keep_patterns: list[str] | None = None,
        dry_run: bool = True,
    ) -> dict[str, Any]:
        """Clean up unused/unknown game profiles.

        Removes profiles for games that aren't in our known list, keeping
        only ABSO profiles and user-specified patterns.

        Args:
            keep_patterns: List of name patterns to keep (case-insensitive substring match).
            dry_run: If True, just report what would be deleted without deleting.

        Returns:
            Dict with cleanup results.
        """
        keep_patterns = keep_patterns or []

        # Always keep these
        always_keep = [
            "Base Profile",
            "NVIDIA",
            "_GLOBAL",
            "ABSO",
            # Games the user might care about
            "Rivals",
            "Slippi",
            "Dolphin",
            "Melee",
            "Diablo",
            "Ryujinx",
        ]
        keep_patterns.extend(always_keep)

        with self._drs as drs:
            all_profiles = drs.enumerate_profiles()

        to_delete = []
        to_keep = []

        for p in all_profiles:
            name = p.get("name", "")

            # Skip predefined NVIDIA profiles
            if p.get("is_predefined"):
                to_keep.append({"name": name, "reason": "predefined"})
                continue

            # Check if matches any keep pattern
            should_keep = False
            for pattern in keep_patterns:
                if pattern.lower() in name.lower():
                    should_keep = True
                    to_keep.append({"name": name, "reason": f"matches '{pattern}'"})
                    break

            if not should_keep:
                to_delete.append(name)

        result = {
            "total_profiles": len(all_profiles),
            "to_delete": len(to_delete),
            "to_keep": len(to_keep),
            "dry_run": dry_run,
            "delete_list": to_delete[:50],  # First 50 for preview
            "delete_list_truncated": len(to_delete) > 50,
        }

        if not dry_run and to_delete:
            delete_result = self.delete_profiles_by_name(to_delete, dry_run=False)
            result["deleted"] = delete_result["deleted"]
            result["errors"] = delete_result["errors"]

        return result

    def _try_npi_for_app_binding(self, profile_name: str, app_executable: str) -> bool:
        """Try to launch NPI for easy app binding.

        When NVAPI app binding fails, this launches NPI so the user can
        easily add the application to the profile manually.

        Args:
            profile_name: The profile to bind to.
            app_executable: The executable to add.

        Returns:
            True if NPI was launched successfully.
        """
        try:
            from abso.settings.nvidia.npi import NPIManager

            npi = NPIManager()
            if npi.is_available():
                logger.info(f"Launching NPI for app binding: {app_executable} -> {profile_name}")
                return npi.launch_for_app_binding(profile_name, app_executable)
            else:
                logger.debug("NPI not available for app binding fallback")
                return False
        except Exception as e:
            logger.warning(f"Failed to launch NPI for app binding: {e}")
            return False

    @staticmethod
    def open_nvidia_control_panel() -> bool:
        """Open NVIDIA Control Panel to the 3D settings page.

        Returns:
            True if NVCP was launched, False if not available.
        """
        import os
        import subprocess

        # Try different methods to open NVCP
        nvcp_commands = [
            # Modern Windows - ms-settings URI (opens to NVCP if installed)
            ["cmd", "/c", "start", "ms-settings:display-advancedgraphics"],
            # Direct NVCP launch via control panel
            ["control", "desk.cpl,,3"],
            # Try nvcplui.exe directly
            [os.path.join(os.environ.get("PROGRAMFILES", "C:\\Program Files"),
                          "NVIDIA Corporation", "Control Panel Client", "nvcplui.exe")],
        ]

        for cmd in nvcp_commands:
            try:
                subprocess.Popen(cmd, shell=False)
                logger.info(f"Launched NVIDIA Control Panel via: {cmd[0]}")
                return True
            except (FileNotFoundError, OSError):
                continue

        logger.warning("Could not find NVIDIA Control Panel")
        return False

    @staticmethod
    def get_manual_binding_instructions(profile_name: str, app_executable: str) -> str:
        """Get instructions for manually binding an app to an NVIDIA profile.

        Args:
            profile_name: The name of the ABSO profile.
            app_executable: The executable to bind.

        Returns:
            Formatted instructions string.
        """
        return f"""
NVIDIA Profile Manual Binding Instructions
==========================================

Your NVIDIA profile '{profile_name}' has been created with all settings configured.
However, automatic application binding failed due to driver compatibility.

To complete the setup, please add '{app_executable}' to the profile manually.

Use Nvidia Profile Inspector
----------------------------
1. Download NPI from: https://github.com/Orbmu2k/nvidiaProfileInspector
2. Launch nvidiaProfileInspector.exe AS ADMINISTRATOR
   (without elevation it cannot write to the driver profile database)
3. Find '{profile_name}' in the profile dropdown
4. In the "Application name" section, click the green + button
5. Enter: {app_executable}
6. Click "Apply changes"

If NPI warns that '{app_executable}' already belongs to another profile, note the
name it reports - the executable is bound elsewhere and that binding wins.

Why not the NVIDIA App?
-----------------------
The NVIDIA App's Graphics > Program Settings replaced Manage 3D Settings for
per-program tuning, but it has no equivalent of the old "Use the settings for
this program:" profile picker. It cannot point an executable at a named driver
profile, so it cannot finish this particular step.

NVIDIA Control Panel was retired from Game Ready and Studio drivers in version
610.47. It remains available as an unsupported Microsoft Store download, but it
receives no further fixes and should not be relied on. NPI talks to the driver
profile database directly and is unaffected by the retirement.

The profile settings are already configured - you just need to link the executable.
"""


# =============================================================================
# Module-level convenience functions
# =============================================================================

_manager: DRSProfileManager | None = None


def get_manager() -> DRSProfileManager:
    """Get the global DRS profile manager instance."""
    global _manager
    if _manager is None:
        _manager = DRSProfileManager()
    return _manager


def apply_nvidia_settings(
    app_executable: str,
    settings: dict[str, Any],
    profile_name: str | None = None,
) -> dict[str, Any]:
    """Apply NVIDIA settings to an application.

    Convenience function that uses the global manager.

    Args:
        app_executable: The executable name (e.g., "game.exe").
        settings: Dictionary of settings to apply.
        profile_name: Optional custom profile name.

    Returns:
        Results dictionary.
    """
    return get_manager().apply_settings_to_app(app_executable, settings, profile_name)


def set_gsync(app_executable: str, enabled: bool) -> dict[str, Any]:
    """Enable or disable G-Sync for an application.

    Args:
        app_executable: The executable name.
        enabled: True to enable, False to disable.

    Returns:
        Results dictionary.
    """
    return get_manager().set_gsync_for_app(app_executable, enabled)


def set_low_latency(app_executable: str, mode: str = "on") -> dict[str, Any]:
    """Set Low Latency Mode for an application.

    Args:
        app_executable: The executable name.
        mode: "off", "on", or "ultra".

    Returns:
        Results dictionary.
    """
    return get_manager().set_low_latency_for_app(app_executable, mode)
