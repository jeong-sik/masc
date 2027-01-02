(** What a Keeper reads when it asks for a name, or for a file's outline
    (RFC keeper-code-question-takes-a-name D1 to D3).

    The answer is text, one place to a line, with paths from the Keeper's
    root. It says what was not looked at: a definition that was not
    recognised is still among the places the name appears, and is never
    reported as missing. A TypeScript alias needs an assignment in the
    lines read from the file. Ctags also labels imports as aliases. While
    there is time, read batches of source excerpts until the displayed
    definitions are filled or the search's candidate budget is exhausted.
    Unchecked aliases and tags without a matching assignment in the
    excerpts are counted separately in a name search. *)

type failure =
  | Lane of Keeper_sandbox_code_lookup.refusal Keeper_sandbox_tree_read.error
      (** The sandbox refused the path, lacks the program, or did not answer. *)
  | Search_failed  (** [rg] ended with an error and had found nothing. *)
  | Unknown_language of string  (** Ctags does not read this kind of file. *)
  | Outline_unfinished of Keeper_sandbox_code_lookup.ending

(** A recognised definition of the queried symbol, with optional excerpt and
    attached documentation comment. *)
type definition_entry =
  { path : string  (** File path relative to the Keeper's root. *)
  ; line : int  (** 1-based line number of the definition. *)
  ; declaration : string option
      (** Single-line declaration excerpt around [line]; [None] when the
          source window was not read or was blank. *)
  ; comment : string option
      (** Documentation comment attached to the declaration, if any. *)
  }

(** Non-definition occurrences of the queried symbol in one file. *)
type other_file_hits =
  { path : string  (** File path relative to the Keeper's root. *)
  ; lines : int list  (** Sorted unique 1-based line numbers. *)
  }

(** Typed result of looking up a symbol by name under a Keeper's tree. *)
type by_name_result =
  { symbol : string
  ; place : string  (** Display name of the searched root or path. *)
  ; definitions : definition_entry list
  ; other_places : other_file_hits list
  ; search_truncated : bool
      (** [true] when the underlying [rg] search hit its byte or time limit, or
          ended with an error after finding partial hits. *)
  ; definitions_complete : bool
      (** [true] iff every matched file was inspected by Ctags and every
          candidate excerpt check completed; [false] when [rg] stopped early,
          Ctags was unavailable/capped/timed out/could not read a file, or
          source excerpt checks did not finish. *)
  ; truncated : bool
      (** [true] when either [search_truncated] is [true] or
          [not definitions_complete]. *)
  ; notes : string list
      (** Caveats explaining anything not inspected (missing Ctags, file cap,
          size/time limits, unchecked TypeScript aliases). *)
  }

val files_told_apart : int
(** How many files Ctags reads for one name. At most this many source
    windows are read for that search, including multiple hits in one file. *)

val by_name_structured :
  exclude_confidential:bool ->
  run:Keeper_sandbox_code_lookup.run ->
  budget_sec:float ->
  root:string ->
  path:string ->
  symbol:string ->
  (by_name_result, failure) result
(** Structured definitions and other occurrences of [symbol] below [path].
    When [exclude_confidential] is [true], confidential targets and files are
    excluded before searching, Ctags classification, counting, and excerpt
    reads, and a target swap between stages fails immediately with
    {!Keeper_sandbox_code_lookup.Place_changed} or
    {!Keeper_sandbox_code_lookup.Confidential_path}. All text fields in the
    returned {!by_name_result} are sanitized UTF-8. *)

val format_by_name : by_name_result -> string
(** Render a {!by_name_result} into the concise line-oriented text format
    returned to Keepers by {!by_name}. *)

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
