(** What a command printed, without the Keeper's secrets. *)

val snapshot :
  additional_secret_files:string list ->
  base_path:string ->
  keeper_name:string ->
  Keeper_secret_redaction.t
(** The Keeper's secret values as they are now, with those of
    [additional_secret_files], such as a GitHub identity bound to the guest. *)

val output :
  Keeper_secret_redaction.t -> stdout:string -> stderr:string -> string * string * string
(** [stdout], [stderr], and [stdout] followed by [stderr], each redacted. *)
