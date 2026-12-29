#include <stdint.h>

#ifdef __APPLE__
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>
extern int moder_sandbox_mac_fail_handshake;
extern int moder_sandbox_mac_force_deferred_reap;
extern int moder_sandbox_mac_deferred_pid;
#endif

int32_t moder_sandbox_test_force_handshake_failure(int32_t enabled) {
#ifdef __APPLE__
  __atomic_store_n(&moder_sandbox_mac_fail_handshake, enabled, __ATOMIC_RELEASE);
#else
  (void)enabled;
#endif
  return 0;
}

int32_t moder_sandbox_test_force_deferred_reap(int32_t enabled) {
#ifdef __APPLE__
  __atomic_store_n(&moder_sandbox_mac_deferred_pid, 0, __ATOMIC_RELEASE);
  __atomic_store_n(&moder_sandbox_mac_force_deferred_reap, enabled, __ATOMIC_RELEASE);
#else
  (void)enabled;
#endif
  return 0;
}

int32_t moder_sandbox_test_deferred_pid(void) {
#ifdef __APPLE__
  return __atomic_load_n(&moder_sandbox_mac_deferred_pid, __ATOMIC_ACQUIRE);
#else
  return 0;
#endif
}

int32_t moder_sandbox_test_open_inherited_fd(void) {
#ifdef __APPLE__
  int fd = open("/private/etc/hosts", O_RDONLY | O_CLOEXEC);
  if (fd < 0) return -1;
  int high = fcntl(fd, F_DUPFD, 100);
  close(fd);
  return high;
#else
  return -1;
#endif
}

int32_t moder_sandbox_test_close_inherited_fd(int32_t fd) {
#ifdef __APPLE__
  return close(fd);
#else
  (void)fd;
  return -1;
#endif
}

int32_t moder_sandbox_test_pid_alive(int32_t pid) {
#ifdef __APPLE__
  if (pid <= 0) return 0;
  return kill((pid_t)pid, 0) == 0 || errno != ESRCH;
#else
  (void)pid;
  return 0;
#endif
}

#if !defined(_WIN32)

extern int moder_sandbox_proc_count_failure;

int32_t moder_sandbox_test_force_proc_failure(int32_t enabled) {
#ifdef __APPLE__
  __atomic_store_n(&moder_sandbox_proc_count_failure, enabled != 0, __ATOMIC_RELEASE);
#else
  moder_sandbox_proc_count_failure = enabled != 0;
#endif
  return 0;
}

#endif
