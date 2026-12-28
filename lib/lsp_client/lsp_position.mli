(** Turning (file, 1-based line, symbol, occurrence) into the (line, column)
    a language server is asked at.

    One owner for the address arithmetic both askers share — the
    [keeper_code_query] tool and the REST question route. Requested lines and
    occurrences are 1-based, the way [Grep] and [Read] report them. Callers
    convert the line to zero-based; {!column_of} already returns the
    zero-based UTF-16 character offset used by the protocol. *)

val line_of_document :
  Lsp_questions.document -> line_index:int -> (string, string) result
(** The line as the document holds it, so the column search is over the same
    bytes the language server is given. [line_index] is 0-based. *)

val columns_of : line:string -> symbol:string -> int list
(** Every byte offset where [symbol] starts on [line]. Finding a column is
    not parsing — the language server still decides what the name means. *)

val unique_literal_line : text:string -> symbol:string -> int option
(** The 1-based line of a single literal match in the document. No candidate
    for overlapping or repeated matches, a match cutting through a Unicode
    identifier (XID_Continue on both sides), empty or multiline names, or
    invalid UTF-8. Only a hint to the caller after a rejected position. *)

val column_of :
  line:string ->
  symbol:string ->
  occurrence:int ->
  line_number:int ->
  (int, string) result
(** The [occurrence]-th (1-based) start of [symbol] on [line], expressed as a
    zero-based UTF-16 code-unit offset for the question pool's LSP requests.
    Unlike {!columns_of}, this is not a byte offset or terminal-cell column.
    Invalid UTF-8 in the line or symbol is refused before dispatch.
    [line_number] identifies a rejected line without returning its contents. *)

val language_of :
  path:string -> (Lsp_process_manager.language, string) result
(** The language a server covers for [path]'s extension, or which
    extensions are covered. *)

val not_in_a_project : path:string -> markers:string list -> string
(** Why a file with no root marker above it is not asked about. [path] is
    the file as the caller named it. One owner for the sentence, whichever
    side of the sandbox walked the tree. *)
