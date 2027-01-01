(** Stage on the publication volume or, for a preview, outside the
    workspace. The same launch command and package determine both passes. *)

type t

val declaration : Radio_install_options.location -> string
val releases : Radio_install_options.location -> string

val recover : Radio_install_options.location -> dry_run:bool -> (unit, string) result
(** Before reading the former declaration, reconcile an interrupted pair.
    The caller supplies the user request's mode, including for an upgrade
    whose internal first pass always previews. *)

val run :
  root:string -> random:(int -> string) -> options:Radio_install_options.t ->
  previous:Radio_install_plan.previous option -> (t, string) result

val summary : t -> string
val changed : t -> bool
val publish_id : t -> string
val finish_unchanged :
  location:Radio_install_options.location -> previous:Radio_install_plan.previous ->
  t -> (string, string) result
(** After an unchanged upgrade preview, recheck the declaration under
    its lock and finish any interrupted public directory exchange.
    Do not rewrite the pair, provision keys or run retention. *)

val published_message : t -> (string, string) result
