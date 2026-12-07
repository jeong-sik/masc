(** One [binding.sources] or [binding.records] entry of a Lane Add-on
    declaration, put into or taken out of the declaration's TOML text
    (docs/guides/lane-declaration-editor.md). An entry of either array is
    named by its [source_id].

    Text in, text out. Nothing here reads a file, loads a package or takes a
    lock, and nothing decides whether the edited declaration is valid: the
    declaration loader does that when the text is saved.

    The lines are changed by {!Toml_line_editor}, so comments and every line
    the request does not name stay as they are. That editor does not know an
    entry's sub-tables and answers [Ok] for some spellings it cannot edit, so
    its result is never trusted on its own: the edited text is parsed with the
    loader's parser and must read as the original document with the request
    applied, and with nothing else changed. *)

type change =
  | Add_source of { source_id : string; fields : (string * Toml_line_editor.value) list }
      (** A new entry after the last one. Refused when the id is taken. *)
  | Replace_source of { source_id : string; fields : (string * Toml_line_editor.value) list }
      (** The entry with this id holds [source_id] and [fields] afterwards and
          nothing else. Refused when no entry has the id. *)
  | Remove_source of { source_id : string }
  | Add_record of { source_id : string; fields : (string * Toml_line_editor.value) list }
      (** {!Add_source} for a [binding.records] grant. *)
  | Replace_record of { source_id : string; fields : (string * Toml_line_editor.value) list }
      (** {!Replace_source} for a [binding.records] grant. *)
  | Remove_record of { source_id : string }
      (** Taking out the last grant leaves [records = []], as taking out the
          last source leaves [sources = []]. *)

(** Why a text is not edited. The first group is read off the text as it was
    given, judging only the array the change names; the second is found only
    after the lines were changed. *)
type uneditable =
  | Text_does_not_parse
  | Value_left_open
      (** The line editor reads a value as still open at the end of the text,
          though the loader's parser reads the text: a basic string continued
          over a line break with a backslash, with a bracket on its second
          line, is one. *)
  | Binding_set_by_a_top_level_key
      (** A dotted key or an inline table before the first header. *)
  | Binding_is_not_a_table
  | Sources_is_an_inline_array_with_entries
  | Sources_is_not_an_array
  | Entry_without_a_one_line_source_id
  | Entries_share_a_source_id
  | Records_is_an_inline_array_with_entries
  | Records_is_not_an_array
  | Record_entry_without_a_one_line_source_id
  | Record_entries_share_a_source_id
  | Line_editor_refused
  | Edited_text_does_not_parse
  | Edited_text_reads_differently
      (** The lines changed and the result parses, but not as the request
          applied to the original document. *)

type refusal =
  | Invalid_request of string
  | No_such_source of string
  | Source_exists of string
  | No_such_record of string
  | Record_exists of string
  | Uneditable_form of uneditable

type request = { source_text : string; change : change }

val request_of_json : Yojson.Safe.t -> (request, refusal) result
(** [{"source_text", "change": {"kind", "source_id", "fields"}}]. An unknown
    key, a key given twice, an unknown [kind], [fields] on a removal, a
    [source_id] inside [fields] and a field value that is not a string, an
    integer, a float, a boolean or an array of strings are each an
    {!Invalid_request}. The keys of [fields] are not chosen here. *)

val edit : string -> change -> (string, refusal) result
(** The text with the change applied. The form of the text is judged before
    the id, so a text that is not edited answers {!Uneditable_form} whether or
    not it holds the id. A replacement with the values the entry already holds
    answers the given text byte for byte. *)

val refusal_code : refusal -> string
(** ["invalid_request"], ["no_such_source"], ["source_exists"],
    ["no_such_record"], ["record_exists"] or ["uneditable_form"]. *)

val refusal_message : refusal -> string
