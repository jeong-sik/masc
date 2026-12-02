(** Channel to guild relation, kept across restarts.

    Discord names a channel's guild only on the messages and channel lists it
    sends. A server binding covers the channels of its guild, so after a
    restart a bound server would cover nothing until the directory refresh has
    read every guild again. This registry writes each relation down as it is
    learned and reads them back the first time the file is used.

    The file is a derived cache, not the authority: Discord is. It is only
    appended to, one line per new or changed relation, and nothing treats its
    absence or loss as data loss. The latest line for a channel wins.

    Registry access retries an unsuccessful load. Appends require a successful
    load. While the file is unavailable, {!find} still answers from relations
    registered in this process. On recovery, those observations take precedence
    over the cached rows for the same channels. *)

type row_error =
  | Not_json of string
  | Not_object
  | Missing_field of string
  | Unexpected_field of string  (** Unknown, or written twice. *)
  | Not_string of string
  | Blank_field of string
  | Non_canonical_field of string
      (** Has whitespace around it, which the writer never produces. *)

type error =
  | Read_failed of { path : string; detail : string }
  | Row_invalid of { path : string; line : int; error : row_error }
      (** [line] counts from 1. A blank line is a row and is refused. *)
  | Append_failed of { path : string; detail : string }

val error_to_string : error -> string

type t

val filename : string
(** The file's name beside the Discord binding store. *)

val create : path:(unit -> string) -> t
(** [path] is read at each use, like every other store path, so a registry
    follows a path that is set after it was created. Each distinct path has
    its own relations and keeps its first successful load. *)

val register : t -> channel_id:string -> guild_id:string -> (unit, error) result
(** Remember that [channel_id] is in [guild_id]. The relation is known to this
    process even when the read or append returns an error. A relation missing
    from the file is retried the next time it is named. A blank id is ignored. *)

val register_guild : t -> guild_id:string -> channel_ids:string list -> (unit, error) result
(** {!register} for every channel of one guild, as one write: a guild's channel
    list costs one append whatever its length. *)

val find : t -> channel_id:string -> string option
(** [None] when there is no known relation for [channel_id]. *)

val fault : t -> error option
(** The current load error, or the last append error while relations remain
    unwritten. [None] when neither error applies. *)
