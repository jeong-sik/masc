(** Private, content-addressed ordinary-memory replay segments. The live
    checkpoint selects a chain, so a published segment from an interrupted
    compaction never becomes evidence on its own. *)

val directory_suffix : string
val directory_for_keepers_dir : keepers_dir:string -> keeper_id:string -> string

val capture
  :  log_path:string
  -> expected_rows_end:int
  -> expected_tail:Librarian_log.line
  -> (Agent_core.Checkpoint_objects.digest option, string) result
(** Copy the live journal at the held append boundary and durably publish one
    segment before replacing it. [Ok None] means the live journal contains an
    undecodable complete line. The ordinary archive still preserves that damage
    and a later checkpoint can start a new replayable segment chain. *)

val read
  :  log_path:string
  -> Agent_core.Checkpoint_objects.digest
  -> (Librarian_formation_row.t list, string) result
(** Load only the verified chain selected by the captured checkpoint, oldest
    first. Every segment is checked against the digest that names it. *)

val read_suffix
  :  log_path:string
  -> max_bytes:int
  -> max_rows:int
  -> predecessor:int
  -> Agent_core.Checkpoint_objects.digest
  -> (Librarian_formation_row.t list, string) result
(** Read verified segments back to the requested predecessor. Both bounds
    apply across all opened segments. Missing history is an error. *)

val decode_log_row : string -> Librarian_log.line option

val previous_segment : Librarian_log.line -> Agent_core.Checkpoint_objects.digest option
(** The link on a live baseline, or [None] when there is no durable predecessor. *)
