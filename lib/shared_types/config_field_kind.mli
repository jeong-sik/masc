(** One end of a fractional range: the value may sit on it, or must stay
    strictly inside it. *)
type bound =
  | Inclusive of float
  | Exclusive of float

(** What a settings field holds, as the configuration schema endpoint reports
    it. A client picks the editor for a field from this kind alone, never from
    the key name or the stored value. *)
type t =
  | Boolean
  | Integer of {
      min_inclusive : int option;
      max_inclusive : int option;
      unit : Number_unit.t option;
          (** What the number measures. [None] only for a number the file
              holds under a key no schema row declares. *)
    }
  | Float of {
      lower : bound option;
      upper : bound option;
      unit : Number_unit.t option;
    }
  | Line  (** One line of text. A line break is not part of the value. *)
  | Text  (** Text of any number of lines. Line breaks are part of the value. *)
  | Enum of { first : string; rest : string list }
      (** One of the listed values. The list has at least one value. *)
  | Runtime_target of { first : string; rest : string list }
      (** One of the listed runtime or lane ids. A client may also show the
          standing the runtime document gives each one. The list has at
          least one value. *)
  | String_list
  | Structured
  | Secret

val enum_of_choices : string list -> t option
(** [Some (Enum ...)] over the given values; [None] when there are no
    values to pick from. Callers with a static choice list should use
    [enum_of_choices_or_invalid] so an emptied list fails loudly instead
    of silently degrading the field to a free [Line]. *)

val enum_of_choices_or_invalid : string -> string list -> t
(** [enum_of_choices] for a static choice list, raising [Invalid_argument]
    naming the given surface when the list is empty. An empty list here is
    a programming error, not a user state. *)

val runtime_target_of_choices : string list -> t option
(** [Some (Runtime_target ...)] over the given runtime and lane ids; [None]
    when there are none to pick from. *)

val inclusive : bound option -> float option
(** The end's value when the value may sit on it. *)

val exclusive : bound option -> float option
(** The end's value when the value must stay strictly inside it. *)

val wire_members : t -> (string * Yojson.Safe.t) list
(** The ["type"] member, with ["range"] and a known ["unit"] for a number and ["enum_values"] for
    an enum or a runtime target. ["type"] is one of ["boolean"], ["integer"], ["float"],
    ["string"] ([Line]), ["text"], ["enum"], ["runtime_target"],
    ["string_list"], ["structured"], ["secret"]. A float range names each end
    twice, as ["min_inclusive"] and ["min_exclusive"], ["max_inclusive"] and
    ["max_exclusive"]; at most one of each pair is not null. *)
