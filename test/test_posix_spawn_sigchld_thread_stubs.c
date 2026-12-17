/* Delivers SIGCHLD to a thread other than the one that runs the Eio scheduler.

   The runtime's C handler only records the signal there, and the scheduler's
   own wait is not interrupted. A signal that lands on the scheduler's thread
   just before it blocks leaves the same state; this reaches it every time. */

#include <pthread.h>
#include <signal.h>
#include <time.h>

#include <caml/fail.h>
#include <caml/mlvalues.h>

static pthread_t sender;

static void *send_after_a_pause(void *unused)
{
  sigset_t sigchld;
  struct timespec pause = { 0, 300 * 1000 * 1000 };
  (void) unused;
  while (nanosleep(&pause, &pause) != 0) ;
  sigemptyset(&sigchld);
  sigaddset(&sigchld, SIGCHLD);
  pthread_sigmask(SIG_UNBLOCK, &sigchld, NULL);
  pthread_kill(pthread_self(), SIGCHLD);
  return NULL;
}

CAMLprim value masc_test_sigchld_on_another_thread_start(value v_unit)
{
  if (pthread_create(&sender, NULL, send_after_a_pause, NULL) != 0)
    caml_failwith("pthread_create");
  return v_unit;
}

CAMLprim value masc_test_sigchld_on_another_thread_join(value v_unit)
{
  pthread_join(sender, NULL);
  return v_unit;
}
