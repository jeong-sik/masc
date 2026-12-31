(** Board — MASC internal board (Mastodon-style federation ready).

    Type SSOT for the board subsystem. All public types are surfaced
    here; the implementations live in [board_core.ml] / [board.ml] /
    [board_dispatch.ml].

    Design properties (enforced by callers, documented for readers):
    - ID validation (no path traversal; see {!Post_id} / {!Comment_id})
    - TTL optional (0 = permanent, default)
    - Explicit persistence errors
    - Cryptographic IDs (no prediction)
    - Atomic writes (no corruption)
    - Automatic sweeper (no manual cleanup)

    @since 0.5.0 *)

(** {1 Error Types — No Silent Failures} *)

type board_error =
  | Invalid_id of string
  | Post_not_found of string
  | Comment_not_found of string
  | Io_error of string
  | Validation_error of string
  | Already_voted of string
  | Already_exists of string
  | Unauthorized of string
    (** Actor attempted an owner-gated mutation (e.g. editing a post they
        do not own). Distinct from [Validation_error] so callers can map it
        to a 403-class rejection rather than a generic input error. *)
  | Recipient_lookup_failed of string
    (** The declared-recipient lookup could not answer for a name in the
        text: a Keeper's settings could not be read, or two Keepers claim one
        alias. The write is refused and nothing is stored. *)
[@@deriving show]

(** Reads that require a complete source distinguish unavailable data from
    an invalid or absent ID. *)
type board_read_error =
  | Read_invalid_id of string
  | Read_post_not_found of string
  | Read_comment_not_found of string
  | Read_source_unavailable of board_error
      (** A required source cannot establish the requested row or complete list. *)
[@@deriving show]

val board_error_of_read_error : board_read_error -> board_error
(** Public-safe projection for callers carrying reads and writes in one
    [board_error] result. Source failures become a fixed [Io_error] message;
    raw parser fragments, paths and exceptions remain in the internal read
    error and source diagnostics, never in this public error. *)

(** {1 Safe ID Modules — Parse, Don't Validate} *)

(* The shared alphanumeric regex [^[a-zA-Z0-9_-]+$] is not exported.
   [Post_id] and [Sub_board_id] apply it and hand back a parsed value; a
   caller holding the raw regex could validate without parsing, which is the
   split those modules exist to remove. [Comment_id] carries its own, stricter
   shape. *)

module Post_id : sig
  type t
  val of_string : string -> (t, board_error) result
  (** Validates [a-zA-Z0-9_-]+, length 1–64. *)
  val of_string_for_read : string -> (t, board_read_error) result
  (** The same parse, answered as a read error. *)
  val to_string : t -> string
  val generate : unit -> t
  (** Cryptographic random id, prefix ["p-"]. *)
  val json_schema_pattern : string
  (** The [of_string] shape as a JSON Schema pattern. It mirrors the parser
      exactly, so it never rejects an id [of_string] accepts. *)
end

module Comment_id : sig
  type t
  val of_string : string -> (t, board_error) result
  (** Accepts exactly the shape {!generate} mints: ["c-"] followed by 32
      lowercase hex characters (trimmed). Anything else is [Invalid_id] with
      {!accepted_format} in the message. *)
  val of_string_for_read : string -> (t, board_read_error) result
  (** The same parse, answered as a read error. *)
  val to_string : t -> string
  val generate : unit -> t
  (** Cryptographic random id, prefix ["c-"], 16 random bytes as 32 hex
      characters. *)
  val accepted_format : string
  (** Human-readable shape for error messages and tool descriptions. *)
  val json_schema_pattern : string
  (** The same shape as a JSON Schema [pattern] regex, for tool input
      schemas that take a comment id. *)
end

module Deletion_id : sig
  type t
  val of_string : string -> (t, board_error) result
  val to_string : t -> string
  val generate : unit -> t
  (** One decision identity: [d-] and 32 lowercase hexadecimal characters. *)
end

module Author_change_id : sig
  type t
  val of_string : string -> (t, string) result
  val to_string : t -> string
end

module Agent_id : sig
  type t
  val parse : string -> (t, board_error) result
  (** Pure parsing of a trimmed Board identity, using {!Validation.Id_shape.parse}.
      Rejected prose candidates do not emit validation diagnostics. *)
  val of_string : string -> (t, board_error) result
  (** Validates [a-zA-Z0-9._-]+(:[a-zA-Z0-9._-]+)?, length 1–64.
      Trims input, delegates to {!Validation.Id_shape.validate}, and records
      rejections. Use at external author or actor input boundaries. *)
  val to_string : t -> string
  val compare : t -> t -> int
end

module Direct_submission : sig
  type id
  val of_string : string -> (id, string) result
  type t = Publish of id | Recover of id

  type receipt
  (** Immutable identity of one author's send and its original request.
      Recover can read this receipt but never create a missing post. *)
  val receipt :
    t -> author:Agent_id.t -> title:string -> body:string ->
    hearth:string option -> targets:Agent_id.t list -> receipt
  val same_key : receipt -> receipt -> bool
  val same_request : receipt -> receipt -> bool
  val to_yojson : receipt -> Yojson.Safe.t
  val of_yojson : Yojson.Safe.t -> receipt option
end

(** {1 Visibility & Post Kinds} *)

type visibility =
  | Public      (** Visible to federation. *)
  | Unlisted    (** Not in feeds, but accessible. *)
  | Internal    (** This MASC instance only. *)
  | Direct      (** Mentioned agents only. *)

type audience =
  | Targets of Agent_id.t list
  | Broadcast
  | Thread_participants
  | Discoverable
(** Closed Board routing authority. Target identities remain Board-level
    {!Agent_id.t}; no Keeper dependency crosses into this library. *)

type post_kind =
  | Human_post
  | Automation_post
  | System_post

(** {1 Records — Mandatory TTL} *)

(** Typed provenance of a board post — which keeper turn produced
    it and through which channel.  [source] is the channel's
    [Surface_ref.lane_label] string (not the typed [Surface_ref.t], which lives
    in the [masc] umbrella that depends on [masc_board]).  Both sub-fields are
    optional; an all-[None] origin is represented as [origin = None]. *)
type post_origin = {
  turn_ref : Ids.Turn_ref.t option;
  source : string option;
}

val keeper_authored_origin :
  ?turn_ref:Ids.Turn_ref.t -> source:string -> unit -> post_origin
(** Build the [origin] of a keeper-authored board post.
    [source] names the producing channel; [turn_ref] is the turn-level join key
    and is [None] only when no mint-once-safe reference is reachable. *)

type post_close_state = {
  closed_by : Agent_id.t;
  (** Who closed the post. Reopening replaces this with [None]; it does not
      mutate the record in place. *)
  closed_at : float;
  successor_id : Post_id.t option;
  (** The post that continues this thread, when the closer names one. A
      reader following a closed thread lands here instead of a dead end. *)
  summary : string option;
  (** Why the thread closed / where it continues, for a reader who was not
      there when it happened. *)
}

(** Replaced in [posts], never changed in place: a snapshot reuses the row
    it rendered while the table holds the same physical post, so a field
    that could change in place would leave that row stale. *)
type post = {
  id : Post_id.t;
  author : Agent_id.t;
  title : string;
  body : string;
  post_kind : post_kind;
  meta_json : Yojson.Safe.t option;
  visibility : visibility;
  audience : audience option;
  (** Persisted write-boundary audience. [None] grants no recipient access. *)
  direct_submission : Direct_submission.receipt option;
  created_at : float;
  content_updated_at: float; (* Last title, body or author change. *)
  author_change_id : Author_change_id.t option;
  (** Last recorded edit, close or reopen. A new post has no such change.
      Votes, comments and pins do not replace this identity. *)
  updated_at : float;
  expires_at : float;
  votes_up : int;
  votes_down : int;
  reply_count : int;
  pinned : bool;
  hearth : string option;
  thread_id : string option;
  origin : post_origin option;
  closed : post_close_state option;
  (** [None] means open (the default for every post minted before this
      field existed, and for every open post since). A row stored without
      this key decodes to [None]; the key is only ever written when the
      post is actually closed. *)
  attachment_ids : string list;
  (** Canonical [att_<64hex>] identifiers persisted in {!Attachment_store}.
      Empty when absent on read. *)
}

val supports_direct_submission : post -> bool
(** Only a human Direct post with recorded targets can carry a send receipt. *)

val record_author_change : post -> post
(** Give a new identity to the author's change, even if the text and
    open/closed state have returned to a value a reader saw earlier. *)

(** Whether a post takes another comment. Derived from its closed state on
    every read; nothing stores it. *)
type comment_intake =
  | Takes_comments
  | Closed_to_comments of post_close_state
      (** [post.closed] is [Some]. Carries the successor when one is named. *)

(** Replaced in [comments], never changed in place, as [post] is. *)
type comment = {
  id : Comment_id.t;
  post_id : Post_id.t;
  parent_id : Comment_id.t option;
  author : Agent_id.t;
  content : string;
  audience : audience option;
  (** Persisted write-boundary audience. [None] grants no recipient access. *)
  created_at : float;
  expires_at : float;
  votes_up : int;
  votes_down : int;
  attachment_ids : string list;
  (** Canonical [att_<64hex>] identifiers persisted in {!Attachment_store}.
      Empty when absent on read. *)
}

type source_completeness =
  | Source_complete
  | Source_incomplete of board_error

type comments_observation = {
  comments : comment list;
  completeness : source_completeness;
}
(** Rows and source status captured together under persistence then state
    locks. Incomplete rows remain available for display; neither their absence
    nor their count establishes the contents of the complete thread. *)

type publication = Published | Recovered

type post_creation = {
  publication : publication;
  post : post;
  audience : audience;
  unresolved : string list;
}
(** Successful post write together with the audience fixed at the same write
    boundary. Consumers must not re-derive routing from mutable projections.
    [unresolved] holds the names in the text that looked like addresses but
    no Keeper declares, as the author wrote them. It is for the write
    response only and is never stored. *)

type comment_creation = {
  comment : comment;
  audience : audience;
  unresolved : string list;
}
(** Successful comment write and its write-boundary routing authority.
    [unresolved] is as in {!post_creation}. *)

type reaction_target_type =
  | Reaction_post
  | Reaction_comment

type reaction_target =
  | Reaction_post_target of Post_id.t
  | Reaction_comment_target of Comment_id.t

val reaction_target_type_of_target : reaction_target -> reaction_target_type
val reaction_target_id_to_string : reaction_target -> string
val reaction_target_equal : reaction_target -> reaction_target -> bool
val reaction_target_of_string :
  reaction_target_type -> string -> (reaction_target, board_error) result
(** Decode a boundary [(target_type, target_id)] pair once, validating the
    id with the module its type names. *)

type reaction = {
  target : reaction_target;
  user_id : Agent_id.t;
  emoji : string;
  created_at : float;
}

type reaction_summary = {
  emoji : string;
  count : int;
  reacted : bool;
  recent_user_ids : Agent_id.t list;
}

type reaction_toggle_result = {
  post_id : Post_id.t; (** Canonical parent admitted for this exact write. *)
  target : reaction_target;
  user_id : Agent_id.t;
  emoji : string;
  reacted : bool;
  summary : reaction_summary list;
}

type reaction_set_outcome =
  | Reaction_updated of reaction_toggle_result
  | Reaction_unchanged of reaction_toggle_result
(** Outcome of an idempotent desired-state reaction write. [Reaction_updated]
    persisted a state change; [Reaction_unchanged] verified the current source
    snapshots read-only when the desired state already matched. *)

(** {1 SubBoard — Named spaces within the board} *)

module Sub_board_id : sig
  type t
  val of_string : string -> (t, board_error) result
  (** Validates [a-zA-Z0-9_-]+, length 1–64. *)
  val to_string : t -> string
  val generate : unit -> t
  (** Cryptographic random id, prefix ["sb-"]. *)
end

(** The name a sub-board is stored under, and the hearth of its posts. *)
module Sub_board_slug : sig
  type t = private string
  val of_string : string -> (t, board_error) result
  (** Trims and lowercases, then accepts [[a-z0-9][a-z0-9_-]*], length 1–64. *)
end

type sub_board_access =
  | Open          (** Anyone can post and read. *)
  | Members_only  (** Only listed members can post; anyone can read. *)
  | Owner_only    (** Only the owner can post; anyone can read. *)
[@@deriving enumerate]

type sub_board = {
  id : Sub_board_id.t;
  slug : string;
  (** URL-safe lowercase identifier, e.g. ["announcements"]. *)
  name : string;
  description : string;
  owner : Agent_id.t;
  members : Agent_id.t list;
  (** Agents allowed to post when [access = Members_only].  The owner is
      always included. *)
  access : sub_board_access;
  created_at : float;
  post_count : int;
}

val find_sub_board :
  board_of_id:(string -> sub_board option) ->
  id_of_slug:(string -> string option) ->
  string ->
  (sub_board, board_error) result
(** The sub-board a caller named by its id, or by its slug as
    {!Sub_board_slug.of_string} reads it. [board_of_id] and [id_of_slug] look
    in the rows to search. No such sub-board is [Invalid_id]. *)

(** What a sub-board update does to [description]. The stored form of "no
    description" is [""]. *)
type sub_board_description_edit =
  | Keep_description  (** Leave the stored description as it is. *)
  | Clear_description  (** Store the empty description. *)
  | Set_description of string  (** Store this text, trimmed. *)

(** {1 Read pagination and sweeper defaults} *)

module Limits : sig
  val default_comment_page_limit : int
  (** Default number of comments returned by [masc_board_post_get] when the
      caller names no page: the newest comments, since a reader that does not
      know the thread yet wants its tail. *)
  val max_comment_page_limit : int
  (** Maximum comments returned by one [masc_board_post_get] page, and the
      most a prompt that quotes a thread carries ({!Comment_page.newest}). *)
  val default_ttl_hours : int
  (** [0] — permanent (no expiry). *)
  val sweeper_interval_sec : int
  val sweeper_batch_size : int
end

(** {1 Comment pages}

    The one place a comment thread is cut into pages. [masc_board_post_get]
    and the verifier's read of a submitted Board snapshot both page through
    it, so an offset means the same thing on either surface. *)
module Comment_page : sig
  type anchor = Exact | After
  (** [Exact] reads just the named comment. [After] skips the named comment. *)

  val anchor_name : anchor -> string
  (** The argument that selects this way of reading by id. *)

  (** Where a page starts. [From_offset] counts from the oldest comment;
      [Latest] is the page that ends at the newest comment when the caller
      named no start, and the empty page of [comment_tail=0]; [Tail] is the
      same page when the caller asked for the newest [comment_tail] comments
      by name. [By_id] locates the comment in the current thread on each
      read. Under the same [fits], [Latest] and [Tail] cut the
      same page. They differ in what the caller said: [Latest] names no place
      in the thread, [Tail] names the end of it. *)
  type start =
    | From_offset of int
    | Latest
    | Tail
    | By_id of anchor * Comment_id.t

  type request = private
    { start : start
    ; limit : int
    }
  (** Built only by {!request_of_args}: a [From_offset] is [>= 0] and
      [1 <= limit <= Limits.max_comment_page_limit]. For [Tail], [limit] is
      the [comment_tail] count, [1 <= limit <= Limits.max_comment_page_limit].
      For [Latest], [limit] is {!Limits.default_comment_page_limit} or the
      [comment_limit] when the caller named no start, and [0] when
      [comment_tail] is [0]: an empty page beside the post body.
      [By_id (Exact, _)] always has [limit = 1]. *)

  type argument =
    | Comment_offset
    | Comment_limit
    | Comment_tail
    | Id_argument of anchor

  val argument_names : string list
  (** The names of the arguments {!request_of_args} reads, in the order it
      reads them. A comment page selection carried beside its bytes (a
      verifier's source cursor) is these members of the call and no others. *)

  type request_error =
    | Arguments_not_an_object
    | Not_an_integer of
        { argument : argument
        ; given : string
          (** The JSON kind that arrived, as {!Json_util.kind_name} names it. *)
        }
    | Not_a_string of
        { argument : argument
        ; given : string
        }
    | Not_a_comment_id of anchor * string
        (** The named argument is not in the shape {!Comment_id} mints. *)
    | Negative_offset of int
    | Limit_out_of_bounds of int
    | Tail_out_of_bounds of int
    | Conflicting_arguments of
        { given : argument
        ; conflicts_with : argument
        }
        (** Two arguments that each say where the page starts, or
            two that each set the size. Neither wins. *)

  val request_of_args : Yojson.Safe.t -> (request, request_error) result
  (** Reads [comment_offset], [comment_limit] (absent:
      {!Limits.default_comment_page_limit}), [comment_tail], [comment_id] and
      [after_comment_id] from a tool call's arguments. With none of the four
      start arguments the page starts at the newest comment ([Latest]); a
      [comment_tail] of [1] or more starts there too and says so ([Tail]); an
      explicit [comment_offset] (including [0]) starts at that offset, so the
      head of a thread is read with [comment_offset=0]. A count or offset that
      is present but is not a JSON integer is refused, so [null], ["abc"],
      [true] and [2.9] never turn into a page. Both ids must be strings in
      the shape {!Comment_id} mints. [comment_tail] and [comment_id] each go
      alone. [after_comment_id] takes a [comment_limit] and no [comment_offset]. *)

  val request_error_to_string : request_error -> string

  type 'a page =
    { offset : int
    ; items : 'a list
    ; total : int
    ; next_offset : int option
      (** [None] when [items] reaches the last comment. *)
    }

  val newest : 'a list -> 'a page
  (** The last {!Limits.max_comment_page_limit} items: what a prompt that
      quotes a thread carries. [offset] is the number of older items it
      leaves out, and the prompt says that number. *)

  type 'a t =
    | Page of 'a page
    | Offset_out_of_range of
        { requested : int
        ; total : int
        }
        (** [requested] is past the end of the thread. Offset [total] is the
            end itself: a [Page] with no items whose {!Position.line} names
            [total], so it is never mistaken for a thread without comments.
            Nothing past it is clamped to it. Offsets are positions in the
            thread as it is at the read; a sweep that removes comments moves
            every later one down, at the end as anywhere else. *)
    | Comment_not_found of
        { anchor : anchor
        ; comment_id : Comment_id.t
        ; total : int
        }
        (** The named comment was never here or has expired. *)

  val select
    :  ?fits:('a page -> bool)
    -> comment_id_of:('a -> string option)
    -> request
    -> 'a list
    -> 'a t
  (** At most [limit] items from where [request] starts: the longest page
      [fits] accepts, [next_offset] included, found by halving ([fits]
      defaults to accepting every page). [comment_id_of] names an item's
      comment id for a [By_id] start. A [Latest] or [Tail] page ends
      at the last item, so the budget trims its oldest items; a page from any
      other start is trimmed at its end. A page never stops before its first
      item: an item larger than the budget is delivered whole and the
      tool-output boundary decides how it travels, so no comment becomes
      unreadable. Every page returned is one [fits] accepted; the halving
      finds the longest such page when [fits] stays false once it turns false,
      which a page whose size grows with each item satisfies. A page read
      forward grows with each item. A [Latest] or [Tail] page need not: an
      older item added to it can be the parent of replies already on it, and a
      reply printed under its parent is shorter than one that names it. Such a
      page may then hold fewer items than would fit, never more. *)

  val same_page : request -> request -> bool
  (** Whether {!select}, given the same [fits], cuts the same page of one
      thread for both requests: the same start and [limit], where [Latest]
      and [Tail] count as the same start. Two selections are compared with
      it, not with [=], which also tells [Latest] from [Tail]. A reader whose
      [fits] depends on the start, as the board tool's does through the post
      block, can still get different pages for the two. *)

  (** Where a page sits in its thread. Both reading surfaces return it, and a
      caller reads it back without parsing the page's text. *)
  module Position : sig
    type t =
      { offset : int
      ; returned : int
      ; total : int
      ; next_offset : int option
      ; next_after_comment_id : Comment_id.t option
        (** Last returned comment of a live page with later replies. Use
            [after_comment_id] on that post to follow it across offset shifts. *)
      }

    val of_page : 'a page -> t
    (** Numeric position, also used for immutable submitted evidence. *)

    val of_comments : comment page -> t
    (** Live Board position. A forward anchor refers only to a comment on
        this page. If it expires, the next read rejects the missing ID. *)

    val to_yojson : t -> Yojson.Safe.t
    (** [{offset, returned, total, has_more, next_offset}]; [next_offset] is
        [null] on the last page. [next_after_comment_id] is added only for a
        live page with a forward anchor. *)

    val of_yojson : Yojson.Safe.t -> t option
    (** Total decoder: [None] for anything this module did not write. *)

    val line : t -> string
    (** The one line a text page carries, naming its range, a forward
        [after_comment_id] (or [comment_offset] without an anchor) when
        present, and the preceding non-overlapping
        [comment_offset]/[comment_limit] when older comments exist. A page at
        the end of a non-empty thread names the thread's size at the read.
        Every text rendering of a page uses this printer. *)

    val metadata_key : string
    (** ["masc.comment_page"]. *)

    val to_metadata : t -> Yojson.Safe.t
    (** The metadata object carrying the position under {!metadata_key}, for a
        handler with no other metadata to merge. A tool result's text is for
        the model; this rides beside it for a caller that continues the read. *)

    val of_metadata : Yojson.Safe.t option -> t option
    (** The position in a result's metadata: [None] for absent metadata, an
        absent key, or a value this module did not write. *)
  end
end

(** {1 Vote Direction} *)

type vote_direction = Up | Down

(** {1 Incremental Hot-Post & Recent-Post Indexes} *)

type hot_post_key =
  { net_vote : int
  ; created_at : float
  ; post_id : string
  }

val hot_post_key_of_post : post -> hot_post_key
val compare_hot_post_key : hot_post_key -> hot_post_key -> int

module Hot_post_set : Set.S with type elt = hot_post_key

type recent_post_key =
  { recent_created_at : float
  ; recent_post_id : string
  }

val recent_post_key_of_post : post -> recent_post_key
val compare_recent_post_key : recent_post_key -> recent_post_key -> int

module Recent_post_set : Set.S with type elt = recent_post_key

module Author_map : Map.S with type key = Agent_id.t

val updated_post_key_of_post : post -> float * string
module Updated_post_set : Set.S with type elt = float * string
(** Observation cursor order: [updated_at ASC, post_id ASC]. *)

(** {1 In-Memory Store} *)

type flusher_msg =
  | Flush
  | Sweep

(** What [lstat] said of a source's file, of the lock file its transactions
    take and of the directory that holds both, when a read of that source
    began (#55465).

    A source refused for a cause that lasts while these stay as they are is
    read again once any of the three differs from what its refusal carries.
    Only the types live here: [Board_source_file] in the Board library takes
    the entries, compares them and says which causes they hold. *)
module Source_file : sig
  type entry =
    | Absent  (** [lstat] found nothing at the path. *)
    | Present of {
        kind : Unix.file_kind;
        permissions : int;
        owner : int;  (** [st_uid]. *)
        group : int;  (** [st_gid]. *)
        device : int;
        inode : int;
        size : int;
        modified : float;
        changed : float;
        (** [st_ctime]: moves when the bytes, the mode, the owner, the link
            count or the times are changed, so a file written in place with
            its modification time set back still differs. Reading the file
            does not move it. *)
        links : int;
      }
    | Uninspected of Unix.error
    (** [lstat] failed for another reason than a missing entry. Two such
        entries are the same when the error is. *)

  (** The directory that holds the file and its lock file. Its size and its
      times are left out: every file created, renamed or removed in it moves
      them, and the Board's other sources write there. What is kept is what
      decides whether the two files can be reached and created: what the
      entry is, its mode, its owner, and which directory it is. *)
  type directory =
    | Directory_present of {
        kind : Unix.file_kind;
        permissions : int;
        owner : int;
        group : int;
        device : int;
        inode : int;
      }
    | Directory_absent of directory
    (** [lstat] found nothing at the path. A file transaction creates a
        missing directory first, and whether it may is decided by the parent:
        the payload is the same question asked of the parent, up to the
        nearest directory that exists. *)
    | Directory_uninspected of Unix.error
    (** [lstat] failed for another reason than a missing entry, or nothing
        is at a path that has no parent. *)

  type entries = { data : entry; lock : entry; directory : directory }
  (** [lstat] of the source's file, of its lock file and of their directory.
      None is followed when it is a symbolic link. *)

  type seen =
    | Unread
    (** The refusal was not made by a read that took the entries: a write, a
        guard or a check refused the store, or a read was stopped before its
        first step. Such a source is read again at the next call. *)
    | Read_at of entries
    (** A read made the refusal. The entries were taken as the first step of
        that read, before the workspace was observed and before any lock, so
        a change during the read shows as a change afterwards. The first
        transaction on a file creates its lock file, and its directory when
        that is missing, which is such a change: a source that read refused
        is read once more. *)
end

type posts_source_observation = {
  source_path : string;
  version : Fs_compat.Private_jsonl_version.t;
  workspace_observation : Board_workspace_binding.observation;
}

type posts_source_history =
  | No_observation
  | Posts_observed of posts_source_observation

type posts_row_error =
  | Invalid_posts_json of { line : int; detail : string }
  | Invalid_posts_row of { line : int }

type posts_source_file = Posts_file

type posts_source_stage =
  | Read_posts | Decode_posts | Encode_posts
  | Write_posts | Project_posts | Report_source

type posts_source_diagnostic =
  | File_diagnostic of {
      file : posts_source_file;
      error : Fs_compat.private_jsonl_transaction_error;
    }
  | Workspace_diagnostic of Board_workspace_binding.rejection
  | Posts_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Raised_diagnostic of {
      stage : posts_source_stage;
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
(** One chronological trace for the current operation. Transaction entries
    retain their original primary/cleanup order; prior operations are not replayed. *)

type posts_source_failure =
  | Posts_not_observed
  | Posts_rows_rejected of posts_row_error list
  | Posts_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Posts_missing
  | Posts_source_binding_mismatch
  | Posts_policy_source_is_posts_source
  | Posts_workspace_binding_refused of Board_workspace_binding.rejection
  | Posts_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type posts_unsettled_write_kind =
  | Append_write
  | Rewrite_write
(** What the unknown write was: a line appended to [expected]'s file, or a
    full-file replacement of it. *)

type posts_unsettled_write = {
  expected : posts_source_observation;
  kind : posts_unsettled_write_kind;
}
(** The write whose outcome is unknown, and the file it was issued against.
    Only a fresh store settles it, by reading the file: reading it here cannot
    rule out a late completion from a cancelled call's worker. *)

type posts_source_state =
  | Posts_unobserved
  | Posts_readable of {
      observation : posts_source_observation;
      rows : post Board_row_index.t;
      (** What [observation]'s file says about each post. Only a file that
          loaded completely has it. *)
      diagnostics : posts_source_diagnostic list;
    }
  | Posts_refused of {
      last_observed : posts_source_history;
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
      seen : Source_file.seen;
    }
  | Posts_unsettled of {
      last_observed : posts_source_history;
      failure : posts_source_failure;
      pending : posts_unsettled_write;
      diagnostics : posts_source_diagnostic list;
    }

type posts_write_outcome =
  | Posts_written of { diagnostics : posts_source_diagnostic list }
  | Posts_not_written of {
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
    }
  | Posts_write_unknown of {
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
    }

type posts_source_read =
  | Posts_complete of {
      observation : posts_source_observation;
      posts : post list;
      rows : post Board_row_index.t;
      diagnostics : posts_source_diagnostic list;
      entries : Source_file.entries;
    }
  | Posts_partial of {
      observation : posts_source_observation;
      posts : post list;
      errors : posts_row_error list;
      diagnostics : posts_source_diagnostic list;
      entries : Source_file.entries;
    }
  | Posts_unavailable of {
      failure : posts_source_failure;
      diagnostics : posts_source_diagnostic list;
      seen : Source_file.seen;
    }

type posts_source_io = {
  posts : Fs_compat.private_jsonl_transaction_io_for_testing option;
}
(** Immutable real-transaction seam for the posts file. None selects
    production IO. *)

type comments_source_observation = {
  source_path : string;
  version : Fs_compat.Private_jsonl_version.t;
  workspace_observation : Board_workspace_binding.observation;
}

type comments_source_history =
  | No_comments_observation
  | Comments_observed of comments_source_observation
  | Comments_present_without_snapshot
(** A validated nonauthoritative read can prove Present without granting an
    exact snapshot for mutation. This still prevents later Missing from being
    treated as an uninitialized source. *)

type comments_row_error =
  | Invalid_comments_json of { line : int; detail : string }
  | Invalid_comments_row of { line : int }

type comments_source_stage =
  | Read_comments | Decode_comments | Encode_comments
  | Write_comments | Project_comments | Report_comments

type comments_source_diagnostic =
  | Comments_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Comments_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Comments_workspace_diagnostic of Board_workspace_binding.rejection
  | Comments_display_diagnostic of Fs_compat.Private_jsonl_unique_fold.error
  | Comments_display_cleanup_diagnostic of Fs_compat.private_jsonl_operation_failure
  | Comments_raised_diagnostic of {
      stage : comments_source_stage;
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }

type comments_source_failure =
  | Comments_not_observed
  | Comments_rows_rejected of comments_row_error list
  | Comments_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Comments_missing
  | Comments_source_binding_mismatch
  | Comments_snapshot_stale
  | Comments_publication_pending
  | Comments_workspace_refused of Board_workspace_binding.rejection
  | Comments_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }
  | Comments_write_unknown of comments_source_failure
  (** An earlier write failed this way and may have reached the file. Only a
      restart reads the file again. *)

type comments_write_kind = Comments_append | Comments_rewrite

type comments_unsettled_write = {
  expected : comments_source_observation;
  kind : comments_write_kind;
}

type comments_publication = {
  observation : comments_source_observation;
  rows : comment Board_row_index.t;
  (** What [observation]'s file says about each comment. *)
  diagnostics : comments_source_diagnostic list;
}
(** The actual successful append receipt, retained before model publication.
    Only its owning store may acknowledge it after a normal publication or
    after recording the exact appended row's rejected-publication cleanup. *)

type comments_source_state =
  | Comments_unobserved
  | Comments_readable of comments_publication
  | Comments_publishing of comments_publication
  | Comments_refused of {
      last_observed : comments_source_history;
      failure : comments_source_failure;
      diagnostics : comments_source_diagnostic list;
      seen : Source_file.seen;
    }
  | Comments_unsettled of {
      pending : comments_unsettled_write;
      failure : comments_source_failure;
      diagnostics : comments_source_diagnostic list;
    }
(** [No_comments_observation] means this store has never observed this source.
    A first observed Missing source is legitimate empty input;
    losing a source this store observed Present is refused. This lifetime
    evidence does not prove absence across different processes. *)

type sub_boards_source_observation = {
  policy_path : string;
  policy_snapshot : Fs_compat.private_jsonl_snapshot;
  policy_workspace : Board_workspace_binding.observation;
}

type sub_boards_source_history =
  | No_policy_observation
  | Policy_observed of sub_boards_source_observation
  | Policy_present_without_snapshot

type sub_boards_row_error =
  | Invalid_policy_json of { line : int; detail : string }
  | Invalid_policy_row of { line : int }

type sub_boards_source_diagnostic =
  | Policy_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Policy_workspace_diagnostic of Board_workspace_binding.rejection
  | Policy_raised_diagnostic of {
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }

type sub_boards_source_failure =
  | Policy_not_observed
  | Policy_rows_rejected of sub_boards_row_error list
  | Policy_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Policy_missing
  | Policy_binding_mismatch
  | Policy_publication_pending
  | Policy_workspace_refused of Board_workspace_binding.rejection
  | Policy_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type sub_boards_write_kind = Policy_append | Policy_rewrite

type sub_boards_pending_write = {
  policy_before : sub_boards_source_observation;
  policy_kind : sub_boards_write_kind;
  policy_intended_content : Fs_compat.Private_jsonl_content.t;
}

type sub_boards_publication = {
  policy_after : sub_boards_source_observation;
  policy_cleanup : sub_boards_source_diagnostic list;
}

type sub_boards_source_state =
  | Policy_unobserved
  | Policy_readable of sub_boards_source_observation
  | Policy_publishing of sub_boards_publication
  | Policy_refused of {
      policy_history : sub_boards_source_history;
      policy_failure : sub_boards_source_failure;
      policy_diagnostics : sub_boards_source_diagnostic list;
      policy_seen : Source_file.seen;
    }
  | Policy_unsettled of {
      policy_pending : sub_boards_pending_write;
      policy_failure : sub_boards_source_failure;
      policy_diagnostics : sub_boards_source_diagnostic list;
    }
(** Policy authority belongs to persist_mutex. Unknown writes and interrupted
    model publication remain fail-stop for this store, with the exact pending
    bytes or known-success receipt retained. Only a fresh store can reload
    them. This is not multi-source crash recovery; see #26378. *)

type reactions_source_observation = {
  reaction_path : string;
  reaction_snapshot : Fs_compat.private_jsonl_snapshot;
  reaction_workspace : Board_workspace_binding.observation;
}

type reactions_source_history =
  | No_reactions_observation
  | Reactions_observed of reactions_source_observation
  | Reactions_present_without_snapshot

type reactions_row_error =
  | Invalid_reaction_json of { line : int; detail : string }
  | Invalid_reaction_row of { line : int }

type reactions_source_diagnostic =
  | Reaction_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Reaction_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Reaction_workspace_diagnostic of Board_workspace_binding.rejection
  | Reaction_raised_diagnostic of {
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
  | Reaction_projection_diagnostic of board_error

type reactions_source_failure =
  | Reactions_not_observed
  | Reactions_rows_rejected of reactions_row_error list
  | Reactions_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Reactions_missing
  | Reactions_binding_mismatch
  | Reactions_publication_pending
  | Reactions_workspace_refused of Board_workspace_binding.rejection
  | Reactions_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type reactions_pending_write = {
  reaction_before : reactions_source_observation;
  reaction_intended_content : Fs_compat.Private_jsonl_content.t;
}

type reactions_publication = {
  reaction_after : reactions_source_observation;
  reaction_cleanup : reactions_source_diagnostic list;
}

type reactions_source_state =
  | Reactions_unobserved
  | Reactions_readable of reactions_source_observation
  | Reactions_publishing of reactions_publication
  | Reactions_refused of {
      reaction_history : reactions_source_history;
      reaction_failure : reactions_source_failure;
      reaction_diagnostics : reactions_source_diagnostic list;
      reaction_seen : Source_file.seen;
    }
  | Reactions_unsettled of {
      reaction_pending : reactions_pending_write;
      reaction_failure : reactions_source_failure;
      reaction_diagnostics : reactions_source_diagnostic list;
    }
(** Reaction authority belongs to persist_mutex. Known file success remains owned
    until model publication is acknowledged. Unknown writes and unfinished
    publication require a fresh store; an ordinary reload cannot clear them. *)


type deletion_outcome =
  | Durable_deletion
  | Deletion_decision_pending of string
  | Deletion_persistence_pending of string
(** Decision_pending does not establish model application. Persistence_pending
    does; neither authorizes replay or claims durable completion. *)

type sub_board_deletion_authorization =
  | Operator_sub_board_deletion
  | Owner_sub_board_deletion of Agent_id.t
(** Authority supplied by the calling boundary, never decoded from a marker. *)

type deletion_operation =
  | Delete_post of {
      deleted_post : Post_id.t;
      deleted_comments : Comment_id.t list;
    }
  | Delete_sub_board of {
      deleted_sub_board : Sub_board_id.t;
      deleted_slug : string;
      unlinked_posts : Post_id.t list;
    }

type deletion_plan = {
  decision_id : Deletion_id.t;
  operation : deletion_operation;
}
(** Fixed original identities. Recovery never expands the selected children or
    posts by looking up a slug again. Later boards and posts remain outside it. *)

type deletion_observation = {
  decision_path : string;
  decision_snapshot : Fs_compat.private_jsonl_snapshot;
  decision_workspace : Board_workspace_binding.observation;
}

type deletion_diagnostic =
  | Deletion_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Deletion_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Deletion_workspace_diagnostic of Board_workspace_binding.rejection
  | Deletion_raised_diagnostic of {
      exception_ : exn; backtrace : Printexc.raw_backtrace;
    }

type deletion_failure =
  | Deletion_invalid_decision of string
  | Deletion_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Deletion_workspace_refused of Board_workspace_binding.rejection
  | Deletion_marker_missing
  | Deletion_binding_mismatch
  | Deletion_projection_rejected of board_error
  | Deletion_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type deletion_receipt = {
  decision : deletion_plan;
  decision_after : deletion_observation;
  decision_cleanup : deletion_diagnostic list;
}
(** Known durable marker publication, retained before any model change. *)

type deletion_progress =
  | Decision_recorded
  | Model_applied
  | Sources_uncertain
  | Sources_written
(** Sources_uncertain retains an unknown source effect and requires fresh-store
    recovery. Same-store reload and ordinary flush do not replay that effect.
    Sources_written means no file still holds a row the recorded operation
    removed: every file that did has a known durable rewrite. *)

type deletion_work = {
  decision_receipt : deletion_receipt;
  deletion_progress : deletion_progress;
  deletion_last_failure : deletion_failure option;
  deletion_diagnostics : deletion_diagnostic list;
}

type deletion_attempt =
  | Recording_decision of deletion_plan
  | Retiring_decision of deletion_receipt

type deletion_state =
  | Deletion_unobserved
  | Deletion_readable of {
      observation : deletion_observation;
      plan : deletion_plan option;
      diagnostics : deletion_diagnostic list;
    }
  | Deletion_pending of deletion_work
  | Deletion_unsettled of {
      before : deletion_observation;
      attempt : deletion_attempt;
      intended_content : Fs_compat.Private_jsonl_content.t;
      failure : deletion_failure;
      diagnostics : deletion_diagnostic list;
    }
  | Deletion_refused of {
      last_observed : deletion_observation option;
      read_entries : Source_file.seen option;
      failure : deletion_failure;
      diagnostics : deletion_diagnostic list;
    }
  | Deletion_projection_failed of {
      receipt : deletion_receipt;
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
(** Sole deletion owner under persist_mutex. Ordinary flush/reload cannot settle
    an unknown record/retirement or an exceptional model publication. A fresh
    initializer durably fences an observed decision before applying its fixed
    IDs to fresh complete models. All selected known writes precede retirement. *)

type votes_source_observation = {
  vote_path : string;
  vote_snapshot : Fs_compat.private_jsonl_snapshot;
  vote_workspace : Board_workspace_binding.observation;
}

type votes_source_history =
  | No_votes_observation
  | Votes_observed of votes_source_observation
  | Votes_present_without_snapshot

type votes_row_error =
  | Invalid_vote_json of { line : int; detail : string }
  | Invalid_vote_row of { line : int }

type votes_source_diagnostic =
  | Vote_file_diagnostic of Fs_compat.private_jsonl_transaction_error
  | Vote_guard_diagnostic of Fs_compat.private_jsonl_guard_failure
  | Vote_workspace_diagnostic of Board_workspace_binding.rejection
  | Vote_raised_diagnostic of {
      exception_ : exn;
      backtrace : Printexc.raw_backtrace;
    }
  | Vote_projection_diagnostic of board_error

type votes_source_failure =
  | Votes_not_observed
  | Votes_rows_rejected of votes_row_error list
  | Votes_transaction_failed of Fs_compat.private_jsonl_transaction_error
  | Votes_missing
  | Votes_binding_mismatch
  | Votes_publication_pending
  | Votes_workspace_refused of Board_workspace_binding.rejection
  | Votes_raised of { exception_ : exn; backtrace : Printexc.raw_backtrace }

type votes_write_kind = Vote_append | Vote_rewrite

type votes_pending_write = {
  vote_before : votes_source_observation;
  vote_kind : votes_write_kind;
  vote_intended_content : Fs_compat.Private_jsonl_content.t;
}

type votes_publication = {
  vote_after : votes_source_observation;
  vote_cleanup : votes_source_diagnostic list;
}

type votes_source_state =
  | Votes_unobserved
  | Votes_readable of votes_source_observation
  | Votes_publishing of votes_publication
  | Votes_refused of {
      vote_history : votes_source_history;
      vote_failure : votes_source_failure;
      vote_diagnostics : votes_source_diagnostic list;
      vote_seen : Source_file.seen;
    }
  | Votes_unsettled of {
      vote_pending : votes_pending_write;
      vote_failure : votes_source_failure;
      vote_diagnostics : votes_source_diagnostic list;
    }
(** Vote authority belongs to persist_mutex. Known file success remains owned
    until model publication is acknowledged. Unknown writes and unfinished
    publication require a fresh store; an ordinary reload cannot clear them. *)

module Rewrites : sig
  type file = Posts | Comments | Votes | Reactions | Sub_boards
  (** In the order a deletion rewrites them. *)

  include Set.S with type elt = file
end
(** The files that hold a row that has to go: the row of something removed, or
    one that a later row replaced. The next flush writes each of them again
    from memory.

    A new post, comment, vote or reaction is in its file before it is in
    memory. What a vote or a comment changes on its post (the counts, the time
    of the last activity) is not a reason to write the post again: loading
    works it out from the votes and comments. Only an activity time given by a
    comment that is gone waits here to be saved, and that comment's row stays
    until the post's own row says it.

    The provisional row of a confirmed comment is not a reason either. It goes
    when something else makes the comments due. *)

(** What the sweeper knows about the rows in memory that can expire. *)
type next_expiry =
  | Expiry_unscanned
      (** Rows came from a file since the last scan, so nothing is known. *)
  | Expires_no_earlier_than of float
      (** No row expires before this time; [infinity] when no row can. *)

type store = {
  (** Canonical posts observation/refusal/uncertainty, owned by persist_mutex.
      Successful loads and writes advance it. A post in memory can be ahead of
      its row in the counts and the activity time, which loading works out. *)
  mutable posts_source : posts_source_state;
  posts_source_io : posts_source_io;
  (** Comments' source, uncertainty and unfinished model publication are owned
      by persist_mutex; no separate load-success flag grants authority. *)
  mutable comments_source : comments_source_state;
  comments_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  (** None selects production comments IO. *)
  mutable sub_boards_source : sub_boards_source_state;
  sub_boards_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  (** Vote-file observation and unfinished effects are owned by persist_mutex. *)
  mutable votes_source : votes_source_state;
  votes_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  (** None selects production vote-file IO. *)
  mutable reactions_source : reactions_source_state;
  reactions_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  deletion_source_io : Fs_compat.private_jsonl_transaction_io_for_testing option;
  mutable workspace_binding : Board_workspace_binding.t;
  (** One explicit BasePath capture attempt, refined with actual Present
      state-directory observations under persist_mutex or quiescent loading.
      Each binding value is immutable; refinement cannot heal a failed capture.
      Path projection creates nothing and grants no loaded-source authority. *)
  posts : (string, post) Hashtbl.t;
  comments : (string, comment) Hashtbl.t;
  vote_log : (string, vote_direction * float) Hashtbl.t;
  (** #10086: value carries [(direction, cast_ts)] so a rewrite of the
      ledger preserves the original cast time. *)
  post_count : int ref;
  mutable last_sweep : float;
  mutable next_expiry : next_expiry;
  (** Read and written under [mutex]. Whoever adds a row that can expire
      lowers it, and whoever replaces the rows from a file resets it. *)
  mutex : Eio.Mutex.t;
  persist_mutex : Eio.Mutex.t;
  mutable karma_cache : ((string * int) list * (string * (string * int) list) list) option;
  (** [None] = stale. *)
  mutable hot_post_index : Hot_post_set.t;
  (** Incremental immutable Hot-ordered index ([net_vote DESC, created_at DESC, post_id ASC]). *)
  mutable updated_post_index : Updated_post_set.t;
  (** Incremental observation cursor index, maintained with every post mutation. *)
  mutable recent_post_index : Recent_post_set.t;
  (** Incremental immutable Recent-ordered index ([created_at DESC, post_id ASC]). *)
  mutable recent_posts_by_author : Recent_post_set.t Author_map.t;
  (** The keys of [recent_post_index], split by the author of the post. An
      author with no post has no entry. *)
  comments_by_post : (string, string list) Hashtbl.t;
  (** post_id -> comment_id list. *)
  reactions : (string, reaction) Hashtbl.t;
  (** Unique reactions keyed by target type, target id, user id, and emoji. *)
  mutable rewrites_due : Rewrites.t;
  mutable deletion_state : deletion_state;
  mutable last_flush : float;
  flusher_inbox : flusher_msg Eio.Stream.t;
  flusher_inbox_capacity : int;
  (** Fixed when this store's [flusher_inbox] is created. *)
  sub_boards : (string, sub_board) Hashtbl.t;
  (** Sub-board id -> sub_board record. *)
  sub_boards_by_slug : (string, string) Hashtbl.t;
  (** slug -> sub_board id index for O(1) slug lookup. *)
  posts_by_turn_ref : (string, string) Hashtbl.t;
  (** [Ids.Turn_ref.to_string] -> post id. Maintained on
      create, rebuilt on load. *)
}
