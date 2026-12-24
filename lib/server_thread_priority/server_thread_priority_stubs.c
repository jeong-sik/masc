#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/unixsupport.h>

#ifdef __APPLE__
#include <errno.h>
#include <pthread.h>
#include <pthread/introspection.h>
#include <string.h>

/* xnu osfmk/kern/sched.h: an ordinary thread starts at BASEPRI_DEFAULT (31),
   work a person asked for runs at BASEPRI_USER_INITIATED (37), and the main
   threads of the application in front at BASEPRI_BACKGROUND and
   BASEPRI_FOREGROUND (46, 47). */
#define SERVER_PRIORITY 37

/* Under SCHED_OTHER, the policy a new thread has even when it inherits 37,
   macOS lowers the priority as the thread computes: on a busy host to about
   20. Under SCHED_RR it stays at 37. After about a second of computing without
   a stop macOS reports such a thread as SCHED_OTHER, still at 37. */
static int fix_own_priority(void)
{
  struct sched_param param;
  memset(&param, 0, sizeof param);
  param.sched_priority = SERVER_PRIORITY;
  return pthread_setschedparam(pthread_self(), SCHED_RR, &param);
}

/* Apple's header asks shipping code not to rely on this function. The weak
   declaration lets the program load on a macOS without it; the address is
   then NULL. */
extern pthread_introspection_hook_t
pthread_introspection_hook_install(pthread_introspection_hook_t hook)
  __attribute__((weak_import));

static pthread_introspection_hook_t previous_hook = NULL;

/* Runs on each new thread before its own code. That is the only place that
   sees them all: OCaml starts a domain's backup thread, and Eio its system
   threads, without asking masc. RFC-main-domain-scheduler-latency 7.8 has the
   measurements without it. A thread that macOS runs for libdispatch refuses
   the change and keeps its priority; none of them runs OCaml code. It also
   runs in a forked child, which is raised until it executes a program. */
static void on_thread_event(unsigned int event, pthread_t thread, void *address, size_t size)
{
  if (event == PTHREAD_INTROSPECTION_THREAD_START) (void)fix_own_priority();
  if (previous_hook != NULL) previous_hook(event, thread, address, size);
}

static void install_hook(void)
{
  previous_hook = pthread_introspection_hook_install(on_thread_event);
}

static pthread_once_t hook_once = PTHREAD_ONCE_INIT;
#endif

/* The constructors of [Server_thread_priority.outcome] in declaration order:
   [Not_mac] = 0 and [Raised] = 1 are immediates, [Refused error] is block
   tag 0. */
CAMLprim value masc_server_thread_priority_raise_all(value unit)
{
  CAMLparam1(unit);
#ifdef __APPLE__
  CAMLlocal2(error, refused);
  int code = pthread_introspection_hook_install == NULL ? ENOSYS : fix_own_priority();
  if (code != 0) {
    error = caml_unix_error_of_code(code);
    refused = caml_alloc_small(1, 0);
    Field(refused, 0) = error;
    CAMLreturn(refused);
  }
  pthread_once(&hook_once, install_hook);
  CAMLreturn(Val_int(1));
#else
  CAMLreturn(Val_int(0));
#endif
}
