(** Puts another module in a seat a patch names.

    A template names its modules by role, such as [keeper:coordinator] and
    [group:workers]. Reseating rewrites every place the patch names the seat
    so that it names the occupant: cable ends, [[patch].mounted], bay pins,
    and the names a gate, a filter or an insert scope holds without an
    address. Nothing is stored.

    There is no rule here about which module may take which seat. The
    document after the change is read by {!Patchbay_toml.parse_toml}, the
    reading a save goes through, and its refusal is the answer: a Keeper put
    in a group's seat is refused when a cable uses a port a Keeper does not
    have, and taken when every port fits.

    One thing the parser cannot see is refused here. A gate, a filter and the
    scope, point and Add-on handler of an insert call a module by a bare name
    of one kind: a group's slug, a Keeper's name, a goal id, a tool name, an
    Add-on installation. When the occupant has no name of that kind, such a
    place would keep the seat's name, the patch would still parse, and the
    cable would wait on a module that is not there. The reseat is refused and
    the places are named.

    An insert's scope is a Keeper or a group, so it follows a Keeper into a
    group's seat and a group into a Keeper's. An insert's handler keeps its
    tool name when its Add-on changes, as a cable's port does.

    @stability Evolving *)

(** A place that calls a module by a bare name. *)
type place =
  | Cable_gate of string  (** By cable id. *)
  | Cable_filter of string
  | Gate_utility of Patchbay_first_class.slug
  | Switch_branch of
      { utility : Patchbay_first_class.slug
      ; branch : string
      }
  | Insert_scope of string  (** By insert id. *)
  | Insert_point of string  (** [before_tool:<name>] or [after_tool:<name>]. *)
  | Insert_handler of string  (** The Add-on installation of [addon]. *)
  | Insert_gate of string

val place_to_string : place -> string

type refusal =
  | Seat_not_on_patch of Patchbay_first_class.module_addr
      (** Nothing in the patch names the seat. *)
  | Seat_named_where_occupant_cannot_go of
      { seat : Patchbay_first_class.module_addr
      ; occupant : Patchbay_first_class.module_addr
      ; places : place list
      }
      (** [places] call the seat by a bare name, and the occupant has no name
          of that kind to put there. *)
  | Result_not_a_patch of Patchbay_toml.parse_error
      (** {!Patchbay_toml.parse_toml} refuses the document after the change. *)

val refusal_to_string : refusal -> string

val reseat :
  seat:Patchbay_first_class.module_addr ->
  occupant:Patchbay_first_class.module_addr ->
  Patchbay_toml.patch_doc ->
  (Patchbay_toml.patch_doc, refusal) result
(** The patch with [occupant] wherever it named [seat]. A module that ends up
    named twice in [mounted], or twice in one bay, is kept once. The patch is
    returned as it is when [seat] and [occupant] are the same module. *)
