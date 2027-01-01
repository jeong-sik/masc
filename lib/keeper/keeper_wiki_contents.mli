(** The wiki directory observed once at the start of a Keeper turn.
    Direct turns, autonomous turns and previews share this observation. *)

type page = private Named of string | Unnamed

val page_of_file : string -> page
(** A wiki file's basename. Only the name the wiki accepts as a topic
    can enter a request. Any other file only contributes to the count. *)

type t =
  | Off  (** Disabled or no observation requested. *)
  | Listed of page list  (** One per regular page file, in name order. *)
  | Unlisted of string  (** Directory error for the operator log. *)

val observe : base_path:string -> t
(** [wiki_contents.enabled] defaults to true. When off, no filesystem
    access. When on, {!Tool_wiki.list_pages} checks the directory and
    file types. The turn opens neither page contents nor the saved index.
    A name records what was listed. Opening it later can still fail. *)
