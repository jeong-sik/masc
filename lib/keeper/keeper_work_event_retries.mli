(** The Keeper's own earlier turns for the exact work events in this intake.
    Only the turn log has the event identity and the closing outcome together.
    An outcome is not a receipt for any of that turn's tool calls. *)

type t

val empty : t

val read :
  keepers_dir:string ->
  keeper_name:string ->
  current_turn:Ids.Turn_ref.t ->
  max_turns:int ->
  Keeper_event_queue.stimulus list ->
  t
(** One reverse scan for the entire batch, limited to [max_turns] closed
    turns on the current trace since history was last discarded. No scan when
    the feature is off or the intake contains no Patchbay event. The
    current turn is excluded by identity, independently of wall time. *)

type attempt = { number : int; outcome : Keeper_turn_log.outcome }
type evidence = { attempts : attempt list; read_incomplete : bool }

val for_post : t -> post_id:string -> evidence option
(** Oldest observed first, one entry per turn. [None] means no evidence
    to include in the prompt. A read failure is reported only for admitted
    events, with any more recent attempts already seen. *)
