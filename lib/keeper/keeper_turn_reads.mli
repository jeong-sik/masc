(** What one dispatch reads about the turns before it: where they end on this
    history, and how far Memory has read them.

    Each is read when a candidate first asks, and once for all of them, so
    every candidate starts from the same facts. Both count messages of the
    history the turn was given. *)

type t

val create :
  keeper_name:string ->
  base_path:string ->
  walk_owner:Keeper_walk_owner.walk_owner ->
  input_source:Keeper_request_source.t ->
  first_message:int ->
  ?turn_first_message:int ->
  Agent_core.Types.message list ->
  t
(** [first_message] is the number of the list's first message in the stored
    history. [turn_first_message] is the number of the turn's own first message,
    when the history already holds part of the turn. *)

val boundary : t -> Keeper_carried_front.turn_start
(** The end of the last completed turn. A request with no absorbed point starts
    here (RFC keeper-context-window-in-tokens §13.4), and arguments completed
    before it bind. *)

val this_turn : t -> int option
(** Where this turn began. *)

val continues : t -> Keeper_turn_log_store.continuation

val request_input : t -> Keeper_turn_continuity.request_input
(** The turn's history with how far the Memory writer has read it. A person's
    Keeper, a fork and a patch have no such read end. *)

(** {1 For an official client}

    These lanes cut their own start out of the same history, so they take the
    same facts. *)

val official_client_boundary : t -> Keeper_carried_front.turn_start
(** As {!boundary}. A turn without a session trace does not know where the last
    one ended. That sends the newest atom alone
    ({!Keeper_carried_front.Turn_boundary_unknown}): a short range costs one
    turn of context, and the whole history costs the turn. *)

val official_client_continuity : t -> Keeper_turn_continuity.continuity
