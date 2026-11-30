(** JSON values in the form JSON Schema 2020-12 compares them.

    Numbers compare by value: [1] and [1.0] are the same number, an integer
    is a number with no fractional part (validation spec §6.1.1), and an
    integer of any size compares exactly with a fraction. A literal with a
    fraction or an exponent is read as binary64 first, the way JavaScript
    and Python's json read it, so [1.0000000000000000001] is the integer 1.

    {!of_yojson} refuses what is not JSON rather than carrying it into a
    comparison: NaN, Infinity, a literal beyond binary64's range, and a
    member name that appears twice in one object. Yojson itself also reads
    comments and unquoted member names; such input parses as the JSON it
    spells. *)

type number

type t = private
  | Null
  | Bool of bool
  | Number of number
  | String of string
  | Array of t list
  | Object of (string * t) list
      (** Member names are unique; members keep the order they were written in. *)

type parse_error =
  | Non_finite_number of { pointer : string }
  | Duplicate_member of { pointer : string; name : string }

val of_yojson : Yojson.Safe.t -> (t, parse_error) result
val parse_error_to_string : parse_error -> string

val equal : t -> t -> bool
(** JSON Schema equality: numbers by value, objects regardless of member
    order, and a boolean never equals a number. *)

val compare_number : number -> number -> int
val is_integer : number -> bool

val to_int : number -> int option
(** The number when it is an integer that fits an OCaml [int]. *)

val number_to_string : number -> string

val pointer_append : string -> string -> string
(** [pointer_append pointer token] extends an RFC 6901 pointer by one
    reference token, escaping [~] as [~0] and [/] as [~1]. The document root
    is the empty pointer. *)
