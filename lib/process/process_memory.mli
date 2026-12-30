(** Current process resident memory, independent of the OCaml heap. *)
type source = Mach_task_info | Proc_statm
type sample = { resident_bytes : int64; source : source }

val resident_set : unit -> (sample, string) result
(** Reads this process's current RSS, never its historical maximum. Linux's
    [/proc/self/statm] is a kernel approximation. Call from a system thread
    when used in an Eio request path. Unsupported systems and failed probes
    return [Error], not a zero measurement. *)

type footprint =
  { charged_bytes : int64  (** What the system charges to this process now. *)
  ; peak_bytes : int64  (** The most it has charged since the process started. *)
  }

val footprint : unit -> (footprint option, string) result
(** The memory macOS charges to this process: [phys_footprint], the count of
    the [footprint] command. Memory the process has freed and the system may
    take back is not in it, while {!resident_set} counts it until it is taken.
    [Ok None] on a system that keeps no such count, Linux included. A failed
    probe is an [Error]. *)
