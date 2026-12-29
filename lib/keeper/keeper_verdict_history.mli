(** Lookup for a Task verdict whose projected transition predates
    per-post retention. The queue owner serializes projections. *)
val retained_result :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  encode:(Keeper_event_queue_state.transition_receipt ->
          Keeper_event_queue.stimulus -> Yojson.Safe.t) ->
  Keeper_event_queue.stimulus -> (Keeper_event_queue_persistence.retained_verdict, string) result
(** Only a canonical single-source terminal transaction can confirm a
    consumed verdict. Require a complete, stable ledger before returning
    absence. This read never submits work to the shared executor. *)

val finished_result :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  encode:(Keeper_event_queue_state.transition_receipt ->
          Keeper_event_queue.stimulus -> Yojson.Safe.t) ->
  post_id:string -> stimulus_kind:Keeper_reaction_ledger_wire.stimulus_kind ->
  (bool, string) result
(** Whether this Keeper finished or cancelled the event on any retained day. A
    handover to another Keeper finishes nothing. A row that could not be read
    is an error unless another row already proves the finish. *)

val retained_board_result :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  encode:(Keeper_event_queue_state.transition_receipt ->
          Keeper_event_queue.stimulus -> Yojson.Safe.t) ->
  Keeper_event_queue.stimulus -> (Keeper_event_queue_transition_laws.Retained.result, string) result
(** Index canonical Board transitions by opaque candidate and normalized
    admission. A post id alone cannot identify a comment or a judgment. *)
