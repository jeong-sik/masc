(** Exact queue selections observed by one heartbeat intake. The batch retains
    every source envelope and repetition binding without choosing an invocation. *)
type t
val empty : t
val of_selections :
  ?connector_items:(string * Keeper_external_attention.item) list ->
  Keeper_event_queue_state.pending_selection list -> t
(** The exact selections one intake admitted. Backlog that was not admitted is
    observation only; it gains no execution or acknowledgement authority. *)
val selections : t -> Keeper_event_queue_state.pending_selection list
val connector_items : t -> (string * Keeper_external_attention.item) list
(** Original-message rows from this intake. They do not enter the durable
    source batch or reply-route receipts. *)
val stimuli : t -> Keeper_event_queue.stimulus list
val count : t -> int
val first : t -> Keeper_event_queue_state.pending_selection option

val observed_sources_to_yojson : t -> Yojson.Safe.t
(** Diagnostic projection of every exact intake selection, in order:
    canonical stimulus id, payload kind, source snapshot reference, admitted revision and
    optional first-admission clock. No source payload is copied. This records
    observation at turn entry, not provider dispatch, delivery or acknowledgement;
    [validate] may subsequently withdraw a selection. It grants no replay or
    deduplication authority. *)

val validate :
  diagnostic:Keeper_event_queue_state.pending_selection option ->
  standing:
    (Keeper_event_queue_state.pending_selection ->
     (Keeper_event_queue_state.admitted_selection_standing, string) result) ->
  t -> (t * Keeper_event_queue_state.pending_selection list, string) result
(** Validate the exact batch at provider dispatch. A selection another
    transition withdrew after intake leaves the returned batch and is listed
    separately; the rest keep their order. Only when no source was admitted,
    retain the existing diagnostic-selection check. That diagnostic never
    becomes an admitted source and is not returned by [selections]. *)

type turn_input
val for_turn :
  ?on_verification_pending:(unit -> unit) ->
  channel:Keeper_world_observation.keeper_cycle_channel -> t -> turn_input
(** [channel] is the one the cycle was decided on
    ({!Keeper_world_observation.keeper_cycle_decision}). *)

val verification_pending : turn_input -> unit
(** Re-arm the cycle's wake check if verification began after intake. *)

val sources : turn_input -> t
val opening : turn_input -> Keeper_turn_opening.t
(** An input without rows is named by its channel: [Cadence] when the Keeper's
    own schedule decided the cycle, [Woken []] when something it read elsewhere
    did. What started the cycle does not tell the two apart: the boundary can
    fall due while a woken cycle waits for its turn, and a turn that rolled over
    runs on without a sleep. No Fresh/Resume is inferred. *)

val wake : turn_input -> Keeper_registry.wake_reason
(** {!opening} as the registry names it: the rows' payloads, for the
    observation and prompt boundary. *)
