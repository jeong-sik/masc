(** Block-anchored discussions and replacement proposals for shared artifact
    drafts (RFC workspace-documents-are-written-together §4.3).

    Anchors store [(block, quote, prefix, suffix)] and resolve dynamically
    against the current rendered Markdown source of [block]. Proposals may be
    accepted only when the derived {!anchor_state} is [Anchored _]. *)

type anchor =
  { block : Draft_block.Block_id.t
  ; quote : string
  ; prefix : string
  ; suffix : string
  }

val equal_anchor : anchor -> anchor -> bool

type anchor_state =
  | Anchored of { start : int; stop : int }
      (** Unique match inside the block's rendered Markdown source, with
          UTF-16 code unit indices [[start, stop)]. *)
  | Anchor_lost
  | Anchor_ambiguous of int
  | Block_gone

val equal_anchor_state : anchor_state -> anchor_state -> bool
val resolve_anchor : block_source:string option -> anchor -> anchor_state
val apply_proposal_to_source :
  block_source:string ->
  anchor ->
  proposal:string ->
  (string, anchor_state) result
(** Apply [proposal] in place of [anchor.quote] inside [block_source] iff
    {!resolve_anchor} returns [Anchored _]. Returns [Error state] when the
    anchor is lost or ambiguous. *)

type mention_receipt =
  { keeper : Keeper_id.Keeper_name.t
  ; request_id : string
  }

val equal_mention_receipt : mention_receipt -> mention_receipt -> bool

type command =
  | Comment of
      { anchor : anchor
      ; body : Draft_block.inline
      ; proposal : string option
      }
  | Reply of { thread_id : string; body : Draft_block.inline }
  | Resolve of string
  | Reopen of string
  | Accept of string
  | Reject of string

val equal_command : command -> command -> bool
val mentions_of_command : command -> Keeper_id.Keeper_name.t list

type request =
  { id : string
  ; command : command
  }

type event =
  | Command of
      { request : request
      ; actor : string
      ; at : string
      ; mentions : mention_receipt list
      ; applied_revision : int option
      }
  | Answered of
      { thread_id : string
      ; draft_revision : int
      ; actor : string
      ; at : string
      }

type status = Open | Resolved
type proposal_status = No_proposal | Pending | Accepted | Rejected

type reply =
  { id : string
  ; actor : string
  ; at : string
  ; body : Draft_block.inline
  ; mentions : mention_receipt list
  }

type answer =
  { draft_revision : int
  ; actor : string
  ; at : string
  }

type thread =
  { id : string
  ; anchor : anchor
  ; author : string
  ; created_at : string
  ; body : Draft_block.inline
  ; mentions : mention_receipt list
  ; proposal : string option
  ; proposal_status : proposal_status
  ; applied_revision : int option
  ; status : status
  ; replies : reply list
  ; answers : answer list
  }

val validate_request : request -> (unit, string) result
val check : event list -> actor:string -> request -> (event option, string) result
(** Validate [request] against the existing discussion log.
    Returns [Ok (Some existing)] on idempotent replay by the same [actor] with
    an identical command; returns [Error _] if [request.id] was reused with a
    different command or actor, or if the thread transition is invalid. *)

val check_thread_exists : event list -> string -> (unit, string) result
(** [Ok ()] iff [thread_id] names a thread created in the discussion log. *)

val append_command :
  event list ->
  actor:string ->
  at:string ->
  mentions:mention_receipt list ->
  applied_revision:int option ->
  request ->
  (event list * event, string) result

val append_answered :
  event list ->
  thread_id:string ->
  draft_revision:int ->
  actor:string ->
  at:string ->
  (event list * event, string) result

val threads : event list -> (thread list, string) result
val find_thread : event list -> string -> (thread option, string) result

val anchor_to_json : anchor -> Yojson.Safe.t
val anchor_of_json : Yojson.Safe.t -> (anchor, string) result
val anchor_state_to_json : anchor_state -> Yojson.Safe.t
val mention_receipt_to_json : mention_receipt -> Yojson.Safe.t
val mention_receipt_of_json : Yojson.Safe.t -> (mention_receipt, string) result
val request_to_json : request -> Yojson.Safe.t
val request_of_json : Yojson.Safe.t -> (request, string) result
(** Strict persisted decoder accepting only canonical span arrays for inline
    comment/reply bodies. *)

val request_of_author_json :
  is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  Yojson.Safe.t ->
  (request, string) result
(** Strict authoring decoder accepting either a plain UTF-8 string (parsed once
    with {!Draft_block.parse_inline}) or a canonical span array for [body]. *)

val event_to_json : event -> Yojson.Safe.t
val event_of_json : Yojson.Safe.t -> (event, string) result
val events_to_json : event list -> Yojson.Safe.t
val events_of_json : Yojson.Safe.t -> (event list, string) result

val thread_to_json :
  ?anchor_state:anchor_state ->
  ?mention_statuses:(string * Yojson.Safe.t) list ->
  thread ->
  Yojson.Safe.t
