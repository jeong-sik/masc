(** Comment-preserving, line-based TOML editing.

    The editor updates selected table keys without parsing and re-emitting the
    whole file, so comments, blank lines, and unrelated table content remain
    byte-for-byte stable. *)

val escape_string : string -> string
(** Escape a TOML basic string payload. *)

val render_key : string -> string
(** A key or one table-path segment as TOML spells it: bare when it is only
    letters, digits, underscore and dash, quoted otherwise. *)

val render_path : string list -> string
(** Render each key independently so literal dots stay inside their segment. *)

val scalar_line : key:string -> value:string -> string
(** Render [key = "value"]. *)

val split_lines : string -> string list * bool
(** Split content into lines and whether it ended with a trailing newline. *)

val join_lines : string list -> trailing_newline:bool -> string
(** Join lines, optionally restoring a final newline. *)

type header =
  | Table of string list
  | Table_array of string list
(** A table header by the key path the TOML grammar reads out of it: [Table]
    for [[a.b]], [Table_array] for [[[a.b]]]. Keys are unescaped. *)

val header_of_line : string -> header option
(** The header [line] opens, when the line parses on its own as one empty
    table and nothing else. Whitespace, quoting and a trailing comment are
    the grammar's to read; a line that does not parse alone is [None]. *)

val is_table_header : string -> bool
(** Return [true] when [header_of_line line] is a header of either kind. *)

val header_trailing_comment : string -> string option
(** The comment after a header line, with the spaces before it:
    [Some "  # note"] for [\[a.b\]  # note]. [None] when the line is not a
    header or carries no comment. A [#] inside a quoted key is not one. *)

val is_table : path:string -> string -> bool
(** Return [true] when [line] opens the standard table [[path]], compared by
    the key path the grammar reads from each. *)

val has_table : string -> path:string -> bool
(** Whether a header opens the standard table [[path]]. Dotted keys, a value
    written inside its parent and the headers of its children can hold a table
    too. None of them gives an editor a section to add to or to take out. *)

val table_paths : string -> string list list
(** The key path of every standard table a header opens, in file order. *)

val comment_count : string -> int
(** How many comments the text holds. No edit here writes one, so what an edit
    leaves fewer of went with the value or the table it replaced. *)

val split_at : int -> 'a list -> 'a list * 'a list
(** Split a list at [n], returning [(prefix, suffix)]. *)

val find_index : ('a -> bool) -> 'a list -> int option
(** Return the zero-based index of the first matching element. *)

val structural_lines : string list -> bool list
(** For each line, whether it begins outside every value opened on an earlier
    line. A header, key or comment is structure only on such a line: inside a
    triple-quoted string or a multi-line array the same text is data. *)

val mask_values
  :  secret:(table:string list -> string -> bool)
  -> mask:string
  -> string list
  -> string list
(** The same lines with [mask] in place of every value whose key, as it is
    spelled left of the [=], is [secret]: at the top of a table, inside an
    inline table and inside an array of them, on however many lines it is
    written. The text of a string is not read. [table] is the path of the table
    the key is in: that of the header above it, then the keys of the inline
    tables around it.

    A comment is read as TOML text of its own, one line at a time, so a setting
    commented out on one line is masked too, as a key of the tables commented
    out above it and as one of the table the file is in. Only a header with a
    comment line of its own counts, not one after other text. A value commented
    out over several lines is masked on its first line only, and a quote left
    open in the prose of a comment hides the settings after it on that line from
    this reading. *)

val skip_value : opening:string -> string list -> string list option
(** Advance past the continuation lines of an assignment opened on [opening],
    returning the remaining lines starting at the next structural line. [None]
    when the lines run out with that value still open: the caller cannot tell
    where it ends, and taking every remaining line as the value would drop
    them. *)

type unclosed_value =
  { line : int  (** 1-based line the value opens on *)
  ; key : string option  (** its key, as {!key_of_line} reads it *)
  }
(** A value still open at the end of the file. Every later header and key then
    reads as part of that value, so the editors below refuse the file rather
    than guess where the value ends: a guess drops the lines after it and still
    loads. The opening line itself is not kept, since it may carry a secret. *)

val unclosed_value_message : unclosed_value -> string

val find_unclosed_value : string list -> unclosed_value option
(** The value still open when [lines] (from {!split_lines}) run out: a value
    left open runs a span located by {!structural_lines} to the end of the
    file. {!readable_lines} checks this first. *)

type refusal =
  | Unclosed of unclosed_value
      (** The file has a value left open; see {!unclosed_value}. *)
  | Unparsable of string
      (** The file does not parse as TOML; the parser's message. The scanner
          behind {!structural_lines} counts brackets and quotes and nothing
          more, so it can read such a file as closed: a stray closing bracket
          further down closes an array the grammar never closes. An edit would
          then replace the lines in between as the array's continuation, and
          the file that comes out loads with them gone. *)
  | Key_held_as_table of string
      (** The key the edit names, as a dotted path, is a table: a dotted key in
          its table starts with it ([key.x = 1]), or a header names a table
          under it ([\[path.key\]], [\[\[path.key.x\]\]]). There is no
          [key] line to rewrite, and a [key = value] line beside the table
          would make the loader refuse the file. *)
(** Why an editor below changed nothing. *)

val refusal_message : refusal -> string

val readable_lines : string -> (string list * bool, refusal) result
(** [split_lines content] when the editors may change [content]: every value
    closes ({!find_unclosed_value}) and the whole text parses as TOML. A writer
    that replaces a span it located by {!structural_lines} checks this first.
    A file that fails is refused as it is; nothing in it is repaired. *)

val key_path_of_string : string -> string list option
(** The key path a text spells when all of it is one, as it stands between the
    brackets of a header or left of an [=]: [a.b] is [["a"; "b"]] and ["a.b"]
    is [["a.b"]]. [None] for any other text, an empty one included, so a path
    has at least one key. {!render_path} spells it again. *)

val key_path_of_line : string -> string list option
(** Return the key path of a [key = value] line, if present. A bare dotted key
    splits into its segments ([a.b] is [["a"; "b"]]), while a quoted segment
    keeps its dots (["a.b"] is [["a.b"]]), so the two spellings never collide. *)

val key_of_line : string -> string option
(** Return the assignment key in a [key = value] line, if present, with the
    path segments joined by ['.']. Prefer {!key_path_of_line} for comparison. *)

val edit_table_scalar :
  string -> path:string -> key:string -> value:string option ->
  (string, refusal) result
(** Set or remove a scalar key inside [[path]]. A key the table does not hold
    yet goes below its last value line, above the blank lines and comments
    that trail the table; the other [edit_table_*] setters place one the same
    way. Every [edit_table_*] setter answers [Error] and changes nothing for a
    file {!readable_lines} refuses, and for a key the table holds as a table
    ([Key_held_as_table]), whether setting or removing it. *)

val edit_table_multiline_array :
  string -> path:string -> key:string -> values:string list ->
  (string, refusal) result
(** Set a multi-line string array key inside [[path]]. *)

val edit_table_int :
  string -> path:string -> key:string -> value:int -> (string, refusal) result
(** Set a typed integer while retaining unrelated lines and comments. *)

val edit_table_bool :
  string -> path:string -> key:string -> value:bool -> (string, refusal) result
(** Set a typed boolean while retaining unrelated lines and comments. Bare
    [true]/[false], not a quoted string: a reader that expects a boolean
    refuses ["true"]. When replacing an existing boolean, its trailing
    comment and preceding whitespace are retained. *)

val edit_table_float :
  string -> path:string -> key:string -> value:float -> (string, refusal) result
(** Set a typed float while retaining unrelated lines and comments. The value
    always carries a decimal point or exponent, so a reader that expects a
    float does not read it back as an integer. *)

(** {1 Array-of-tables entries} *)

type value =
  | String of string
  | Int of int
  | Float of float
  | Bool of bool
  | String_list of string list
      (** An array of basic strings, written on one line: [key = []] or
          [key = ["a", "b"]]. A grant's [visibilities] and [paths] are such
          arrays. *)
  | Inline_table of (string * value) list
      (** A one-line table that preserves nested values and their types:
          [key = { "/amount" = { gte = 50000 } }]. *)
(** A typed entry field. One [\[\[a.b\]\]] entry mixes types — a voice endpoint
    carries [id] and [kind] strings, an [enabled] bool and a [timeout_seconds]
    float in the same table — so a writer that rendered every field as a string
    would quote the bool and the loader would refuse it by type. *)

val value_line : key:string -> value:value -> string
(** Render [key = value] in TOML's spelling for the type. A [Float] always keeps
    a point or an exponent, so it does not read back as an integer. A
    [String_list] is one line, whatever its length. Replacing a key that
    holds a multi-line array takes every line of that array, and the comment
    after its closing bracket stays on the new line. *)

val add_table : string -> path:string -> (string, refusal) result
(** Append the header [[path]], with nothing under it, when the text has none. *)

val edit_table_value :
  string -> path:string -> key:string -> value:value option ->
  (string, refusal) result
(** Set or remove a typed key inside [[path]], appending [[path]] when absent
    and [value] is [Some _]. Same placement, trailing-comment, and
    [Key_held_as_table] rules as {!edit_table_scalar}. *)

val edit_table_rows :
  string -> path:string -> key:string -> rows:(string * value) list list ->
  (string, refusal) result
(** Set [key] inside [[path]] to an array of inline tables, one on each line:
    {v
steps = [
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
]
    v}
    An array already there is replaced whole, the comments between its elements
    included. Same placement, trailing-comment and [Key_held_as_table] rules as
    {!edit_table_multiline_array}. *)

val edit_table_row :
  string -> path:string -> key:string -> row:(string * value) list option ->
  (string, refusal) result
(** Set [key] inside [[path]] to one such row, or remove it. Same rules as
    {!edit_table_value}. *)

type nested_edit_error =
  | Invalid_document
  | Unclosed_nested_value of unclosed_value
  | Unreachable_table

val nested_edit_error_message : nested_edit_error -> string

val edit_nested_scalar :
  string -> path:string list -> key:string -> value:value option ->
  (string, nested_edit_error) result
(** Set a scalar on a standard, inline, dotted, or absent table. [None]
    removes that exact key. Only the owning declaration is rewritten. Comments
    between the texts of a list go above its new line.
    The parsed result must match the requested edit and preserve the other
    values in the document. *)

val edit_nested_values :
  string -> (string list * string * value option) list ->
  (string, nested_edit_error) result
(** {!edit_nested_scalar} for several keys, each with the path of its table,
    in one reading of the document. An error returns no partial document. *)

val edit_fields_in_table :
  string -> table:string -> (string * Otoml.t option) list ->
  (string, nested_edit_error) result
(** Apply key edits in order relative to a table in the original document.
    The table and keys are TOML paths, including quoted segments. [None] removes
    that exact field. The nested editor checks the original document and
    compares the final document with the ordered edits applied to the parsed
    original, including fields inside inline tables. An error returns no
    partial document. Standard tables and table arrays are not assignment values. *)

type entry_error =
  | Inline_key_at_path of string
      (** The parent table already assigns this path as a key. An empty endpoint
          list is spelled [endpoints = []] today, and opening
          [[[...endpoints]]] beside it makes the file refuse to load: a table
          duplicated by an array of tables. *)
  | Standard_table_at_path of string
      (** The path already exists as a standard table [[a.b]]. One path cannot
          be both spellings, and a line editor cannot merge them. *)
  | Entry_refused of refusal
      (** The file is one {!readable_lines} refuses, or a named field is a
          table in the entry: a dotted key in the entry or a header under the
          entry's path opens it. *)

val entry_error_message : entry_error -> string

val is_table_array : path:string -> string -> bool
(** Return [true] when [line] opens the array-of-tables [\[\[path\]\]], compared
    by the key path the grammar reads from each. The array-of-tables counterpart
    of {!is_table}, which answers [false] for the same path. *)

val table_array_entry_ids : string -> path:string -> id_key:string -> string list
(** The [id_key] value of every [\[\[path\]\]] entry, in file order. An entry
    carrying no [id_key] line, or one whose value is not a string, is skipped:
    {!upsert_table_array_entry} cannot address it either. *)

val upsert_table_array_entry
  :  string
  -> path:string
  -> id_key:string
  -> id:string
  -> fields:(string * value option) list
  -> (string, entry_error) result
(** Set [fields] on the [\[\[path\]\]] entry whose [id_key] is [id], appending a
    new entry after the last existing one when no entry carries that id.

    Only the lines named in [fields] are written. Every other line in the entry —
    comments, blanks, fields not named — passes through unchanged, and a named
    field the entry does not have yet goes below the entry's last value line,
    above the blank lines and comments that trail the entry.

    A field whose value is [None] is dropped from the entry, the way
    {!edit_table_scalar} removes a key. Switching an endpoint from a hosted
    provider to a local one has to drop [api_key_env]: left behind, it would
    send an Authorization header the local server never asked for, and the
    endpoint would answer 401 rather than fall through the chain.

    [id_key] is skipped if it also appears in [fields]: [id] is the one source of
    the entry's identity, and writing a second spelling of it from the field list
    would let the two disagree.

    Refused, writing nothing, when the path already exists in another shape --
    see {!entry_error}. A line editor can add an entry beside other entries; it
    cannot reconcile an array-of-tables with a key or a standard table of the
    same path, and producing a file the loader rejects is worse than saying so.

    Every entry carrying [id] is addressed, not only the first. Two entries
    claiming one id is already a configuration this editor cannot choose
    between, and applying to each keeps the call meaning what it says rather
    than picking one silently and leaving the other to be found later. *)

val edit_entry_at
  :  string
  -> path:(string * int) list
  -> (string * value option) list
  -> (string option, refusal) result
(** Set or remove fields of the entry that [path] counts its way to, from zero:
    [["channels", 0; "shows", 4]] is the fifth [\[\[channels.shows\]\]] below the
    first [\[\[channels\]\]]. Its other lines stay, as for
    {!upsert_table_array_entry}. Comments among the values of a string list
    stay above its replacement. [None] when no header opens that entry, such as
    for an array written as a value. *)

val remove_entry_at : string -> path:(string * int) list -> (string option, refusal) result
(** Drop that entry and the tables below it, and leave the comments that
    {!remove_table_array_entry} leaves. *)

val add_entry_at
  :  string
  -> path:(string * int) list
  -> key:string
  -> (string * value) list
  -> (string option, refusal) result
(** Put another entry after the last one of the array [key] in the entry at
    [path], or in the whole file when [path] is empty. [None] when the array is
    written as a value, which a header would declare a second time. *)

val remove_table_array_entry
  :  string
  -> path:string
  -> id_key:string
  -> id:string
  -> (string, refusal) result
(** Drop the [\[\[path\]\]] entry whose [id_key] is [id]: its header, its body,
    and any table named under its path, which is that entry's own.

    Two things are left where they are. Comments above the header: an operator
    wrote them about the endpoint, nothing in the text says where that block
    begins, and the whisper endpoint in a live runtime.toml carries twelve lines
    of measured notes above its header -- a rule that swallowed them would
    delete the reason the setting exists. And a comment block sitting just above
    the NEXT header, with the blank lines separating it: that block documents
    the header below it, not this entry.

    Every entry carrying [id] is dropped, not only the first. *)

type table_removal =
  | Table_removed of string  (** The content without the table. *)
  | Table_absent
      (** No line opens [[path]] as a standard table. A table written inline in
          its parent ([[a]] then [b = { ... }]) is absent here: this editor
          removes only a table that has its own header. *)
  | Table_removal_refused of refusal
      (** The file is one {!readable_lines} refuses, so nothing was removed. *)

val remove_table : string -> path:string -> table_removal
(** Drop the standard table [[path]]: its header, its body, and any table named
    under its path. Comments above the header and a comment block documenting
    the next header stay where they are, for the reasons
    {!remove_table_array_entry} gives. *)

type table_rename =
  | Table_renamed of string
  | Table_rename_absent
  | Table_rename_conflict
  | Table_rename_refused of refusal

val rename_table : string -> path:string -> to_path:string -> table_rename
(** Rewrite the header of the standard table at [path] to name [to_path],
    leaving its body and the comments around it untouched. [Table_rename_absent]
    when the file has no such header -- an inline or dotted declaration has
    none to rewrite -- and [Table_rename_conflict] when it already declares
    [to_path], which renaming onto would declare the same table twice and fail
    the whole load. *)
