(** Carried container image inputs and [masc document-renderer-setup] builder
    (RFC workspace-documents-arrive-as-pages-and-text §3.2).

    The build context contains the Dockerfile and the Python modules. Its SHA-256
    digest is stamped on the built image via {!image_label} so unchanged inputs
    are never rebuilt and runtime execution verifies that the local image
    matches this binary. *)

type file =
  { path : string
  ; contents : string
  }

val image_name : string
(** Image tag built and run by MASC: ["masc-document-renderer:latest"]. *)

val image_label : string
(** Image label holding {!image_digest}:
    ["org.masc.document-renderer.inputs"]. *)

val contract_revision : string
(** Worker stdin/stdout tar contract revision (part of renderer cache key). *)

val image_inputs : file list
(** Build context files in sorted path order. *)

val image_digest : string
(** Deterministic SHA-256 digest over {!image_inputs} (path, byte length, and
    contents of each file). *)

type setup_outcome =
  | Built
  | Already_built

type setup_error =
  | Image_not_built of
      { image : string
      ; reason : string
      }

val setup_outcome_to_string : setup_outcome -> string
val setup_error_to_string : setup_error -> string

val command : Lane_addon_types.runtime -> string
(** The engine's own program. *)

val configured_runtime : unit -> (Lane_addon_types.runtime, string) result
(** The engine that [[sandbox] document_renderer_runtime] of runtime.toml names
    ({!Document_renderer_setting}). Each engine keeps its images apart, so the
    image is built into the one that runs it. *)

val installed :
  run:(string list -> (string, string) result) ->
  Lane_addon_types.runtime ->
  (Lane_addon_engine.image_identity, string) result
(** The local {!image_name} when its {!image_label} is {!image_digest}. [run]
    gives the engine's program these arguments and answers its stdout. *)

val setup :
  ?command:string ->
  ?nameserver:(unit -> (Ipaddr.t, string) result) ->
  runtime:Lane_addon_types.runtime ->
  unit ->
  (setup_outcome, setup_error) result
(** Build {!image_name} into [runtime]'s image store, unless {!installed}
    already finds it there. Apple Container's builder VM resolves names through
    [nameserver]; when that is [Error], nothing is built and its text is the
    reason. [command] stands in for {!command}, and [nameserver] for
    {!Env_config_sandbox.Runtime.microvm_dns}. *)
