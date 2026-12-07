(** What a settings field holds, as the configuration schema endpoint reports
    it. A client picks the editor for a field from this kind alone, never from
    the key name or the stored value. *)
type t =
  | Boolean
  | Integer of { min_inclusive : int option; max_inclusive : int option }
  | Float of {
      min_inclusive : float option;
      min_exclusive : float option;
      max_inclusive : float option;
    }
  | Line  (** One line of text. A line break is not part of the value. *)
  | Text  (** Text of any number of lines. Line breaks are part of the value. *)
  | Enum of { first : string; rest : string list }
      (** One of the listed values. The list has at least one value. *)
  | String_list
  | Structured
  | Secret

val enum_of_choices : string list -> t
(** [Enum] over the given values. With no values there is nothing to pick
    from, so the field is a free [Line]. *)

val wire_members : t -> (string * Yojson.Safe.t) list
(** The ["type"] member, with ["range"] for a number and ["enum_values"] for
    an enum. ["type"] is one of ["boolean"], ["integer"], ["float"],
    ["string"] ([Line]), ["text"], ["enum"], ["string_list"], ["structured"],
    ["secret"]. *)
