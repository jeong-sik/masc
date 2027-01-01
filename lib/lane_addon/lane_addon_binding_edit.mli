(** One [binding.sources], [binding.records], or [webhooks] entry, a
    package string setting in [binding], or a
    root-table key ([enabled], [run_id], [operator_authority]), changed inside
    a Lane Add-on declaration's TOML text
    (docs/guides/lane-declaration-editor.md). A binding entry is named by its
    [source_id]; a webhook entry is named by its [id].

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
      (** Taking out the last grant leaves [records = []] on one line, as taking
          out the last source leaves [sources = []] on one line. *)
  | Set_binding_string of { key : string; value : string }
      (** Set a single bare key in [binding]. Refuse [sources], [records],
          paths and replacement of a value that is not a string. *)
  | Set_enabled of { enabled : bool }
      (** Set root-table [enabled]. When the key is absent (default [true] in
          {!Lane_addon_config}), setting [true] returns the text byte for byte
          and setting [false] inserts [enabled = false]. *)
  | Set_run_id of { run_id : string }
      (** Replace an existing root-table string [run_id] in place, keeping its
          trailing comment. A blank [run_id] is an {!Invalid_request}. *)
  | Add_webhook of { webhook_id : string; fields : (string * Toml_line_editor.value) list }
      (** Append a new [[[webhooks]]] entry named by [id = webhook_id]. Refused
          when the id is taken. *)
  | Replace_webhook of { webhook_id : string; fields : (string * Toml_line_editor.value) list }
      (** Replace all non-[id] fields of the [[[webhooks]]] entry with this id.
          Refused when no entry has the id. *)
  | Remove_webhook of { webhook_id : string }
      (** Drop the [[[webhooks]]] entry with this id. Removing the last entry
          leaves no [webhooks] key. *)
  | Set_operator_authority of { operator_authority : bool }
      (** Set root-table [operator_authority]. When absent (default [false] in
          {!Lane_addon_config}), setting [false] returns the text byte for byte
          and setting [true] inserts [operator_authority = true]. *)

(** Why a text is not edited. The first group is read off the text as it was
    given, judging only the target the change names (root-table edits do not
    require [binding] to be editable); the second is found only after the lines
    were changed. *)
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
  | Binding_setting_is_not_a_string
  | Sources_is_an_inline_array_with_entries
  | Sources_is_not_an_array
  | Entry_without_a_one_line_source_id
  | Entries_share_a_source_id
  | Records_is_an_inline_array_with_entries
  | Records_is_not_an_array
  | Record_entry_without_a_one_line_source_id
  | Record_entries_share_a_source_id
  | Enabled_is_not_a_boolean
  | Run_id_is_not_a_string
  | Webhooks_is_an_inline_array_with_entries
  | Webhooks_is_not_an_array
  | Webhook_entry_without_a_one_line_id
  | Webhook_entries_share_an_id
  | Operator_authority_is_not_a_boolean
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
  | No_such_webhook of string
  | Webhook_exists of string
  | Uneditable_form of uneditable

type request = { source_text : string; change : change }

val request_of_json : Yojson.Safe.t -> (request, refusal) result
(** [{"source_text", "change": ...}] where [change] is
    [{"kind", "source_id", "fields"}] for binding additions/replacements,
    [{"kind", "source_id"}] for binding removals,
    [{"kind": "set_binding_string", "key", "value"}] for a string setting,
    [{"kind", "webhook_id", "fields"}] for webhook additions/replacements,
    [{"kind", "webhook_id"}] for webhook removals,
    [{"kind": "set_enabled", "enabled"}] for [Set_enabled],
    [{"kind": "set_run_id", "run_id"}] for [Set_run_id], or
    [{"kind": "set_operator_authority", "operator_authority"}] for
    [Set_operator_authority]. Webhook [fields] additionally allow flat
    string-valued JSON objects such as [identity]. The [deliver_when] table
    follows {!Lane_webhook_condition.parse}, including string choices,
    booleans and integer comparisons. *)

val edit : string -> change -> (string, refusal) result
(** The text with the change applied. The form of the text is judged before
    the id, so a text that is not edited answers {!Uneditable_form} whether or
    not it holds the id. A replacement with the values the entry already holds
    answers the given text byte for byte. *)

val refusal_code : refusal -> string
(** ["invalid_request"], ["no_such_source"], ["source_exists"],
    ["no_such_record"], ["record_exists"], ["no_such_webhook"],
    ["webhook_exists"] or ["uneditable_form"]. *)

val refusal_message : refusal -> string
