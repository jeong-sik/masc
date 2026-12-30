(** Durable append-only JSONL storage for shared block-based artifact drafts
    ([<base_path>/.masc/artifact_drafts/<artifact_id>.json], schema
    [masc.artifact_draft.v3], RFC workspace-documents-are-written-together
    §4.2–§4.4 & §4.8). *)

val dirname : string
(** Directory name directly below [<base_path>/.masc]: ["artifact_drafts"]. *)

val is_known_keeper : base_path:string -> Keeper_id.Keeper_name.t -> bool
(** Default Keeper existence predicate checking live registration and on-disk
    Keeper config/runtime declarations. *)

type store_unavailable =
  | Fs_read of Fs_compat.owned_regular_file_read_error
  | Journal_admission of
      { role : Fs_compat.owned_private_jsonl_role
      ; error : Fs_compat.owned_regular_file_read_error
      }
  | Journal_tx of Fs_compat.private_jsonl_transaction_error
  | Attachment_read of Attachment_store.get_error
  | Journal_undecodable of string
      (** The journal exists but does not decode as this build's draft schema
          (for example a pre-v3 draft). Retrying does not change it. The
          reason is logged and stays out of public replies. *)
  | Store_io of string

val store_unavailable_to_string : store_unavailable -> string
(** Operator-facing message. Journal admission errors keep their path and
    ownership details in the typed cause. *)

type open_error =
  | Open_invalid of string
  | Html_publication
  | Open_publication_moved of { latest : int }
  | Unsupported_markdown of
      { line : int
      ; structure : Draft_block_markdown.unsupported_structure
      }
  | Open_parse_error of Draft_block_markdown.parse_error
  | Open_artifact_error of Published_artifact_store.error
  | Open_unavailable of store_unavailable
  | Open_commit_uncertain

val open_error_message : open_error -> string

type read_error =
  | Read_invalid of string
  | Read_missing
  | Read_generation_changed of Artifact_draft.target
  | Read_unavailable of store_unavailable

val read_error_message : read_error -> string

type thread_view =
  { thread : Artifact_discussion.thread
  ; anchor_state : Artifact_discussion.anchor_state
  }

type full_view =
  { draft : Artifact_draft.t
  ; blocks : Artifact_draft.block list
      (** All blocks by default, or the requested subset in document order when
          [?blocks] is passed to {!read}. *)
  ; content : string
  ; threads : thread_view list
  }

type delta_view =
  { target : Artifact_draft.target
  ; base_publication : int
  ; base_sha256 : Agent_core_sha256.t
  ; delta : Artifact_draft.delta
  ; threads : thread_view list
  ; exports : Artifact_draft.export_record list
  }

type read_view =
  | Full of full_view
  | Delta of delta_view

type discuss_error =
  | Discuss_invalid of string
  | Discuss_missing
  | Discuss_generation_changed of Artifact_draft.target
  | Discuss_conflict of string
  | Discuss_proposal_parse_error of Draft_block_markdown.parse_error
  | Discuss_anchor_unavailable of Artifact_discussion.anchor_state
  | Discuss_unavailable of store_unavailable
  | Discuss_commit_uncertain

val discuss_error_message : discuss_error -> string

type discuss_result =
  { view : full_view
  ; event : Artifact_discussion.event
  ; replayed : bool
  }

type mention_delivery_unavailable =
  | Broadcast_error of Workspace_broadcast.broadcast_error
  | Lookup_failed of string

type mention_delivery_status =
  | Delivered of Workspace_broadcast.mention_delivery
  | Delivery_not_recorded
  | Delivery_status_unavailable of mention_delivery_unavailable

val mention_delivery_status_to_json : mention_delivery_status -> Yojson.Safe.t

val format_comment_mention_body :
  artifact_id:string ->
  thread_id:string ->
  block_id:Draft_block.Block_id.t ->
  body_text:string ->
  string
(** Deterministic server-formatted [Fleet_conversation] body carrying
    [artifact_id], [thread_id], [block_id], and the comment/reply text. Used
    identically by {!dispatch_discussion_mentions} and {!lookup_mention_statuses}
    so {!Workspace_broadcast.find_broadcast} always matches the persisted row. *)

val dispatch_discussion_mentions :
  config:Workspace.config ->
  artifact_id:string ->
  threads:thread_view list ->
  event:Artifact_discussion.event ->
  (Artifact_discussion.mention_receipt * mention_delivery_status) list
(** Deliver each recorded mention receipt of [event] to its typed Keeper
    recipient via {!Workspace_broadcast.broadcast_to_keepers}. Never discards a
    committed discussion event when delivery fails or is rejected. *)

val lookup_mention_statuses :
  config:Workspace.config ->
  artifact_id:string ->
  threads:thread_view list ->
  (string * Yojson.Safe.t) list
(** Project persisted mention delivery status per [request_id] via
    {!Workspace_broadcast.find_broadcast}, keeping [Delivery_not_recorded] and
    [Delivery_status_unavailable] distinct from delivered states. *)

type publish_result =
  | Published of
      { publication : Published_artifact.revision
      ; draft : Artifact_draft.t
      ; already_current : bool
      }
  | Publication_moved of { latest : int }
  | Base_uncertain of { publication : int }
  | Publish_invalid of string
  | Publish_missing
  | Publish_generation_changed of Artifact_draft.target
  | Publish_artifact_error of Published_artifact_store.error
  | Publish_unavailable of store_unavailable

val open_draft :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  base_path:string ->
  actor:string ->
  artifact_id:string ->
  revision:int ->
  unit ->
  (full_view, open_error) result
(** Open (or return the existing) shared draft for a published Markdown
    artifact. Rejects HTML publications with {!Html_publication}, non-latest
    revisions on initial draft creation with {!Open_publication_moved} without
    writing any draft file, and unsupported Markdown structures with
    {!Unsupported_markdown}. *)

val read :
  ?require_generation:string ->
  ?since_generation:string ->
  ?since:int ->
  ?blocks:Draft_block.Block_id.t list ->
  base_path:string ->
  artifact_id:string ->
  unit ->
  (read_view, read_error) result
(** Read a shared draft.
    - When [require_generation] is set and does not match the current draft
      generation, returns [Error (Read_generation_changed current_target)].
    - When [since] is set and [since_generation] matches the current generation
      (or is omitted) and [since] is within [[0, rev]], returns [Delta _]
      carrying [changed_blocks], [deleted_blocks], [block_order], and threads.
      Otherwise falls back to [Full _]. *)

val save :
  ?actor_is_keeper:bool ->
  base_path:string ->
  actor:string ->
  Artifact_draft.save ->
  Artifact_draft.save_result
(** Validate, 3-way merge, verify and promote referenced attachments to
    durable retention, and atomically append a save batch. *)

val discuss :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  ?actor_is_keeper:bool ->
  base_path:string ->
  actor:string ->
  target:Artifact_draft.target ->
  Artifact_discussion.request ->
  (discuss_result, discuss_error) result
(** Apply a discussion command. [Comment] requires an [Anchored _] quote;
    [Accept] applies the proposal, verifies and promotes any referenced
    attachments to durable retention under [actor]/[actor_is_keeper], and
    commits the updated block and discussion event in one JSONL append only
    when the anchor resolves to [Anchored _]. *)

val publish :
  base_path:string ->
  actor:string ->
  target:Artifact_draft.target ->
  draft_revision:int ->
  ?recover_publication:int ->
  ?title:string ->
  ?summary:string ->
  ?task_id:Published_artifact.link_update ->
  ?goal_id:Published_artifact.link_update ->
  unit ->
  publish_result
(** Publish the exact rendered Markdown of [draft_revision] as the next
    revision of [target.artifact_id] and append a [Published] entry to the
    draft. Returns [Publication_moved] when an external publication advanced
    past [base_publication], and [Base_uncertain] if publication succeeded but
    recording [Published] in the draft failed. With [recover_publication] the
    caller can record the exact existing publication or confirm its base.
    Recovery cannot create a new revision. It checks the latest publication,
    rendered snapshot and supplied metadata before touching the draft.
    An external publication one past the base with
    this same body is [Publication_moved] only when the call names a title,
    summary or link it does not have; a call that names none adopts it as the
    draft's base. *)

type export_result =
  | Exported of
      { target : Artifact_draft.target
      ; format : Export_format.t
      ; draft_revision : int
      ; attachment : Attachment_store.meta
      ; record : Artifact_draft.export_record
      ; exports : Artifact_draft.export_record list
      }
  | No_table
  | Unsupported_hwpx_export of { reason : string }
  | Export_invalid of string
  | Export_missing
  | Export_generation_changed of Artifact_draft.target
  | Export_refused of Document_renderer.refusal
  | Export_unavailable of Document_renderer.unavailable
  | Export_store_unavailable of store_unavailable

val export_draft :
  ?runner:Document_renderer.runner ->
  ?expected_generation:string ->
  ?draft_revision:int ->
  base_path:string ->
  actor:string ->
  artifact_id:string ->
  format:Export_format.t ->
  unit ->
  export_result
(** Export a shared draft snapshot (current revision by default, or an explicit
    [draft_revision] in [[0, rev]]) into a downloadable {!Export_format.t}
    attachment via {!Document_renderer.export_document}.

    Runs pure host pre-checks before invoking the isolated container:
    - [Xlsx] with zero [Table] blocks returns [No_table].
    - [Hwpx] with empty blocks or unsupported image formats (WebP/GIF) returns
      [Unsupported_hwpx_export] rather than dropping content silently.

    Verified output bytes are stored as a new [Durable] attachment and recorded
    in the draft JSONL ledger via [Exported], triggering SSE invalidation.
    The result names the exact draft generation used by the renderer and
    rechecked at append time, even when the caller omitted a precondition. *)

val validate_all_files :
  base_path:string -> ((string * (unit, string) result) list, string) result
(** Read-only preflight scan for {!Keeper_durable_store}: decodes every
    [*.json] draft journal under [<base_path>/.masc/artifact_drafts/] with the
    production v3 decoder and verifies filename-to-artifact-id identity. *)

module For_testing : sig
  val save_with_body_limit :
    max_bytes:int -> base_path:string -> actor:string -> Artifact_draft.save ->
    Artifact_draft.save_result
  (** Exercise the normal save path with a small rendered-body limit. *)

  val publish_with_draft_append_hook :
    after_publish:(unit -> (unit, string) result) ->
    base_path:string ->
    actor:string ->
    target:Artifact_draft.target ->
    draft_revision:int ->
    ?title:string ->
    ?summary:string ->
    ?task_id:Published_artifact.link_update ->
    ?goal_id:Published_artifact.link_update ->
    unit ->
    publish_result
end
