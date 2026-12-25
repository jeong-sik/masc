(** Shared file-backed binding store and audit log for Channel Gate
    connectors. *)

type binding = {
  channel_id : string;
  keeper_name : string;
}

type guild_id_field =
  | Omit
  | Include_empty

type audit_event = {
  timestamp : string;
  action : string;
  channel_id : string;
  keeper_name : string;
  actor_id : string;
  actor_name : string;
  previous_keeper : string;
}

type t

type row_error =
  | Row_not_object
  | Missing_field of string
  | Unexpected_field of string  (** Unknown, or written twice. *)
  | Field_not_object of string
  | Field_not_string of string
  | Blank_field of string
  | Non_canonical_field of { field : string; value : string }
  | Unknown_value of { field : string; value : string }
(** Why one row of an array document is refused. *)

type binding_decode_error =
  | Expected_object
  | Blank_channel_id
  | Non_canonical_channel_id of string
  | Keeper_name_not_string of string
  | Blank_keeper_name of string
  | Non_canonical_keeper_name of {
      channel_id : string;
      keeper_name : string;
    }
  | Duplicate_channel_id of string
  | Expected_array
  | Row_decode_failed of { index : int; error : row_error }
  | Duplicate_target of { kind : string; id : string }

type binding_store_error =
  | Binding_store_io_failed of string
  | Binding_store_decode_failed of {
      path : string;
      error : binding_decode_error;
    }

type audit_append_error =
  | Audit_append_failed of Fs_compat.private_jsonl_append_error
  | Audit_append_failed_with_cleanup of {
      error : Fs_compat.private_jsonl_append_error;
      cleanup_failure : Fs_compat.private_jsonl_operation_failure;
    }
  | Audit_io_failed of string

type refusal =
  | Invalid_binding of string  (** An id or a name in the request. *)
  | Binding_missing
  | Binding_owner_changed
      (** The row belongs to another Keeper than the caller expected. *)

type mutation_error =
  | Mutation_refused of refusal  (** Nothing was written. *)
  | Mutation_superseded  (** The document is not the one [still] asked for. *)
  | Mutation_read_failed of binding_store_error
  | Mutation_write_failed of string
  | Mutation_audit_failed of {
      audit_error : audit_append_error;
      binding_rollback_error : string option;
    }

val create :
  connector_id:string ->
  binding_store_path:(unit -> string) ->
  binding_store_read_path:(unit -> string) ->
  binding_audit_path:(unit -> string) ->
  binding_audit_read_path:(unit -> string) ->
  guild_id_field:guild_id_field ->
  t
(** Every committed binding change, and a failed audit whose rollback also
    failed, calls [Gate_connector_announce.changed ~connector_id]. *)

val normalize_bindings_json :
  Yojson.Safe.t -> (binding list, binding_decode_error) result
val binding_store_error_to_string : binding_store_error -> string
val mutation_error_to_string : mutation_error -> string
val read_bindings_result : t -> (binding list, binding_store_error) result
val bound_channels_result :
  t -> keeper_name:string -> (string list, binding_store_error) result
val find_binding_by_channel_id :
  binding list -> channel_id:string -> binding option
(** [find_binding_by_channel_id bindings ~channel_id] returns the first
    binding whose [channel_id] is equal to [channel_id], or [None] when
    no binding matches.  Compares the ids as given; callers normalize
    beforehand. *)

val binding_json : binding -> Yojson.Safe.t
val audit_event_json : t -> audit_event -> Yojson.Safe.t
val read_document_result :
  t ->
  decode:(Yojson.Safe.t -> ('document, binding_decode_error) result) ->
  empty:'document ->
  ('document, binding_store_error) result
(** Read the store file with a connector's own format. A missing file is
    [empty]. *)

val mutate_document :
  ?still:('document -> bool) ->
  t ->
  decode:(Yojson.Safe.t -> ('document, binding_decode_error) result) ->
  empty:'document ->
  encode:('document -> Yojson.Safe.t) ->
  decide:('document -> ('document * Yojson.Safe.t * 'a, refusal) result) ->
  ('a, mutation_error) result
(** The durable change every store makes: read under the lock, write the
    decided document atomically, append the decided audit row, and restore the
    previous document if the audit append fails. With [still], a document it
    answers [false] for is {!Mutation_superseded}: it is asked under the lock,
    before [decide], and nothing is written. *)

val bind :
  ?still:(binding option -> bool) ->
  t ->
  channel_id:string ->
  keeper_name:string ->
  actor_name:string ->
  (unit, mutation_error) result
(** Trim and validate channel and Keeper names, then atomically replace the
    channel's binding and append its audit record. Validation precedes store
    reads; the channel error precedes the Keeper error. The previous owner and
    wall-clock audit timestamp are observed inside the durable transaction.
    Each store retains its own paths and [guild_id_field] serialization.
    [still] is asked about the channel's row, as {!mutate_document} asks. *)

val unbind :
  t ->
  ?expected_keeper_name:string ->
  channel_id:string ->
  actor_name:string ->
  unit ->
  (unit, mutation_error) result
(** Remove an existing binding and append its audit record in one durable
    transaction. [None] permits any current owner; [Some expected] requires
    an exact owner match without normalizing [expected]. Missing or changed
    bindings refuse without writing a binding or audit record. Only the
    channel name is trimmed; actor identity is retained as supplied. *)

val read_recent_audit : t -> limit:int -> Yojson.Safe.t list
(** Newest-first valid JSON rows, skipping blank and malformed lines. A
    nonpositive limit or a missing path returns no rows. The complete binary
    file, including an unterminated final line, is read under the canonical
    append mutex; parsing then stops after [limit] valid rows outside the
    mutex. Other file errors propagate. *)
