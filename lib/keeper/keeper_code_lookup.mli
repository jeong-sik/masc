(** What a Keeper reads when it asks for a name, or for a file's outline
    (RFC keeper-code-question-takes-a-name D1 to D3).

    The answer is text, one place to a line, with paths from the Keeper's
    root. It says what was not looked at: a definition that was not
    recognised is still among the places the name appears, and is never
    reported as missing. A TypeScript alias needs an assignment in the
    lines read from the file. Ctags also labels imports as aliases. While
    there is time, keep reading candidates until the displayed definitions
    are filled. Both answers say how many alias tags lacked confirmation. *)

type failure =
  | Lane of Keeper_sandbox_code_lookup.refusal Keeper_sandbox_tree_read.error
      (** The sandbox refused the path, lacks the program, or did not answer. *)
  | Search_failed  (** [rg] ended with an error and had found nothing. *)
  | Unknown_language of string  (** Ctags does not read this kind of file. *)
  | Outline_unfinished of Keeper_sandbox_code_lookup.ending

val files_told_apart : int
(** How many files Ctags reads for one name. *)

val by_name :
  run:Keeper_sandbox_code_lookup.run ->
  budget_sec:float ->
  root:string ->
  path:string ->
  symbol:string ->
  (string, failure) result
(** The definitions of [symbol] below [path], what is written about them, and
    the other places the name appears. [budget_sec] is for the whole
    question. Without Ctags the places are all there is, and the answer says
    why. *)

val outline :
  run:Keeper_sandbox_code_lookup.run ->
  budget_sec:float ->
  root:string ->
  path:string ->
  (string, failure) result
(** The file's definitions: each line's number and what is written on it. *)
