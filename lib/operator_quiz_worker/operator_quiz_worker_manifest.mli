(** What the worker takes from its package, written into the binary:
    [revision] and [[resources] max_reply_bytes] from [lane.toml], and the
    note preparation, author and grade prompts. *)

type t = private {
  revision : string;  (** the worker's serverInfo version *)
  max_reply_bytes : int;  (** the largest reply line the host reads, newline included *)
  prompts : Operator_quiz.Flow.prompts;
}

val of_files : (string -> string option) -> (t, string) result
(** Reads [lane.toml], [prompts/notes.md], [prompts/author.md] and [prompts/grade.md] through
    the reader. A missing file, a manifest that does not parse, a blank
    [revision] or a [max_reply_bytes] that is not a positive integer is an
    error that names it. *)

val load : unit -> (t, string) result
(** {!of_files} over the files written into the worker. *)
