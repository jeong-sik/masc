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

val choose :
  base_path:string -> keeper:string -> offer:offer option ->
  operation_id:Keeper_operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t ->
  Keeper_chat_operation_store.t -> (decision, Keeper_chat_operation_store.error) result
(** Blocking reads of both journals and the ordinary queue. Do not
    interleave any other admission between [choose] and the commit. *)

val submit :
  base_path:string -> meta:Keeper_meta_contract.keeper_meta option ->
  offer -> (receipt, Keeper_chat_operation_store.error) result
(** Commit on the Owner fiber after checking the same live operator. *)

val guard_ordinary :
  base_path:string -> keeper:string -> operation_id:Keeper_operation_id.t ->
  source:Yojson.Safe.t -> (unit, Keeper_chat_operation_store.error) result
(** Non-native callers cannot claim an operation already owned by a fork. *)
