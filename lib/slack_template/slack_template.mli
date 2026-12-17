(** Slack Block Kit templates
    ([RFC-a-keeper-answers-slack-with-rich-blocks-and-files] §3.3).

    A template is a block skeleton, the slots that skeleton leaves open, and
    the kind of value each slot takes. A Keeper names a template and gives
    values. {!fill} checks the values and builds the blocks, so a wrong value
    is refused before anything reaches Slack, and a value can never change
    the skeleton.

    This module does not read files and does not send. It does not escape
    mentions or redact secrets; the sender applies those to the filled
    blocks, as it does to blocks a Keeper writes by hand. *)

(** The kind of value a slot takes. The list is closed so that every
    consumer must handle each kind. *)
type slot_kind =
  | Text of { max_chars : int }
      (** A non-empty string of at most [max_chars] characters. *)
  | Integer of { min : int; max : int }
      (** An integer from [min] to [max], both included. *)
  | Rows
      (** A table: an array of rows, the first row the header. Becomes the
          [rows] of a [data_table] block. Header cells are strings. Other
          cells are non-empty strings, which become [raw_text], or numbers,
          which become [raw_number]. The limits are the ones Slack documents
          for [data_table]: 2 to 201 rows counting the header, 1 to 20
          columns, every row the same width, and 20,000 characters across
          all cells. *)

type slot = { name : string; kind : slot_kind; optional : bool }

type t

(** Why {!parse} refuses a template. *)
type refusal =
  | Invalid_id of string
      (** An id is 1 to 40 characters of [a-z], [0-9] and [_]. *)
  | Not_toml of string
  | Missing_field of string  (** [category], [summary] or [blocks]. *)
  | Wrong_field_type of { field : string; expected : string }
  | Skeleton_not_json of string
  | Skeleton_not_block_array
      (** [blocks] must be a JSON array of objects. *)
  | Slot_not_a_table of string
  | Unknown_slot_kind of { slot : string; kind : string }
  | Bad_slot_field of { slot : string; field : string }
      (** A required field of the slot is missing or has the wrong type, or
          its value is out of range. *)
  | Slot_not_declared of string
      (** The skeleton uses a slot that [[slots]] does not declare. *)
  | Slot_unused of string
      (** [[slots]] declares a slot that the skeleton never uses. *)
  | Optional_block_has_required_slot of { optional : string; required : string }
      (** Leaving an optional slot out drops its whole top-level block. A
          block that also holds a required slot would lose that value. *)
  | Example_value_unsupported of string
      (** An [[example]] value is not a string, number, boolean or array. *)
  | Example_refused of fill_error
      (** The [[example]] does not fill the template. *)

(** Why {!fill} refuses the values. *)
and fill_error =
  | Missing_value of string
  | Unknown_value of string
  | Wrong_value_type of { slot : string; expected : string }
  | Text_empty of string
  | Text_too_long of { slot : string; max_chars : int; actual : int }
  | Integer_out_of_range of { slot : string; min : int; max : int; actual : int }
  | Rows_refused of { slot : string; reason : rows_error }

and rows_error =
  | Too_few_rows of int  (** Fewer than 2 rows. *)
  | Too_many_rows of int  (** More than 201 rows. *)
  | Row_not_array of int  (** Row index, 0 for the header. *)
  | No_columns
  | Too_many_columns of int
  | Ragged_row of { row : int; expected : int; actual : int }
  | Header_not_text of { col : int }
  | Empty_cell of { row : int; col : int }
  | Cell_not_text_or_number of { row : int; col : int }
  | Too_many_chars of int  (** Characters across all cells. *)

val parse : id:string -> string -> (t, refusal) result
(** [parse ~id text] reads a template from TOML [text]:

    {v
    category = "Lists of Information"
    summary = "..."
    blocks = '''[ {"type": "header", ...}, ... ]'''

    [slots]
    title = { type = "text", max_chars = 150 }
    note = { type = "text", max_chars = 300, optional = true }
    size = { type = "integer", min = 1, max = 100 }
    rows = { type = "rows" }

    [example]
    title = "..."
    v}

    A slot appears in [blocks] as the node [{"$slot": "name"}]. The template
    is refused unless every slot in [blocks] is declared, every declared slot
    is used, no block mixes optional and required slots, and [[example]]
    fills it. *)

val id : t -> string
val category : t -> string
val summary : t -> string

val slots : t -> slot list
(** Sorted by name. *)

val example : t -> (string * Yojson.Safe.t) list
(** The values of [[example]], sorted by slot name. *)

val fill : t -> (string * Yojson.Safe.t) list -> (Yojson.Safe.t list, fill_error) result
(** [fill template values] checks [values] against the slots and returns the
    blocks.

    - A required slot without a value is refused. A [null] value counts as no
      value.
    - A value for a slot the template does not declare is refused.
    - Each [{"$slot": name}] node is replaced by the checked value as one JSON
      node. Text is never spliced into the skeleton, so a quote or a brace in
      a value cannot break it. The skeleton is walked once, so a value that
      looks like a slot node stays as it is.
    - A top-level block that holds a slot left out is dropped. *)

val refusal_to_string : refusal -> string
val fill_error_to_string : fill_error -> string
