(** Docker CLI termination and in-container command termination. *)

type t

val prepare : exits:(int * 'a) list -> string list -> (t, string) result
(** Keep zero-only reads direct. If nonzero exits carry results, request
    an explicit guest status, with every caller argument passed positionally.
    Refuse argument bytes Docker cannot forward exactly. For framed reads,
    supply a path such as [./-program] if an executable name starts with [-].
    [126], [127] and statuses greater than [128] cannot be admitted as
    results because a shell also reports them for execution failure or
    signal termination. *)

val argv : t -> string list
(** The command suffix inside the container, before any Docker arguments. *)

val observe :
  t -> status:Unix.process_status -> stderr:string ->
  (Unix.process_status * string, string) result
(** Return the guest status and only its diagnostic bytes. The Docker
    transport must succeed and deliver a final record for a wrapped read.
    No stdout, stderr or command arguments enter the error. *)
