(** Patch templates this masc build offers
    ([RFC-patchbay-stages-first-class-modules-across-bays] §7.9).

    A template is a patch file shipped in the binary as
    [config/patch-templates/<id>.toml]. It is read by the parser and graph
    checks a saved patch goes through, and its id comes from the file name the
    same way. A template has no pass history: digests, last fire times and join
    progress exist only in the engine state. *)

type scan_result = {
  templates : Patchbay_toml.patch_doc list;  (** Sorted by id. *)
  refused : Patchbay_toml.refused_patch list;
      (** In file path order. A [.toml] file directly in the directory gets
          the reason a saved patch would get. Any other file, which a patch
          scan would skip, is refused as [Refused_invalid_filename]. A broken
          template is reported here, never dropped. *)
}

val scan : files:string list -> read:(string -> string option) -> scan_result
(** [scan ~files ~read] reads every file under {!Common.patch_templates_dirname}
    among [files], paths relative to the embedded [config/] tree, through
    [read]. Each such file is offered or refused. A file that is not
    [<id>.toml] directly in that directory is refused with
    [Refused_invalid_filename]. *)

val shipped : unit -> scan_result
(** {!scan} over this build's embedded [config/] tree. *)
