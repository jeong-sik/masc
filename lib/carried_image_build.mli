(** A Docker image built from files this masc carries. A label on the image
    holds the digest of those files, so unchanged files are not built again. *)

type outcome =
  | Built
  | Already_built  (** The image already held the label of these files. *)

val outcome_to_string : outcome -> string

val build :
  docker:string ->
  context_prefix:string ->
  image:string ->
  label:string ->
  digest:string ->
  files:(string * string) list ->
  (outcome, string) result
(** [files] are the paths and contents of the whole build context, which is
    written to a new temporary directory named from [context_prefix] and
    removed afterwards. [label] is set to [digest] on the image. An [Error]
    says why there is no image. *)
