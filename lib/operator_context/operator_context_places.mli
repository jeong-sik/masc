(** The operator's named places, as [places.toml] holds them.

    {v
[[place]]
name = "office"
latitude = 37.0
longitude = 127.0
radius_m = 150
    v}

    A file is taken whole or refused whole. A refusal names the entry and
    key but never carries a value: a longitude typed wrong is still close
    to a real one. *)

type place = private
  { name : string  (** Trimmed and not empty. *)
  ; latitude : float  (** Degrees, -90 to 90. *)
  ; longitude : float  (** Degrees, -180 to 180. *)
  ; radius_m : float  (** Finite and above 0. *)
  }

type key =
  | Name
  | Latitude
  | Longitude
  | Radius_m

type invalid =
  | Blank_name
  | Name_not_utf_8  (** TOML holds UTF-8 only: such a name would make a file that does not read. *)
  | Outside_range of key

val make :
  name:string -> latitude:float -> longitude:float -> radius_m:float -> (place, invalid) result
(** A place with its name trimmed and [-0.0] read as [0.0]. A value that is
    not finite is outside its range. *)

val latitude_in_range : float -> bool
val longitude_in_range : float -> bool

type error =
  | Not_toml of { parser_message : string }
      (** The parser's own words, which may quote the file. Only the
          operator's screen shows them; what reaches a Keeper drops them. *)
  | Unknown_top_level_key of { key : string }
  | Not_a_place_list  (** [place] is there but is not an array of tables. *)
  | Unknown_key of { entry : int; key : string }
  | Missing_key of { entry : int; key : key }
  | Wrong_type of { entry : int; key : key }
  | Empty_name of { entry : int }
  | Name_not_utf_8 of { entry : int }
  | Duplicate_name of { name : string }
  | Out_of_range of { entry : int; key : key }
(** Entries are numbered from 1 in file order. *)

val parse : string -> (place list, error) result
(** An empty text is no places. Numbers may be integers or floats. *)

val encode : place list -> string
(** The text of a file that {!parse} reads back as the same list. Comments
    written by hand are not kept. *)

val upsert : place -> place list -> place list * bool
(** The list with the place in it and whether it replaced one of the same
    name, which keeps its position. A new name goes last. *)

val remove : name:string -> place list -> place list option
(** [None] when no place has that name, trimmed as {!make} trims it. *)
