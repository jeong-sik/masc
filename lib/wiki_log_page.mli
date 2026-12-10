(** One page of the wiki's [log.md], as the dashboard and the TUI read it.

    The route [GET /api/v1/wiki/log] and the GraphQL field [Query.wikiLog]
    build their answer here, so the two cannot say different things about the
    same file. {!Wiki_log} parses the lines; this module adds the author and
    the note that the parser leaves in the raw text, and cuts the page. *)

val read_raw : base_path:string -> (string * Wiki_log.t, string) result
(** The raw text of [log.md] and what {!Wiki_log.parse} reads from it. A wiki
    with no [log.md] gives [("", Wiki_log.empty)]; a file that exists and does
    not read gives [Error]. *)

type entry =
  { idx : int  (** Position among the readable lines, counted from 0. *)
  ; written_at : float
  ; action : string
  ; revision : int
  ; page : string
  ; author : string option
  ; note : string option
  }

type t =
  { total_lines : int  (** Readable lines in the whole file. *)
  ; unknown_action : int
  ; unreadable_line : int
  ; limit : int  (** The page size after clamping to [1 .. max_limit]. *)
  ; entries : entry list  (** Newest first. *)
  }

val default_limit : int
val max_limit : int

val read
  :  ?limit:int
  -> ?before_idx:int
  -> ?page:string
  -> base_path:string
  -> unit
  -> (t, string) result
(** [read ~base_path ()] is the newest [limit] lines (default
    {!default_limit}, at most {!max_limit}). [before_idx] keeps only lines
    that come earlier in the file than that position; [page] keeps only the
    lines written for that page. *)

val to_json : t -> Yojson.Safe.t
(** The [data] body of the route's answer. *)
