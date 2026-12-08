(** Patchbay_bay_layout — deterministic N-Bay horizontal stage & vertical slot
    layout engine for un-bucketed MASC first-class patchbay modules, plus
    strict [\[\[bays\]\]] TOML and Yojson serialization.

    Handles both serial multi-stage chains ([-a-b-c-d-e-]) and diamond fan-out /
    intra-bay vertical spine / fan-in meshes ([가 -> {a,b,c,d} -> 나] with
    [a -> b -> c -> d] or peer cyclic [a <-> b <-> c <-> d]), without imposing
    numeric hop caps. *)

type cable_edge = {
  id : string;
  from_jack : Patchbay_first_class.out_jack;
  to_jack : Patchbay_first_class.in_jack;
}

type bay_pin = {
  id : Patchbay_first_class.slug;
  title : string;
  modules : Patchbay_first_class.module_addr list;
}

type bay_origin =
  | Bay_auto
  | Bay_pinned of Patchbay_first_class.slug

type placed_module = {
  addr : Patchbay_first_class.module_addr;
  bay_index : int;
  slot_index : int;
}

type stage_bay = {
  bay_index : int;
  id : string;
  title : string;
  origin : bay_origin;
  modules : Patchbay_first_class.module_addr list;
}

type cable_geometry =
  | Forward_span of { from_bay : int; to_bay : int; span : int }
  | Intra_bay_vertical of {
      bay_index : int;
      from_slot : int;
      to_slot : int;
      slot_delta : int;
    }
  | Feedback_return of { from_bay : int; to_bay : int; span : int }

type routed_cable = {
  cable_id : string;
  from_jack : Patchbay_first_class.out_jack;
  to_jack : Patchbay_first_class.in_jack;
  geometry : cable_geometry;
}

type rack_layout = {
  bays : stage_bay list;
  placements : placed_module list;
  cables : routed_cable list;
}

type layout_error =
  | Duplicate_bay_id of string
  | Empty_bay_modules of string
  | Duplicate_module_pin of {
      module_addr : string;
      first_bay : string;
      second_bay : string;
    }
  | Duplicate_cable_id of string
  | Empty_cable_id
  | Toml_error of string

val layout_error_to_string : layout_error -> string

val compute :
  ?mounted:Patchbay_first_class.module_addr list ->
  ?bays:bay_pin list ->
  cables:cable_edge list ->
  unit ->
  (rack_layout, layout_error) result

val bays_of_toml : Otoml.t -> (bay_pin list, layout_error) result
(** Read the value of a patch document's [bays] key, an array of tables
    ([\[\[bays\]\]]). A bay has [id] (a slug), an optional [title] (blank or
    absent becomes the [id]) and a non-empty [modules]; any other key is an
    error, as are a repeated bay [id] and a module pinned twice. Which keys a
    patch document may hold is {!Patchbay_toml}'s to say, not this module's. *)

val mounted_of_toml :
  Otoml.t -> (Patchbay_first_class.module_addr list, layout_error) result
(** Read the value of [[patch].mounted], an array of module address strings.
    An address that does not parse or appears twice is an error. *)

val render_bays_toml : bay_pin list -> string
(** Render [\[\[bays\]\]] entries. A blank title is written as the bay's [id],
    so what {!bays_of_toml} reads back is what was rendered. *)

val layout_to_yojson : rack_layout -> Yojson.Safe.t
