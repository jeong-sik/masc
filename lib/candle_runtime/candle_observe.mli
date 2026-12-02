(** One immutable authoritative view for a whole response. Reading replays recorded
    half-life boundaries without publishing policy, repairing or truncating rows. *)
type t
val read : now:(unit -> float) -> base_path:string -> t

type touched =
  | Every_keeper  (** The half-life moved, so every balance does. *)
  | Keepers of string list  (** Sorted, without duplicates; may be empty. *)

val event_touches : Candle_event.t -> touched
(** Wallets affected by a single ledger fact. *)

val keepers_touched : Candle_event.t list -> touched
(** The Keepers whose balance, equipment or account revision the events
    change: exactly the Keepers whose account revision reads each event. *)
val summary : t -> Candle_observation.t

val decay_basis : t -> (Candle_decay_basis.t, string) result option
(** The ledger folded without the decay to the read time, from the same
    events as {!summary} and {!balance}, folded when asked.
    [None] when Candle is off or disabled. *)
val balance : t -> keeper:string -> string option
val equipment : t -> keeper:string -> (Keeper_portrait_look.equipment, string) result
(** Stable digest of the Keeper's durable paid/purchased/equipped facts,
    historical half-life boundaries, configured half-life, ownership and current
    catalog prices, or of a Disabled reason. Pure wall-clock decay preserves
    this revision; real relevant facts or policy changes invalidate it. Off has
    no account revision. *)
val account_revision : t -> keeper:string -> string option
val account_revision_reader : t -> keeper:string -> string option
(** Precompute keeper-independent policy, supply, catalog, and event encodings
    once for [t] and return a per-keeper revision lookup for multi-keeper
    response projections. *)
val ready_account_revision : events:Candle_event.t list -> policy:Candle_config.policy -> balance:Candle_balance.t -> keeper:string -> string
(** The same durable account identity, for a response derived from one current
    view's events, policy and balance without rereading its policy or ledger.
    The balance supplies canonical ownership; its clock-derived wallet amount
    is deliberately excluded from the revision. *)
val disabled_account_revision : string -> string
(** The same Disabled identity for its exact observed reason. *)
