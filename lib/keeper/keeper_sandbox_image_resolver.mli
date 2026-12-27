(** The build a Keeper's container starts from.

    A Keeper's [sandbox_image] is a name in this host's image catalog
    ({!Keeper_sandbox_image_catalog}). {!resolve} reads shipped names and the
    host's promoted builds on every call and keeps nothing, so a
    [masc sandbox-image promote] reaches
    the next caller that asks. A caller that starts and later stops a
    container resolves once for that decision and keeps the answer, so the
    two never look at different builds. A catalog that cannot be read is a
    refusal: there is no image to fall back to that anyone chose. *)

type error =
  | Not_declared  (** The Keeper's [sandbox_image] is absent or blank. *)
  | Catalog_unreadable of Keeper_sandbox_image_catalog.load_error
  | Unresolved of Keeper_sandbox_image_catalog.missing
      (** The catalog found no promoted build. Carries its exact typed reason. *)
  | No_image_store of { keeper : string; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile }
      (** The profile starts no container ([remote_ssh]), or it is [microvm]
          with no [microvm_backend], so there is no store to look in. *)

(** What is wrong and, where the operator can fix it, the commands to run. *)
val error_to_string : error -> string

val firecracker_import_instructions : name:string -> string
(** How to install a kernel and root filesystem in the Firecracker store
    and select the imported reference for this catalog name. *)

val error_code : error -> string
(** Stable category for localized presentation; the diagnostic text remains
    available separately. *)

val shipped_layouts :
  unit ->
  ((string * Keeper_sandbox_image_catalog.layout) list, Keeper_sandbox_image_catalog.load_error) result
(** Every name in the binary's shipped catalog with where its image keeps its
    toolchain ({!Keeper_sandbox_image_catalog.shipped_layouts}). The server
    writes each name's guest shim config from it at startup. *)

val resolve :
  config_root:string ->
  store:Keeper_sandbox_image_catalog.store ->
  string option ->
  (Keeper_sandbox_image_catalog.pinned, error) result
(** [resolve ~config_root ~store declared] reads shipped names and
    [<config_root>/sandbox-image-builds.toml] builds, then returns the build promoted
    for [declared] on [store]. An absent host file means no build is promoted. *)

val resolve_in_workspace :
  base_path:string ->
  store:Keeper_sandbox_image_catalog.store ->
  string option ->
  (Keeper_sandbox_image_catalog.pinned, error) result
(** {!resolve} in the config root the server resolves for [base_path]. *)

val for_keeper :
  base_path:string ->
  Keeper_meta_contract.keeper_meta ->
  (Keeper_sandbox_image_catalog.pinned, error) result
(** {!resolve_in_workspace} for a Keeper's own [sandbox_image]: the store is
    Docker's for [sandbox_profile = "docker"] and the Keeper's
    [microvm_backend] for [microvm]. *)
