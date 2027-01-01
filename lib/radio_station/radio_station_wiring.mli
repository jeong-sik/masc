(** The operator's radio installation. Allocate each port once for the
    station manifest, the inbound webhooks and the patch. *)

type roster = {
  name : string;
  motto : string;
  hosts : string list;
  standby_hosts : string list;
  panelists : string list;
  newsroom : string list;
}
(** The station's complete lists in declaration order, including
    presenters and guests named in the timetable. *)

type policy

val distinct : string list -> string list
(** Preserve the first occurrence of each name. A person appearing in
    several programmes owns one set of outputs per role. *)

val review_output : string
(** The installation output carrying invitations to review a script. *)


val policy : wake:(string -> (string, string) result) -> string -> (policy, string) result
(** Read the shared webhook names and each role's wake setting from the
    radio package's TOML. [wake] validates and returns Patchbay's spelling
    of a wake mode. The station determines which lines admit questions. *)

val shared : policy -> string list
(** Shared output names in declaration order. Check these against the
    installation template before publishing. *)

type t

val offered : policy -> outputs:string list -> policy
(** Before packages recorded their roster, a shared webhook could
    exist only for an output that the old manifest declared. *)

val plan :
  policy:policy -> installation:string -> roster:roster -> review_to:string list -> steer:bool -> (t, string) result
(** [review_to] contains destination jacks. [steer] adds one private
    return for each presenter, substitute and guest. Only a panelist's
    invitation and their return can carry a guest question. *)

val outputs : t -> string
(** Additional [world.outputs] tables for the station manifest. *)

val webhooks : t -> string
(** The installation's inbound webhook declarations. *)

val patch : t -> string
(** A complete patch for a new installation. *)

val bindings : t -> string list
(** Webhook identifiers in the order of their declarations. *)

val previous :
  policy:policy -> installation:string -> current:roster -> candidates:string list ->
  private_outputs:string list -> (roster * t * bool, string) result
(** For a package predating the roster record, reproduce every private
    output, including its order and the presence of returns. A candidate
    must be an explicit name from the station, a guest grant or a cable.
    Refuse an unknown or ambiguous port. The caller must still compare
    the complete webhooks to the reproduced plan before using it. *)

val guest_bindings : t -> string list -> string list
(** The invitations and returns allocated to the supplied panelists.
    Never includes a person's other roles. *)

val extend : t -> installed:string -> connect_guests:string list -> (string, string) result
(** Keep the operator's TOML verbatim and append missing cables only.
    With no guests specified, add each planned return whose output has
    no cable. With explicit guests, consider just their invitations and
    planned returns. Each such output must be unused or connected once
    to that guest's inbox. Refuse unknown panelists and conflicting ids. *)

val follow : before:t -> after:t -> installed:string -> (string, string) result
(** Follow a change in the roster of one installation. Add new private
    outputs and listener request destinations. Remove a departed route
    only if its complete installed table still matches [before]. Leave
    review routes, operator edits and deliberate omissions alone, even
    when [after] changes the wake policy. Refuse conflicting connections
    and any edit that would lose comments or change unrelated TOML. *)
