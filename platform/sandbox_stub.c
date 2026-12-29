#if !defined(_WIN32)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE
#endif
#ifdef __APPLE__
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif
#endif
#endif

#include <moonbit.h>

#ifndef __APPLE__
MOONBIT_FFI_EXPORT int32_t moder_sandbox_ready(int32_t handle, int32_t wait_ms) {
  (void)handle;
  (void)wait_ms;
  return -11;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_confirm(int32_t handle) {
  (void)handle;
  return -11;
}
#endif

#if defined(__GNUC__) && defined(__OPTIMIZE__)
#define MODER_TEST_HELPER static __attribute__((unused))
#else
#define MODER_TEST_HELPER
#endif

#ifdef _WIN32

/*
 * Windows native sandbox backend for the TCC-based MoonBit native toolchain.
 * TCC does not ship the Windows SDK headers, so the small Win32 surface used
 * here is declared explicitly and resolved against the system DLLs.
 */

typedef void *HANDLE;
typedef void *HMODULE;
typedef void *PSID;
typedef void *SRWLOCK;
typedef uint16_t WCHAR;
typedef WCHAR *LPWSTR;
typedef const WCHAR *LPCWSTR;
typedef uint32_t DWORD;
typedef int BOOL;
typedef int32_t HRESULT;
typedef uintptr_t ULONG_PTR;
typedef intptr_t LONG_PTR;
typedef uintptr_t SIZE_T;
typedef uint64_t ULONGLONG;
typedef uint8_t BYTE;
typedef uint16_t WORD;
typedef int32_t NTSTATUS;

typedef struct {
  DWORD nLength;
  void *lpSecurityDescriptor;
  BOOL bInheritHandle;
} SECURITY_ATTRIBUTES;

typedef struct {
  DWORD dwLowDateTime;
  DWORD dwHighDateTime;
} FILETIME;

typedef struct {
  DWORD dwOemId;
  WORD wProcessorArchitecture;
  WORD wReserved;
  DWORD dwPageSize;
  void *lpMinimumApplicationAddress;
  void *lpMaximumApplicationAddress;
  ULONG_PTR dwActiveProcessorMask;
  DWORD dwNumberOfProcessors;
  DWORD dwProcessorType;
  DWORD dwAllocationGranularity;
  WORD wProcessorLevel;
  WORD wProcessorRevision;
} SYSTEM_INFO;

typedef struct {
  DWORD cb;
  LPWSTR lpReserved;
  LPWSTR lpDesktop;
  LPWSTR lpTitle;
  DWORD dwX;
  DWORD dwY;
  DWORD dwXSize;
  DWORD dwYSize;
  DWORD dwXCountChars;
  DWORD dwYCountChars;
  DWORD dwFillAttribute;
  DWORD dwFlags;
  WORD wShowWindow;
  WORD cbReserved2;
  BYTE *lpReserved2;
  HANDLE hStdInput;
  HANDLE hStdOutput;
  HANDLE hStdError;
} STARTUPINFOW;

typedef struct {
  STARTUPINFOW StartupInfo;
  void *lpAttributeList;
} STARTUPINFOEXW;

typedef struct {
  HANDLE hProcess;
  HANDLE hThread;
  DWORD dwProcessId;
  DWORD dwThreadId;
} PROCESS_INFORMATION;

typedef struct {
  PSID Sid;
  DWORD Attributes;
} SID_AND_ATTRIBUTES;

typedef struct {
  PSID AppContainerSid;
  SID_AND_ATTRIBUTES *Capabilities;
  DWORD CapabilityCount;
  DWORD Reserved;
} SECURITY_CAPABILITIES;

typedef struct {
  int64_t PerProcessUserTimeLimit;
  int64_t PerJobUserTimeLimit;
  DWORD LimitFlags;
  SIZE_T MinimumWorkingSetSize;
  SIZE_T MaximumWorkingSetSize;
  DWORD ActiveProcessLimit;
  ULONG_PTR Affinity;
  DWORD PriorityClass;
  DWORD SchedulingClass;
} JOBOBJECT_BASIC_LIMIT_INFORMATION;

typedef struct {
  ULONGLONG ReadOperationCount;
  ULONGLONG WriteOperationCount;
  ULONGLONG OtherOperationCount;
  ULONGLONG ReadTransferCount;
  ULONGLONG WriteTransferCount;
  ULONGLONG OtherTransferCount;
} IO_COUNTERS;

typedef struct {
  JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
  IO_COUNTERS IoInfo;
  SIZE_T ProcessMemoryLimit;
  SIZE_T JobMemoryLimit;
  SIZE_T PeakProcessMemoryUsed;
  SIZE_T PeakJobMemoryUsed;
} JOBOBJECT_EXTENDED_LIMIT_INFORMATION;

typedef struct {
  void *pMultipleTrustee;
  int MultipleTrusteeOperation;
  int TrusteeForm;
  int TrusteeType;
  void *ptstrName;
} TRUSTEE_W;

typedef struct {
  DWORD grfAccessPermissions;
  DWORD grfAccessMode;
  DWORD grfInheritance;
  TRUSTEE_W Trustee;
} EXPLICIT_ACCESS_W;

typedef struct {
  DWORD dwFileAttributes;
  FILETIME ftCreationTime;
  FILETIME ftLastAccessTime;
  FILETIME ftLastWriteTime;
  DWORD nFileSizeHigh;
  DWORD nFileSizeLow;
  DWORD dwReserved0;
  DWORD dwReserved1;
  WCHAR cFileName[260];
  WCHAR cAlternateFileName[14];
} WIN32_FIND_DATAW;

extern void *malloc(size_t);
extern void free(void *);
extern void *calloc(size_t, size_t);
extern void *realloc(void *, size_t);

extern HMODULE LoadLibraryA(const char *);
extern void *GetProcAddress(HMODULE, const char *);
extern DWORD GetLastError(void);
extern void *GetProcessHeap(void);
extern void *HeapAlloc(void *, DWORD, SIZE_T);
extern BOOL HeapFree(void *, DWORD, void *);
extern void *LocalFree(void *);
extern BOOL CloseHandle(HANDLE);
extern HANDLE CreateFileW(LPCWSTR, DWORD, DWORD, SECURITY_ATTRIBUTES *, DWORD, DWORD, HANDLE);
extern BOOL WriteFile(HANDLE, const void *, DWORD, DWORD *, void *);
extern BOOL ReadFile(HANDLE, void *, DWORD, DWORD *, void *);
extern BOOL PeekNamedPipe(HANDLE, void *, DWORD, DWORD *, DWORD *, DWORD *);
extern BOOL CreatePipe(HANDLE *, HANDLE *, SECURITY_ATTRIBUTES *, DWORD);
extern BOOL SetHandleInformation(HANDLE, DWORD, DWORD);
extern BOOL CreateProcessW(LPCWSTR, LPWSTR, void *, void *, BOOL, DWORD, void *, LPCWSTR,
                           void *, PROCESS_INFORMATION *);
extern DWORD ResumeThread(HANDLE);
extern BOOL TerminateProcess(HANDLE, DWORD);
extern BOOL GetExitCodeProcess(HANDLE, DWORD *);
extern DWORD WaitForSingleObject(HANDLE, DWORD);
extern DWORD GetCurrentProcessId(void);
extern HANDLE GetCurrentProcess(void);
extern BOOL GetProcessTimes(HANDLE, FILETIME *, FILETIME *, FILETIME *, FILETIME *);
extern HANDLE OpenProcess(DWORD, BOOL, DWORD);
extern uint64_t GetTickCount64(void);
extern HANDLE CreateJobObjectW(SECURITY_ATTRIBUTES *, LPCWSTR);
extern BOOL SetInformationJobObject(HANDLE, int, void *, DWORD);
extern BOOL AssignProcessToJobObject(HANDLE, HANDLE);
extern BOOL TerminateJobObject(HANDLE, DWORD);
extern void Sleep(DWORD);
extern BOOL InitializeProcThreadAttributeList(void *, DWORD, DWORD, SIZE_T *);
extern BOOL UpdateProcThreadAttribute(void *, DWORD, SIZE_T, void *, SIZE_T, void *, void *);
extern void DeleteProcThreadAttributeList(void *);
extern DWORD GetEnvironmentVariableW(LPCWSTR, LPWSTR, DWORD);
extern BOOL CreateDirectoryW(LPCWSTR, void *);
extern BOOL RemoveDirectoryW(LPCWSTR);
extern BOOL DeleteFileW(LPCWSTR);
extern BOOL MoveFileExW(LPCWSTR, LPCWSTR, DWORD);
extern HANDLE FindFirstFileW(LPCWSTR, WIN32_FIND_DATAW *);
extern BOOL FindNextFileW(HANDLE, WIN32_FIND_DATAW *);
extern BOOL FindClose(HANDLE);
extern BOOL DeviceIoControl(HANDLE, DWORD, void *, DWORD, void *, DWORD, DWORD *, void *);
extern HANDLE GetStdHandle(DWORD);
extern void AcquireSRWLockExclusive(SRWLOCK *);
extern void ReleaseSRWLockExclusive(SRWLOCK *);

typedef HRESULT (*CreateAppContainerProfileFn)(LPCWSTR, LPCWSTR, LPCWSTR, SID_AND_ATTRIBUTES *, DWORD,
                                                PSID *);
typedef HRESULT (*DeleteAppContainerProfileFn)(LPCWSTR);
typedef HRESULT (*DeriveAppContainerSidFromAppContainerNameFn)(LPCWSTR, PSID *);
typedef BOOL (*ConvertSidToStringSidWFn)(PSID, LPWSTR *);
typedef BOOL (*ConvertStringSidToSidWFn)(LPCWSTR, PSID *);
typedef void *(*FreeSidFn)(PSID);
typedef HRESULT (*GetAppContainerFolderPathFn)(LPCWSTR, LPWSTR *);
typedef DWORD (*GetSecurityInfoFn)(HANDLE, int, DWORD, PSID *, PSID *, void **, void **, void **);
typedef DWORD (*SetEntriesInAclWFn)(uint32_t, EXPLICIT_ACCESS_W *, void *, void **);
typedef BOOL (*InitializeSecurityDescriptorFn)(void *, DWORD);
typedef BOOL (*SetSecurityDescriptorDaclFn)(void *, BOOL, void *, BOOL);
typedef BOOL (*MakeSelfRelativeSDFn)(void *, void *, DWORD *);
typedef NTSTATUS (*NtSetSecurityObjectFn)(HANDLE, DWORD, void *);
typedef DWORD (*RtlNtStatusToDosErrorFn)(NTSTATUS);
typedef DWORD (*SetNamedSecurityInfoWFn)(LPWSTR, int, DWORD, PSID, PSID, void *, void *);

static HMODULE g_userenv = 0;
static HMODULE g_advapi = 0;
static HMODULE g_ntdll = 0;
static CreateAppContainerProfileFn g_create_profile = 0;
static DeleteAppContainerProfileFn g_delete_profile = 0;
static DeriveAppContainerSidFromAppContainerNameFn g_derive_sid = 0;
static ConvertSidToStringSidWFn g_sid_to_string = 0;
static ConvertStringSidToSidWFn g_string_to_sid = 0;
static FreeSidFn g_free_sid = 0;
static GetAppContainerFolderPathFn g_get_ac_folder = 0;
static void *(*g_cotask_free)(void *) = 0;
static GetSecurityInfoFn g_get_security_info = 0;
static SetEntriesInAclWFn g_set_entries_in_acl = 0;
static InitializeSecurityDescriptorFn g_init_security_descriptor = 0;
static SetSecurityDescriptorDaclFn g_set_security_descriptor_dacl = 0;
static MakeSelfRelativeSDFn g_make_self_relative_sd = 0;
static NtSetSecurityObjectFn g_nt_set_security_object = 0;
static RtlNtStatusToDosErrorFn g_rtl_status_to_dos_error = 0;
static SetNamedSecurityInfoWFn g_set_named_security_info = 0;

static int g_probe_state = -2;
static DWORD g_probe_error = 0;
static DWORD g_last_start_error = 0;
static int g_force_env_failure = 0;
static int g_test_force_probe_failure = 0;
static int g_test_force_cleanup_failure = 0;
static DWORD g_test_stale_pid = 0;
static int g_test_stale_active = 0;
static uint32_t g_profile_counter = 0;
static uint32_t g_junction_counter = 0;
static SRWLOCK g_acl_lock = 0;

struct SandboxContext {
  int active;
  HANDLE process;
  HANDLE job;
  HANDLE pipe_read;
  HANDLE output_file;
  DWORD pid;
  uint64_t started_ms;
  int timeout_ms;
  int max_output_bytes;
  int total_output;
  int truncated;
  int timed_out;
  int cancelled;
  int finished;
  int marker_written;
  DWORD exit_code;
  DWORD last_error;
  int workspace_granted;
  int profile_created;
  WCHAR *profile_name;
  PSID profile_sid;
  WCHAR *profile_sid_string;
  WCHAR *profile_ac_path;
  WCHAR *workspace;
  WCHAR **traverse_paths;
  int traverse_count;
  int traverse_cap;
  WCHAR *marker_path;
  WCHAR *cwd_link;
  WCHAR *journal_path;
};

static int wlen(const WCHAR *s) {
  int n = 0;
  if (!s) return 0;
  while (s[n]) n++;
  return n;
}

static void wcopy(WCHAR *dst, const WCHAR *src) {
  int i = 0;
  while (src[i]) {
    dst[i] = src[i];
    i++;
  }
  dst[i] = 0;
}

static void wcat(WCHAR *dst, const WCHAR *src) {
  wcopy(dst + wlen(dst), src);
}

static WCHAR *concat_wide(const WCHAR *a, const WCHAR *b) {
  if (!a || !b) return 0;
  size_t len_a = (size_t)wlen(a);
  size_t len_b = (size_t)wlen(b);
  WCHAR *out = (WCHAR *)calloc(len_a + len_b + 1, sizeof(WCHAR));
  if (!out) return 0;
  for (size_t i = 0; i < len_a; i++) out[i] = a[i];
  for (size_t i = 0; i <= len_b; i++) out[len_a + i] = b[i];
  return out;
}

static int utf8_put_codepoint(char *dst, size_t cap, size_t *used, uint32_t cp) {
  size_t need = cp < 0x80u ? 1u : cp < 0x800u ? 2u : cp < 0x10000u ? 3u : 4u;
  if (*used + need > cap) return 0;
  if (need == 1u) {
    dst[(*used)++] = (char)cp;
  } else if (need == 2u) {
    dst[(*used)++] = (char)(0xC0u | (cp >> 6));
    dst[(*used)++] = (char)(0x80u | (cp & 0x3Fu));
  } else if (need == 3u) {
    dst[(*used)++] = (char)(0xE0u | (cp >> 12));
    dst[(*used)++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
    dst[(*used)++] = (char)(0x80u | (cp & 0x3Fu));
  } else {
    dst[(*used)++] = (char)(0xF0u | (cp >> 18));
    dst[(*used)++] = (char)(0x80u | ((cp >> 12) & 0x3Fu));
    dst[(*used)++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
    dst[(*used)++] = (char)(0x80u | (cp & 0x3Fu));
  }
  return 1;
}

static int utf8_append_wide(const WCHAR *src, char *dst, size_t cap, size_t *used) {
  for (size_t i = 0; src[i]; i++) {
    uint32_t cp = (uint32_t)src[i];
    if (cp >= 0xD800u && cp <= 0xDBFFu && src[i + 1] >= 0xDC00u &&
        src[i + 1] <= 0xDFFFu) {
      cp = 0x10000u + ((cp - 0xD800u) << 10) + ((uint32_t)src[i + 1] - 0xDC00u);
      i++;
    } else if (cp >= 0xD800u && cp <= 0xDFFFu) {
      cp = 0xFFFDu;
    }
    if (!utf8_put_codepoint(dst, cap, used, cp)) return 0;
  }
  return 1;
}

static int ascii_append_char(char *dst, size_t cap, size_t *used, char ch) {
  if (*used + 1 > cap) return 0;
  dst[(*used)++] = ch;
  return 1;
}

static int ascii_append_u64(char *dst, size_t cap, size_t *used, uint64_t value) {
  char digits[24];
  int count = 0;
  if (value == 0) {
    digits[count++] = '0';
  } else {
    while (value > 0) {
      digits[count++] = (char)('0' + (value % 10u));
      value /= 10u;
    }
  }
  for (int i = count - 1; i >= 0; i--) {
    if (!ascii_append_char(dst, cap, used, digits[i])) return 0;
  }
  return 1;
}

static int utf8_decode_to_wide(const unsigned char *src, size_t len, WCHAR *dst, int cap) {
  size_t index = 0;
  int out = 0;
  while (index < len) {
    uint32_t b0 = src[index++];
    uint32_t cp = 0;
    int extra = 0;
    if (b0 < 0x80u) {
      if (b0 == 0) return 0;
      cp = b0;
    } else if ((b0 & 0xE0u) == 0xC0u) {
      cp = b0 & 0x1Fu;
      extra = 1;
      if (cp < 2u) return 0;
    } else if ((b0 & 0xF0u) == 0xE0u) {
      cp = b0 & 0x0Fu;
      extra = 2;
    } else if ((b0 & 0xF8u) == 0xF0u) {
      cp = b0 & 0x07u;
      extra = 3;
      if (cp > 4u) return 0;
    } else {
      return 0;
    }
    if (index + (size_t)extra > len) return 0;
    for (int i = 0; i < extra; i++) {
      uint32_t b = src[index++];
      if ((b & 0xC0u) != 0x80u) return 0;
      cp = (cp << 6) | (b & 0x3Fu);
    }
    if ((extra == 2 && cp < 0x800u) || (extra == 3 && cp < 0x10000u) ||
        (cp >= 0xD800u && cp <= 0xDFFFu) || cp > 0x10FFFFu) {
      return 0;
    }
    if (cp <= 0xFFFFu) {
      if (out + 1 >= cap) return 0;
      dst[out++] = (WCHAR)cp;
    } else {
      if (out + 2 >= cap) return 0;
      cp -= 0x10000u;
      dst[out++] = (WCHAR)(0xD800u + (cp >> 10));
      dst[out++] = (WCHAR)(0xDC00u + (cp & 0x3FFu));
    }
  }
  if (out >= cap) return 0;
  dst[out] = 0;
  return out > 0;
}

static WCHAR *quote_wide_arg(const WCHAR *arg) {
  int len = wlen(arg);
  WCHAR *out = (WCHAR *)malloc((size_t)(len * 4 + 4) * sizeof(WCHAR));
  if (!out) return 0;
  int need_quote = len == 0;
  for (int i = 0; i < len; i++) {
    WCHAR c = arg[i];
    if (c == ' ' || c == '\t' || c == '"') need_quote = 1;
  }
  if (!need_quote) {
    wcopy(out, arg);
    return out;
  }
  WCHAR *p = out;
  *p++ = '"';
  int backslashes = 0;
  for (int i = 0; i < len; i++) {
    WCHAR c = arg[i];
    if (c == '\\') {
      backslashes++;
    } else if (c == '"') {
      for (int j = 0; j < backslashes * 2 + 1; j++) *p++ = '\\';
      *p++ = '"';
      backslashes = 0;
    } else {
      for (int j = 0; j < backslashes; j++) *p++ = '\\';
      backslashes = 0;
      *p++ = c;
    }
  }
  for (int j = 0; j < backslashes * 2; j++) *p++ = '\\';
  *p++ = '"';
  *p = 0;
  return out;
}

static WCHAR *copy_wide(const WCHAR *src);

static void append_powershell_quoted(WCHAR *dst, const WCHAR *value) {
  WCHAR *p = dst + wlen(dst);
  *p++ = '\'';
  for (int i = 0; value[i]; i++) {
    if (value[i] == '\'') {
      *p++ = '\'';
      *p++ = '\'';
    } else {
      *p++ = value[i];
    }
  }
  *p++ = '\'';
  *p = 0;
}

static WCHAR *build_command_line(const WCHAR *program, int32_t shell_kind, const WCHAR *command,
                                 const WCHAR *cwd_link) {
  WCHAR *quoted_program = quote_wide_arg(program);
  if (!quoted_program) return 0;
  WCHAR *arg = 0;
  const WCHAR *suffix = 0;
  if (shell_kind == 1) {
    size_t effective_cap = (size_t)wlen(command) + (size_t)wlen(cwd_link) * 4 + 320;
    WCHAR *effective = (WCHAR *)calloc(effective_cap, sizeof(WCHAR));
    if (!effective) {
      free(quoted_program);
      return 0;
    }
    wcat(effective, L"$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[System.Text.Encoding]::UTF8; Set-Location -LiteralPath ");
    append_powershell_quoted(effective, cwd_link);
    wcat(effective, L"; ");
    wcat(effective, command);
    arg = quote_wide_arg(effective);
    free(effective);
    suffix = L" -NoLogo -NoProfile -Command ";
  } else {
    arg = quote_wide_arg(command);
    suffix = L" -lc ";
  }
  if (!arg) {
    free(quoted_program);
    return 0;
  }
  size_t cap = (size_t)wlen(quoted_program) + (size_t)wlen(suffix) + (size_t)wlen(arg) + 1;
  WCHAR *line = (WCHAR *)malloc(cap * sizeof(WCHAR));
  if (!line) {
    free(quoted_program);
    free(arg);
    return 0;
  }
  line[0] = 0;
  wcat(line, quoted_program);
  wcat(line, suffix);
  wcat(line, arg);
  free(quoted_program);
  free(arg);
  return line;
}

static WCHAR *wide_from_ascii(const char *s) {
  int n = 0;
  while (s[n]) n++;
  WCHAR *out = (WCHAR *)malloc((size_t)(n + 1) * sizeof(WCHAR));
  if (!out) return 0;
  for (int i = 0; i < n; i++) out[i] = (WCHAR)(unsigned char)s[i];
  out[n] = 0;
  return out;
}

static WCHAR *wide_from_mb(moonbit_string_t s) {
  if (!s) {
    WCHAR *empty = (WCHAR *)malloc(sizeof(WCHAR));
    if (empty) empty[0] = 0;
    return empty;
  }
  int n = Moonbit_array_length((void *)s);
  WCHAR *out = (WCHAR *)malloc((size_t)(n + 1) * sizeof(WCHAR));
  if (!out) return 0;
  for (int i = 0; i < n; i++) out[i] = s[i];
  out[n] = 0;
  return out;
}

static WCHAR *wide_path_from_mb(moonbit_string_t s) {
  WCHAR *out = wide_from_mb(s);
  if (!out) return 0;
  for (int i = 0; out[i]; i++) {
    if (out[i] == '/') out[i] = '\\';
  }
  return out;
}

static void append_u32(WCHAR *dst, uint32_t value) {
  WCHAR digits[16];
  int count = 0;
  if (value == 0) {
    digits[count++] = '0';
  } else {
    while (value > 0) {
      digits[count++] = (WCHAR)('0' + (value % 10));
      value /= 10;
    }
  }
  WCHAR *end = dst + wlen(dst);
  for (int i = count - 1; i >= 0; i--) *end++ = digits[i];
  *end = 0;
}

static void append_u64(WCHAR *dst, uint64_t value) {
  WCHAR digits[24];
  int count = 0;
  if (value == 0) {
    digits[count++] = '0';
  } else {
    while (value > 0) {
      digits[count++] = (WCHAR)('0' + (uint32_t)(value % 10));
      value /= 10;
    }
  }
  WCHAR *end = dst + wlen(dst);
  for (int i = count - 1; i >= 0; i--) *end++ = digits[i];
  *end = 0;
}

static void append_ascii_u32(char *dst, uint32_t value) {
  char digits[16];
  int count = 0;
  if (value == 0) {
    digits[count++] = '0';
  } else {
    while (value > 0) {
      digits[count++] = (char)('0' + (value % 10));
      value /= 10;
    }
  }
  int len = 0;
  while (dst[len]) len++;
  for (int i = count - 1; i >= 0; i--) dst[len++] = digits[i];
  dst[len] = 0;
}

static int load_win32_apis(void) {
  if (g_create_profile) return 0;
  g_userenv = LoadLibraryA("userenv.dll");
  g_advapi = LoadLibraryA("advapi32.dll");
  g_ntdll = LoadLibraryA("ntdll.dll");
  if (!g_userenv || !g_advapi || !g_ntdll) {
    g_probe_error = 100 + (g_userenv ? 0 : 1) + (g_advapi ? 0 : 2) + (g_ntdll ? 0 : 4);
    return -1;
  }
  g_create_profile = (CreateAppContainerProfileFn)(void *)GetProcAddress(
      g_userenv, "CreateAppContainerProfile");
  g_delete_profile = (DeleteAppContainerProfileFn)(void *)GetProcAddress(
      g_userenv, "DeleteAppContainerProfile");
  g_derive_sid = (DeriveAppContainerSidFromAppContainerNameFn)(void *)GetProcAddress(
      g_userenv, "DeriveAppContainerSidFromAppContainerName");
  g_sid_to_string = (ConvertSidToStringSidWFn)(void *)GetProcAddress(
      g_advapi, "ConvertSidToStringSidW");
  g_string_to_sid = (ConvertStringSidToSidWFn)(void *)GetProcAddress(
      g_advapi, "ConvertStringSidToSidW");
  g_free_sid = (FreeSidFn)(void *)GetProcAddress(g_advapi, "FreeSid");
  g_get_security_info = (GetSecurityInfoFn)(void *)GetProcAddress(
      g_advapi, "GetSecurityInfo");
  g_set_entries_in_acl = (SetEntriesInAclWFn)(void *)GetProcAddress(
      g_advapi, "SetEntriesInAclW");
  g_init_security_descriptor = (InitializeSecurityDescriptorFn)(void *)GetProcAddress(
      g_advapi, "InitializeSecurityDescriptor");
  g_set_security_descriptor_dacl = (SetSecurityDescriptorDaclFn)(void *)GetProcAddress(
      g_advapi, "SetSecurityDescriptorDacl");
  g_make_self_relative_sd = (MakeSelfRelativeSDFn)(void *)GetProcAddress(
      g_advapi, "MakeSelfRelativeSD");
  g_nt_set_security_object = (NtSetSecurityObjectFn)(void *)GetProcAddress(
      g_ntdll, "NtSetSecurityObject");
  g_rtl_status_to_dos_error = (RtlNtStatusToDosErrorFn)(void *)GetProcAddress(
      g_ntdll, "RtlNtStatusToDosError");
  g_get_ac_folder = (GetAppContainerFolderPathFn)(void *)GetProcAddress(
      g_userenv, "GetAppContainerFolderPath");
  g_set_named_security_info = (SetNamedSecurityInfoWFn)(void *)GetProcAddress(
      g_advapi, "SetNamedSecurityInfoW");
  {
    HMODULE ole32 = LoadLibraryA("ole32.dll");
    if (ole32) {
      g_cotask_free = (void *(*)(void *))(void *)GetProcAddress(ole32, "CoTaskMemFree");
    }
  }
  if (!g_create_profile || !g_delete_profile || !g_derive_sid || !g_sid_to_string ||
      !g_string_to_sid || !g_free_sid || !g_get_security_info || !g_set_entries_in_acl ||
      !g_init_security_descriptor || !g_set_security_descriptor_dacl ||
      !g_make_self_relative_sd || !g_nt_set_security_object || !g_set_named_security_info) {
    g_probe_error = 200 + (g_create_profile ? 0 : 1) + (g_delete_profile ? 0 : 2) +
                    (g_derive_sid ? 0 : 4) + (g_sid_to_string ? 0 : 8) +
                    (g_string_to_sid ? 0 : 16) + (g_free_sid ? 0 : 32);
    return -2;
  }
  return 0;
}

static int modify_path_acl(const WCHAR *path, PSID sid, int grant,
                           uint32_t permissions, uint32_t inheritance) {
  if (!path || !sid || !g_get_security_info || !g_set_entries_in_acl ||
      !g_set_named_security_info) {
    return -1;
  }
  HANDLE handle = CreateFileW(path, 0x00020000u | 0x00040000u, 7, 0, 3, 0x02000000u, 0);
  if (!handle || handle == (HANDLE)-1) {
    return -(int)GetLastError();
  }
  void *old_dacl = 0;
  void *sd = 0;
  DWORD err = g_get_security_info(handle, 1, 4, 0, 0, &old_dacl, 0, &sd);
  CloseHandle(handle);
  if (err != 0) {
    if (sd) LocalFree(sd);
    return -(int)err;
  }
  EXPLICIT_ACCESS_W ea;
  for (size_t i = 0; i < sizeof(ea); i++) ((BYTE *)&ea)[i] = 0;
  ea.grfAccessPermissions = grant ? permissions : 0u;
  ea.grfAccessMode = grant ? 1u : 4u;
  ea.grfInheritance = grant ? inheritance : 0u;
  ea.Trustee.TrusteeForm = 0;
  ea.Trustee.TrusteeType = 0;
  ea.Trustee.ptstrName = sid;
  void *new_dacl = 0;
  err = g_set_entries_in_acl(1, &ea, old_dacl, &new_dacl);
  if (err == 0) {
    WCHAR *name = copy_wide(path);
    if (name) {
      err = g_set_named_security_info(name, 1, 4, 0, 0, new_dacl, 0);
      free(name);
    } else {
      err = 8;
    }
  }
  if (new_dacl) LocalFree(new_dacl);
  if (sd) LocalFree(sd);
  return err == 0 ? 0 : -(int)err;
}

static int modify_workspace_acl(const WCHAR *workspace, PSID sid, int grant) {
  return modify_path_acl(workspace, sid, grant, 0x001F01FFu, 3u);
}

static int modify_traverse_acl(const WCHAR *dir_path, PSID sid, int grant) {
  if (!sid || !g_get_security_info || !g_set_entries_in_acl ||
      !g_init_security_descriptor || !g_set_security_descriptor_dacl ||
      !g_make_self_relative_sd || !g_nt_set_security_object) {
    return -1;
  }
  HANDLE handle = CreateFileW(dir_path, 0x00020000u | 0x00040000u, 7, 0, 3, 0x02000000u, 0);
  if (!handle || handle == (HANDLE)-1) {
    return -(int)GetLastError();
  }
  void *old_dacl = 0;
  void *sd = 0;
  DWORD err = g_get_security_info(handle, 1, 4, 0, 0, &old_dacl, 0, &sd);
  if (err != 0) {
    if (sd) LocalFree(sd);
    CloseHandle(handle);
    return -(int)err;
  }
  EXPLICIT_ACCESS_W ea;
  for (size_t i = 0; i < sizeof(ea); i++) ((BYTE *)&ea)[i] = 0;
  ea.grfAccessPermissions = 0x1200A0u;
  ea.grfAccessMode = grant ? 1u : 4u;
  ea.grfInheritance = 0u;
  ea.Trustee.TrusteeForm = 0;
  ea.Trustee.TrusteeType = 0;
  ea.Trustee.ptstrName = sid;
  void *new_dacl = 0;
  err = g_set_entries_in_acl(1, &ea, old_dacl, &new_dacl);
  int result = 0;
  if (err != 0) {
    result = -(int)err;
  } else {
    uint64_t absolute_sd[16];
    for (size_t i = 0; i < sizeof(absolute_sd) / sizeof(absolute_sd[0]); i++) {
      absolute_sd[i] = 0;
    }
    if (!g_init_security_descriptor(absolute_sd, 1)) {
      result = -(int)GetLastError();
    } else if (!g_set_security_descriptor_dacl(absolute_sd, 1, new_dacl, 0)) {
      result = -(int)GetLastError();
    } else {
      DWORD needed = 0;
      g_make_self_relative_sd(absolute_sd, 0, &needed);
      if (needed == 0) {
        result = -(int)GetLastError();
      } else {
        void *relative_sd = malloc((size_t)needed);
        if (!relative_sd) {
          result = -8;
        } else if (!g_make_self_relative_sd(absolute_sd, relative_sd, &needed)) {
          result = -(int)GetLastError();
        } else {
          NTSTATUS status = g_nt_set_security_object(handle, 4, relative_sd);
          if (status != 0) {
            result = -(int)(g_rtl_status_to_dos_error
                                ? g_rtl_status_to_dos_error(status)
                                : (status < 0 ? -status : status));
          }
        }
        if (relative_sd) free(relative_sd);
      }
    }
  }
  if (new_dacl) LocalFree(new_dacl);
  if (sd) LocalFree(sd);
  CloseHandle(handle);
  return result;
}

static WCHAR *copy_wide(const WCHAR *src) {
  if (!src) return 0;
  WCHAR *out = (WCHAR *)malloc((size_t)(wlen(src) + 1) * sizeof(WCHAR));
  if (!out) return 0;
  wcopy(out, src);
  return out;
}

static WCHAR *join_two(const WCHAR *a, const WCHAR *b) {
  size_t cap = (size_t)(wlen(a) + wlen(b) + 2);
  WCHAR *out = (WCHAR *)calloc(cap, sizeof(WCHAR));
  if (!out) return 0;
  wcopy(out, a);
  wcat(out, L"\\");
  wcat(out, b);
  return out;
}

static WCHAR *resolve_profile_ac_path(const WCHAR *sid_string, const WCHAR *profile_name) {
  if (g_get_ac_folder && sid_string) {
    LPWSTR raw = 0;
    HRESULT hr = g_get_ac_folder(sid_string, &raw);
    if (hr >= 0 && raw && raw[0]) {
      WCHAR *copy = copy_wide(raw);
      if (g_cotask_free) g_cotask_free(raw);
      if (copy) return copy;
    } else if (raw && g_cotask_free) {
      g_cotask_free(raw);
    }
  }
  WCHAR local[1024];
  DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", local, 1024);
  if (n == 0 || n >= 1024) return 0;
  WCHAR *packages = join_two(local, L"Packages");
  WCHAR *pkg = join_two(packages, profile_name);
  free(packages);
  if (!pkg) return 0;
  WCHAR *ac = join_two(pkg, L"AC");
  free(pkg);
  return ac;
}

static WCHAR *get_sandbox_state_dir(void) {
  WCHAR local[1024];
  DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", local, 1024);
  if (n == 0 || n >= 1024) return 0;
  WCHAR *owner = join_two(local, L"Moder");
  if (!owner) return 0;
  CreateDirectoryW(owner, 0);
  WCHAR *product = join_two(owner, L"moder-core");
  free(owner);
  if (!product) return 0;
  CreateDirectoryW(product, 0);
  WCHAR *state = join_two(product, L"sandbox-state");
  free(product);
  if (!state) return 0;
  CreateDirectoryW(state, 0);
  return state;
}

static uint64_t current_process_creation_time(void) {
  FILETIME created;
  FILETIME exited;
  FILETIME kernel;
  FILETIME user;
  if (!GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user)) return 0;
  return ((uint64_t)created.dwHighDateTime << 32) | (uint64_t)created.dwLowDateTime;
}

static int write_journal_for_ctx_pid(struct SandboxContext *ctx, DWORD pid) {
  if (!ctx || !ctx->profile_name || !ctx->workspace) return -1;
  uint64_t created = current_process_creation_time();
  if (created == 0) return -2;
  WCHAR *dir = get_sandbox_state_dir();
  if (!dir) return -3;
  WCHAR *base = join_two(dir, ctx->profile_name);
  free(dir);
  if (!base) return -3;
  WCHAR *path = concat_wide(base, L".txt");
  if (!path) {
    free(base);
    return -3;
  }
  free(base);
  WCHAR *tmp = concat_wide(path, L".tmp");
  if (!tmp) {
    free(path);
    return -3;
  }
  size_t record_cap =
      ((size_t)wlen(ctx->profile_name) + (size_t)wlen(ctx->workspace)) * 3u + 96u;
  char *record = (char *)calloc(record_cap, 1);
  if (!record) {
    free(path);
    free(tmp);
    return -3;
  }
  size_t used = 0;
  int encoded = ascii_append_u64(record, record_cap, &used, (uint64_t)pid) &&
                ascii_append_char(record, record_cap, &used, '\n') &&
                ascii_append_u64(record, record_cap, &used, created) &&
                ascii_append_char(record, record_cap, &used, '\n') &&
                utf8_append_wide(ctx->profile_name, record, record_cap, &used) &&
                ascii_append_char(record, record_cap, &used, '\n') &&
                utf8_append_wide(ctx->workspace, record, record_cap, &used);
  HANDLE file = CreateFileW(tmp, 0x40000000u, 0, 0, 2, 0x80u, 0);
  int ok = 0;
  if (encoded && file && file != (HANDLE)-1) {
    DWORD bytes = (DWORD)used;
    DWORD written = 0;
    if (WriteFile(file, record, bytes, &written, 0) && written == bytes) ok = 1;
  }
  if (file && file != (HANDLE)-1) {
    CloseHandle(file);
  }
  if (ok && !MoveFileExW(tmp, path, 1u | 8u)) ok = 0;
  if (!ok) DeleteFileW(tmp);
  free(record);
  free(tmp);
  if (!ok) {
    free(path);
    return -4;
  }
  if (ctx->journal_path) free(ctx->journal_path);
  ctx->journal_path = path;
  return 0;
}

static int write_journal_for_ctx(struct SandboxContext *ctx) {
  return write_journal_for_ctx_pid(ctx, GetCurrentProcessId());
}

struct MountPointReparseBuffer {
  DWORD ReparseTag;
  WORD ReparseDataLength;
  WORD Reserved;
  WORD SubstituteNameOffset;
  WORD SubstituteNameLength;
  WORD PrintNameOffset;
  WORD PrintNameLength;
  WCHAR PathBuffer[1];
};

static int create_workspace_junction(const WCHAR *link_path, const WCHAR *target_path) {
  if (!CreateDirectoryW(link_path, 0)) {
    return -(int)GetLastError();
  }
  HANDLE handle = CreateFileW(link_path, 0x40000000u, 0, 0, 3,
                              0x02000000u | 0x00200000u, 0);
  if (!handle || handle == (HANDLE)-1) {
    int error = -(int)GetLastError();
    RemoveDirectoryW(link_path);
    return error;
  }
  WCHAR substitute[1024];
  substitute[0] = 0;
  wcat(substitute, L"\\??\\");
  if (wlen(target_path) + wlen(substitute) >= 1024) {
    CloseHandle(handle);
    RemoveDirectoryW(link_path);
    return -206;
  }
  wcat(substitute, target_path);
  int print_len = wlen(target_path);
  int sub_len = wlen(substitute);
  int path_bytes = (sub_len + 1 + print_len + 1) * (int)sizeof(WCHAR);
  int data_len = 8 + path_bytes;
  int total = 8 + data_len;
  struct MountPointReparseBuffer *buffer =
      (struct MountPointReparseBuffer *)calloc(1, (size_t)total);
  if (!buffer) {
    CloseHandle(handle);
    RemoveDirectoryW(link_path);
    return -8;
  }
  buffer->ReparseTag = 0xA0000003u;
  buffer->ReparseDataLength = (WORD)data_len;
  buffer->SubstituteNameOffset = 0;
  buffer->SubstituteNameLength = (WORD)(sub_len * (int)sizeof(WCHAR));
  buffer->PrintNameOffset = (WORD)((sub_len + 1) * (int)sizeof(WCHAR));
  buffer->PrintNameLength = (WORD)(print_len * (int)sizeof(WCHAR));
  WCHAR *dst = buffer->PathBuffer;
  for (int i = 0; i <= sub_len; i++) dst[i] = substitute[i];
  dst += sub_len + 1;
  for (int i = 0; i <= print_len; i++) dst[i] = target_path[i];
  DWORD returned = 0;
  BOOL ok = DeviceIoControl(handle, 0x000900A4u, buffer, (DWORD)total, 0, 0, &returned, 0);
  int error = ok ? 0 : -(int)GetLastError();
  free(buffer);
  CloseHandle(handle);
  if (!ok) RemoveDirectoryW(link_path);
  return error;
}

static int release_profile_for_ctx(struct SandboxContext *ctx, int allow_delete_journal);

static int create_profile_for_ctx(struct SandboxContext *ctx) {
  if (load_win32_apis() != 0) return -1;
  WCHAR name[160];
  name[0] = 0;
  wcat(name, L"moder.core.sandbox.");
  append_u32(name, (uint32_t)GetCurrentProcessId());
  wcat(name, L".");
  g_profile_counter++;
  append_u32(name, g_profile_counter);
  wcat(name, L".");
  append_u32(name, (uint32_t)GetTickCount64());
  ctx->profile_name = copy_wide(name);
  if (!ctx->profile_name) return -3;
  if (write_journal_for_ctx(ctx) != 0) {
    release_profile_for_ctx(ctx, 1);
    return -7;
  }
  PSID sid = 0;
  HRESULT hr = g_create_profile(name, L"Moder Core Sandbox",
                                L"Moder Core task-scoped sandbox", 0, 0, &sid);
  if (hr < 0) {
    if ((uint32_t)hr != 0x800700B7u || g_derive_sid(name, &sid) < 0) {
      release_profile_for_ctx(ctx, 1);
      return -2;
    }
  }
  ctx->profile_created = 1;
  if (!sid) {
    release_profile_for_ctx(ctx, 1);
    return -2;
  }
  WCHAR *sid_string = 0;
  if (!g_sid_to_string(sid, &sid_string)) {
    if (g_free_sid) g_free_sid(sid);
    release_profile_for_ctx(ctx, 1);
    return -3;
  }
  WCHAR *ac_path = resolve_profile_ac_path(sid_string, name);
  if (!ac_path) {
    LocalFree(sid_string);
    if (g_free_sid) g_free_sid(sid);
    release_profile_for_ctx(ctx, 1);
    return -4;
  }
  CreateDirectoryW(ac_path, 0);
  {
    WCHAR temp_path[1024];
    temp_path[0] = 0;
    wcopy(temp_path, ac_path);
    wcat(temp_path, L"\\Temp");
    CreateDirectoryW(temp_path, 0);
  }
  ctx->profile_sid = sid;
  ctx->profile_sid_string = sid_string;
  ctx->profile_ac_path = ac_path;
  return 0;
}

static int release_profile_for_ctx(struct SandboxContext *ctx, int allow_delete_journal) {
  if (!ctx) return 0;
  int ok = allow_delete_journal ? 1 : 0;
  if (ctx->profile_name) {
    if (g_delete_profile && ctx->profile_created) {
      HRESULT hr = g_delete_profile(ctx->profile_name);
      if (hr < 0 && (uint32_t)hr != 0x80070002u) ok = 0;
    }
    ctx->profile_created = 0;
    free(ctx->profile_name);
    ctx->profile_name = 0;
  }
  if (ctx->profile_ac_path) {
    free(ctx->profile_ac_path);
    ctx->profile_ac_path = 0;
  }
  if (ctx->profile_sid_string) {
    LocalFree(ctx->profile_sid_string);
    ctx->profile_sid_string = 0;
  }
  if (ctx->profile_sid) {
    if (g_free_sid) g_free_sid(ctx->profile_sid);
    ctx->profile_sid = 0;
  }
  if (ctx->journal_path) {
    if (ok) {
      if (!DeleteFileW(ctx->journal_path) && GetLastError() != 2u) ok = 0;
    }
    free(ctx->journal_path);
    ctx->journal_path = 0;
  }
  return ok ? 0 : -1;
}

static int acl_cleanup_ok(int result) {
  return result == 0 || result == -2 || result == -3;
}

static int release_workspace_traverse_impl(struct SandboxContext *ctx) {
  if (!ctx) return 0;
  int ok = 1;
  for (int i = ctx->traverse_count - 1; i >= 0; i--) {
    if (ctx->traverse_paths[i] && ctx->profile_sid) {
      int result = modify_traverse_acl(ctx->traverse_paths[i], ctx->profile_sid, 0);
      if (!acl_cleanup_ok(result)) ok = 0;
    }
  }
  for (int i = 0; i < ctx->traverse_count; i++) {
    if (ctx->traverse_paths[i]) {
      free(ctx->traverse_paths[i]);
      ctx->traverse_paths[i] = 0;
    }
  }
  free(ctx->traverse_paths);
  ctx->traverse_paths = 0;
  ctx->traverse_count = 0;
  ctx->traverse_cap = 0;
  return ok ? 0 : -1;
}

static int release_workspace_grant_impl(struct SandboxContext *ctx) {
  if (!ctx) return 0;
  int ok = g_test_force_cleanup_failure ? 0 : 1;
  if (ctx->workspace_granted && ctx->workspace && ctx->profile_sid) {
    if (!g_test_force_cleanup_failure) {
      int result = modify_workspace_acl(ctx->workspace, ctx->profile_sid, 0);
      if (!acl_cleanup_ok(result)) {
        ok = 0;
      } else {
        ctx->workspace_granted = 0;
      }
    }
  } else {
    ctx->workspace_granted = 0;
  }
  if (release_workspace_traverse_impl(ctx) != 0) ok = 0;
  return ok ? 0 : -1;
}

static int release_workspace_grant_for_ctx(struct SandboxContext *ctx) {
  if (!ctx) return 0;
  AcquireSRWLockExclusive(&g_acl_lock);
  int result = release_workspace_grant_impl(ctx);
  ReleaseSRWLockExclusive(&g_acl_lock);
  return result;
}

static int is_drive_absolute(const WCHAR *path) {
  return path && path[0] && path[1] == ':' && (path[2] == '\\' || path[2] == '/');
}

static int grant_traverse_path_for_ctx(struct SandboxContext *ctx, const WCHAR *path) {
  if (modify_traverse_acl(path, ctx->profile_sid, 1) != 0) return -2;
  WCHAR *stored = copy_wide(path);
  if (!stored) {
    modify_traverse_acl(path, ctx->profile_sid, 0);
    return -3;
  }
  if (ctx->traverse_count >= ctx->traverse_cap) {
    int next = ctx->traverse_cap ? ctx->traverse_cap * 2 : 16;
    WCHAR **items = (WCHAR **)realloc(
        ctx->traverse_paths, (size_t)next * sizeof(WCHAR *));
    if (!items) {
      modify_traverse_acl(path, ctx->profile_sid, 0);
      free(stored);
      return -1;
    }
    ctx->traverse_paths = items;
    ctx->traverse_cap = next;
  }
  ctx->traverse_paths[ctx->traverse_count++] = stored;
  return 0;
}

static int acquire_workspace_grant_for_ctx(struct SandboxContext *ctx,
                                           const WCHAR *workspace) {
  if (!is_drive_absolute(workspace)) return -4;
  AcquireSRWLockExclusive(&g_acl_lock);
  if (!ctx->workspace) ctx->workspace = copy_wide(workspace);
  if (!ctx->workspace) {
    ReleaseSRWLockExclusive(&g_acl_lock);
    return -1;
  }
  WCHAR *cur = copy_wide(workspace);
  if (!cur) {
    ReleaseSRWLockExclusive(&g_acl_lock);
    return -1;
  }
  int error = 0;
  for (;;) {
    int len = wlen(cur);
    while (len > 3 && (cur[len - 1] == '\\' || cur[len - 1] == '/')) {
      cur[--len] = 0;
    }
    int slash = -1;
    for (int i = len - 1; i >= 0; i--) {
      if (cur[i] == '\\' || cur[i] == '/') {
        slash = i;
        break;
      }
    }
    if (slash < 0) break;
    if (slash <= 2) {
      cur[0] = workspace[0];
      cur[1] = ':';
      cur[2] = '\\';
      cur[3] = 0;
    } else {
      cur[slash] = 0;
    }
    error = grant_traverse_path_for_ctx(ctx, cur);
    if (error != 0) break;
    if (wlen(cur) == 3 && cur[1] == ':' && cur[2] == '\\') break;
  }
  free(cur);
  if (error != 0) {
    release_workspace_grant_impl(ctx);
    ReleaseSRWLockExclusive(&g_acl_lock);
    return -4;
  }
  if (modify_workspace_acl(workspace, ctx->profile_sid, 1) != 0) {
    release_workspace_grant_impl(ctx);
    ReleaseSRWLockExclusive(&g_acl_lock);
    return -2;
  }
  ctx->workspace_granted = 1;
  ReleaseSRWLockExclusive(&g_acl_lock);
  return 0;
}

static int next_journal_line(const WCHAR **cursor, WCHAR *out, int cap) {
  if (!cursor || !*cursor || !out || cap <= 1) return 0;
  const WCHAR *src = *cursor;
  int n = 0;
  while (*src && *src != '\n') {
    if (n + 1 < cap) out[n++] = *src;
    src++;
  }
  if (*src == '\n') src++;
  out[n] = 0;
  *cursor = src;
  return n > 0;
}

static int parse_journal_u32(const WCHAR *text, DWORD *out) {
  if (!text || !out || !text[0]) return 0;
  uint64_t value = 0;
  for (int i = 0; text[i]; i++) {
    if (text[i] < '0' || text[i] > '9') return 0;
    value = value * 10u + (uint64_t)(text[i] - '0');
    if (value > 0xFFFFFFFFu) return 0;
  }
  *out = (DWORD)value;
  return 1;
}

static int parse_journal_u64(const WCHAR *text, uint64_t *out) {
  if (!text || !out || !text[0]) return 0;
  uint64_t value = 0;
  for (int i = 0; text[i]; i++) {
    if (text[i] < '0' || text[i] > '9') return 0;
    uint64_t digit = (uint64_t)(text[i] - '0');
    if (value > (0xFFFFFFFFFFFFFFFFULL - digit) / 10u) return 0;
    value = value * 10u + digit;
  }
  *out = value;
  return 1;
}

static int read_journal_file(const WCHAR *path, WCHAR *buffer, int cap) {
  if (!path || !buffer || cap <= 1) return 0;
  HANDLE file = CreateFileW(path, 0x80000000u, 7u, 0, 3, 0x80u, 0);
  if (!file || file == (HANDLE)-1) return 0;
  unsigned char raw[8192];
  DWORD got = 0;
  BOOL ok = ReadFile(file, raw, (DWORD)sizeof(raw), &got, 0);
  CloseHandle(file);
  if (!ok || got == 0 || got >= (DWORD)sizeof(raw)) return 0;
  int legacy_utf16 = 0;
  size_t start = 0;
  if (got >= 2 && raw[0] == 0xFFu && raw[1] == 0xFEu) {
    legacy_utf16 = 1;
    start = 2;
  } else if (got >= 4 && (got % 2u) == 0 && raw[1] == 0 && raw[0] >= '0' &&
             raw[0] <= '9') {
    legacy_utf16 = 1;
  }
  if (legacy_utf16) {
    if (((got - start) % 2u) != 0) return 0;
    int chars = (int)((got - start) / 2u);
    if (chars <= 0 || chars + 1 > cap) return 0;
    for (int i = 0; i < chars; i++) {
      buffer[i] = (WCHAR)((uint32_t)raw[start + (size_t)i * 2u] |
                          ((uint32_t)raw[start + (size_t)i * 2u + 1u] << 8));
    }
    buffer[chars] = 0;
    return 1;
  }
  return utf8_decode_to_wide(raw, (size_t)got, buffer, cap);
}

static int journal_process_is_live(DWORD pid, uint64_t created) {
  if (g_test_stale_active && pid == g_test_stale_pid) return 0;
  HANDLE process = OpenProcess(0x1000u, 0, pid);
  if (!process) return 0;
  FILETIME actual_created;
  FILETIME exited;
  FILETIME kernel;
  FILETIME user;
  BOOL ok = GetProcessTimes(process, &actual_created, &exited, &kernel, &user);
  CloseHandle(process);
  if (!ok) return 0;
  uint64_t actual =
      ((uint64_t)actual_created.dwHighDateTime << 32) | (uint64_t)actual_created.dwLowDateTime;
  return actual == created;
}

static int revoke_workspace_acl_for_sid(const WCHAR *workspace, PSID sid) {
  if (!workspace || !sid || !is_drive_absolute(workspace)) return -4;
  WCHAR *cur = copy_wide(workspace);
  if (!cur) return -8;
  int ok = 1;
  for (;;) {
    int len = wlen(cur);
    while (len > 3 && (cur[len - 1] == '\\' || cur[len - 1] == '/')) {
      cur[--len] = 0;
    }
    int slash = -1;
    for (int i = len - 1; i >= 0; i--) {
      if (cur[i] == '\\' || cur[i] == '/') {
        slash = i;
        break;
      }
    }
    if (slash < 0) break;
    if (slash <= 2) {
      cur[0] = workspace[0];
      cur[1] = ':';
      cur[2] = '\\';
      cur[3] = 0;
    } else {
      cur[slash] = 0;
    }
    if (!acl_cleanup_ok(modify_traverse_acl(cur, sid, 0))) ok = 0;
    if (wlen(cur) == 3 && cur[1] == ':' && cur[2] == '\\') break;
  }
  free(cur);
  if (!acl_cleanup_ok(modify_workspace_acl(workspace, sid, 0))) ok = 0;
  return ok ? 0 : -1;
}

static int state_file_count(void);

static int sweep_sandbox_state(int force) {
  static int sweep_done = 0;
  if (sweep_done && !force) return 0;
  sweep_done = 1;
  if (!g_derive_sid || !g_delete_profile) return 0;
  WCHAR *dir = get_sandbox_state_dir();
  if (!dir) return 0;
  WCHAR *pattern = concat_wide(dir, L"\\*.txt");
  if (!pattern) {
    free(dir);
    return 0;
  }
  WIN32_FIND_DATAW data;
  HANDLE find = FindFirstFileW(pattern, &data);
  free(pattern);
  if (!find || find == (HANDLE)-1) {
    free(dir);
    return 0;
  }
  int cleaned = 0;
  do {
    if (data.dwFileAttributes & 0x10u) continue;
    WCHAR *full = join_two(dir, data.cFileName);
    if (!full) continue;
    WCHAR content[4096];
    content[0] = 0;
    if (read_journal_file(full, content, 4096)) {
      const WCHAR *cursor = content;
      WCHAR line_pid[32];
      WCHAR line_created[64];
      WCHAR line_profile[192];
      WCHAR line_workspace[1400];
      DWORD pid = 0;
      uint64_t created = 0;
      if (next_journal_line(&cursor, line_pid, 32) &&
          next_journal_line(&cursor, line_created, 64) &&
          next_journal_line(&cursor, line_profile, 192) &&
          next_journal_line(&cursor, line_workspace, 1400) &&
          parse_journal_u32(line_pid, &pid) &&
          parse_journal_u64(line_created, &created) &&
          !journal_process_is_live(pid, created)) {
        int acl_ok = 1;
        PSID sid = 0;
        if (g_derive_sid(line_profile, &sid) >= 0 && sid) {
          if (line_workspace[0] &&
              revoke_workspace_acl_for_sid(line_workspace, sid) != 0) {
            acl_ok = 0;
          }
          if (g_free_sid) g_free_sid(sid);
        } else {
          acl_ok = 0;
        }
        int profile_ok = 0;
        if (acl_ok) {
          HRESULT hr = g_delete_profile(line_profile);
          if (hr >= 0 || (uint32_t)hr == 0x80070002u) profile_ok = 1;
        }
        if (acl_ok && profile_ok && DeleteFileW(full)) {
          cleaned++;
        }
      }
    }
    free(full);
  } while (FindNextFileW(find, &data));
  FindClose(find);
  free(dir);
  return cleaned;
}

static int state_file_count(void) {
  WCHAR *dir = get_sandbox_state_dir();
  if (!dir) return 0;
  WCHAR *pattern = concat_wide(dir, L"\\*.txt");
  if (!pattern) {
    free(dir);
    return 0;
  }
  WIN32_FIND_DATAW data;
  HANDLE find = FindFirstFileW(pattern, &data);
  free(pattern);
  free(dir);
  if (!find || find == (HANDLE)-1) return 0;
  int count = 0;
  do {
    if (!(data.dwFileAttributes & 0x10u)) count++;
  } while (FindNextFileW(find, &data));
  FindClose(find);
  return count;
}

static struct SandboxContext *g_slots[64];

static WCHAR ascii_lower_wide(WCHAR c) {
  if (c >= 'A' && c <= 'Z') return (WCHAR)(c + ('a' - 'A'));
  return c;
}

static int env_name_compare(const WCHAR *a, const WCHAR *b) {
  size_t i = 0;
  for (;;) {
    WCHAR ca = a[i];
    WCHAR cb = b[i];
    if (ca == '=' || ca == 0 || cb == '=' || cb == 0) break;
    WCHAR la = ascii_lower_wide(ca);
    WCHAR lb = ascii_lower_wide(cb);
    if (la != lb) return la < lb ? -1 : 1;
    i++;
  }
  int end_a = a[i] == '=' || a[i] == 0;
  int end_b = b[i] == '=' || b[i] == 0;
  if (end_a && end_b) return 0;
  return end_a ? -1 : 1;
}

/* Win32 expects environment blocks sorted case-insensitively by name. */
static WCHAR *sort_env_block(WCHAR *block) {
  size_t count = 0;
  size_t pos = 0;
  while (block[pos] != 0) {
    count++;
    pos += (size_t)wlen(block + pos) + 1;
  }
  size_t *offsets = (size_t *)calloc(count > 0 ? count : 1, sizeof(size_t));
  if (!offsets) return 0;
  size_t index = 0;
  pos = 0;
  while (block[pos] != 0) {
    offsets[index++] = pos;
    pos += (size_t)wlen(block + pos) + 1;
  }
  for (size_t i = 1; i < count; i++) {
    size_t current = offsets[i];
    size_t j = i;
    while (j > 0 && env_name_compare(block + offsets[j - 1], block + current) > 0) {
      offsets[j] = offsets[j - 1];
      j--;
    }
    offsets[j] = current;
  }
  WCHAR *sorted = (WCHAR *)calloc(pos + 1, sizeof(WCHAR));
  if (!sorted) {
    free(offsets);
    return 0;
  }
  size_t out = 0;
  for (size_t i = 0; i < count; i++) {
    const WCHAR *entry = block + offsets[i];
    int length = wlen(entry);
    for (int k = 0; k <= length; k++) sorted[out + (size_t)k] = entry[k];
    out += (size_t)length + 1;
  }
  sorted[out] = 0;
  free(offsets);
  return sorted;
}

static WCHAR *local_base_for_profile(const WCHAR *ac_path, const WCHAR *profile_name) {
  if (!ac_path || !profile_name || !profile_name[0]) return 0;
  WCHAR suffix[320];
  suffix[0] = 0;
  wcopy(suffix, L"\\Packages\\");
  wcat(suffix, profile_name);
  wcat(suffix, L"\\AC");
  int ac_len = wlen(ac_path);
  int suffix_len = wlen(suffix);
  if (ac_len <= suffix_len) return 0;
  const WCHAR *tail = ac_path + (ac_len - suffix_len);
  for (int i = 0; i < suffix_len; i++) {
    if (ascii_lower_wide(tail[i]) != ascii_lower_wide(suffix[i])) return 0;
  }
  int base_len = ac_len - suffix_len;
  WCHAR *base = (WCHAR *)calloc((size_t)base_len + 1, sizeof(WCHAR));
  if (!base) return 0;
  for (int i = 0; i < base_len; i++) base[i] = ac_path[i];
  base[base_len] = 0;
  return base;
}

static uint16_t *build_stripped_env_impl(const WCHAR *workspace, const WCHAR *program,
                                         const WCHAR *ac_path, const WCHAR *profile_name) {
  WCHAR name[32];
  name[0] = 0;
  wcopy(name, L"SystemRoot");
  WCHAR sysroot[1024];
  DWORD n = GetEnvironmentVariableW(name, sysroot, 1024);
  if (n == 0 || n >= 1024) {
    wcopy(sysroot, L"C:\\Windows");
  }
  if (!ac_path) return 0;
  WCHAR *local_base = local_base_for_profile(ac_path, profile_name);
  if (!local_base) return 0;
  WCHAR system_drive[16];
  system_drive[0] = sysroot[0] ? sysroot[0] : 'C';
  system_drive[1] = ':';
  system_drive[2] = 0;
  size_t cap = (size_t)(wlen(sysroot) * 16 + wlen(workspace) * 8 +
                        wlen(program) * 2 + wlen(ac_path) * 10 +
                        wlen(local_base) * 4 + 4096);
  WCHAR *base = (WCHAR *)calloc(cap, sizeof(WCHAR));
  if (!base) {
    free(local_base);
    return 0;
  }
  WCHAR *p = base;
  wcopy(p, L"ComSpec=");
  wcat(p, sysroot);
  wcat(p, L"\\System32\\cmd.exe");
  p += wlen(p) + 1;
  wcopy(p, L"LOCALAPPDATA=");
  wcat(p, local_base);
  p += wlen(p) + 1;
  wcopy(p, L"APPDATA=");
  wcat(p, ac_path);
  p += wlen(p) + 1;
  wcopy(p, L"ProgramData=");
  wcat(p, system_drive);
  wcat(p, L"\\ProgramData");
  p += wlen(p) + 1;
  wcopy(p, L"ProgramFiles=");
  wcat(p, system_drive);
  wcat(p, L"\\Program Files");
  p += wlen(p) + 1;
  wcopy(p, L"ProgramFiles(x86)=");
  wcat(p, system_drive);
  wcat(p, L"\\Program Files (x86)");
  p += wlen(p) + 1;
  wcopy(p, L"PATH=");
  wcat(p, sysroot);
  wcat(p, L"\\System32;");
  wcat(p, sysroot);
  wcat(p, L"\\System32\\WindowsPowerShell\\v1.0;");
  WCHAR *program_dir = copy_wide(program);
  if (program_dir) {
    int last_slash = -1;
    for (int i = 0; program_dir[i]; i++) {
      if (program_dir[i] == '\\' || program_dir[i] == '/') last_slash = i;
    }
    if (last_slash > 0) {
      program_dir[last_slash] = 0;
      wcat(p, program_dir);
      wcat(p, L";");
      wcat(p, program_dir);
      wcat(p, L"\\..\\usr\\bin;");
    }
    free(program_dir);
  }
  wcat(p, sysroot);
  p += wlen(p) + 1;
  wcopy(p, L"PATHEXT=.COM;.EXE;.BAT;.CMD");
  p += wlen(p) + 1;
  /*
   * Keep the built-in WindowsPowerShell module directory ahead of the shared
   * Program Files module directory. Windows PowerShell 5.1 resolves core
   * cmdlets such as Set-Location and Write-Output from the former; vendors
   * that install large third-party module trees into the latter can stall or
   * break cmdlet autoloading when that directory is searched first.
   */
  wcopy(p, L"PSModulePath=");
  wcat(p, sysroot);
  wcat(p, L"\\System32\\WindowsPowerShell\\v1.0\\Modules;");
  wcat(p, system_drive);
  wcat(p, L"\\Program Files\\WindowsPowerShell\\Modules");
  p += wlen(p) + 1;
  wcopy(p, L"SystemDrive=");
  wcat(p, system_drive);
  p += wlen(p) + 1;
  wcopy(p, L"SystemRoot=");
  wcat(p, sysroot);
  p += wlen(p) + 1;
  wcopy(p, L"TEMP=");
  wcat(p, ac_path);
  wcat(p, L"\\Temp");
  p += wlen(p) + 1;
  wcopy(p, L"TMP=");
  wcat(p, ac_path);
  wcat(p, L"\\Temp");
  p += wlen(p) + 1;
  wcopy(p, L"USERPROFILE=");
  wcat(p, workspace);
  p += wlen(p) + 1;
  wcopy(p, L"WINDIR=");
  wcat(p, sysroot);
  p += wlen(p) + 1;
  *p = 0;
  WCHAR *sorted = sort_env_block(base);
  free(base);
  free(local_base);
  return sorted;
}

static int probe_windows_sandbox(void) {
  if (g_probe_state != -2) return g_probe_state;
  g_probe_state = -1;
  if (load_win32_apis() != 0) {
    return g_probe_state;
  }
  HANDLE probe_job = CreateJobObjectW(0, 0);
  if (!probe_job) {
    g_probe_error = 1500 + GetLastError();
    g_probe_state = -3;
    return g_probe_state;
  }
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION probe_limits;
  for (size_t i = 0; i < sizeof(probe_limits); i++) {
    ((BYTE *)&probe_limits)[i] = 0;
  }
  probe_limits.BasicLimitInformation.LimitFlags = 0x2000u | 0x8u;
  probe_limits.BasicLimitInformation.ActiveProcessLimit = 4;
  if (!SetInformationJobObject(probe_job, 9, &probe_limits, sizeof(probe_limits))) {
    g_probe_error = 1600 + GetLastError();
    CloseHandle(probe_job);
    g_probe_state = -3;
    return g_probe_state;
  }
  WCHAR name[128];
  name[0] = 0;
  wcat(name, L"moder.core.probe.");
  append_u32(name, (uint32_t)GetCurrentProcessId());
  wcat(name, L".");
  append_u32(name, (uint32_t)GetTickCount64());
  PSID sid = 0;
  HRESULT hr = g_create_profile(name, L"Moder Probe", L"Moder sandbox probe", 0, 0, &sid);
  if (hr < 0) {
    g_probe_error = 2000 + (DWORD)(hr < 0 ? -hr : hr);
    CloseHandle(probe_job);
    g_probe_state = -2;
    return g_probe_state;
  }
  SECURITY_CAPABILITIES sc;
  STARTUPINFOEXW si;
  PROCESS_INFORMATION pi;
  for (size_t i = 0; i < sizeof(sc); i++) ((BYTE *)&sc)[i] = 0;
  for (size_t i = 0; i < sizeof(si); i++) ((BYTE *)&si)[i] = 0;
  for (size_t i = 0; i < sizeof(pi); i++) ((BYTE *)&pi)[i] = 0;
  sc.AppContainerSid = sid;
  SIZE_T attr_size = 0;
  int attr_initialized = 0;
  InitializeProcThreadAttributeList(0, 1, 0, &attr_size);
  void *attr_buf = malloc(attr_size ? attr_size : 1);
  int ok = 0;
  int attr_ok = 0;
  int launched = 0;
  DWORD launch_error = 0;
  if (attr_buf && InitializeProcThreadAttributeList(attr_buf, 1, 0, &attr_size)) {
    attr_initialized = 1;
    attr_ok = UpdateProcThreadAttribute(attr_buf, 0, (SIZE_T)0x00020009, &sc, sizeof(sc), 0, 0) != 0;
    si.StartupInfo.cb = sizeof(STARTUPINFOEXW);
    si.lpAttributeList = attr_buf;
    WCHAR sysroot[1024];
    DWORD n = GetEnvironmentVariableW(L"SystemRoot", sysroot, 1024);
    if (n == 0 || n >= 1024) wcopy(sysroot, L"C:\\Windows");
    WCHAR *cmd = (WCHAR *)calloc((size_t)(wlen(sysroot) + 64), sizeof(WCHAR));
    if (cmd) {
      wcopy(cmd, L"\"");
      wcat(cmd, sysroot);
      wcat(cmd, L"\\System32\\cmd.exe\" /d /s /c exit 0");
    }
    if (attr_ok && cmd) {
      if (g_test_force_probe_failure) {
        launch_error = 5u;
      } else if (CreateProcessW(0, cmd, 0, 0, 0,
                                0x00080000u | 0x4u | 0x08000000u, 0, 0, &si, &pi) != 0) {
        launched = 1;
      } else {
        launch_error = GetLastError();
      }
    }
    if (cmd) free(cmd);
  }
  if (launched) {
    if (!AssignProcessToJobObject(probe_job, pi.hProcess)) {
      g_probe_error = 3500 + GetLastError();
      TerminateProcess(pi.hProcess, 1);
      WaitForSingleObject(pi.hProcess, 5000);
    } else if (ResumeThread(pi.hThread) == (DWORD)-1) {
      g_probe_error = 3600 + GetLastError();
      TerminateProcess(pi.hProcess, 1);
      WaitForSingleObject(pi.hProcess, 5000);
    } else {
      DWORD wait = WaitForSingleObject(pi.hProcess, 10000);
      DWORD code = 1;
      if (wait != 0) {
        TerminateProcess(pi.hProcess, 1);
        g_probe_error = 4000 + wait;
      } else {
        GetExitCodeProcess(pi.hProcess, &code);
        if (code != 0) {
          g_probe_error = 5000 + code;
        } else {
          ok = 1;
        }
      }
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
  } else {
    ok = 0;
    if (g_probe_error == 0) {
      g_probe_error = 3000 + (launch_error != 0 ? launch_error : 1u);
    }
  }
  if (ok) g_probe_state = 0;
  if (g_probe_state != 0) g_probe_state = -3;
  if (attr_buf) {
    if (attr_initialized) DeleteProcThreadAttributeList(attr_buf);
    free(attr_buf);
  }
  CloseHandle(probe_job);
  g_delete_profile(name);
  if (sid) g_free_sid(sid);
  return g_probe_state;
}

static void zero_ctx(struct SandboxContext *ctx) {
  BYTE *p = (BYTE *)ctx;
  for (size_t i = 0; i < sizeof(*ctx); i++) p[i] = 0;
}

static void close_ctx_handles(struct SandboxContext *ctx) {
  if (ctx->pipe_read) {
    CloseHandle(ctx->pipe_read);
    ctx->pipe_read = 0;
  }
  if (ctx->output_file) {
    CloseHandle(ctx->output_file);
    ctx->output_file = 0;
  }
  if (ctx->job) {
    CloseHandle(ctx->job);
    ctx->job = 0;
  }
  if (ctx->process) {
    CloseHandle(ctx->process);
    ctx->process = 0;
  }
}

static int destroy_ctx(int slot) {
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  struct SandboxContext *ctx = g_slots[slot];
  close_ctx_handles(ctx);
  if (ctx->cwd_link) {
    RemoveDirectoryW(ctx->cwd_link);
  }
  int workspace_ok = release_workspace_grant_for_ctx(ctx) == 0;
  int profile_ok = release_profile_for_ctx(ctx, workspace_ok) == 0;
  if (ctx->workspace) free(ctx->workspace);
  if (ctx->marker_path) free(ctx->marker_path);
  if (ctx->cwd_link) free(ctx->cwd_link);
  free(ctx);
  g_slots[slot] = 0;
  if (!workspace_ok) return -21;
  if (!profile_ok) return -22;
  return 0;
}

static void drain_pipe(struct SandboxContext *ctx) {
  if (!ctx->pipe_read) return;
  BYTE buf[4096];
  for (int rounds = 0; rounds < 1024; rounds++) {
    DWORD avail = 0;
    if (!PeekNamedPipe(ctx->pipe_read, 0, 0, 0, &avail, 0)) break;
    if (avail == 0) break;
    DWORD got = 0;
    DWORD want = avail > sizeof(buf) ? (DWORD)sizeof(buf) : avail;
    if (!ReadFile(ctx->pipe_read, buf, want, &got, 0) || got == 0) break;
    int remain = ctx->max_output_bytes - ctx->total_output;
    if (remain < 0) remain = 0;
    int to_write = (int)got <= remain ? (int)got : remain;
    if (to_write > 0 && ctx->output_file) {
      DWORD written = 0;
      if (!WriteFile(ctx->output_file, buf, (DWORD)to_write, &written, 0)) {
        ctx->last_error = GetLastError();
        ctx->truncated = 1;
        if (ctx->job) TerminateJobObject(ctx->job, 125);
        break;
      }
      ctx->total_output += to_write;
    }
    if ((int)got > to_write) {
      ctx->truncated = 1;
      if (ctx->job) TerminateJobObject(ctx->job, 125);
      break;
    }
  }
}

static void write_exit_marker(struct SandboxContext *ctx, DWORD code) {
  if (!ctx->marker_path || !ctx->marker_path[0] || ctx->marker_written) return;
  ctx->marker_written = 1;
  HANDLE file = CreateFileW(ctx->marker_path, 0x40000000u, 1, 0, 2, 0x80, 0);
  if (!file || file == (HANDLE)-1) return;
  char digits[32];
  digits[0] = 0;
  append_ascii_u32(digits, (uint32_t)code);
  DWORD written = 0;
  int len = 0;
  while (digits[len]) len++;
  WriteFile(file, digits, (DWORD)len, &written, 0);
  CloseHandle(file);
}

static int poll_context(struct SandboxContext *ctx) {
  if (!ctx || !ctx->active) return 0;
  if (ctx->finished) {
    return 1 | (ctx->timed_out ? 2 : 0) | (ctx->truncated ? 4 : 0) |
           (ctx->cancelled ? 8 : 0);
  }
  drain_pipe(ctx);
  uint64_t elapsed = GetTickCount64() - ctx->started_ms;
  if (!ctx->timed_out && ctx->timeout_ms > 0 && elapsed >= (uint64_t)ctx->timeout_ms) {
    ctx->timed_out = 1;
    ctx->last_error = 124;
    if (ctx->job) TerminateJobObject(ctx->job, 124);
  }
  if (ctx->process && WaitForSingleObject(ctx->process, 0) == 0) {
    DWORD code = 0;
    if (GetExitCodeProcess(ctx->process, &code)) {
      /* Reap any stragglers that outlived the shell process. */
      if (ctx->job) TerminateJobObject(ctx->job, code);
      drain_pipe(ctx);
      if (ctx->pipe_read) {
        CloseHandle(ctx->pipe_read);
        ctx->pipe_read = 0;
      }
      if (ctx->output_file) {
        CloseHandle(ctx->output_file);
        ctx->output_file = 0;
      }
      ctx->finished = 1;
      if (ctx->timed_out) {
        ctx->exit_code = 124;
      } else if (ctx->truncated) {
        ctx->exit_code = 125;
      } else if (ctx->cancelled) {
        ctx->exit_code = 1;
      } else {
        ctx->exit_code = code;
      }
      write_exit_marker(ctx, ctx->exit_code);
    }
  }
  return (ctx->finished ? 1 : 0) | (ctx->timed_out ? 2 : 0) | (ctx->truncated ? 4 : 0) |
         (ctx->cancelled ? 8 : 0);
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_probe(void) {
  int result = probe_windows_sandbox();
  if (result == 0) sweep_sandbox_state(0);
  return result == 0 ? 0 : (result < 0 ? result : -1);
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_probe_error(void) {
  if (g_probe_state == -2) probe_windows_sandbox();
  return (int32_t)g_probe_error;
}

MOONBIT_FFI_EXPORT void moder_sandbox_reset_probe(void) {
  g_probe_state = -2;
  g_probe_error = 0;
  g_last_start_error = 0;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_start_error(void) {
  return (int32_t)g_last_start_error;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_start(
    moonbit_string_t program_mb, int32_t shell_kind, moonbit_string_t command_mb,
    moonbit_string_t workspace_mb, moonbit_string_t output_mb, moonbit_string_t marker_mb,
    int32_t timeout_ms, int32_t max_output_bytes, int32_t max_processes, int32_t allow_network,
    int32_t strip_environment) {
  g_last_start_error = 0;
  int slot = -1;
  for (int i = 0; i < 64; i++) {
    if (!g_slots[i]) {
      slot = i;
      break;
    }
  }
  if (slot < 0) return -1;
  if (max_processes < 1) return -2;
  WCHAR *program = wide_path_from_mb(program_mb);
  WCHAR *command = wide_from_mb(command_mb);
  WCHAR *workspace = wide_path_from_mb(workspace_mb);
  WCHAR *output_path = wide_path_from_mb(output_mb);
  WCHAR *marker_path = wide_path_from_mb(marker_mb);
  WCHAR *command_line = 0;
  struct SandboxContext *ctx = (struct SandboxContext *)calloc(1, sizeof(struct SandboxContext));
  WCHAR *env_block = 0;
  void *attr_buf = 0;
  int attr_initialized = 0;
  HANDLE pipe_read = 0;
  HANDLE pipe_write = 0;
  HANDLE nul_handle = 0;
  HANDLE job = 0;
  HANDLE process = 0;
  HANDLE thread = 0;
  int result = -3;
  PSID cap_sids[3];
  SID_AND_ATTRIBUTES caps[3];
  for (int i = 0; i < 3; i++) {
    cap_sids[i] = 0;
    caps[i].Sid = 0;
    caps[i].Attributes = 4;
  }
  if (!program || !command || !workspace || !output_path || !marker_path || !ctx) goto fail;
  if (wlen(program) == 0 || wlen(command) == 0 || wlen(workspace) == 0 ||
      wlen(output_path) == 0) {
    result = -3;
    goto fail;
  }
  zero_ctx(ctx);
  ctx->timeout_ms = timeout_ms > 0 ? timeout_ms : 120000;
  ctx->max_output_bytes = max_output_bytes > 0 ? max_output_bytes : 1048576;
  if (load_win32_apis() != 0) {
    result = -4;
    goto fail;
  }
  sweep_sandbox_state(0);
  ctx->workspace = copy_wide(workspace);
  if (!ctx->workspace) {
    result = -3;
    goto fail;
  }
  int profile_result = create_profile_for_ctx(ctx);
  if (profile_result != 0) {
    result = profile_result == -7 ? -18 : -5;
    goto fail;
  }
  if (acquire_workspace_grant_for_ctx(ctx, workspace) != 0) {
    result = -6;
    goto fail;
  }
  {
    WCHAR link_buf[1024];
    link_buf[0] = 0;
    wcopy(link_buf, ctx->profile_ac_path);
    wcat(link_buf, L"\\ws.");
    g_junction_counter++;
    append_u32(link_buf, g_junction_counter);
    int junction_error = create_workspace_junction(link_buf, workspace);
    if (junction_error != 0) {
      g_last_start_error = (DWORD)(junction_error < 0 ? -junction_error : junction_error);
      result = -16;
      goto fail;
    }
    ctx->cwd_link = copy_wide(link_buf);
    if (!ctx->cwd_link) {
      RemoveDirectoryW(link_buf);
      result = -3;
      goto fail;
    }
  }
  command_line = build_command_line(program, shell_kind, command, workspace);
  if (!command_line) {
    result = -3;
    goto fail;
  }
  if (wlen(marker_path) > 0) {
    ctx->marker_path = (WCHAR *)malloc((size_t)(wlen(marker_path) + 1) * sizeof(WCHAR));
    if (!ctx->marker_path) goto fail;
    wcopy(ctx->marker_path, marker_path);
  }

  SECURITY_ATTRIBUTES sa;
  for (size_t i = 0; i < sizeof(sa); i++) ((BYTE *)&sa)[i] = 0;
  sa.nLength = sizeof(SECURITY_ATTRIBUTES);
  sa.bInheritHandle = 1;
  if (!CreatePipe(&pipe_read, &pipe_write, &sa, 0)) {
    result = -7;
    goto fail;
  }
  if (!SetHandleInformation(pipe_read, 1, 0)) {
    result = -7;
    goto fail;
  }
  WCHAR *nul_name = wide_from_ascii("NUL");
  if (!nul_name) goto fail;
  nul_handle = CreateFileW(nul_name, 0x80000000u, 3, &sa, 3, 0, 0);
  free(nul_name);
  if (nul_handle == (HANDLE)-1 || !nul_handle) {
    result = -7;
    goto fail;
  }
  WCHAR *output_copy = (WCHAR *)malloc((size_t)(wlen(output_path) + 1) * sizeof(WCHAR));
  if (!output_copy) goto fail;
  wcopy(output_copy, output_path);
  ctx->output_file = CreateFileW(output_copy, 0x40000000u, 1, 0, 2, 0x80, 0);
  free(output_copy);
  if (ctx->output_file == (HANDLE)-1 || !ctx->output_file) {
    ctx->output_file = 0;
    result = -8;
    goto fail;
  }

  job = CreateJobObjectW(0, 0);
  if (!job) {
    result = -9;
    goto fail;
  }
  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
  for (size_t i = 0; i < sizeof(limits); i++) ((BYTE *)&limits)[i] = 0;
  limits.BasicLimitInformation.LimitFlags = 0x2000u | 0x8u;
  limits.BasicLimitInformation.ActiveProcessLimit = (DWORD)max_processes;
  if (!SetInformationJobObject(job, 9, &limits, sizeof(limits))) {
    result = -10;
    goto fail;
  }

  SECURITY_CAPABILITIES sc;
  for (size_t i = 0; i < sizeof(sc); i++) ((BYTE *)&sc)[i] = 0;
  sc.AppContainerSid = ctx->profile_sid;
  DWORD capability_count = 0;
  if (allow_network) {
    WCHAR *cap_names[3];
    cap_names[0] = wide_from_ascii("S-1-15-3-1");
    cap_names[1] = wide_from_ascii("S-1-15-3-2");
    cap_names[2] = wide_from_ascii("S-1-15-3-3");
    for (int i = 0; i < 3; i++) {
      PSID converted = 0;
      if (cap_names[i] && g_string_to_sid(cap_names[i], &converted)) {
        cap_sids[capability_count] = converted;
        caps[capability_count].Sid = converted;
        caps[capability_count].Attributes = 4;
        capability_count++;
      }
      if (cap_names[i]) free(cap_names[i]);
    }
    if (capability_count != 3) {
      result = -4;
      goto fail;
    }
    sc.Capabilities = caps;
    sc.CapabilityCount = capability_count;
  }

  SIZE_T attr_size = 0;
  InitializeProcThreadAttributeList(0, 2, 0, &attr_size);
  attr_buf = malloc(attr_size ? attr_size : 1);
  if (!attr_buf || !InitializeProcThreadAttributeList(attr_buf, 2, 0, &attr_size)) {
    result = -11;
    goto fail;
  }
  attr_initialized = 1;
  if (!UpdateProcThreadAttribute(attr_buf, 0, (SIZE_T)0x00020009, &sc, sizeof(sc), 0, 0)) {
    result = -12;
    goto fail;
  }
  HANDLE inherit_list[2];
  inherit_list[0] = pipe_write;
  inherit_list[1] = nul_handle;
  if (!UpdateProcThreadAttribute(attr_buf, 0, (SIZE_T)0x00020002, inherit_list,
                                 sizeof(inherit_list), 0, 0)) {
    result = -13;
    goto fail;
  }
  STARTUPINFOEXW si;
  PROCESS_INFORMATION pi;
  for (size_t i = 0; i < sizeof(si); i++) ((BYTE *)&si)[i] = 0;
  for (size_t i = 0; i < sizeof(pi); i++) ((BYTE *)&pi)[i] = 0;
  si.StartupInfo.cb = sizeof(STARTUPINFOEXW);
  si.lpAttributeList = attr_buf;
  si.StartupInfo.dwFlags = 0x100u;
  si.StartupInfo.hStdInput = nul_handle;
  si.StartupInfo.hStdOutput = pipe_write;
  si.StartupInfo.hStdError = pipe_write;
  if (strip_environment) {
    env_block = g_force_env_failure
                    ? 0
                    : build_stripped_env_impl(workspace, program, ctx->profile_ac_path,
                                              ctx->profile_name);
    if (!env_block) {
      g_last_start_error = 8;
      ctx->last_error = 8;
      result = -19;
      goto fail;
    }
  }
  int create_ok = CreateProcessW(
      0, command_line, 0, 0, 1,
      0x00080000u | 0x4u | 0x08000000u | 0x00000400u, env_block, ctx->cwd_link, &si, &pi);
  if (!create_ok) {
    ctx->last_error = GetLastError();
    g_last_start_error = ctx->last_error;
    result = -14;
    goto fail;
  }
  process = pi.hProcess;
  thread = pi.hThread;
  ctx->pid = pi.dwProcessId;
  if (!AssignProcessToJobObject(job, process)) {
    ctx->last_error = GetLastError();
    TerminateProcess(process, 1);
    result = -15;
    goto fail;
  }
  if (ResumeThread(thread) == (DWORD)-1) {
    ctx->last_error = GetLastError();
    TerminateProcess(process, 1);
    result = -17;
    goto fail;
  }
  CloseHandle(thread);
  thread = 0;
  CloseHandle(pipe_write);
  pipe_write = 0;
  CloseHandle(nul_handle);
  nul_handle = 0;
  DeleteProcThreadAttributeList(attr_buf);
  free(attr_buf);
  attr_buf = 0;
  for (int i = 0; i < 3; i++) {
    if (cap_sids[i]) LocalFree(cap_sids[i]);
    cap_sids[i] = 0;
  }
  free(env_block);
  env_block = 0;
  ctx->job = job;
  ctx->process = process;
  ctx->pipe_read = pipe_read;
  ctx->started_ms = GetTickCount64();
  ctx->active = 1;
  g_slots[slot] = ctx;
  free(program);
  free(command);
  free(command_line);
  free(workspace);
  free(output_path);
  free(marker_path);
  return slot + 1;

fail:
  if (thread) CloseHandle(thread);
  if (process) {
    TerminateProcess(process, 1);
    WaitForSingleObject(process, 5000);
    CloseHandle(process);
  }
  if (job) {
    CloseHandle(job);
    job = 0;
  }
  if (pipe_read) CloseHandle(pipe_read);
  if (pipe_write) CloseHandle(pipe_write);
  if (nul_handle && nul_handle != (HANDLE)-1) CloseHandle(nul_handle);
  if (attr_buf) {
    if (attr_initialized) DeleteProcThreadAttributeList(attr_buf);
    free(attr_buf);
  }
  for (int i = 0; i < 3; i++) {
    if (cap_sids[i]) LocalFree(cap_sids[i]);
  }
  if (env_block) free(env_block);
  if (ctx) {
    if (ctx->output_file) CloseHandle(ctx->output_file);
    if (ctx->cwd_link) {
      RemoveDirectoryW(ctx->cwd_link);
      free(ctx->cwd_link);
    }
    int workspace_ok = release_workspace_grant_for_ctx(ctx) == 0;
    release_profile_for_ctx(ctx, workspace_ok);
    if (ctx->workspace) free(ctx->workspace);
    if (ctx->marker_path) free(ctx->marker_path);
    free(ctx);
  }
  free(program);
  free(command);
  free(command_line);
  free(workspace);
  free(output_path);
  free(marker_path);
  return result;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_pid(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return 0;
  return (int32_t)g_slots[slot]->pid;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_poll(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return 0;
  return poll_context(g_slots[slot]);
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_exit_code(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot] || !g_slots[slot]->finished) return -1;
  return (int32_t)g_slots[slot]->exit_code;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_last_error(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return 0;
  return (int32_t)g_slots[slot]->last_error;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_terminate(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  struct SandboxContext *ctx = g_slots[slot];
  ctx->cancelled = 1;
  if (ctx->job) TerminateJobObject(ctx->job, 1);
  return 0;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_cleanup(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  struct SandboxContext *ctx = g_slots[slot];
  if (!ctx->finished) {
    ctx->cancelled = 1;
    if (ctx->job) TerminateJobObject(ctx->job, 1);
    if (ctx->process) {
      if (WaitForSingleObject(ctx->process, 5000) != 0) {
        TerminateProcess(ctx->process, 1);
        WaitForSingleObject(ctx->process, 2000);
      }
    }
    poll_context(ctx);
  }
  if (!ctx->finished) return -1;
  return destroy_ctx(slot);
}

MODER_TEST_HELPER int32_t moder_sandbox_test_abandon(int32_t handle) {
  int slot = handle - 1;
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  struct SandboxContext *ctx = g_slots[slot];
  DWORD journal_pid = 0;
  uint64_t journal_created = 0;
  WCHAR content[4096];
  content[0] = 0;
  int journal_ok = 0;
  if (ctx->journal_path && read_journal_file(ctx->journal_path, content, 4096)) {
    const WCHAR *cursor = content;
    WCHAR line_pid[32];
    WCHAR line_created[64];
    WCHAR line_profile[192];
    WCHAR line_workspace[1400];
    if (next_journal_line(&cursor, line_pid, 32) &&
        next_journal_line(&cursor, line_created, 64) &&
        next_journal_line(&cursor, line_profile, 192) &&
        next_journal_line(&cursor, line_workspace, 1400) &&
        parse_journal_u32(line_pid, &journal_pid) &&
        parse_journal_u64(line_created, &journal_created) && journal_created != 0 &&
        line_profile[0] && line_workspace[0]) {
      journal_ok = 1;
    }
  }
  if (!ctx->finished) {
    ctx->cancelled = 1;
    if (ctx->job) TerminateJobObject(ctx->job, 1);
    if (ctx->process) {
      if (WaitForSingleObject(ctx->process, 5000) != 0) {
        TerminateProcess(ctx->process, 1);
        WaitForSingleObject(ctx->process, 2000);
      }
    }
    poll_context(ctx);
  }
  close_ctx_handles(ctx);
  if (ctx->cwd_link) RemoveDirectoryW(ctx->cwd_link);
  if (!journal_ok) {
    destroy_ctx(slot);
    return -2;
  }
  g_test_stale_pid = journal_pid;
  g_test_stale_active = 1;
  if (ctx->profile_name) free(ctx->profile_name);
  if (ctx->profile_sid && g_free_sid) g_free_sid(ctx->profile_sid);
  if (ctx->profile_sid_string) LocalFree(ctx->profile_sid_string);
  if (ctx->profile_ac_path) free(ctx->profile_ac_path);
  if (ctx->workspace) free(ctx->workspace);
  for (int i = 0; i < ctx->traverse_count; i++) {
    if (ctx->traverse_paths[i]) free(ctx->traverse_paths[i]);
  }
  if (ctx->traverse_paths) free(ctx->traverse_paths);
  if (ctx->marker_path) free(ctx->marker_path);
  if (ctx->cwd_link) free(ctx->cwd_link);
  if (ctx->journal_path) free(ctx->journal_path);
  free(ctx);
  g_slots[slot] = 0;
  return 0;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_sweep_stale(void) {
  int cleaned = sweep_sandbox_state(1);
  g_test_stale_active = 0;
  g_test_stale_pid = 0;
  return cleaned;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_state_file_count(void) {
  return state_file_count();
}

MODER_TEST_HELPER int32_t moder_sandbox_test_force_env_failure(int32_t enabled) {
  g_force_env_failure = enabled != 0;
  return 0;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_force_probe_failure(int32_t enabled) {
  g_test_force_probe_failure = enabled != 0;
  return 0;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_force_cleanup_failure(int32_t enabled) {
  g_test_force_cleanup_failure = enabled != 0;
  return 0;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_force_proc_failure(int32_t enabled) {
  (void)enabled;
  return 0;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_mark_current_pid_stale(void) {
  g_test_stale_pid = GetCurrentProcessId();
  g_test_stale_active = 1;
  return 0;
}

static int stripped_env_test_compare(const WCHAR *a, const WCHAR *b) {
  size_t i = 0;
  for (;;) {
    WCHAR ca = a[i];
    WCHAR cb = b[i];
    if (ca == '=' || ca == 0 || cb == '=' || cb == 0) break;
    if (ca >= 'A' && ca <= 'Z') ca = (WCHAR)(ca + ('a' - 'A'));
    if (cb >= 'A' && cb <= 'Z') cb = (WCHAR)(cb + ('a' - 'A'));
    if (ca != cb) return ca < cb ? -1 : 1;
    i++;
  }
  int end_a = a[i] == '=' || a[i] == 0;
  int end_b = b[i] == '=' || b[i] == 0;
  if (end_a && end_b) return 0;
  return end_a ? -1 : 1;
}

MODER_TEST_HELPER int32_t moder_sandbox_test_stripped_env_sorted(
    moonbit_string_t workspace_mb, moonbit_string_t program_mb, moonbit_string_t ac_mb,
    moonbit_string_t profile_mb) {
  WCHAR *workspace = wide_path_from_mb(workspace_mb);
  WCHAR *program = wide_path_from_mb(program_mb);
  WCHAR *ac_path = wide_path_from_mb(ac_mb);
  WCHAR *profile_name = wide_from_mb(profile_mb);
  if (!workspace || !program || !ac_path || !profile_name) {
    free(workspace);
    free(program);
    free(ac_path);
    free(profile_name);
    return 0;
  }
  uint16_t *env = build_stripped_env_impl(workspace, program, ac_path, profile_name);
  free(workspace);
  free(program);
  free(ac_path);
  free(profile_name);
  if (!env) return 0;
  int sorted = 1;
  int count = 0;
  size_t pos = 0;
  const WCHAR *previous = 0;
  while (env[pos] != 0) {
    const WCHAR *current = (const WCHAR *)env + pos;
    if (previous && stripped_env_test_compare(previous, current) >= 0) sorted = 0;
    previous = current;
    count++;
    pos += (size_t)wlen(current) + 1;
  }
  free(env);
  return sorted && count >= 15 ? 1 : 0;
}

#else

#include <errno.h>
#include <fcntl.h>
#include <dirent.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifdef __linux__
#include <sys/prctl.h>
#endif
#ifdef __APPLE__
#include <dlfcn.h>
#include <crt_externs.h>
#include <libproc.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/proc_info.h>
#include <sys/socket.h>
#endif

extern int32_t moonbit_utf8_len_from_utf16(moonbit_string_t src, int32_t src_offset,
                                            int32_t src_length);
extern int32_t moonbit_utf8_encode_from_utf16(moonbit_string_t src, int32_t src_offset,
                                               int32_t src_length, moonbit_bytes_t dst,
                                               int32_t dst_offset);

static int g_probe_state = -2;
static int g_last_start_error = 0;
int moder_sandbox_proc_count_failure = 0;

static char *dup_str(const char *s) {
  size_t n = strlen(s);
  char *out = (char *)malloc(n + 1);
  if (!out) return 0;
  memcpy(out, s, n + 1);
  return out;
}

static char *utf8_from_mb(moonbit_string_t s) {
  int32_t len = Moonbit_array_length(s);
  int32_t n = moonbit_utf8_len_from_utf16(s, 0, len);
  if (n < 0) n = 0;
  char *out = (char *)malloc((size_t)n + 1);
  if (!out) return 0;
  if (n > 0) moonbit_utf8_encode_from_utf16(s, 0, len, (moonbit_bytes_t)out, 0);
  out[n] = 0;
  return out;
}

struct Argv {
  char **items;
  int len;
  int cap;
};

static void argv_init(struct Argv *a) {
  a->items = 0;
  a->len = 0;
  a->cap = 0;
}

static void argv_free(struct Argv *a) {
  for (int i = 0; i < a->len; i++) free(a->items[i]);
  free(a->items);
  a->items = 0;
  a->len = 0;
  a->cap = 0;
}

static int argv_push_owned(struct Argv *a, char *s) {
  if (!s) return -1;
  if (a->len + 2 > a->cap) {
    int next = a->cap ? a->cap * 2 : 32;
    while (next < a->len + 2) next *= 2;
    char **items = (char **)realloc(a->items, (size_t)next * sizeof(char *));
    if (!items) {
      free(s);
      return -1;
    }
    a->items = items;
    a->cap = next;
  }
  a->items[a->len++] = s;
  a->items[a->len] = 0;
  return 0;
}

static int argv_push(struct Argv *a, const char *s) {
  return argv_push_owned(a, dup_str(s));
}

static int path_executable(const char *path) {
  return path && path[0] && access(path, X_OK) == 0;
}

static int find_bwrap_path(char *out, size_t out_size) {
  const char *override = getenv("MODER_BWRAP");
  if (override && override[0]) {
    if (!path_executable(override)) return -1;
    strncpy(out, override, out_size - 1);
    out[out_size - 1] = 0;
    return 0;
  }
  const char *common[] = {"/usr/bin/bwrap", "/bin/bwrap", "/usr/local/bin/bwrap", 0};
  for (int i = 0; common[i]; i++) {
    if (path_executable(common[i])) {
      strncpy(out, common[i], out_size - 1);
      out[out_size - 1] = 0;
      return 0;
    }
  }
  const char *path = getenv("PATH");
  if (!path) return -1;
  const char *p = path;
  while (*p) {
    const char *end = p;
    while (*end && *end != ':') end++;
    size_t len = (size_t)(end - p);
    if (len > 0 && len + 8 < out_size) {
      memcpy(out, p, len);
      memcpy(out + len, "/bwrap", 7);
      if (path_executable(out)) return 0;
    }
    if (*end == 0) break;
    p = end + 1;
  }
  return -1;
}

static uint64_t now_ms(void) {
  struct timespec ts;
#ifdef CLOCK_MONOTONIC
  if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)(ts.tv_nsec / 1000000);
  }
#endif
  struct timeval tv;
  gettimeofday(&tv, 0);
  return (uint64_t)tv.tv_sec * 1000u + (uint64_t)(tv.tv_usec / 1000);
}

static void kill_group(pid_t pid) {
  if (pid > 0) {
    kill(-pid, SIGKILL);
    kill(pid, SIGKILL);
  }
}

static int add_ro_bind_if_exists(struct Argv *a, const char *src) {
  if (access(src, F_OK) != 0) return 0;
  if (argv_push(a, "--ro-bind") != 0) return -1;
  if (argv_push(a, src) != 0) return -1;
  if (argv_push(a, src) != 0) return -1;
  return 0;
}

static int append_linux_rootfs_args(struct Argv *a) {
  if (argv_push(a, "--tmpfs") != 0) return -1;
  if (argv_push(a, "/") != 0) return -1;
  const char *dirs[] = {"/etc", 0};
  for (int i = 0; dirs[i]; i++) {
    if (argv_push(a, "--dir") != 0) return -1;
    if (argv_push(a, dirs[i]) != 0) return -1;
  }
  const char *system_dirs[] = {"/usr", "/bin", "/sbin", "/lib", "/lib64", 0};
  for (int i = 0; system_dirs[i]; i++) {
    if (access(system_dirs[i], F_OK) != 0) continue;
    if (argv_push(a, "--dir") != 0) return -1;
    if (argv_push(a, system_dirs[i]) != 0) return -1;
    if (add_ro_bind_if_exists(a, system_dirs[i]) != 0) return -1;
  }
  const char *etc_files[] = {"/etc/ld.so.cache",    "/etc/ld.so.conf", "/etc/passwd",
                             "/etc/group",          "/etc/nsswitch.conf",
                             "/etc/hosts",          "/etc/resolv.conf", "/etc/localtime",
                             "/etc/os-release",     "/etc/debian_version", 0};
  for (int i = 0; etc_files[i]; i++) {
    if (add_ro_bind_if_exists(a, etc_files[i]) != 0) return -1;
  }
  const char *etc_dirs[] = {"/etc/ld.so.conf.d", "/etc/ssl", "/etc/ca-certificates",
                            "/etc/alternatives", 0};
  for (int i = 0; etc_dirs[i]; i++) {
    if (add_ro_bind_if_exists(a, etc_dirs[i]) != 0) return -1;
  }
  if (argv_push(a, "--tmpfs") != 0 || argv_push(a, "/tmp") != 0) return -1;
  if (argv_push(a, "--dev") != 0 || argv_push(a, "/dev") != 0) return -1;
  if (argv_push(a, "--proc") != 0 || argv_push(a, "/proc") != 0) return -1;
  return 0;
}

static const char *linux_shell_program(const char *program) {
  if (!program) return "/bin/sh";
  if (strcmp(program, "sh") == 0) return "/bin/sh";
  if (strcmp(program, "bash") == 0) return "/bin/bash";
  if (strcmp(program, "dash") == 0) return "/bin/dash";
  return program;
}

static int build_linux_bwrap_argv(struct Argv *a, const char *bwrap, const char *workspace,
                                  const char *program, int32_t shell_kind, const char *command,
                                  int32_t max_processes, int32_t allow_network,
                                  int32_t strip_environment) {
  if (argv_push(a, bwrap) != 0) return -1;
  const char *base[] = {"--die-with-parent", "--unshare-user", "--unshare-pid", "--as-pid-1", 0};
  for (int i = 0; base[i]; i++) {
    if (argv_push(a, base[i]) != 0) return -1;
  }
  if (!allow_network) {
    if (argv_push(a, "--unshare-net") != 0) return -1;
  }
  if (append_linux_rootfs_args(a) != 0) return -1;
  if (workspace && workspace[0]) {
    if (argv_push(a, "--dir") != 0 || argv_push(a, "/workspace") != 0) return -1;
    if (argv_push(a, "--bind") != 0 || argv_push(a, workspace) != 0 ||
        argv_push(a, "/workspace") != 0)
      return -1;
  }
  if (argv_push(a, "--remount-ro") != 0 || argv_push(a, "/") != 0) return -1;
  if (workspace && workspace[0]) {
    if (argv_push(a, "--chdir") != 0 || argv_push(a, "/workspace") != 0) return -1;
  }
  if (strip_environment) {
    if (argv_push(a, "--clearenv") != 0) return -1;
    const char *env_args[][2] = {{"PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"},
                                 {"HOME", "/workspace"},
                                 {"TMPDIR", "/tmp"},
                                 {"LANG", "C.UTF-8"},
                                 {"TERM", "dumb"},
                                 {0, 0}};
    for (int i = 0; env_args[i][0]; i++) {
      if (argv_push(a, "--setenv") != 0 || argv_push(a, env_args[i][0]) != 0 ||
          argv_push(a, env_args[i][1]) != 0)
        return -1;
    }
  }
  if (argv_push(a, "--") != 0) return -1;
  char ulimit_command[96];
  snprintf(ulimit_command, sizeof(ulimit_command),
           "ulimit -u %d || exit 126; exec \"$@\"", (int)max_processes);
  if (argv_push(a, "/bin/bash") != 0) return -1;
  if (argv_push(a, "-c") != 0) return -1;
  if (argv_push(a, ulimit_command) != 0) return -1;
  if (argv_push(a, "moder-sandbox") != 0) return -1;
  if (argv_push(a, linux_shell_program(program)) != 0) return -1;
  if (shell_kind == 1) {
    if (argv_push(a, "-NoLogo") != 0 || argv_push(a, "-NoProfile") != 0 ||
        argv_push(a, "-Command") != 0)
      return -1;
  } else {
    if (argv_push(a, "-lc") != 0) return -1;
  }
  if (argv_push(a, command) != 0) return -1;
  return 0;
}

static int run_probe_exec(const char *prog, char *const argv[]) {
  pid_t pid = fork();
  if (pid < 0) return -1;
  if (pid == 0) {
    setpgid(0, 0);
    int fd = open("/dev/null", O_WRONLY);
    if (fd >= 0) {
      dup2(fd, 1);
      dup2(fd, 2);
      close(fd);
    }
    alarm(8);
    execv(prog, argv);
    _exit(127);
  }
  int status = 0;
  if (waitpid(pid, &status, 0) < 0) return -1;
  if (WIFEXITED(status) && WEXITSTATUS(status) == 0) return 0;
  return -2;
}

#ifdef __APPLE__
static int mac_proc_probe(void);
static const char macos_profile[] =
    "(version 1)"
    "(deny default)"
    "(allow process-exec process-fork)"
    "(allow signal (target same-sandbox))"
    "(allow process-info* (target same-sandbox))"
    "(allow sysctl-read)"
    "(allow mach-lookup (global-name \"com.apple.system.opendirectoryd.libinfo\") "
    " (global-name \"com.apple.system.opendirectoryd.membership\") "
    " (global-name \"com.apple.bsd.dirhelper\") (global-name \"com.apple.secinitd\"))"
    "(allow system-mac-syscall (mac-policy-name \"vnguard\"))"
    "(allow system-mac-syscall (require-all (mac-policy-name \"Sandbox\") (mac-syscall-number 67)))"
    "(allow file-read-data file-read-metadata file-test-existence (literal \"/\"))"
    "(allow file-read-metadata file-test-existence (literal \"/tmp\") "
    " (literal \"/var\") (literal \"/etc\") (literal \"/private\"))"
    "(allow file-read* file-test-existence (literal \"/private/etc/passwd\") "
    " (literal \"/private/etc/localtime\") (subpath \"/private/var/db/timezone\") "
    " (literal \"/private/var/db/DarwinDirectory/local/recordStore.data\") (subpath \"/usr/share\"))"
    "(allow file-read* file-test-existence file-map-executable "
    " (subpath \"/System/Library\") (subpath \"/Library/Apple\") "
    " (subpath \"/usr/lib\") (subpath \"/usr/bin\") (subpath \"/bin\") "
    " (subpath \"/sbin\") (subpath \"/usr/sbin\") "
    " (literal \"/dev/null\") (literal \"/dev/zero\") "
    " (literal \"/dev/random\") (literal \"/dev/urandom\"))"
    "(allow file-write-data (literal \"/dev/null\"))"
    "(allow file-read* file-test-existence file-write* file-map-executable (subpath (param \"WORKSPACE\")))";

static int macos_profile_for_network(int allow_network, char *out, size_t size) {
  int n = snprintf(out, size, "%s%s", macos_profile,
                   allow_network ? "(allow network*)"
                                   "(allow mach-lookup (global-name \"com.apple.mDNSResponder\"))"
                                 : "");
  return n >= 0 && (size_t)n < size ? 0 : -1;
}

static int macos_probe_access(const char *profile, char *workspace, char *path, int allowed) {
  int diagnostics = getenv("MODER_SANDBOX_REQUIRE_AVAILABLE") != 0;
  int output[2];
  if (pipe(output) != 0) return -7;
  pid_t pid = fork();
  if (pid == 0) {
    close(output[0]);
    if (chdir("/") != 0) _exit(127);
    if (dup2(output[1], 1) < 0) _exit(127);
    close(output[1]);
    if (!diagnostics) {
      int nullfd = open("/dev/null", O_WRONLY);
      if (nullfd >= 0) { dup2(nullfd, 2); close(nullfd); }
    }
    alarm(8);
    char *args[] = {"/usr/bin/sandbox-exec", "-D", workspace,
                    "-p", (char *)profile, "/bin/bash", "--noprofile", "--norc", "-p", "-c",
                    "if { read -r value < \"$1\"; } 2>/dev/null; then "
                    "[ \"$value\" = probe ] && printf ALLOWED; else printf DENIED; fi",
                    "probe", path, 0};
    char *env[] = {"PATH=/usr/bin:/bin", "LANG=C", 0};
    execve(args[0], args, env);
    _exit(127);
  }
  close(output[1]);
  if (pid < 0) { close(output[0]); return -7; }
  char text[32] = {0};
  size_t used = 0;
  while (used < sizeof(text) - 1) {
    ssize_t got = read(output[0], text + used, sizeof(text) - 1 - used);
    if (got > 0) used += (size_t)got;
    else if (got < 0 && errno == EINTR) continue;
    else break;
  }
  close(output[0]);
  int status = 0;
  pid_t waited;
  do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
  if (waited != pid) return -10;
  if (WIFSIGNALED(status)) return -100 - WTERMSIG(status);
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) return -200 - WEXITSTATUS(status);
  if (strcmp(text, allowed ? "ALLOWED" : "DENIED") != 0) return allowed ? -8 : -9;
  return 2;
}

static int macos_probe(void) {
  if (!path_executable("/usr/bin/sandbox-exec")) return -1;
  if (!path_executable("/bin/bash")) return -4;
  if (mac_proc_probe() != 0) return -5;
  char profile[4096];
  if (macos_profile_for_network(0, profile, sizeof(profile)) != 0) return -6;
  char workspace[] = "WORKSPACE=/private/tmp/moder-seatbelt-probe-XXXXXX";
  char *directory = workspace + strlen("WORKSPACE=");
  if (!mkdtemp(directory)) return -7;
  char path[sizeof(workspace) + 8];
  snprintf(path, sizeof(path), "%s/probe", directory);
  int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
  int result = -7;
  if (fd >= 0) {
    int written = write(fd, "probe\n", 6) == 6;
    close(fd);
    if (written) {
      result = macos_probe_access(profile, workspace, path, 1);
      if (result == 2) result = macos_probe_access(profile, "WORKSPACE=/private/var/empty", path, 0);
    }
    unlink(path);
  }
  rmdir(directory);
  return result;
}
#endif

static int probe_unix_sandbox(void) {
  if (g_probe_state != -2) return g_probe_state;
#ifdef __APPLE__
  g_probe_state = macos_probe();
  return g_probe_state;
#else
  char bwrap[1024];
  if (find_bwrap_path(bwrap, sizeof(bwrap)) != 0) {
    g_probe_state = -1;
    return g_probe_state;
  }
  if (!path_executable("/bin/bash")) {
    g_probe_state = -3;
    return g_probe_state;
  }
  struct Argv a;
  argv_init(&a);
  int ok = argv_push(&a, bwrap) == 0;
  const char *base[] = {"--die-with-parent", "--unshare-user", "--unshare-pid", "--as-pid-1",
                        "--unshare-net", 0};
  for (int i = 0; ok && base[i]; i++) ok = argv_push(&a, base[i]) == 0;
  if (ok) ok = append_linux_rootfs_args(&a) == 0;
  if (ok) ok = argv_push(&a, "--remount-ro") == 0 && argv_push(&a, "/") == 0;
  if (ok) {
    ok = argv_push(&a, "--") == 0 && argv_push(&a, "/bin/bash") == 0 &&
         argv_push(&a, "-lc") == 0 && argv_push(&a, "exit 0") == 0;
  }
  int rc = ok ? run_probe_exec(bwrap, a.items) : -1;
  argv_free(&a);
  g_probe_state = rc == 0 ? 0 : -2;
  return g_probe_state;
#endif
}

struct SandboxContext {
  int active;
  pid_t pid;
  int pipe_read;
  int output_fd;
  uint64_t started_ms;
  int timeout_ms;
  int max_processes;
  int process_limit_exceeded;
  int max_output_bytes;
  int total_output;
  int truncated;
  int timed_out;
  int cancelled;
  int finished;
  int marker_written;
  int exit_code;
  int last_error;
  char *marker_path;
#ifdef __APPLE__
  pthread_t monitor;
  int monitor_started;
  int monitor_stop;
  int monitor_failure;
  int launch_fd;
  pthread_mutex_t root_lock;
  int root_reaped;
  struct MacProcess *tracked;
  int tracked_count;
#endif
};

#ifdef __APPLE__
int moder_sandbox_mac_fail_handshake = 0;
int moder_sandbox_mac_force_deferred_reap = 0;
int moder_sandbox_mac_deferred_pid = 0;
#endif

static struct SandboxContext *g_slots[64];

#ifdef __APPLE__
static unsigned int mac_slot_generation[64];

static int mac_slot_handle(int slot) {
  if (mac_slot_generation[slot] >= (unsigned int)(INT_MAX / 64 - 1)) return -1;
  mac_slot_generation[slot]++;
  return (int)(mac_slot_generation[slot] * 64u + (unsigned int)slot + 1u);
}
#endif

static int posix_handle_slot(int32_t handle) {
  if (handle <= 0) return -1;
#ifdef __APPLE__
  unsigned int value = (unsigned int)(handle - 1);
  int slot = (int)(value % 64u);
  if (value / 64u != mac_slot_generation[slot]) return -1;
  return slot;
#else
  return handle - 1;
#endif
}

static int context_flags(struct SandboxContext *ctx) {
  return (ctx->finished ? 1 : 0) | (ctx->timed_out ? 2 : 0) | (ctx->truncated ? 4 : 0) |
         (ctx->cancelled ? 8 : 0) | (ctx->process_limit_exceeded ? 16 : 0);
}

struct ProcEntry {
  pid_t pid;
  pid_t ppid;
  pid_t pgrp;
  int marked;
};

#ifdef __APPLE__
struct MacProcess {
  pid_t pid;
  uint64_t seconds;
  uint64_t micros;
};

struct MacSnapshot {
  struct MacProcess identity;
  pid_t ppid;
  pid_t pgid;
  int marked;
};

typedef int (*MacListPids)(uint32_t, uint32_t, void *, int);
typedef int (*MacPidInfo)(int, int, uint64_t, void *, int);
static MacListPids mac_list_pids;
static MacPidInfo mac_pid_info;

static int mac_init_proc(void) {
  if (mac_list_pids && mac_pid_info) return 0;
  void *library = dlopen("/usr/lib/libproc.dylib", RTLD_NOW | RTLD_LOCAL);
  if (!library) return -1;
  mac_list_pids = (MacListPids)dlsym(library, "proc_listpids");
  mac_pid_info = (MacPidInfo)dlsym(library, "proc_pidinfo");
  if (!mac_list_pids || !mac_pid_info) {
    mac_list_pids = 0;
    mac_pid_info = 0;
    dlclose(library);
    return -1;
  }
  return 0;
}

static int mac_process_info(pid_t pid, struct MacSnapshot *out) {
  struct proc_bsdinfo info;
  errno = 0;
  int size = mac_pid_info(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info));
  if (size != sizeof(info)) return errno == ESRCH || errno == ENOENT ? 1 : -1;
  if (info.pbi_status == 5) return 1;
  out->identity.pid = pid;
  out->identity.seconds = info.pbi_start_tvsec;
  out->identity.micros = info.pbi_start_tvusec;
  out->ppid = (pid_t)info.pbi_ppid;
  out->pgid = (pid_t)info.pbi_pgid;
  return 0;
}

static int mac_proc_probe(void) {
  struct MacSnapshot self;
  return mac_init_proc() == 0 && mac_process_info(getpid(), &self) == 0 ? 0 : -1;
}

static int mac_same_process(struct MacProcess a, struct MacProcess b) {
  return a.pid == b.pid && a.seconds == b.seconds && a.micros == b.micros;
}

static int mac_snapshot(struct SandboxContext *ctx) {
  if (__atomic_load_n(&moder_sandbox_proc_count_failure, __ATOMIC_ACQUIRE)) return -1;
  int bytes = mac_list_pids(PROC_UID_ONLY, getuid(), 0, 0);
  if (bytes <= 0 || bytes > 16384 * (int)sizeof(pid_t)) return -1;
  int capacity = bytes / (int)sizeof(pid_t) + 256;
  pid_t *pids = (pid_t *)calloc((size_t)capacity, sizeof(pid_t));
  struct MacSnapshot *entries = (struct MacSnapshot *)calloc((size_t)capacity, sizeof(*entries));
  if (!pids || !entries) {
    free(pids);
    free(entries);
    return -1;
  }
  int used = mac_list_pids(PROC_UID_ONLY, getuid(), pids, capacity * (int)sizeof(pid_t));
  int count = 0;
  int failed = used <= 0 || used >= capacity * (int)sizeof(pid_t);
  for (int i = 0; !failed && i < used / (int)sizeof(pid_t); i++) {
    if (__atomic_load_n(&ctx->monitor_stop, __ATOMIC_ACQUIRE)) { failed = 1; break; }
    if (pids[i] <= 0) continue;
    int result = mac_process_info(pids[i], &entries[count]);
    if (result < 0) failed = 1;
    else if (result == 0) count++;
  }
  free(pids);
  if (failed) {
    free(entries);
    return -1;
  }
  int root_alive = 0;
  for (int i = 0; i < count; i++) {
    if (mac_same_process(entries[i].identity, ctx->tracked[0])) {
      root_alive = 1;
      entries[i].marked = 1;
      continue;
    }
    for (int j = 1; j < ctx->tracked_count; j++) {
      if ((j & 255) == 0 && __atomic_load_n(&ctx->monitor_stop, __ATOMIC_ACQUIRE)) {
        free(entries);
        return -1;
      }
      if (!mac_same_process(entries[i].identity, ctx->tracked[j])) continue;
      entries[i].marked = 1;
      break;
    }
  }
  ctx->tracked_count = 1;
  for (int i = 0; i < count; i++)
    if (entries[i].marked && !mac_same_process(entries[i].identity, ctx->tracked[0]))
      ctx->tracked[ctx->tracked_count++] = entries[i].identity;
  int changed = 1;
  while (changed) {
    if (__atomic_load_n(&ctx->monitor_stop, __ATOMIC_ACQUIRE)) {
      free(entries);
      return -1;
    }
    changed = 0;
    for (int i = 0; i < count; i++) {
      if (entries[i].marked) continue;
      int belongs = root_alive && entries[i].pgid == ctx->pid;
      for (int j = 0; !belongs && j < count; j++) {
        if ((j & 255) == 0 && __atomic_load_n(&ctx->monitor_stop, __ATOMIC_ACQUIRE)) {
          free(entries);
          return -1;
        }
        if (entries[j].marked && entries[i].ppid == entries[j].identity.pid) belongs = 1;
      }
      if (!belongs) continue;
      if (ctx->tracked_count >= 8192) {
        free(entries);
        return -1;
      }
      entries[i].marked = 1;
      ctx->tracked[ctx->tracked_count++] = entries[i].identity;
      changed = 1;
    }
  }
  int running = 0;
  for (int i = 0; i < count; i++)
    if (entries[i].marked) running++;
  free(entries);
  return running;
}

static void mac_kill_tracked(struct SandboxContext *ctx) {
  pthread_mutex_lock(&ctx->root_lock);
  if (!ctx->root_reaped && ctx->pid > 0) {
    kill(-ctx->pid, SIGKILL);
    kill(ctx->pid, SIGKILL);
  }
  pthread_mutex_unlock(&ctx->root_lock);
  for (int i = ctx->tracked_count - 1; i >= 0; i--) {
    struct MacSnapshot current;
    if (mac_process_info(ctx->tracked[i].pid, &current) == 0 &&
        mac_same_process(current.identity, ctx->tracked[i]))
      kill(current.identity.pid, SIGKILL);
  }
}

static void *mac_monitor(void *data) {
  struct SandboxContext *ctx = (struct SandboxContext *)data;
  pthread_mutex_lock(&ctx->root_lock);
  pthread_mutex_unlock(&ctx->root_lock);
  while (!__atomic_load_n(&ctx->monitor_stop, __ATOMIC_ACQUIRE)) {
    int count = mac_snapshot(ctx);
    if (__atomic_load_n(&ctx->monitor_stop, __ATOMIC_ACQUIRE)) break;
    if (count < 0 || count > ctx->max_processes) {
      __atomic_store_n(&ctx->monitor_failure, count < 0 ? 1 : 2, __ATOMIC_RELEASE);
      break;
    }
    usleep(20000);
  }
  mac_kill_tracked(ctx);
  return 0;
}

static void mac_stop_monitor(struct SandboxContext *ctx) {
  if (!ctx->monitor_started) return;
  __atomic_store_n(&ctx->monitor_stop, 1, __ATOMIC_RELEASE);
  pthread_join(ctx->monitor, 0);
  ctx->monitor_started = 0;
}

static pthread_mutex_t mac_reap_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t mac_reap_ready = PTHREAD_COND_INITIALIZER;
static pid_t mac_reap_queue[64];

static void *mac_reap_children(void *unused) {
  (void)unused;
  pthread_mutex_lock(&mac_reap_lock);
  for (;;) {
    int pending = 0;
    for (int slot = 0; slot < 64; slot++) {
      pid_t pid = mac_reap_queue[slot];
      if (!pid) continue;
      pid_t result = waitpid(pid, 0, WNOHANG);
      if (result == pid || (result < 0 && errno == ECHILD)) mac_reap_queue[slot] = 0;
      else pending = 1;
    }
    if (!pending) {
      pthread_cond_wait(&mac_reap_ready, &mac_reap_lock);
    } else {
      pthread_mutex_unlock(&mac_reap_lock);
      usleep(20000);
      pthread_mutex_lock(&mac_reap_lock);
    }
  }
}

static int mac_prepare_reaper(void) {
  static int started = 0;
  if (__atomic_load_n(&moder_sandbox_mac_force_deferred_reap, __ATOMIC_ACQUIRE) == 2) return -1;
  if (started) return 0;
  pthread_attr_t attr;
  pthread_t thread;
  if (pthread_attr_init(&attr) != 0) return -1;
  int result = pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
  if (result == 0) result = pthread_create(&thread, &attr, mac_reap_children, 0);
  pthread_attr_destroy(&attr);
  if (result == 0) started = 1;
  return result;
}

static int mac_reserve_slot(void) {
  int slot = -1;
  pthread_mutex_lock(&mac_reap_lock);
  for (int index = 0; index < 64; index++) {
    if (!g_slots[index] && !mac_reap_queue[index] &&
        mac_slot_generation[index] < (unsigned int)(INT_MAX / 64 - 1)) {
      slot = index;
      break;
    }
  }
  pthread_mutex_unlock(&mac_reap_lock);
  return slot;
}

static void mac_defer_reap(int slot, pid_t pid) {
  pthread_mutex_lock(&mac_reap_lock);
  mac_reap_queue[slot] = pid;
  __atomic_store_n(&moder_sandbox_mac_deferred_pid, pid, __ATOMIC_RELEASE);
  pthread_cond_signal(&mac_reap_ready);
  pthread_mutex_unlock(&mac_reap_lock);
}
#else
static int count_sandbox_processes(pid_t root, int limit) {
  if (moder_sandbox_proc_count_failure) return -1;
  DIR *dir = opendir("/proc");
  if (!dir) return -1;
  struct ProcEntry *entries = 0;
  int count = 0;
  int capacity = 0;
  int failed = 0;
  for (;;) {
    errno = 0;
    struct dirent *entry = readdir(dir);
    if (!entry) {
      if (errno != 0) failed = 1;
      break;
    }
    if (entry->d_name[0] < '0' || entry->d_name[0] > '9') continue;
    char *end = 0;
    errno = 0;
    long parsed_pid = strtol(entry->d_name, &end, 10);
    pid_t pid = (pid_t)parsed_pid;
    if (errno != 0 || !end || *end != 0 || parsed_pid <= 0 || (long)pid != parsed_pid) {
      failed = 1;
      break;
    }
    char path[64];
    int path_len = snprintf(path, sizeof(path), "/proc/%ld/stat", (long)pid);
    if (path_len <= 0 || (size_t)path_len >= sizeof(path)) {
      failed = 1;
      break;
    }
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
      if (errno == ENOENT || errno == ESRCH) continue;
      failed = 1;
      break;
    }
    char buf[512];
    ssize_t n = -1;
    do {
      n = read(fd, buf, sizeof(buf) - 1);
    } while (n < 0 && errno == EINTR);
    int read_errno = errno;
    close(fd);
    if (n == 0) continue;
    if (n < 0) {
      if (read_errno == ENOENT || read_errno == ESRCH) continue;
      failed = 1;
      break;
    }
    buf[n] = 0;
    char *close_paren = 0;
    for (ssize_t i = 0; i < n; i++) {
      if (buf[i] == ')') close_paren = buf + i;
    }
    if (!close_paren) {
      failed = 1;
      break;
    }
    char state = 0;
    int ppid = 0;
    int pgrp = 0;
    if (sscanf(close_paren + 1, " %c %d %d", &state, &ppid, &pgrp) != 3) {
      failed = 1;
      break;
    }
    if (state == 'Z' || state == 'X' || state == 'x') continue;
    if (count == capacity) {
      int next = capacity ? capacity * 2 : 256;
      if (next > 1048576) {
        failed = 1;
        break;
      }
      struct ProcEntry *grown =
          (struct ProcEntry *)realloc(entries, (size_t)next * sizeof(struct ProcEntry));
      if (!grown) {
        failed = 1;
        break;
      }
      entries = grown;
      capacity = next;
    }
    entries[count].pid = pid;
    entries[count].ppid = (pid_t)ppid;
    entries[count].pgrp = (pid_t)pgrp;
    /* The process at root is the host-side bwrap launcher; it clones the
     * namespaced child and waits outside the sandbox. Count only the
     * sandboxed processes it spawns, never the launcher itself. */
    entries[count].marked =
        (pid != root && (ppid == root || pgrp == root)) ? 1 : 0;
    count++;
  }
  closedir(dir);
  if (failed) {
    free(entries);
    return -1;
  }
  int changed = 1;
  while (changed) {
    changed = 0;
    for (int i = 0; i < count; i++) {
      if (entries[i].marked) continue;
      for (int j = 0; j < count; j++) {
        if (entries[j].marked && entries[i].ppid == entries[j].pid) {
          entries[i].marked = 1;
          changed = 1;
          break;
        }
      }
    }
  }
  int total = 0;
  for (int i = 0; i < count; i++) {
    if (entries[i].marked) total++;
  }
  free(entries);
  (void)limit;
  return total;
}
#endif

static void stop_posix_tree(struct SandboxContext *ctx) {
#ifdef __APPLE__
  mac_stop_monitor(ctx);
#else
  kill_group(ctx->pid);
#endif
}

static void write_marker_posix(struct SandboxContext *ctx, int code) {
  if (!ctx->marker_path || !ctx->marker_path[0] || ctx->marker_written) return;
  ctx->marker_written = 1;
  int fd = open(ctx->marker_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd < 0) return;
  char buf[32];
  int n = snprintf(buf, sizeof(buf), "%d", code);
  if (n > 0) {
    ssize_t ignored = write(fd, buf, (size_t)n);
    (void)ignored;
  }
  close(fd);
}

static void write_all_fd(int fd, const char *buf, int len) {
  int offset = 0;
  while (offset < len) {
    ssize_t n = write(fd, buf + offset, (size_t)(len - offset));
    if (n > 0) {
      offset += (int)n;
    } else if (n < 0 && errno == EINTR) {
      continue;
    } else {
      break;
    }
  }
}

static void drain_pipe_posix(struct SandboxContext *ctx) {
  if (ctx->pipe_read < 0 || ctx->output_fd < 0) return;
  char buf[4096];
  for (int rounds = 0; rounds < 1024; rounds++) {
    ssize_t got = read(ctx->pipe_read, buf, sizeof(buf));
    if (got > 0) {
      int remain = ctx->max_output_bytes - ctx->total_output;
      if (remain < 0) remain = 0;
      int to_write = (int)got <= remain ? (int)got : remain;
      if (to_write > 0) {
        write_all_fd(ctx->output_fd, buf, to_write);
        ctx->total_output += to_write;
      }
      if ((int)got > to_write) {
        ctx->truncated = 1;
        stop_posix_tree(ctx);
        break;
      }
    } else if (got == 0) {
      break;
    } else if (errno == EINTR) {
      continue;
    } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
      break;
    } else {
      break;
    }
  }
}

static int poll_posix(struct SandboxContext *ctx) {
  if (!ctx || !ctx->active) return 0;
  if (ctx->finished) return context_flags(ctx);
  drain_pipe_posix(ctx);
  uint64_t elapsed = now_ms() - ctx->started_ms;
  if (!ctx->timed_out && ctx->timeout_ms > 0 && elapsed >= (uint64_t)ctx->timeout_ms) {
    ctx->timed_out = 1;
    ctx->last_error = 124;
    stop_posix_tree(ctx);
  }
#ifdef __APPLE__
  if (ctx->cancelled && __atomic_load_n(&moder_sandbox_mac_force_deferred_reap, __ATOMIC_ACQUIRE) == 1)
    return context_flags(ctx);
  int monitor_failure = __atomic_load_n(&ctx->monitor_failure, __ATOMIC_ACQUIRE);
  if (monitor_failure) {
    ctx->process_limit_exceeded = 1;
    ctx->last_error = monitor_failure == 1 ? EIO : 126;
    stop_posix_tree(ctx);
  }
#else
  if (!ctx->process_limit_exceeded && ctx->max_processes > 0) {
    int running = count_sandbox_processes(ctx->pid, ctx->max_processes);
    if (running < 0) {
      ctx->process_limit_exceeded = 1;
      ctx->last_error = EIO;
      kill_group(ctx->pid);
    } else if (running > ctx->max_processes) {
      ctx->process_limit_exceeded = 1;
      ctx->last_error = 126;
      kill_group(ctx->pid);
    }
  }
#endif
  if (ctx->truncated) stop_posix_tree(ctx);
  int status = 0;
#ifdef __APPLE__
  pthread_mutex_lock(&ctx->root_lock);
  siginfo_t child_info;
  memset(&child_info, 0, sizeof(child_info));
  int observed = waitid(P_PID, (id_t)ctx->pid, &child_info, WEXITED | WNOHANG | WNOWAIT);
  int observe_error = errno;
  pthread_mutex_unlock(&ctx->root_lock);
  pid_t waited = 0;
  if (observed == 0 && child_info.si_pid == ctx->pid) {
    stop_posix_tree(ctx);
    pthread_mutex_lock(&ctx->root_lock);
    waited = waitpid(ctx->pid, &status, WNOHANG);
    if (waited == ctx->pid || (waited < 0 && errno == ECHILD)) ctx->root_reaped = 1;
    pthread_mutex_unlock(&ctx->root_lock);
  } else if (observed < 0 && observe_error == ECHILD) {
    pthread_mutex_lock(&ctx->root_lock);
    ctx->root_reaped = 1;
    pthread_mutex_unlock(&ctx->root_lock);
    waited = -1;
    errno = ECHILD;
  }
#else
  pid_t waited = waitpid(ctx->pid, &status, WNOHANG);
#endif
  if (waited == ctx->pid || (waited < 0 && errno == ECHILD)) {
#ifdef __APPLE__
    stop_posix_tree(ctx);
    monitor_failure = __atomic_load_n(&ctx->monitor_failure, __ATOMIC_ACQUIRE);
    if (monitor_failure) {
      ctx->process_limit_exceeded = 1;
      ctx->last_error = monitor_failure == 1 ? EIO : 126;
    }
#endif
    drain_pipe_posix(ctx);
    if (ctx->pipe_read >= 0) {
      close(ctx->pipe_read);
      ctx->pipe_read = -1;
    }
    if (ctx->output_fd >= 0) {
      close(ctx->output_fd);
      ctx->output_fd = -1;
    }
    if (ctx->timed_out) {
      ctx->exit_code = 124;
    } else if (ctx->truncated) {
      ctx->exit_code = 125;
    } else if (ctx->process_limit_exceeded) {
      ctx->exit_code = 126;
    } else if (ctx->cancelled) {
      ctx->exit_code = 1;
    } else if (WIFEXITED(status)) {
      ctx->exit_code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
      ctx->exit_code = 128 + WTERMSIG(status);
    } else {
      ctx->exit_code = 1;
    }
    ctx->finished = 1;
    write_marker_posix(ctx, ctx->exit_code);
  }
  return context_flags(ctx);
}

static void destroy_posix_slot(int slot) {
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return;
  struct SandboxContext *ctx = g_slots[slot];
  if (ctx->pipe_read >= 0) close(ctx->pipe_read);
  if (ctx->output_fd >= 0) close(ctx->output_fd);
  if (ctx->marker_path) free(ctx->marker_path);
#ifdef __APPLE__
  mac_stop_monitor(ctx);
  pthread_mutex_destroy(&ctx->root_lock);
  free(ctx->tracked);
#endif
  free(ctx);
  g_slots[slot] = 0;
}

#ifdef __APPLE__
static void mac_reap_failed_launch(int slot, pid_t pid);
#endif

static int cleanup_posix_slot(int slot) {
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  struct SandboxContext *ctx = g_slots[slot];
#ifdef __APPLE__
  if (ctx->launch_fd >= 0) {
    close(ctx->launch_fd);
    mac_stop_monitor(ctx);
    mac_reap_failed_launch(slot, ctx->pid);
    drain_pipe_posix(ctx);
    destroy_posix_slot(slot);
    return 0;
  }
#endif
  if (!ctx->finished) {
    ctx->cancelled = 1;
    stop_posix_tree(ctx);
#ifdef __APPLE__
    const int cleanup_polls = 50;
#else
    const int cleanup_polls = 500;
#endif
    for (int i = 0; i < cleanup_polls; i++) {
      int flags = poll_posix(ctx);
      if (flags & 1) break;
      usleep(10000);
    }
    if (!ctx->finished) {
      stop_posix_tree(ctx);
#ifdef __APPLE__
      mac_defer_reap(slot, ctx->pid);
      destroy_posix_slot(slot);
      return -23;
#else
      int status = 0;
      pid_t waited = -1;
      do {
        waited = waitpid(ctx->pid, &status, 0);
      } while (waited < 0 && errno == EINTR);
      ctx->finished = 1;
      ctx->exit_code = 1;
      write_marker_posix(ctx, ctx->exit_code);
#endif
    }
  }
  destroy_posix_slot(slot);
  return 0;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_probe(void) {
  return probe_unix_sandbox();
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_probe_error(void) {
  return g_probe_state < 0 ? -g_probe_state : 0;
}

MOONBIT_FFI_EXPORT void moder_sandbox_reset_probe(void) {
  g_probe_state = -2;
  g_last_start_error = 0;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_start_error(void) {
  return g_last_start_error;
}

#ifdef __APPLE__
static const char *mac_shell_path(const char *program) {
  if (strcmp(program, "sh") == 0) return "/bin/sh";
  if (strcmp(program, "bash") == 0) return "/bin/bash";
  if (strcmp(program, "zsh") == 0) return "/bin/zsh";
  if (strcmp(program, "/bin/sh") == 0 || strcmp(program, "/bin/bash") == 0 ||
      strcmp(program, "/bin/zsh") == 0) return program;
  return 0;
}

static void mac_reap_failed_launch(int slot, pid_t pid) {
  kill(pid, SIGKILL);
  uint64_t deadline = now_ms() + 500;
  do {
    if (__atomic_load_n(&moder_sandbox_mac_force_deferred_reap, __ATOMIC_ACQUIRE) == 1) break;
    pid_t waited = waitpid(pid, 0, WNOHANG);
    if (waited == pid || (waited < 0 && errno == ECHILD)) return;
    usleep(10000);
  } while (now_ms() < deadline);
  mac_defer_reap(slot, pid);
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_ready(int32_t handle, int32_t wait_ms) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || !g_slots[slot]) return -11;
  struct SandboxContext *ctx = g_slots[slot];
  if (ctx->launch_fd < 0 || now_ms() - ctx->started_ms >= 5000) return -11;
  struct pollfd ready = {ctx->launch_fd, POLLIN, 0};
  int result = poll(&ready, 1, wait_ms);
  if (!result || (result < 0 && errno == EINTR)) return 0;
  char acknowledgement = 0;
  if (result < 0 || read(ctx->launch_fd, &acknowledgement, 1) != 1 || acknowledgement != 'R' ||
      __atomic_load_n(&moder_sandbox_mac_fail_handshake, __ATOMIC_ACQUIRE) == 1) return -11;
  return 1;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_confirm(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || !g_slots[slot]) return -11;
  struct SandboxContext *ctx = g_slots[slot];
  if (ctx->launch_fd < 0 || now_ms() - ctx->started_ms >= 5000) return -11;
  if (__atomic_load_n(&moder_sandbox_mac_fail_handshake, __ATOMIC_ACQUIRE) == 3 ||
      mac_snapshot(ctx) != 1) return -10;
  pthread_mutex_lock(&ctx->root_lock);
  if (pthread_create(&ctx->monitor, 0, mac_monitor, ctx) != 0) {
    pthread_mutex_unlock(&ctx->root_lock);
    return -10;
  }
  ctx->monitor_started = 1;
  if (send(ctx->launch_fd, "G\n", 2, 0) != 2) {
    __atomic_store_n(&ctx->monitor_stop, 1, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&ctx->root_lock);
    return -11;
  }
  close(ctx->launch_fd);
  ctx->launch_fd = -1;
  ctx->started_ms = now_ms();
  pthread_mutex_unlock(&ctx->root_lock);
  return 0;
}

static int start_macos_sandbox(
    const char *program, int shell_kind, const char *command, const char *workspace,
    const char *output_path, const char *marker_path, int timeout_ms, int max_output_bytes,
    int max_processes, int allow_network, int strip_environment) {
  if (mac_prepare_reaper() != 0) return -12;
  const char *shell = mac_shell_path(program);
  char profile[4096];
  char *root = realpath(workspace, 0);
  struct stat st;
  if (!shell || shell_kind != 0 || !root || strcmp(root, "/") == 0 || stat(root, &st) != 0 ||
      !S_ISDIR(st.st_mode) || macos_profile_for_network(allow_network, profile, sizeof(profile)) != 0) {
    free(root);
    return -3;
  }
  size_t size = strlen(root) + 32;
  char *parameter = (char *)malloc(size);
  char *home = (char *)malloc(size);
  char *tmp = (char *)malloc(size);
  struct SandboxContext *ctx = (struct SandboxContext *)calloc(1, sizeof(*ctx));
  const char *prefix = "printf R >&3 || exit 125; "
                       "IFS= read -r moder_ack <&3 || exit 125; "
                       "[ \"$moder_ack\" = G ] || exit 125; exec 3>&-; "
                       "if [ \"$0\" = /bin/sh ]; then set -o posix || exit 125; fi\n";
  char *confirmed_command = (char *)malloc(strlen(prefix) + strlen(command) + 1);
  if (!parameter || !home || !tmp || !ctx || !confirmed_command) {
    free(root);
    free(parameter);
    free(home);
    free(tmp);
    free(ctx);
    free(confirmed_command);
    return -9;
  }
  if (pthread_mutex_init(&ctx->root_lock, 0) != 0) {
    free(root); free(parameter); free(home); free(tmp); free(ctx); free(confirmed_command);
    return -9;
  }
  snprintf(confirmed_command, strlen(prefix) + strlen(command) + 1, "%s%s", prefix, command);
  snprintf(parameter, size, "WORKSPACE=%s", root);
  snprintf(home, size, "HOME=%s", root);
  snprintf(tmp, size, "TMPDIR=%s", root);
  ctx->pipe_read = -1;
  ctx->output_fd = -1;
  ctx->tracked = (struct MacProcess *)calloc(8192, sizeof(*ctx->tracked));
  if (marker_path[0]) ctx->marker_path = dup_str(marker_path);
  int slot = mac_reserve_slot();
  int handle = slot >= 0 ? mac_slot_handle(slot) : -1;
  int result = -1;
  int pipefd[2] = {-1, -1};
  int readyfd[2] = {-1, -1};
  int nullfd = -1, outfd = -1, ackfd = -1, inputfd = -1;
  int actions_ready = 0, attr_ready = 0;
  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attr;
  pid_t pid = -1;
  if (!ctx->tracked || (marker_path[0] && !ctx->marker_path)) { result = -9; goto done; }
  if (handle <= 0) goto done;
  ctx->output_fd = open(output_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (ctx->output_fd < 0) { g_last_start_error = errno; result = -6; goto done; }
  if (pipe(pipefd) != 0) { g_last_start_error = errno; result = -7; goto done; }
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, readyfd) != 0) { g_last_start_error = errno; result = -7; goto done; }
  if (fcntl(pipefd[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(pipefd[1], F_SETFD, FD_CLOEXEC) < 0 ||
      fcntl(readyfd[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(readyfd[1], F_SETFD, FD_CLOEXEC) < 0) {
    g_last_start_error = errno; result = -7; goto done;
  }
  int no_sigpipe = 1;
  if (setsockopt(readyfd[0], SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe)) != 0) {
    g_last_start_error = errno; result = -7; goto done;
  }
  if (fcntl(pipefd[0], F_SETFL, O_NONBLOCK) < 0) {
    g_last_start_error = errno;
    result = -7;
    goto done;
  }
  nullfd = open("/dev/null", O_RDONLY | O_CLOEXEC);
  if (nullfd >= 0) inputfd = fcntl(nullfd, F_DUPFD_CLOEXEC, 10);
  outfd = fcntl(pipefd[1], F_DUPFD_CLOEXEC, 10);
  ackfd = fcntl(readyfd[1], F_DUPFD_CLOEXEC, 10);
  if (inputfd < 0 || outfd < 0 || ackfd < 0) { g_last_start_error = errno; result = -7; goto done; }
  int error = posix_spawn_file_actions_init(&actions);
  if (error != 0) { g_last_start_error = error; result = -5; goto done; }
  actions_ready = 1;
#if __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 260000
  error = posix_spawn_file_actions_addchdir(&actions, root);
#else
  error = posix_spawn_file_actions_addchdir_np(&actions, root);
#endif
  if (error != 0 || (error = posix_spawn_file_actions_adddup2(&actions, inputfd, 0)) != 0 ||
      (error = posix_spawn_file_actions_adddup2(&actions, outfd, 1)) != 0 ||
      (error = posix_spawn_file_actions_adddup2(&actions, outfd, 2)) != 0 ||
      (error = posix_spawn_file_actions_adddup2(&actions, ackfd, 3)) != 0) {
    g_last_start_error = error; result = -5; goto done;
  }
  error = posix_spawnattr_init(&attr);
  if (error != 0) { g_last_start_error = error; result = -5; goto done; }
  attr_ready = 1;
  sigset_t empty, defaults;
  sigemptyset(&empty);
  sigemptyset(&defaults);
  sigaddset(&defaults, SIGPIPE);
  sigaddset(&defaults, SIGINT);
  sigaddset(&defaults, SIGTERM);
  short flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP |
                POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK;
  if ((error = posix_spawnattr_setflags(&attr, flags)) != 0 ||
      (error = posix_spawnattr_setpgroup(&attr, 0)) != 0 ||
      (error = posix_spawnattr_setsigdefault(&attr, &defaults)) != 0 ||
      (error = posix_spawnattr_setsigmask(&attr, &empty)) != 0) {
    g_last_start_error = error; result = -5; goto done;
  }
  int posix_shell = strcmp(shell, "/bin/sh") == 0;
  char *args[16] = {"/usr/bin/sandbox-exec", "-D", parameter, "-p", profile,
                    posix_shell ? "/bin/bash" : (char *)shell};
  int argument = 6;
  if (strcmp(shell, "/bin/zsh") == 0) {
    args[argument++] = "-f";
  } else {
    args[argument++] = "--noprofile";
    args[argument++] = "--norc";
    args[argument++] = "-p";
  }
  args[argument++] = "-c";
  int early_exit = __atomic_load_n(&moder_sandbox_mac_fail_handshake, __ATOMIC_ACQUIRE) == 2;
  args[argument++] = early_exit ? "IFS= read -r gate <&3; exit 125" : confirmed_command;
  args[argument++] = (char *)shell;
  char *clean_env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", home, tmp, "LANG=C", "TERM=dumb", 0};
  error = posix_spawn(&pid, args[0], &actions, &attr, args,
                      strip_environment ? clean_env : *_NSGetEnviron());
  if (error != 0) { pid = -1; g_last_start_error = error; result = -8; goto done; }
  close(ackfd);
  ackfd = -1;
  close(pipefd[1]);
  pipefd[1] = -1;
  close(readyfd[1]);
  readyfd[1] = -1;
  struct MacSnapshot root_info;
  if (mac_process_info(pid, &root_info) != 0) {
    result = -10;
    goto done;
  }
  ctx->pid = pid;
  ctx->tracked[0] = root_info.identity;
  ctx->tracked_count = 1;
  ctx->max_processes = max_processes;
  if (early_exit) shutdown(readyfd[0], SHUT_WR);
  ctx->launch_fd = readyfd[0];
  ctx->active = 1;
  ctx->pipe_read = pipefd[0];
  ctx->started_ms = now_ms();
  ctx->timeout_ms = timeout_ms > 0 ? timeout_ms : 120000;
  ctx->max_output_bytes = max_output_bytes > 0 ? max_output_bytes : 1048576;
  result = handle;
  g_slots[slot] = ctx;
done:
  if (result <= 0) {
    if (ctx->monitor_started) mac_stop_monitor(ctx);
    if (pid > 0) mac_reap_failed_launch(slot, pid);
    if (pipefd[0] >= 0) close(pipefd[0]);
    if (pipefd[1] >= 0) close(pipefd[1]);
    if (readyfd[0] >= 0) close(readyfd[0]);
    if (readyfd[1] >= 0) close(readyfd[1]);
    if (ctx->output_fd >= 0) close(ctx->output_fd);
    free(ctx->marker_path);
    pthread_mutex_destroy(&ctx->root_lock);
    free(ctx->tracked);
    free(ctx);
  }
  if (actions_ready) posix_spawn_file_actions_destroy(&actions);
  if (attr_ready) posix_spawnattr_destroy(&attr);
  if (nullfd >= 0) close(nullfd);
  if (inputfd >= 0) close(inputfd);
  if (outfd >= 0) close(outfd);
  if (ackfd >= 0) close(ackfd);
  free(parameter);
  free(home);
  free(tmp);
  free(confirmed_command);
  free(root);
  return result;
}
#endif

MOONBIT_FFI_EXPORT int32_t moder_sandbox_start(
    moonbit_string_t program_mb, int32_t shell_kind, moonbit_string_t command_mb,
    moonbit_string_t workspace_mb, moonbit_string_t output_mb, moonbit_string_t marker_mb,
    int32_t timeout_ms, int32_t max_output_bytes, int32_t max_processes, int32_t allow_network,
    int32_t strip_environment) {
#ifdef __APPLE__
  g_last_start_error = 0;
  if (probe_unix_sandbox() != 2) return -4;
  if (max_processes < 1) return -2;
  char *program = utf8_from_mb(program_mb);
  char *command = utf8_from_mb(command_mb);
  char *workspace = utf8_from_mb(workspace_mb);
  char *output = utf8_from_mb(output_mb);
  char *marker = utf8_from_mb(marker_mb);
  int result = -3;
  if (program && command && workspace && output && marker &&
      program[0] && command[0] && workspace[0] && output[0])
    result = start_macos_sandbox(program, shell_kind, command, workspace, output, marker,
                                 timeout_ms, max_output_bytes, max_processes,
                                 allow_network, strip_environment);
  free(program);
  free(command);
  free(workspace);
  free(output);
  free(marker);
  return result;
#else
  g_last_start_error = 0;
  if (probe_unix_sandbox() != 0) return -4;
  if (max_processes < 1) return -2;
  int slot = -1;
  for (int i = 0; i < 64; i++) {
    if (!g_slots[i]) {
      slot = i;
      break;
    }
  }
  if (slot < 0) return -1;
  char *program = utf8_from_mb(program_mb);
  char *command = utf8_from_mb(command_mb);
  char *workspace = utf8_from_mb(workspace_mb);
  char *output_path = utf8_from_mb(output_mb);
  char *marker_path = utf8_from_mb(marker_mb);
  if (!program || !command || !workspace || !output_path || !marker_path ||
      !program[0] || !command[0] || !workspace[0] || !output_path[0]) {
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -3;
  }
  char bwrap[1024];
  if (find_bwrap_path(bwrap, sizeof(bwrap)) != 0) {
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -4;
  }
  struct Argv a;
  argv_init(&a);
  if (build_linux_bwrap_argv(&a, bwrap, workspace, program, shell_kind, command, max_processes,
                             allow_network, strip_environment) != 0) {
    argv_free(&a);
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -5;
  }
  int output_fd = open(output_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (output_fd < 0) {
    g_last_start_error = errno;
    argv_free(&a);
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -6;
  }
  int pipefd[2];
  if (pipe(pipefd) != 0) {
    g_last_start_error = errno;
    close(output_fd);
    argv_free(&a);
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -7;
  }
  fcntl(pipefd[0], F_SETFL, O_NONBLOCK);
  fcntl(pipefd[0], F_SETFD, FD_CLOEXEC);
  fcntl(pipefd[1], F_SETFD, 0);
  pid_t parent_pid = getpid();
  pid_t pid = fork();
  if (pid < 0) {
    g_last_start_error = errno;
    close(pipefd[0]);
    close(pipefd[1]);
    close(output_fd);
    argv_free(&a);
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -8;
  }
  if (pid == 0) {
    setpgid(0, 0);
#ifdef __linux__
    prctl(PR_SET_PDEATHSIG, SIGKILL);
#endif
    if (getppid() != parent_pid) _exit(127);
    signal(SIGPIPE, SIG_DFL);
    int devnull = open("/dev/null", O_RDONLY);
    if (devnull >= 0) {
      dup2(devnull, 0);
      close(devnull);
    }
    dup2(pipefd[1], 1);
    dup2(pipefd[1], 2);
    close(pipefd[0]);
    close(pipefd[1]);
    close(output_fd);
    execv(bwrap, a.items);
    _exit(127);
  }
  setpgid(pid, pid);
  close(pipefd[1]);
  struct SandboxContext *ctx = (struct SandboxContext *)calloc(1, sizeof(struct SandboxContext));
  if (!ctx) {
    g_last_start_error = ENOMEM;
    kill_group(pid);
    int status = 0;
    waitpid(pid, &status, 0);
    close(pipefd[0]);
    close(output_fd);
    argv_free(&a);
    free(program);
    free(command);
    free(workspace);
    free(output_path);
    free(marker_path);
    return -9;
  }
  ctx->active = 1;
  ctx->pid = pid;
  ctx->pipe_read = pipefd[0];
  ctx->output_fd = output_fd;
  ctx->started_ms = now_ms();
  ctx->timeout_ms = timeout_ms > 0 ? timeout_ms : 120000;
  ctx->max_processes = max_processes;
  ctx->max_output_bytes = max_output_bytes > 0 ? max_output_bytes : 1048576;
  if (marker_path[0]) ctx->marker_path = dup_str(marker_path);
  g_slots[slot] = ctx;
  argv_free(&a);
  free(program);
  free(command);
  free(workspace);
  free(output_path);
  free(marker_path);
  return slot + 1;
#endif
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_pid(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return 0;
  return (int32_t)g_slots[slot]->pid;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_poll(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return 0;
  return poll_posix(g_slots[slot]);
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_exit_code(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || slot >= 64 || !g_slots[slot] || !g_slots[slot]->finished) return -1;
  return (int32_t)g_slots[slot]->exit_code;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_last_error(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return 0;
  return (int32_t)g_slots[slot]->last_error;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_terminate(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  struct SandboxContext *ctx = g_slots[slot];
  ctx->cancelled = 1;
  stop_posix_tree(ctx);
  return 0;
}

MOONBIT_FFI_EXPORT int32_t moder_sandbox_cleanup(int32_t handle) {
  int slot = posix_handle_slot(handle);
  if (slot < 0 || slot >= 64 || !g_slots[slot]) return -1;
  return cleanup_posix_slot(slot);
}

#endif
