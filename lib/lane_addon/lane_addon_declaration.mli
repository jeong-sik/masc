(** One bounded document owner for HTTP and Keeper configuration editing.
    These blocking filesystem operations run under the runtime's configuration
    serializer and a system-thread boundary. They never start workers.
    Revision conflict exclusion applies to callers sharing that serializer.
    Direct filesystem writers are not participants: the final read detects
    already-visible edits, but cannot make replacement or removal conditional
    on arbitrary concurrent writes after that read. *)
type document = private {
  file_name : string; source_path : string; source_text : string;
  source_revision : Agent_core_sha256.t; desired_revision : string option;
  enabled : bool option;
  run_id : string option; binding : Yojson.Safe.t option;
  (** Whether the declaration is enabled, its run, and its binding as the
      loader read them from [source_text], so a reader of the document knows
      what the file declares without a TOML grammar of its own
      (docs/guides/lane-declaration-editor.md). All three are [None] when the
      loader refuses the text, which is when [desired_revision] is [None]. *)
  storage_private : bool;
  (** The current manifest opts in to shared storage. Independent of the
      declaration text revision and used only by host authorization. *)
  messages : string list;
  installation_id : string option;
  (** Installation named by this exact text, or [None] when it did not load.
      A cached listing can refer to an earlier occupant of the same file. *)
  webhooks : Lane_webhook_config.t list option;
  (** [None] when parsing failed, [Some []] for a file without webhooks.
      The editor summary includes only binding IDs, directions and ports. *)
}
type error_code = Invalid_request | Not_found | Revision_conflict | Invalid_declaration | Io_error
type error = { code : error_code; message : string; current : document option }
type change =
  | Create of { source_text : string }  (** The file must not exist yet. *)
  | Save of { source_text : string; expected_source_revision : Agent_core_sha256.t }
  | Remove of { expected_source_revision : Agent_core_sha256.t }
      (** Deletes the file at exactly that revision, whether or not its text loads. *)
type write_request = private { file_name : string; change : change }
type write_state = Created | Saved | Unchanged | Removed
type durability = Durable | Unconfirmed of string
type receipt = private {
  document : document;
  (** What the file holds now, or held until it was [Removed]. *)
  state : write_state; durability : durability;
}

val read_request : ?operator_directory:string -> Yojson.Safe.t -> (string, error) result
(** Return the exact [source_path]. An operator checking the result of
    a create may instead supply its single direct-child [file_name].
    Only the server supplies [operator_directory]. *)

val write_request : Yojson.Safe.t -> (write_request, error) result

val source_revision_of_text : string -> (Agent_core_sha256.t, string) result
(** The [expected_source_revision] of a save, a removal or a webhook request.
    Text that is not a SHA-256 was never a document's revision, so the request
    is refused with the reason; only the revision of other bytes means that the
    declaration changed. *)

(** [packages] resolves a declaration that names a carried package, and
    [workspace] bounds the manifest of an unmarked one
    ({!Lane_addon_config.load_file}). *)
val read : packages:string -> workspace:string -> directory:string -> source_path:string -> (document, error) result
val write : packages:string -> workspace:string -> directory:string -> write_request -> (receipt, error) result
val log_detach_removal : installation_id:string -> instance_id:string -> unit
(** Record a declaration removed by Detach after its own staged-file check.
    [write] records the changes it publishes itself. *)

val document_to_json : document -> Yojson.Safe.t
val receipt_to_json : ?owner_recheck_required:bool -> ?include_document:bool -> receipt -> Yojson.Safe.t
(** A published write still has a state and a durability result if the ownership
    check fails. Omit its document when read access has not been confirmed. *)
val error_to_json : error -> Yojson.Safe.t

module For_testing : sig
  val write :
    replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
    packages:string -> workspace:string -> directory:string -> write_request -> (receipt, error) result
end
