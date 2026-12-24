(** Workspace message documents and the earlier durable commit of an
    addressed message. Readers agree on which outbox entries can be replayed.
    Inspection alone neither wakes a Keeper nor moves an invalid entry. *)

open Workspace_utils_backend_setup

type decode_error = Malformed of string | Incompatible of string

val decode : context:string -> string -> (Masc_domain.message, decode_error) result
(** Reject repaired text and repeated top-level fields. The same bytes
    must identify the message, its age and its delivery obligation. *)

val read : config -> string -> (string option, string) result
(** Read from the selected store. Only absence yields [Ok None]. *)

val committed_request : string -> string option
(** The final request identifier in a committed filename. Sender names
    may contain underscores. *)

val committed_names :
  config -> string list -> (string -> string String_assoc.occurrence, string) result
(** Index only the requested identities in one pass over the selected
    store. The empty set needs no listing. A repeated request never elects
    one of its rows. Read the selected document again before using it. *)

val routing_for_delivery : Masc_domain.message -> Masc_domain.broadcast_routing
(** Legacy producer-stamped text predates explicit alias routing. *)

val outbox_dirname : string
val with_delivery_lock : config -> unavailable:(string -> 'a) -> (unit -> 'a) -> 'a
(** Serialize addressed submissions and recovery per workspace. Memory
    writers publish local mirrors under the same process and file locks.
    Lock acquisition errors take [unavailable] without running the body. *)

val confirm_fresh_request : config -> request_id:string -> (unit, string) result
(** Under the publication lock, a Memory miss alone cannot authorize a new
    producer request. An existing disk claim must remain with its store. *)

val with_delivery_mutex : config -> (unit -> 'a) -> 'a
(** Local admission for retention, which independently checks the marker
    and the identity and bytes of the old document before removal. *)

val restore_receipt :
  config -> Masc_domain.message -> Yojson.Safe.t ->
  (Masc_domain.message * Workspace_utils_ops.write_json_commit, string) result
(** Under the delivery lock, restore the missing receipt from its marker.
    Return the actual receipt, which may have bound an exact target on disk
    before the marker advanced. A competing claim prevents recovery. *)

val filename : string -> string
val file : config -> string -> string

type rejection =
  | Malformed_filename
  | Malformed_json
  | Invalid_current_schema
  | Request_identity_mismatch

type entry = (Masc_domain.message, rejection * string) result

val message_file : config -> Masc_domain.message -> string

val bind_exact :
  config -> recipient:Keeper_id.Keeper_name.t -> source:[ `Marker | `Receipt ] ->
  Masc_domain.message -> (Masc_domain.message, string) result
(** Bind a matching legacy retry under the delivery lock. Confirm the
    committed receipt before advancing its marker. An interrupted pair
    must complete this transition before Keeper intake. *)

val restore_marker :
  config -> Masc_domain.message -> (Workspace_utils.write_json_commit, string) result
(** Recreate a missing marker from a unique pending receipt with a known
    Keeper. Never infer a prior assignment from today's alias registry. *)

val pending_owner :
  config -> request_id:string ->
  (Masc_domain.message * [ `Assigned of Keeper_id.Keeper_name.t
                         | `Assign of (Keeper_id.Keeper_name.t -> (unit, string) result) ],
   string) result
(** Under the delivery lock, bind a text request before intake. The marker
    owns the decision. The committed message records the same owner so that
    terminal retries and conditional cleanup outlive marker retirement. *)

val receipt_owner :
  config -> request_id:string -> seq:int -> from_agent:string ->
  (Keeper_id.Keeper_name.t option, string) result

val settle :
  config -> Masc_domain.message -> Masc_domain.message_mention_delivery ->
  (Workspace_utils.write_json_commit, string) result
(** Transition the observed pending row while preserving its addressing evidence. *)

val confirm_assignment : config -> Masc_domain.message -> (unit, string) result
(** A pending owner can precede the receipt update. A settled message
    and its marker must agree about the assignment. *)

val read_outbox_document :
  config -> request_id:string -> ((Masc_domain.message * Yojson.Safe.t) option, string) result
(** Keep the actual envelope, including the resolved owner, when rebuilding
    a missing committed receipt from a validated marker. *)

val read_outbox : config -> request_id:string -> (Masc_domain.message option, string) result
(** Use the identical filename, schema and sequence checks for a retry. *)

val fold_outbox :
  config -> init:'a ->
  f:('a -> name:string -> raw:string -> entry -> ('a, string) result) ->
  ('a, string) result
(** Visit every visible marker in listing order. A marker that cannot be
    read fails the observation. Invalid bytes are given to the caller for
    quarantine by the delivery process. *)

val reserved_sequence : config -> (int, string) result
(** Highest sequence already accepted by the outbox, including any
    surviving local markers in Memory mode as a number floor only. Read this before
    scanning completed messages as delivery can turn a marker into a row. *)

val capture_suffix : string

val with_messages :
  config -> root:string ->
  ((string -> (string * (unit -> bool)) option) -> 'a) -> 'a
(** Read a committed message from the selected store, together with its
    conditional removal. The callback owns the directory handle. A removal
    must be used inside that callback and only after an expiry decision. *)

val remove_quarantined : config -> name:string -> raw:string -> (unit, string) result
(** Remove the literal leaf only if the quarantine evidence matches. *)

val same_submission : marker:Masc_domain.message -> committed:Masc_domain.message -> bool
(** Only a pending legacy row with no recorded addressing mode or sender
    origin can gain an exact route on retry. An addressed submission
    can be accepted or rejected, never converted to a passive message. *)

val remove_settled : config -> Masc_domain.message -> (unit, string) result
(** A settled receipt can retire only its own marker. *)
