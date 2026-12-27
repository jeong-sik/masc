(** The image and effective resource options for one Docker start. *)
type t = private
  { image : string
  ; resource_args : string list
  }

val resolve : image:string -> limits:Keeper_docker_limits.t -> t
(** Read once before deciding whether to adopt or create a container. *)

val configuration_key : t -> string
(** Identifies the same image reference and resource arguments used for creation. *)

val managed_label : t -> string
(** The key=value pair for both [docker run --label] and [docker ps --filter]. *)
