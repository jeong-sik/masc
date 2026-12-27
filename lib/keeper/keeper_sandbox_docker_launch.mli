(** The image and effective resource options for one Docker start. *)
type t = private
  { image : string
  ; resource_args : string list
  }

val resolve : image:string -> t
(** Read once before deciding whether to adopt or create a container. *)

val configuration_key : t -> string
(** Identifies the same image reference and resource arguments used for creation. *)
