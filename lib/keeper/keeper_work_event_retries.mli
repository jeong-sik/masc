(** The Keeper's own earlier turns for Patchbay events and delegation
    completions in this intake.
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
(** One reverse scan for the entire batch, limited to [max_turns]
    admissions on the current trace since history was last discarded. No scan when
    the feature is off or neither kind of event was admitted. The
    current turn is excluded by identity, independently of wall time. *)

type attempt = { number : int; outcome : Keeper_turn_log.outcome option }
type evidence = { attempts : attempt list; read_incomplete : bool }

val for_post : t -> post_id:string -> evidence option
(** For a Patchbay post. Oldest observed first, one entry per turn. An attempt without a
    matching close has no known outcome. A damaged row leaves newer
    attempts available. A moved or unreadable file can discard the whole
    scan. In both cases [read_incomplete] is set for admitted events only.
    [None] from [for_post] means no evidence to include in the prompt. *)

val for_delegate : t -> Keeper_event_queue.delegate_completion -> evidence option
(** Same evidence for a delegation, matching both the operation and the
    answering Keeper. These are admissions at the asker. They establish
    neither the contents of an earlier reply nor what the asker did with it.
    [None] means no evidence to include in the prompt. *)
