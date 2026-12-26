(** Which boot of which kernel this process runs under. *)

val id : unit -> string option
(** The id the running kernel gave its boot: Darwin's [kern.bootsessionuuid],
    or Linux's [/proc/sys/kernel/random/boot_id]. Processes that read one id
    share one kernel, and so its table of file locks. A computer that was
    started again, a virtual machine and another host each read another id.
    [None] when the platform names none. It starts no process. *)
