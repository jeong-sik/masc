(** What a [share] table would show, for the operator who wrote it (RFC
    accounts-read-a-running-installation 3.7).

    {!t} holds names and counts and nothing else: no title, body or author of a
    post and no content of a wiki page or an artifact can reach it. The server
    builds it from the table in runtime.toml as the file is now, and
    [masc share show] reads it back with {!of_yojson}. *)

(** What the shared routes find behind a chosen name. *)
type state =
  | Found
  | Missing
  | Unreadable  (** It is there and does not read. *)

(** One chosen hearth. [public], [unlisted] and [internal] are the posts the
    shared routes show; [direct] posts are in the hearth too and are never
    shown. [comments] adds up what the shown posts count, [post_attachments]
    counts the distinct attachment ids of the shown posts, and [oldest] and
    [newest] are the [created_at] of the shown posts. [sub_board] is whether a
    sub-board has this hearth as its slug. *)
type hearth =
  { name : string
  ; public : int
  ; unlisted : int
  ; internal : int
  ; direct : int
  ; comments : int
  ; post_attachments : int
  ; oldest : float option
  ; newest : float option
  ; sub_board : bool
  }

type table =
  | Table_read
  | Table_unreadable of string
      (** What {!Share_config.load} said. A server that holds a table that read
          keeps using it, and answers 503 on every shared route after a
          restart until the file is fixed. A server that holds none, or one
          that did not read, answers 503 now or on the next request. *)

type t =
  { table : table
  ; restart_needed : bool
      (** The server holds another table than the file has now. *)
  ; board_hearths : hearth list  (** In the order of the table. *)
  ; wiki_pages : (string * state) list  (** [slug] and what is behind it. *)
  ; artifacts : (string * state) list  (** [id] and what is behind it. *)
  }

val restart_needed :
  active:(Share_config.t, string) result option ->
  on_disk:(Share_config.t, string) result ->
  bool
(** Whether the server holds another table than the file has now. [false]
    while the server has not read a table yet, because the next shared request
    reads the file, and [false] when neither table reads, because every shared
    route answers 503 under either. *)

val hearth_rows :
  Share_config.t -> sub_board_slugs:string list -> Board.post list -> hearth list
(** One row for each hearth of {!Share_config.board_hearths}. [posts] are the
    posts of those hearths as the operator reads them, [Direct] ones included.
    A post counts as shown exactly when [Shared_post.selected] says so. *)

val unreadable_table : restart_needed:bool -> string -> t
(** A table that did not read, so nothing behind it was looked at. *)

val needs_attention : t -> bool
(** The table did not read, a hearth shows nothing, or a wiki page or an
    artifact is not {!Found}. [restart_needed] is no reason. *)

val to_yojson : t -> Yojson.Safe.t

val of_yojson : Yojson.Safe.t -> (t, string) result
(** The inverse of {!to_yojson}. *)

val render : t -> string list
(** The lines [masc share show] prints. *)
