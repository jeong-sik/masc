(** One bounded document owner for HTTP and Keeper configuration editing.
    These blocking filesystem operations run under the runtime's configuration
    serializer and a system-thread boundary. They never start workers.
    Revision conflict exclusion applies to callers sharing that serializer.
    Direct filesystem writers are not participants: the final read detects
    already-visible edits, but cannot make replacement conditional on arbitrary
    concurrent writes after that read. *)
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
type expectation = Create | Save of Agent_core_sha256.t
type write_request = private { file_name : string; source_text : string; expected : expectation }
type write_state = Created | Saved | Unchanged
type durability = Durable | Unconfirmed of string
type receipt = private { document : document; state : write_state; durability : durability }

val read_request : Yojson.Safe.t -> (string, error) result
val write_request : Yojson.Safe.t -> (write_request, error) result

val source_revision_of_text : string -> (Agent_core_sha256.t, string) result
(** The document revision a webhook request expects. Text that is not a SHA-256
    was never a document's revision, so the request is refused with the reason;
    only the revision of other bytes means the declaration changed. *)

(** [packages] resolves a declaration that names a carried package, and
    [workspace] bounds the manifest of an unmarked one
    ({!Lane_addon_config.load_file}). *)
val read : packages:string -> workspace:string -> directory:string -> source_path:string -> (document, error) result
val write : packages:string -> workspace:string -> directory:string -> write_request -> (receipt, error) result
val document_to_json : document -> Yojson.Safe.t
val receipt_to_json : receipt -> Yojson.Safe.t
val error_to_json : error -> Yojson.Safe.t

module For_testing : sig
  val write :
    replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
    packages:string -> workspace:string -> directory:string -> write_request -> (receipt, error) result
end
