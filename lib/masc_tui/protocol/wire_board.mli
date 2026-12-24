(** Board wire codecs: posts, threads, hearths, votes, and the write bodies. *)

open Masc_tui_core

(** {1 Endpoint Builders} *)

type board_sort = Board_posts_graphql_t.board_sort_order =
  | Sort_hot
  | Sort_trending
  | Sort_recent
  | Sort_updated
  | Sort_discussed

val board_list_path :
  ?sort_by:board_sort ->
  ?hearth:string ->
  ?signal_only:bool ->
  ?limit:int ->
  ?offset:int ->
  unit ->
  string
(** [GET /graphql] path of [Query.boardPosts] for the Board feed. *)

val board_post_path :
  post_id:string -> ?comment_offset:int -> ?comment_limit:int -> unit -> string
(** [GET /graphql] path of [Query.boardPost] for a Board thread. *)

val board_hearths_path : string
val board_comment_path : string
val board_vote_path : string
val board_comment_vote_path : string
val board_pin_path : string
val board_delete_path : string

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
(** An audio or MIDI entry of [meta.attachments]. *)

type board_post = {
  id : string;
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
  succession_chain_root_id : string option;
  chain_depth : int option;
  is_signal : bool;
  pinned : bool;
  attachments : Wire_attachment.t list;
  typed_media : board_typed_media list;
}

type board_comment = {
  id : string;
  post_id : string;
  parent_id : string option;
  author : string;
  body : string;
  created_at_unix : float;
  score : int;  (** [votes_up - votes_down] from the server row. *)
  attachments : Wire_attachment.t list;
}

type board_feed = {
  posts : board_post list;
  count : int;
  sort_by : string;
  signal_only : bool;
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
    {!Planning_graphql_normalize} and {!Board_post_graphql_j}. *)

type board_post_extras = {
  audience_label : string option;
  closed_by : string option;
  closed_successor_id : string option;
  flair_label : string option;
  reaction_summary : string option;
}

type board_feed_meta = {
  has_more : bool;
  filtered_out_count : int;
  signal_scan_truncated : bool;
  post_extras : (string * board_post_extras) list;
}

type board_comment_page = {
  offset : int;
  returned : int;
  total : int;
  next_offset : int option;
}

type board_thread_meta = {
  post_id : string;
  post_extras : board_post_extras option;
  comment_page : board_comment_page option;
  comment_audiences : (string * string) list;
}

val decode_board_feed_meta : Yojson.Safe.t -> (board_feed_meta, string) result
(** Decodes feed pagination and post-extras metadata from a GraphQL
    [Query.boardPosts] response. *)

val decode_board_thread_meta : Yojson.Safe.t -> (board_thread_meta, string) result
(** Decodes thread post-extras, comment pagination, and comment audiences from
    a GraphQL [Query.boardPost] response. *)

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

val encode_board_pin : post_id:string -> pinned:bool -> Yojson.Safe.t
val encode_board_delete : post_id:string -> Yojson.Safe.t

type memory_board_ref = {
  post_id : string;
  comment_id : string option;
}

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
