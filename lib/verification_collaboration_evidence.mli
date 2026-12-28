(** Referenced collaboration sources for a standalone reviewer. The Task
    principal is the actual producer, including non-Keeper producers. Goal
    authority covers shared records in the active workspace, not private Direct
    discussions. Direct target readership cannot be reconstructed from mutable
    post text; only the author can expose a Direct post through Task review. *)
type authority = Task_producer of string | Goal_workspace

type error =
  | Invalid_request of string
  | Access_denied of string
  | Source_unavailable of string
  | Storage_failed of string

val error_to_string : error -> string

type capture_error = { source_reference : string option; cause : error }
(** A submitted reference names the individual read that failed. A failed
    shared observation, such as the primary Task backlog, has no such id. *)

val capture_error_to_string : capture_error -> string

(** The arguments that select one page of a submitted Board thread. The cursor
    of such a page carries them as [select]; the review's Board schema names
    the same members. *)
val comment_argument_names : string list
(** Large responses are bounded JSON-text pages. The caller follows next_cursor
    with the same source id and concatenates content to recover the exact
    structured source. Each cursor pins SHA-256 and UTF-8 byte offset; every page
    uses only the immutable submitted bytes and refuses mismatched cursors. The
    cursor of a Board thread also carries the comment arguments that selected
    its page, so a continuation needs no other argument: the same arguments may
    be repeated, and a different selection beside the cursor is an invalid
    request rather than a changed source. *)
val capture : config:Workspace.config -> authority:authority -> references:string list ->
  (Workspace_verification_store.submitted_evidence_item list, capture_error) result
(** Capture explicit collaboration references before the submission commits.
    All Task references in one capture use the same strict primary backlog
    observation. Captured items carry the whole source and its ownership, with
    bytes that are not UTF-8 replaced as the stores replace them; reads never
    consult live Board or Task state. *)
val board_image_reference :
  string -> (string * string * Agent_core_sha256.t) option

val capture_goal :
  config:Workspace.config -> request_id:string -> references:string list ->
  (Workspace_verification_store.submitted_evidence_item list, capture_error) result
(** Capture shared Board and Task records and explicitly selected Board images.
    Image bodies are filed under [request_id] after checking their Board membership
    and attachment access. *)

val goal_image_media_type :
  format:Workspace_verification_store.binary_format -> string -> string option
(** Only a complete Goal image matching its filed format has a media type
    for delivery. Uses the same image reader as submission. *)

val read_board : submitted_evidence:Workspace_verification_store.submitted_evidence_item list -> args:Yojson.Safe.t ->
  (Yojson.Safe.t, error) result
val read_task : submitted_evidence:Workspace_verification_store.submitted_evidence_item list -> args:Yojson.Safe.t ->
  (Yojson.Safe.t, error) result
(** [task_ids] must name exactly one explicitly submitted [task:<id>]. Capture
    uses the strict primary backlog and retains its revision, last update and
    full canonical Task row. Read never consults the current backlog. The row
    describes committed state, including completion time and notes; it is not
    a complete approval history or evidence of external acceptance. A Done row
    does not have typed verifier/verification-id fields; its notes remain
    attributed Task content, not a reconstructed approval certificate. Shared
    Task records are available to both Task and Goal review authority. *)
