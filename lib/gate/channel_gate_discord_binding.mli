(** Discord bindings: what a row covers, which messages start a turn, what
    happens to the rest, the file the rows live in, and which row answers for
    an incoming message.

    Slack, Telegram and iMessage keep the shared channel-only rows of
    {!Channel_gate_binding_store}; only Discord has targets and a stance. *)

type target =
  | Channel of string  (** A channel, thread or direct message channel id. *)
  | Server of string  (** A guild id: every channel of one Discord server. *)

type unmentioned =
  | Ignore  (** A message that does not start a turn is not recorded. *)
  | Passive
      (** It is recorded as conversation the Keeper was not asked to answer:
          nothing is queued and nothing wakes. *)
  | Wake  (** It is recorded and queued for the Keeper to judge. *)

type stance =
  { trigger : Discord_gateway_state.trigger_policy option
      (** [None] inherits the connector's trigger policy. *)
  ; unmentioned : unmentioned
  }

type row =
  { target : target
  ; keeper_name : string
  ; stance : stance
  }

val default_stance : stance
(** The stance of a new row: inherit the trigger policy and record the rest as
    passive rows. A stored row names its own [unmentioned]. *)

val target_kind : target -> string
(** ["channel"] or ["server"], as stored. *)

val target_id : target -> string

val validate_bind_target : target -> (unit, string) result
(** Require a channel or guild snowflake on creation and replacement. Reads
    and removals can still name any target already in the store. *)

val equal_target : target -> target -> bool
val unmentioned_to_string : unmentioned -> string

val unmentioned_of_string : string -> unmentioned option
(** The stored spelling: ["ignore"], ["passive"] or ["wake"]. *)

val channel_bindings : row list -> Channel_gate_binding_store.binding list
(** The channel rows as the shared binding record. A server row names no
    channel and is left out. *)

val decode :
  Yojson.Safe.t -> (row list, Channel_gate_binding_store.binding_decode_error) result
(** Strict: an array of
    [{"target":{"kind","id"},"keeper_name","trigger"?,"unmentioned"}] with no
    other field, one row per target. *)

val encode : row list -> Yojson.Safe.t
(** Rows ordered by target, so the file does not churn. *)

type matched_by =
  | Exact
  | Parent
  | Server_binding

val matched_by_to_string : matched_by -> string

val resolve :
  row list ->
  channel_id:string ->
  parent_channel_id:string option ->
  guild_id:string option ->
  (row * matched_by) option
(** The channel's own row, else its thread parent's, else its server's. A
    direct message has no guild id, so only a channel row answers for it. *)

val read :
  Channel_gate_binding_store.t ->
  (row list, Channel_gate_binding_store.binding_store_error) result

val bind :
  ?still:(row option -> bool) ->
  Channel_gate_binding_store.t ->
  target:target ->
  keeper_name:string ->
  stance:stance ->
  actor_name:string ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** Create or replace the target's row and append its audit record. [still] is
    asked about the row that is there, as
    {!Channel_gate_binding_store.mutate_document} asks. *)

val unbind :
  Channel_gate_binding_store.t ->
  ?expected_keeper_name:string ->
  target:target ->
  actor_name:string ->
  unit ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** Remove the target's row. [expected_keeper_name] refuses when another
    Keeper owns it. *)
