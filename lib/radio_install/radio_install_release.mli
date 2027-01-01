(** Stage on the publication volume or, for a preview, outside the
    workspace. The same launch command and package determine both passes. *)

type t

val declaration : Radio_install_options.location -> string
val releases : Radio_install_options.location -> string

val run :
  root:string -> random:(int -> string) -> options:Radio_install_options.t ->
  previous:Radio_install_plan.previous option -> (t, string) result

val summary : t -> string
val changed : t -> bool
val publish_id : t -> string
val unchanged_message : t -> string
val published_message : t -> (string, string) result
