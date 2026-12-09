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

    @stability Evolving *)

type refusal =
  | Seat_not_on_patch of Patchbay_first_class.module_addr
      (** Nothing in the patch names the seat. *)
  | Result_not_a_patch of string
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
