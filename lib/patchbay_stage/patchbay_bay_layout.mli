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

val parse_bays_toml : string -> (bay_pin list, layout_error) result
(** Parse a standalone TOML document containing only optional [\[\[bays\]\]]
    entries. Rejects any unknown top-level or per-bay key. *)

val parse_bays_from_table : Otoml.t -> (bay_pin list, layout_error) result
(** Extract optional [\[\[bays\]\]] entries from a full patch TOML table,
    allowing standard top-level sections ([patch], [utilities], [cables],
    [inserts], [bays]) and rejecting unknown top-level or per-bay keys. *)

val parse_bays_from_patch_toml : string -> (bay_pin list, layout_error) result
(** Parse a full patch TOML string via {!Otoml_strings.parse} and delegate to
    {!parse_bays_from_table}. *)

val render_bays_toml : bay_pin list -> string
(** Render [\[\[bays\]\]] entries, normalizing blank titles to each bay's [id]
    slug so {!parse_bays_toml} round-trips losslessly. *)

val parse_mounted_from_table :
  Otoml.t -> (Patchbay_first_class.module_addr list, layout_error) result
(** Extract optional [\[patch\].mounted] entries from a full patch TOML table,
    allowing standard top-level sections ([patch], [utilities], [cables],
    [inserts], [bays]) and standard [\[patch\]] keys ([name], [description],
    [enabled], [operator_authority], [mounted]). Rejects unknown keys, invalid
    module addresses, and duplicate addresses. *)

val parse_mounted_from_patch_toml :
  string -> (Patchbay_first_class.module_addr list, layout_error) result
(** Parse a full patch TOML string via {!Otoml_strings.parse} and delegate to
    {!parse_mounted_from_table}. *)

val render_mounted_toml : Patchbay_first_class.module_addr list -> string
(** Render a standalone [\[patch\]] snippet with [mounted = [...]] (or empty
    string when empty) that round-trips with {!parse_mounted_from_patch_toml}. *)

val layout_to_yojson : rack_layout -> Yojson.Safe.t
