(** Carried container image inputs and [masc document-renderer-setup] builder
    (RFC workspace-documents-arrive-as-pages-and-text §3.2).

    The build context contains only [Dockerfile] and [worker.py]. Its SHA-256
    digest is stamped on the built image via {!image_label} so unchanged inputs
    are never rebuilt and runtime execution verifies that the local image
    matches this binary. *)

type file =
  { path : string
  ; contents : string
  }

val image_name : string
(** Docker image tag built and run by MASC: ["masc-document-renderer:latest"]. *)

val image_label : string
(** Image label holding {!image_digest}:
    ["org.masc.document-renderer.inputs"]. *)

val contract_revision : string
(** Worker stdin/stdout tar contract revision (part of renderer cache key). *)

val image_inputs : file list
(** Build context files in sorted path order: [Dockerfile] and [worker.py]. *)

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

val setup : ?docker:string -> unit -> (setup_outcome, setup_error) result
(** Ensure {!image_name} is built locally with {!image_label} = {!image_digest}.
    Does not run if the local image already carries the matching digest label. *)
