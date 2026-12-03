(** Durable admission to a named provider account. Only a committed fresh claim
    authorizes one physical POST. Seeing a receipt, including after reconnect,
    never authorizes sending. The authority has no timeout for an outstanding
    call. A trusted sender must retain its settlement key and confirm completion
    from the upstream protocol. *)

module Account = Llm_provider.Provider_config.Admission_account
module Digest = Agent_core_sha256

type id
val id_of_string : string -> (id, string) result
val id_to_string : id -> string

type settlement_key
val settlement_key_of_string : string -> (settlement_key, string) result
val key_commitment : settlement_key -> Digest.t
(** SHA-256 over the 64 lowercase hex ASCII characters of a random 32-byte key. *)

type binding = {
  call_id : id;
  account : Account.t;
  request_sha256 : Digest.t;
  key_sha256 : Digest.t;
}
type state = Outstanding | Confirmed of Digest.t
type receipt = { call_id : id; account : Account.t; request_sha256 : Digest.t; state : state }
type admission = Send_once of receipt | Existing of receipt | At_capacity
type sender = Operator of Authz_types.User_id.t | Service of Authz_types.Service_id.t

type error =
  | Wrong_authority
  | Unknown_account
  | Not_delegated
  | Binding_conflict
  | Call_not_found
  | Invalid_settlement_key
  | Conflicting_terminal
  | Store_unavailable of string

val provision : root:string -> (id, error) result
(** Create a new ledger and commit witness, or read the identity of a matching
    pair. Every mutation changes the revision in both files atomically.
    Replacing one with an older copy fences the authority. Recovery from a
    rollback of both files requires external reconciliation before resuming. *)

val set_delegation :
  root:string -> authority:id -> capacity:(Account.t -> int option) ->
  account:Account.t -> service:Authz_types.Service_id.t -> permitted:bool -> (unit, error) result
(** The local operator delegates one named account to an existing MASC service
    identity. Revocation blocks fresh grants and preserves prior receipts. *)

val claim :
  root:string -> authority:id -> sender:sender -> capacity:(Account.t -> int option) ->
  binding -> (admission, error) result
(** [capacity] reads the authority's current published configuration inside
    the writer transaction, only for a new call. Receipt lookup precedes it. *)

val inspect :
  root:string -> authority:id -> sender:sender -> call_id:id -> (receipt, error) result

type held = { id : id; owner : string; input : Digest.t }
val outstanding : root:string -> authority:id -> account:Account.t -> (held list, error) result
(** Operator inventory for recovering unsettled calls. It includes removed
    accounts and exposes the sender identity and request digest only. *)

val settle :
  root:string -> authority:id -> sender:sender -> call_id:id -> key:settlement_key ->
  terminal:Digest.t -> (receipt, error) result
(** Identical confirmed evidence can be replayed. An unknown outcome leaves
    the call outstanding, including across process or authority restarts. *)
