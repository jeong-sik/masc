(** A cable delivery can be attributed to a turn only by its event id in
    that Keeper's stimuli. No prompt, response, subject or nearby timestamp
    is used for the join. *)
type t =
  | Unobserved
  | Unreadable
  | Running of float
  | Finished of {
      turn_ref : Ids.Turn_ref.t;
      opened_at : float;
      closed_at : float;
      outcome : Keeper_turn_log.outcome;
    }

(** The selected lines and the latest {!Keeper_turn_log_finished.page_size}
    finished turns per recipient. A missing match stays [Unobserved], even
    if the actual event is further back. A Keeper the reader cannot see has
    no turn evidence and no turn log scan. The returned function checks the
    delivery outcome and both parts of the key, including the Keeper. *)
val for_lines :
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  pending:float option Patchbay_passage.Row_map.t ->
  Patchbay_passage.t list ->
  Patchbay_passage.t -> t
