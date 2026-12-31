(** Wire codec of a Keeper's per-account personal Memory: the private read
    [GET /api/v1/keepers/:name/memory/personal] and the exact retraction
    [POST /api/v1/keepers/:name/memory/retractions].

    The rows are private. Nothing this module returns for a refused or failed
    exchange carries a response body: the 500 answer of the read holds the
    store's own error text. Claims, accounts and names are read as strings, so
    a decode error about one of them says its field and JSON kind, not its
    value. *)

open Masc_tui_core

type fact = {
  memory_id : string;
  account_id : string;  (** The Discord user id of [account]. *)
  account_name : string option;
      (** A name the connector has seen; the id stays the identity. *)
  guild_id : string option;
  channel_id : string;
  server_name : string option;
  channel_name : string option;
  claim : string;
  first_seen : float;
  last_seen : float;
  evidence_message_ids : string list;  (** Never empty. *)
}

type inventory =
  | No_snapshot  (** [present: false]: the Keeper has no Memory snapshot. *)
  | Snapshot of { revision : int; facts : fact list }
      (** [facts] keeps the server's order and may be empty. *)

val path : keeper:string -> string

val decode_inventory :
  keeper:string -> Yojson.Safe.t -> (inventory, string) result
(** Reject a missing, unknown or repeated field, an answer that names another
    Keeper, and two rows with one [memory_id]. *)

(** {1 The read} *)

type refusal =
  | Not_authenticated  (** 401 *)
  | Not_permitted  (** 403 *)
  | Rate_limited  (** 429 *)

type read_failure =
  | Refused of refusal
  | Http_status of int
      (** Any other status. 500 is a snapshot the server could not read. *)
  | Unreachable of Health.transport_error
  | Unreadable_answer of string

val read_of_response :
  keeper:string -> status:int -> body:string -> (inventory, read_failure) result
(** Only a [200] body is decoded; every other status keeps its number alone. *)

val graphql_path : string
(** [POST /graphql] endpoint used for {!graphql_query_body} so the server
    responds with [Cache-Control: no-store] and no ETag caching. *)

val graphql_read_key_path : keeper:string -> string
(** Coalescing key path for [Query.keeperPersonalMemory]. *)

val graphql_query_body : keeper:string -> Yojson.Safe.t
(** JSON body of [POST /graphql] for [Query.keeperPersonalMemory]. *)

val read_of_graphql_response :
  keeper:string -> status:int -> body:string -> (inventory, read_failure) result
(** Decodes the [POST /graphql] answer of [Query.keeperPersonalMemory] without
    quoting private row values or server [readError] text in failure strings. *)

(** {1 The retraction} *)

type reason = private string
(** Non-empty and trimmed, which is what the server accepts. *)

val reason_of_input : string -> reason option

type retraction_request = {
  keeper : string;
  plan_id : string;
  memory_id : string;
  reason : reason;
}

val retraction_path : keeper:string -> string

val retraction_body : retraction_request -> Yojson.Safe.t
(** [{plan_id, retractions: [{memory_id, reason}]}] for the one fact. *)

type support_invalidation = {
  invalidated_memory_id : string;
  missing_premise_ids : string list;
}

type retracted = {
  revision : int;
  removed_memory_ids : string list;
  support_invalidations : support_invalidation list;
      (** Facts that left Memory because a premise of theirs did. *)
}

type not_taken =
  | Keeper_not_registered
  | No_writer_in_process
      (** The two [memory_unwritable] codes the server answers when it has no
          Memory writer to give the write to. *)

type unconfirmed =
  | No_answer of Health.transport_error
  | Unexpected_status of int
  | Unreadable_receipt of string
  | Unsettled_write of string
      (** [memory_unwritable] under any other code. A writer that raised, or
          that could not read back its own append, answers this after the line
          may be on disk. The string is the server's code. It is shown, never
          branched on. *)

type recovery =
  | Snapshot_pending of { commit_seq : int; revision : int }
  | Append_unconfirmed

type retraction_outcome =
  | Recovery_required of recovery
  | Retracted of retracted
  | Not_current
      (** The server answered [not_current]: it held no such fact. *)
  | Rejected of int
      (** A status the server answers before the Memory writer is asked. *)
  | Not_taken of not_taken
      (** No Memory writer was given the write, so nothing was written. *)
  | Unconfirmed of unconfirmed
      (** The fact may or may not have been retracted. *)

val retraction_of_response :
  retraction_request -> status:int -> body:string -> retraction_outcome
(** [Retracted] and [Not_current] need a [200] receipt that names this Keeper,
    this [plan_id] and exactly this [memory_id]. A retraction needs a positive
    revision. The distinct removals must be exactly that fact and the distinct
    facts whose supporting premises were lost. The shared endpoint can
    return [working_state_retained] on an ordinary retraction. Validate
    its type when present. It says nothing about the personal fact.
    [Recovery_required]
    needs their exact 503 receipt, the matching effect disposition and,
    for a confirmed retraction, the journal sequence and revision. *)
