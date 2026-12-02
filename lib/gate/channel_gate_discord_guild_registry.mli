(** Channel to guild relation, kept across restarts.

    Discord names a channel's guild only on the messages and channel lists it
    sends. A server binding covers the channels of its guild, so after a
    restart a bound server would cover nothing until the directory refresh has
    read every guild again. This registry writes each relation down as it is
    learned and reads them back the first time the file is used.

    The file is a derived cache, not the authority: Discord is. It is only
    appended to, one line per new or changed relation, and nothing treats its
    absence or loss as data loss. The latest line for a channel wins.

    A file that cannot be read is not guessed at: nothing is appended to it
    until the process restarts. A relation that could not be written, because
    of that or because the append failed, is returned as [Error] by every
    {!register} that names it again, and {!fault} reports why. The relations
    registered in this process still answer {!find}. *)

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
    its own relations and is read once per process. *)

val register : t -> channel_id:string -> guild_id:string -> (unit, error) result
(** Remember that [channel_id] is in [guild_id]. The relation is known to this
    process even when [Error] is returned; the error says why the file does not
    hold it. A relation that is not on file is written again the next time it
    is named, so a failed write is not forgotten. A relation already on file is
    not written again. A blank id is ignored. *)

val register_guild : t -> guild_id:string -> channel_ids:string list -> (unit, error) result
(** {!register} for every channel of one guild, as one write: a guild's channel
    list costs one append whatever its length. *)

val find : t -> channel_id:string -> string option

val fault : t -> error option
(** Why the file at the current path is not being kept up: it could not be
    read (read first when it has not been yet), or the last append failed and
    no later one has succeeded. [None] for a missing file and for a file that
    is up to date. *)
