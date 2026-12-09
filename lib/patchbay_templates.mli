(** Patch templates this masc build offers
    ([RFC-patchbay-stages-first-class-modules-across-bays] §7.9).

    A template is a patch file shipped in the binary as
    [config/patch-templates/<id>.toml]. It is read by the parser and graph
    checks a saved patch goes through, and its id comes from the file name the
    same way. A template has no pass history: digests, last fire times and join
    progress exist only in the engine state. *)

(** Why a file under {!Common.patch_templates_dirname} is not offered. A
    refusal names the file by its path when the name gives no template id, and
    by the template id otherwise. *)
type refusal =
  | Invalid_file_name of { file : string; detail : string }
      (** The file is not [<id>.toml] directly in the directory, with an id a
          saved patch could have. [file] is its path relative to the embedded
          [config/] tree. *)
  | Unreadable of { template_id : string; detail : string }
      (** [<template_id>.toml] is listed but has no contents in this build. *)
  | Unparsable of { template_id : string; error : Patchbay_toml.parse_error }
      (** The parser or graph checks a saved patch goes through refuse
          [<template_id>.toml]. *)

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
