(** Necessary conditions for waiting on a cable or utility path. A
    successful check never grants delivery. The engine still reads the
    real filter, gate, roster, access and any required prior receipts. *)

type t

val start :
  scan:(Patchbay_first_class.slug -> string Patchbay_loop_laws.Roles.roster) ->
  idle:(Patchbay_first_class.slug -> bool) ->
  unread:string list ->
  source:(Patchbay_first_class.slug * string) option ->
  t
(** [unread] contains file identities of unresolved declarations.
    [source] is the membership required to have heard the event. *)

val source : t -> (Patchbay_first_class.slug * string) option

val require : t -> Patchbay_signal.gate_condition -> t
(** Add conditions necessary for the gate to open on this path. *)

val direct : t -> bool
(** Can the idle conditions still hold, without group receiver seats? *)

val group :
  t ->
  scan:string Patchbay_loop_laws.Roles.roster ->
  gid:Patchbay_first_class.slug ->
  required:int ->
  eligible:int ->
  possible:string list ->
  bool
(** [eligible] counts confirmed seats, disjoint from the [possible]
    identities. An idle member can fill a seat in that same group. *)
