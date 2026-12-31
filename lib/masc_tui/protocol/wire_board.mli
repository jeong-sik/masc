(** Board wire codecs: posts, threads, hearths, votes, and the write bodies. *)

open Masc_tui_core

(** {1 Sort and Filter} *)

type board_sort = Board_posts_graphql_t.board_sort_order =
  | Sort_hot
  | Sort_trending
  | Sort_recent
  | Sort_updated
  | Sort_discussed

val all_board_sorts : board_sort list
val board_sort_of_string : string -> board_sort option
val board_sort_to_string : board_sort -> string
val equal_board_sort : board_sort -> board_sort -> bool
val next_board_sort : board_sort -> board_sort

(** Which posts a feed was asked for. *)
module Feed_filter : sig
  type t = {
    sort_by : board_sort;
    hearth : string option;
    signal_only : bool;
  }

  val equal : t -> t -> bool
end

(** {1 Endpoint Builders} *)

val board_list_path : Feed_filter.t -> limit:int -> string
(** [GET /graphql] path of [Query.boardPosts] for the Board feed. *)

val board_post_path : post_id:string -> string
(** [GET /graphql] path of [Query.boardPost] for a Board thread. *)

val board_hearths_path : string
val board_comment_path : string
val board_vote_path : string
val board_comment_vote_path : string

(** {1 Board Posts & Comments} *)

type post_kind =
  | Human_post
  | Automation_post
  | System_post

type post_visibility =
  | Vis_public
  | Vis_unlisted
  | Vis_internal
  | Vis_direct

type board_media_kind =
  | Media_audio
  | Media_midi

type board_typed_media = {
  media_kind : board_media_kind;
  label : string;  (** The entry's name, else its URL or short artifact hash. *)
  bytes : int option;  (** Reported only for a stored artifact. *)
}
(** An audio or MIDI entry of [BoardPost.media]. *)

type board_attachment =
  | Given of Wire_attachment.t
  | Not_given of { attachment_id : string; detail : string }
      (** The post or comment names this file and the server cannot give it.
          [detail] is the server's reason. *)

type board_line = {
  root_id : string;  (** The oldest post, which stays while the line grows. *)
  position : int;  (** The post's place by date, from 1. *)
  length : int;
}
(** Where a post stands among posts that each gave way to the next. *)

type board_reactions =
  | Reactions of string  (** Each emoji with how many used it. *)
  | Reactions_unread  (** The server could not read them. *)

type author_version = { node_id : string; revision : string }

type board_post_extras = {
  audience_label : string option;
  author_version : author_version option;
  closed_by : string option;
  closed_summary : string option;
  closed_successor : string option;
      (** The title of the post this one was closed in favour of. Only an opened
          post has it: in the feed, that post stands above this one. *)
  flair_label : string option;
  reactions : board_reactions option;  (** [None] for a post without one. *)
}

type board_post = {
  id : string;
  node_id : string;
      (** GraphQL [BoardPost.id], the opaque node id mutations take. *)
  title : string;
  body : string;
  author : string;
  hearth : string option;
  post_kind : post_kind option;
  visibility : post_visibility option;
  created_at_unix : float;
  updated_at_unix : float option;
  score : int;
  comment_count : int;
  author_karma : int Observed.t;
  line : board_line option;  (** [None] for a post that stands alone. *)
  extras : board_post_extras option;
  pinned : bool;
  attachments : board_attachment list;
  typed_media : board_typed_media list;
}

val is_signal : board_post -> bool
(** Whether somebody wrote the post, rather than MASC itself. *)

type board_comment = {
  id : string;
  parent_id : string option;
  author : string;
  author_karma : int Observed.t;
  body : string;
  audience_label : string option;
  created_at_unix : float;
  score : int;
  attachments : board_attachment list;
}

val given_attachments : board_attachment list -> Wire_attachment.t list
(** The files the server gave, in their order. *)

(** What the server reads to answer a feed. *)
type board_source =
  | Source_posts
  | Source_comments
  | Source_votes
  | Source_reactions

type board_feed = {
  posts : board_post list;
      (** Each post of the page, followed by the ones it continues. *)
  has_more : bool;
  unreadable_sources : board_source list;
      (** What the server could not read whole. Posts can be missing from
          [posts] when [Source_posts] is here. The counts on the posts, and
          the orders that sort by them, can be wrong when another one is. *)
}

val decode_board_feed :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (board_feed, string) result
(** Decodes a GraphQL [Query.boardPosts] response via
    {!Planning_graphql_normalize} and {!Board_posts_graphql_j}. *)

val decode_board_thread :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (board_post * board_comment list, string) result
(** Decodes a GraphQL [Query.boardPost] response via
    {!Planning_graphql_normalize} and {!Board_posts_graphql_j}. The comments
    are the latest ones; [comment_count] of the post counts them all. *)

type author_change =
  | Edit_post of { title : string; body : string }
  | Close_post of { summary : string; successor : string option }
  | Reopen_post

type author_receipt =
  | Post_saved of { unresolved_recipients : string list }
  | Post_saved_without_readback
  | Post_refused of string

val author_body : author_version -> author_change -> Yojson.Safe.t
val decode_author_change :
  author_version -> author_change -> Yojson.Safe.t -> (author_receipt, string) result

module Direct : sig
  type draft = { title : string; body : string; hearth : string option }
  type checked = private { draft : draft; targets : string list }
  type submission = private { id : string; checked : checked }
  type request = Preview of draft | Publish of submission | Recover of submission
  type preview = Readers of checked | Unavailable of string
  type receipt = Created of string | Unconfirmed of string | Refused of string

  val new_submission : checked -> submission
  (** Allocate one UUIDv7 when the author confirms a new post. [Recover]
      reuses that submission, including its original text and readers. *)

  val post_body : request -> Yojson.Safe.t
  (** All calls use the body of POST /graphql. Only a response for a
      particular draft can supply the readers to publish it to. *)

  val decode_preview : draft -> Yojson.Safe.t -> (preview, string) result
  val decode_receipt : Yojson.Safe.t -> (receipt, string) result
end

type board_hearth_entry = {
  name : string;
  count : int;
}

val decode_board_hearths : Yojson.Safe.t -> (board_hearth_entry list, string) result

val encode_board_create :
  title:string ->
  body:string ->
  ?hearth:string ->
  ?attachment_ids:string list ->
  unit ->
  Yojson.Safe.t

val encode_board_comment :
  post_id:string -> content:string -> ?parent_id:string -> unit -> Yojson.Safe.t

val encode_board_vote :
  post_id:string -> direction:[ `Up | `Down ] -> Yojson.Safe.t

val encode_board_comment_vote :
  comment_id:string -> direction:[ `Up | `Down ] -> Yojson.Safe.t

val pin_body : node_id:string -> pinned:bool -> Yojson.Safe.t
(** JSON body of [POST /graphql] for [Mutation.setBoardPostPinned]. *)

val delete_body : node_id:string -> Yojson.Safe.t
(** JSON body of [POST /graphql] for [Mutation.deleteBoardPost]. *)

type memory_board_ref = {
  post_id : string;
  comment_id : string option;
}
