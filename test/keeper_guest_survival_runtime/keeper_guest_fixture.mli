(** Files, messages and volume layout shared by the guest survival test and
    the provider it starts in a separate process. *)

val write : string -> string -> unit
val read : string -> string
val json : string -> Yojson.Safe.t
val save_json : string -> Yojson.Safe.t -> unit
val strings : string list -> Yojson.Safe.t
val field : string -> Yojson.Safe.t -> Yojson.Safe.t
val text : Yojson.Safe.t -> string
val value : ('a, string) result -> 'a

val keeper : string
val backend : 'a Masc.Keeper_microvm_backend.runtime
val fixture_effect_stderr : string
val fixture_maintenance_stdout : string
val fixture_maintenance_secret : string
val fixture_maintenance_refusal : string
val image_digest : string

val another_build_agent : string
(** The file in the fixture's root that marks the running guest's agent as
    another build's. The provider's next boot removes it. *)

val fixture_work_root : string -> string
val fixture_build_root : string -> string
val models_build_filesystem : string -> bool
val fixture_build_target : string -> string -> string
val create_fake_volume_image : root:string -> discard_absent:bool -> string -> unit
