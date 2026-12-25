#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <sys/resource.h>
#ifdef __APPLE__
#include <mach/mach.h>
#endif

/* [Some (priority, policy)] of the calling thread, [None] when the system
   does not tell. The priority is the one the thread was given, not the one
   its computing has lowered it to. */
CAMLprim value masc_test_own_priority(value unit)
{
  CAMLparam1(unit);
#ifdef __APPLE__
  CAMLlocal1(pair);
  thread_extended_info_data_t info;
  mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
  mach_port_t self = mach_thread_self();
  kern_return_t result = thread_info(self, THREAD_EXTENDED_INFO, (thread_info_t)&info, &count);
  mach_port_deallocate(mach_task_self(), self);
  if (result != KERN_SUCCESS) CAMLreturn(Val_none);
  pair = caml_alloc_tuple(2);
  Store_field(pair, 0, Val_int(info.pth_priority));
  Store_field(pair, 1, Val_int(info.pth_policy));
  CAMLreturn(caml_alloc_some(pair));
#else
  CAMLreturn(Val_none);
#endif
}

/* Read without nice(2), which would set the value again. */
CAMLprim value masc_test_own_nice(value unit)
{
  (void)unit;
  return Val_int(getpriority(PRIO_PROCESS, 0));
}
