(** Strict JSON field readers shared across wire decoders.
    These functions retain wire contracts' distinction between required,
    nullable, and optional fields; malformed values return a field error.
    They perform no I/O and contain no domain or display projection. *)

val member : string -> Yojson.Safe.t -> Yojson.Safe.t
(** A missing member is [Null]. Use [required_member] when absence and null
    must be distinguished. *)

val required_member : Yojson.Safe.t -> string -> (Yojson.Safe.t, string) result
(** A present null remains [Ok Null]; an absent key is an error. *)

val missing_field : string -> ('a, string) result
val field_type_error : string -> string -> Yojson.Safe.t -> ('a, string) result

val optional_string : Yojson.Safe.t -> string -> (string option, string) result
val required_nullable_int_field : Yojson.Safe.t -> string -> (int option, string) result
val required_nullable_float_field : Yojson.Safe.t -> string -> (float option, string) result
val required_nullable_string_field : Yojson.Safe.t -> string -> (string option, string) result
val required_nullable_bool_field : Yojson.Safe.t -> string -> (bool option, string) result
val required_bool_field : Yojson.Safe.t -> string -> (bool, string) result
val require_string_list : Yojson.Safe.t -> string -> (string list, string) result
val required_string_field : Yojson.Safe.t -> string -> (string, string) result
val optional_string_field : Yojson.Safe.t -> string -> (string option, string) result
val required_nullable_nonblank_string_field : Yojson.Safe.t -> string -> (string option, string) result
val optional_bool_field : Yojson.Safe.t -> string -> (bool option, string) result
val optional_float_field : Yojson.Safe.t -> string -> (float option, string) result
val required_int_field : Yojson.Safe.t -> string -> (int, string) result
val required_nonnegative_int_field : Yojson.Safe.t -> string -> (int, string) result
val required_list_field : Yojson.Safe.t -> string -> (Yojson.Safe.t list, string) result
val optional_list_field : Yojson.Safe.t -> string -> (Yojson.Safe.t list, string) result
val required_object_field : Yojson.Safe.t -> string -> (Yojson.Safe.t, string) result
val optional_object_field : Yojson.Safe.t -> string -> (Yojson.Safe.t option, string) result

(** Optional scalar readers accept an absent member or null as [None]; their
    required_nullable siblings reject absence and accept null as [None].
    [optional_list_field] accepts absence or null as an empty list.
    Object/list readers reject a present value of the wrong JSON shape. *)

val int_field_or :
  Yojson.Safe.t -> string -> default:int -> (int, string) result
(** Absence or null selects the caller's default; a malformed integer fails. *)

val decode_list :
  string -> ('a -> ('b, string) result) -> 'a list -> ('b list, string) result
(** Preserve order; report the first failed element with its zero-based index. *)

val optional_int_field : Yojson.Safe.t -> string -> (int option, string) result
val decode_bool_field_or : Yojson.Safe.t -> string -> default:bool -> (bool, string) result
val required_nonempty_string_field : Yojson.Safe.t -> string -> (string, string) result

(** Structured JSON field decoding errors for typed decoders. *)
type decode_error =
  | Invalid_json_syntax of { detail : string }
  | Expected_object of { context : string option; actual : string }
  | Missing_field of { field : string }
  | Object_mismatch of
      { context : string
      ; unknown : string list
      ; repeated : string list
      ; missing : string list
      }
      (** Every name that is wrong; at least one list is not empty. [unknown]
          holds each name the decoder does not state, as often as it occurs.
          [repeated] and [missing] hold only names the decoder states. *)
  | Field_type_mismatch of { field : string; expected : string; actual : string }
  | Invalid_field_value of { field : string; reason : string }
  | Element_error of { context : string; index : int; cause : decode_error }

val decode_error_to_string : decode_error -> string
(** One sentence for a person. The field names of an {!Object_mismatch} come
    from the refused text: control characters are escaped, each name is cut at
    80 bytes and each group at eight names. *)

(** Typed JSON field decoders returning {!decode_error} instead of erased
    strings so callers can dispatch on the failure kind without string matching. *)
module Typed : sig
  val parse_json_string : string -> (Yojson.Safe.t, decode_error) result
  (** Parse raw JSON text, surfacing {!Invalid_json_syntax} on syntax failure. *)

  val object_members :
    context:string ->
    required:string list ->
    ?optional:string list ->
    (string * Yojson.Safe.t) list ->
    (unit, decode_error) result
  (** [object_members ~context ~required ~optional members] accepts [members]
      when they carry every name in [required], no name outside [required] and
      [optional], and no name twice. The rule is {!Object_fields_laws.check},
      proved in [proofs/object_fields]. *)

  val object_fields :
    context:string ->
    required:string list ->
    ?optional:string list ->
    Yojson.Safe.t ->
    ((string * Yojson.Safe.t) list, decode_error) result
  (** {!object_members} of a JSON object, returning its members. Any other JSON
      value fails with {!Expected_object}. *)

  val required_member :
    Yojson.Safe.t -> string -> (Yojson.Safe.t, decode_error) result
  (** Require a JSON object containing the named key. A present [null] remains
      [Ok `Null]; an absent key fails with {!Missing_field}. *)

  val required_string_field :
    Yojson.Safe.t -> string -> (string, decode_error) result
  (** Require a present JSON string field. Absent fails with {!Missing_field};
      present [null] or any non-string fails with {!Field_type_mismatch}. *)

  val optional_string_field :
    Yojson.Safe.t -> string -> (string option, decode_error) result
  (** Absent or [null] returns [Ok None]; any non-string present value fails
      with {!Field_type_mismatch}. *)

  val optional_nonblank_utf8_field :
    Yojson.Safe.t -> string -> (string option, decode_error) result
  (** Absent or [null] returns [Ok None]; a present string must be valid UTF-8
      and non-blank after trimming, otherwise fails with {!Invalid_field_value}. *)

  val required_int_field :
    Yojson.Safe.t -> string -> (int, decode_error) result
  (** Require a present integer (or valid OCaml [int]-range [`Intlit]). *)

  val required_int_range_field :
    Yojson.Safe.t -> string -> min:int -> max:int -> (int, decode_error) result
  (** Like {!required_int_field}, additionally requiring [min <= v <= max]. *)

  val optional_int_range_field :
    Yojson.Safe.t ->
    string ->
    min:int ->
    max:int ->
    (int option, decode_error) result
  (** Absent or [null] returns [Ok None]; a present integer must satisfy
      [min <= v <= max]. *)

  val required_bool_field :
    Yojson.Safe.t -> string -> (bool, decode_error) result
  (** Require a present JSON boolean field. *)

  val decode_list :
    context:string ->
    ('a -> ('b, decode_error) result) ->
    'a list ->
    ('b list, decode_error) result
  (** Preserve element order; wrap the first failed element in
      {!Element_error} with its zero-based index. *)
end

val object_fields :
  context:string ->
  required:string list ->
  ?optional:string list ->
  Yojson.Safe.t ->
  ((string * Yojson.Safe.t) list, string) result
(** {!Typed.object_fields} for a decoder whose errors are sentences. *)

val object_members :
  context:string ->
  required:string list ->
  ?optional:string list ->
  (string * Yojson.Safe.t) list ->
  (unit, string) result
(** {!Typed.object_members} for a decoder whose errors are sentences. *)
