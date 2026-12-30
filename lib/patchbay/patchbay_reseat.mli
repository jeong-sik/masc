(** Puts another module in a seat a patch names.

    A template names its modules by role, such as [keeper:coordinator] and
    [group:workers]. Reseating rewrites every place the patch names the seat
    so that it names the occupant: cable ends, [[patch].mounted], bay pins,
    and the names a gate, filter, approval rule or walk holds without an address.
    Nothing is stored.

    There is no rule here about which module may take which seat. The
    document after the change is read by {!Patchbay_toml.parse_toml}, the
    reading a save goes through, and its refusal is the answer: a Keeper put
    in a group's seat is refused when a cable uses a port a Keeper does not
    have, and taken when every port fits.

    A gate or filter can use a bare group, goal or tool name. An approval
    rule, a walk's host and the members of a cable name a Keeper. The members a
    cable names belong to the group it goes to, so another group cannot take
    that seat. If the occupant cannot fill that
    role, the old name would remain in the document and the parser would accept it.
    Reseating refuses that change and names the affected places.

    @stability Evolving *)

(** A place that calls a module by a bare name. *)
type place =
  | Outside_text_rule of int  (** Position of the rule, starting at one. *)
  | Walk_host of Patchbay_first_class.slug  (** The walk that names this Keeper. *)
  | Cable_members of string
      (** By cable id. The cable names members of a group. *)
  | Cable_gate of string  (** By cable id. *)
  | Cable_filter of string
  | Gate_utility of Patchbay_first_class.slug
  | Switch_branch of
      { utility : Patchbay_first_class.slug
      ; branch : string
      }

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

val named_groups : Patchbay_toml.patch_doc -> Patchbay_first_class.slug list
(** Every group the patch names, in the places {!reseat} rewrites: cable ends,
    [[patch].mounted], bay pins, and the [group_has_idle] gates of cables and
    gate utilities. Sorted, each once. *)
