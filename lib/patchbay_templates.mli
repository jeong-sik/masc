(** Patch templates this masc build offers
    ([RFC-patchbay-stages-first-class-modules-across-bays] §7.9).

    A template is a patch file shipped in the binary as
    [config/patch-templates/<id>.toml]. It is read by
    {!Patchbay_toml.parse_toml}, as a saved patch is, and its id comes from the
    file name the same way. The cycle check across saved patches in
    {!Patchbay_toml.scan_dir} does not see it. A template has no pass history:
    digests, last fire times and join progress exist only in the engine
    state. *)

(** Why a file under {!Common.patch_templates_dirname} is not offered. A
    refusal names the file by its path when the name gives no template id, and
    by the template id otherwise. Only {!scan} makes one. *)
type refusal = private
  | Invalid_file_name of { file : string; detail : string }
      (** The file is not [<id>.toml] directly in the directory, with an id a
          saved patch could have. [file] is its path relative to the embedded
          [config/] tree, such as [patch-templates/notes.md]. A patch scan
          skips a file that is not [.toml] or sits in a subdirectory; a
          template scan refuses it here, so a stray file is reported. *)
  | Unreadable of { template_id : Patchbay_first_class.slug }
      (** [read] returns [None] for [<template_id>.toml]. *)
  | Unparsable of {
      template_id : Patchbay_first_class.slug;
      error : Patchbay_toml.parse_error;
    }
      (** {!Patchbay_toml.parse_toml} refuses [<template_id>.toml]. An empty
          file is refused here, with [Invalid_schema]. *)

type scan_result = {
  templates : Patchbay_toml.patch_doc list;  (** Sorted by id. *)
  refused : refusal list;
      (** In file path order. A broken template is reported here, never
          dropped. *)
}

val scan : files:string list -> read:(string -> string option) -> scan_result
(** [scan ~files ~read] reads every file under {!Common.patch_templates_dirname}
    among [files], paths relative to the embedded [config/] tree, through
    [read]. Each such file is offered or refused. *)

val shipped : unit -> scan_result
(** {!scan} over this build's embedded [config/] tree. *)

val to_refused_patch : refusal -> Patchbay_toml.refused_patch
(** The refusal in the form Query.patchbay lists it, shared with saved
    patches. A [.toml] file directly in the directory that [read] returns gets
    the reason a saved patch would get. A listed file that [read] does not
    return gets [Refused_io_error]; a patch scan skips a file that is gone when
    it reads it, so a saved patch has no such refusal. Any other file, which a
    patch scan would skip, gets [Refused_invalid_filename]. [id_or_file] is
    the path for {!Invalid_file_name} and the template id otherwise; the
    detail of {!Unreadable} names the file under [config/]. *)

(** Editable operator templates made from the effective Fusion policy. A disabled
    policy offers none. Invalid profiles or colliding template ids have an explicit refusal. *)
val fusion :
  reserved:string list -> (Fusion_policy.t, string) result ->
  Patchbay_toml.patch_doc list * Patchbay_toml.refused_patch list
