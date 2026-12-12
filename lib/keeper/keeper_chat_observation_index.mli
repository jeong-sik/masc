(** Immutable observation indexes for one parsed transcript prefix. The store
    owns their lifetime together with its file identity and redaction policy.
    Appending rows preserves older snapshots; no acknowledgement is persisted
    or advanced here. *)
type t

val empty : t
val append : t -> Keeper_chat_types.chat_message list -> t
(** Rows must be in file append order. Historical answers remain indexed even
    when a reader's acknowledgement has moved past them. For [k] new rows and
    [N] retained rows, index updates cost [O(k log(N+k))], excluding row parsing,
    redaction and variable-length content/identity comparisons. *)

val of_messages : Keeper_chat_types.chat_message list -> t
(** Initial index construction costs [O(N log N)] for [N] rows, with the same
    exclusions as {!append}. *)

val contains_direct_user :
  message_id:string -> delivery_key:Keeper_chat_delivery_identity.delivery_key -> t -> bool
(** Whether this exact accepted user row arrived on the Agent surface.
    A context copy may share the delivery key. An unrelated row can have
    the same message ID. Neither establishes a direct intake. *)

val messages : t -> Keeper_chat_types.chat_message list
(** The full transcript in append order; only explicit whole-history readers
    materialize this list. *)

val pending_users : ?ack_id:string -> t -> Keeper_chat_types.chat_message list
(** Unanswered user rows after the first occurrence of [ack_id], in append
    order. Missing/absent acknowledgement means all user rows. Answered turn
    references and delivery keys are checked across the entire prefix. *)

val fleet_candidates_rev : t -> Keeper_chat_types.chat_message list
(** Newest-first user rows without mentions on Agent/Broadcast surfaces.
    Addressed rows remain in the reactive index. The observer applies its lane
    classifier before taking its limit, independently of acknowledgement. *)
