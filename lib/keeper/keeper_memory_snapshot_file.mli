(** Reading a Memory OS snapshot through its regular-file descriptor.
    An absent entry and an unreadable binding have different meanings for
    boot, explicit writes, and the combined growth budget. *)

type absence = Absent | Appeared_regular

val check_directory : string -> (unit, string) result
(** Allow missing directory components above the file when the nearest
    existing ancestor resolves to a directory. A dangling link fails. *)

val confirm_absence : string -> (absence, string) result
(** After ENOENT, inspect the entry without following the leaf. An entry
    created by a concurrent writer requires a new read. *)

val read : string -> (string option, string) result
(** A fresh tree may have no snapshot. Bounded retries for an entry that
    appeared after a miss never turn an unresolved race into absence. *)

val read_locked : string -> (string option, string) result
(** Fallback after unstable optimistic samples. Lock acquisition and I/O
    failures are read errors. Cancellation propagates. *)

val preflight : string -> (string option, string) result
(** Boot checks a directory already discovered by enumeration. Its
    disappearance is an error. This probe does not create a lock file. *)
