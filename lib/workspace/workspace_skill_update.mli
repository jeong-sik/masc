(** A Keeper's request to replace the body of an already-published Skill, and
    the answer.

    [keeper_skill_publish] creates; it refuses an existing package
    ([Package_already_exists]) and that refusal stays. This hook is the other
    half of the same editor path: the Keeper names the exact package and the
    content revision it read, and the server calls
    {!Server_skill_editor.save}, which re-reads the current revision under the
    path lock and refuses a stale expectation before writing a byte. *)

(** Where the Keeper saw the corrected text work: Memory fact ids, turn
    references, tool call references. Same shape as publish. *)
type evidence = Workspace_skill_publish.evidence

type evidence_error = Workspace_skill_publish.evidence_error =
  | Evidence_empty
  | Evidence_blank_entry of { index : int }

val evidence_of_list : string list -> (evidence, evidence_error) result
val evidence_to_list : evidence -> string list
val evidence_error_to_string : evidence_error -> string

type request =
  { actor : string  (** The editing Keeper's name, written to the audit row. *)
  ; reference : Skill_reference.t
    (** The exact package plus the content revision the Keeper read. The
        editor compares this revision with the file under its lock. *)
  ; source_text : string  (** The whole replacement [SKILL.md]. *)
  ; evidence : evidence
  }

(** What the audit call observed, not a durable receipt. *)
type audit_observation = Workspace_skill_publish.audit_observation =
  | Audit_call_returned
  | Audit_unconfirmed

type skill_kind =
  | Instruction_skill_kind

val skill_kind_to_string : skill_kind -> string

type update_outcome =
  | Updated_and_published of
      { reference : Skill_reference.t
      ; snapshot_revision : string
      ; kind : skill_kind
      ; diagnostics : string list
      }
      (** The file was written and the catalog republished. *)
  | Unchanged of
      { reference : Skill_reference.t
      ; snapshot_revision : string
      ; kind : skill_kind
      ; diagnostics : string list
      }
      (** The replacement was byte-identical to the file already on disk. No
          write happened. *)
  | Updated_but_unpublished of
      { reference : Skill_reference.t
      ; reason : string
      ; kind : skill_kind
      ; diagnostics : string list
      }
      (** The file was written, but the catalog snapshot that would make it
          visible was not published. *)

type history_root = Workspace_root | Source_root

(** [path] is relative to [root]. An external source's history stays at
    the source. Neither the receipt nor the tool needs a host path. *)
type previous_body = private
  { content_revision : string
  ; root : history_root
  ; path : string
  }

val previous_body : history_root -> Skill_reference.content_revision -> previous_body
val history_root_to_string : history_root -> string
val previous_fields : previous_body -> (string * Yojson.Safe.t) list

type outcome =
  { update : update_outcome
  ; audit : audit_observation
  ; previous : previous_body option
  }

(** The file as it is now, returned with a stale refusal. The revision is
    never handed out without the text it names, so a retry has to start from
    that text. *)
type current_document =
  { content_revision : string
  ; source_text : string
  }

(** Why the request or the editor refused it. The Keeper tool branches on
    this, never on the editor's [code] string. *)
type refusal_cause =
  | Request_refused
      (** The request itself was refused before anything was written, for
          example a document that does not parse. Corrected arguments may
          succeed. *)
  | Reference_stale
      (** The content revision the Keeper named is no longer the file's
          revision, or the reference no longer resolves. Nothing was written.
          When [current] is set the Keeper redoes the edit on that text. When
          it is not, the file changed outside the published catalog (or an
          earlier write was not published), so a fresh read returns the
          catalog's revision, which the file no longer matches; reading again
          does not clear it and the operator has to republish. *)
  | Source_unavailable
      (** The workspace, catalog snapshot, or the source is not ready, or the
          source is read-only. Nothing was written. *)
  | Write_outcome_unknown
      (** The write began and its result is not known: the file may hold the
          old text or the new text. This is the only refusal after which the
          file can have changed. *)

type error =
  | Not_installed
  | Refused of
      { code : string
      ; message : string
      ; cause : refusal_cause
      ; audit : audit_observation option
      ; current : current_document option
      ; previous : previous_body option
        (** The text this request would have replaced, when it was kept before
            the write began. Set on {!Write_outcome_unknown}: the write may
            have committed, so this file is the only record of the old text.
            [None] for every refusal made before a copy was taken. *)
      }

(** A refused edit never reaches the hook. *)
val request_of_parts :
  actor:string ->
  source_id:string ->
  package_id:string ->
  name:string ->
  expected_content_revision:string ->
  source_text:string ->
  evidence:string list ->
  (request, string) result

(** The Keeper-writable source a request edits when it names none. Declared in
    config/runtime.toml as [[skills.sources]] id = "project-agents"
    (<base-path>/.agents/skills, read-write). *)
val default_source_id : string

(** The reference a Keeper names: source id, package id, the name inside the
    document, and the revision it read. *)
val reference_of_parts :
  source_id:string ->
  package_id:string ->
  name:string ->
  content_revision:string ->
  (Skill_reference.t, string) result
