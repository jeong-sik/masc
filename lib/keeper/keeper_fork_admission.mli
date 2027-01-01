(** The Keeper Owner is the sole writer of the routing decision. A
    candidate is made from the authenticated connector envelope. Replays
    do not require today's policy to match the policy at first intake. *)
type offer

val offer :
  runner:Keeper_fork_runner.t -> current:(unit -> bool) ->
  meta:Keeper_meta_contract.keeper_meta -> route:string ->
  address:Keeper_fork_dialogue.address -> source:Yojson.Safe.t -> message:string ->
  (offer, string) result

type state = Queued | Running | Delivered | Failed | Cancelled | Unconfirmed
type receipt = { id:string; state:state; existing:bool }
type decision =
  | Queue
  | Existing of Keeper_chat_operation.t
  | Start of offer
  | Reuse of receipt
  | Journal_fault of string

type request = Turn_only | Native of offer option
(** A native retry can still ask for its original receipt without a new
    offer. A turn-only producer can only replay an ordinary operation. *)

type observation
(** The original records for this operation and, only for a new offer,
    the presence of an earlier ordinary message in the conversation. *)

val observe :
  base_path:string -> keeper:string -> busy:bool -> request:request ->
  operation_id:Keeper_operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t ->
  Keeper_chat_operation_store.t -> (observation, Keeper_chat_operation_store.error) result
(** Blocking reads on the Owner's store worker. Every producer can name
    an operation already held by a connector. Only an authenticated
    connector can supply an offer. Do not interleave another admission
    before the commit. *)

val decide : observation -> (decision, Keeper_chat_operation_store.error) result
(** Pure. A new message can branch only when the Keeper is busy and no
    earlier turn of this conversation waits. A handed-back message is
    ordinary. A journal fault cannot establish absence. *)

val submit :
  base_path:string -> meta:Keeper_meta_contract.keeper_meta option ->
  offer -> (receipt, Keeper_chat_operation_store.error) result
(** Commit on the Owner fiber after checking the same live operator. *)
