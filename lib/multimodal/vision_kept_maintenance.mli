(** #39331 milestone B: the {!Reference_sweep} of the kept vision store root.

    The kept root has no size cap on purpose: handles that checkpoints, turn
    records and the durable record point at must not be evicted by a size
    rule. What can go is a kept file nothing references any more. *)

type error = Reference_sweep.error
type report = Reference_sweep.report

val error_to_string : error -> string

val run : consumer_paths:string list -> dir:string -> (report, error) result
(** Sweep the kept vision store at [dir], whose entries are named by their
    digest. [consumer_paths] are the files and trees the reference scan reads
    (the same value [Vision_artifact_reference.is_referenced] takes). Absent
    [dir] is an empty report, not an error: a Keeper with no vision store has
    nothing to sweep. *)
