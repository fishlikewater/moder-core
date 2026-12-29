#include <stdint.h>

#if !defined(_WIN32)

extern int moder_sandbox_proc_count_failure;

int32_t moder_sandbox_test_force_proc_failure(int32_t enabled) {
  moder_sandbox_proc_count_failure = enabled != 0;
  return 0;
}

#endif
