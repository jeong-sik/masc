(** Patch templates this masc build offers
    ([RFC-patchbay-stages-first-class-modules-across-bays] §7.9,
    [RFC-a-production-template-brings-qualified-desks-and-typed-checks] D1).

    A template is shipped in the binary under [config/patch-templates/], in
    one of two forms:
    - [<id>.toml]: a patch alone. Its module names are role seats.
    - [<id>/patch.toml] and [<id>/card.toml] with [<id>/groups/<group>.toml]:
      a patch, the card the dashboard's template menu shows
      ({!Patchbay_template_card}), and the groups the patch works with. The
      dashboard creates a carried group that the workspace does not have yet,
      and uses one it has as it is. It applies a template with its groups from
      the card, so a folder with no card is refused.

    The patch is read by {!Patchbay_toml.parse_toml}, as a saved patch is, and
    a group by {!Keeper_group_config.parse_toml}, as a stored group is. The
    cycle check across saved patches in {!Patchbay_toml.scan_dir} does not see
    a template. A template has no pass history: digests, last fire times and
    join progress exist only in the engine state. *)

type template = {
  patch : Patchbay_toml.patch_doc;
  groups : Keeper_group_config.t list;
      (** Sorted by id. [[]] for a [<id>.toml] template. A folder template
          carries every group its patch names ({!Patchbay_reseat.named_groups})
          and may carry more. *)
  card : Patchbay_template_card.t option;
      (** [None] for a [<id>.toml] template, which carries no group either. *)
}

(** Why a file under {!Common.patch_templates_dirname} is not offered. A
    refusal names the file by its path when the name gives no template id, and
    by the template id otherwise. Only {!scan} makes one. *)
type refusal = private
  | Invalid_file_name of { file : string; detail : string }
      (** The file is neither [<id>.toml] directly in the directory nor
          [<id>/patch.toml], [<id>/card.toml] or [<id>/groups/<group>.toml],
          with ids a saved patch and a stored group could have. [file] is its path relative to
          the embedded [config/] tree, such as [patch-templates/notes.md]. A
          patch scan skips a file that is not [.toml] or sits in a
          subdirectory; a template scan refuses it here, so a stray file is
          reported. *)
  | Unreadable of { template_id : Patchbay_first_class.slug; file : string }
      (** The template's patch file or card [file] is not listed, as when
          [<id>/groups/] holds files and [<id>/patch.toml] or
          [<id>/card.toml] is not shipped, or [read] returns [None] for it. *)
  | Unparsable of {
      template_id : Patchbay_first_class.slug;
      error : Patchbay_toml.parse_error;
    }
      (** {!Patchbay_toml.parse_toml} refuses the template's patch file. An
          empty file is refused here, with [Invalid_schema]. *)
  | Two_forms of { template_id : Patchbay_first_class.slug }
      (** Both [<id>.toml] and the folder [<id>/] are shipped. Neither is
          offered. *)
  | Group_refused of {
      template_id : Patchbay_first_class.slug;
      group_id : Patchbay_first_class.slug;
      error : Keeper_group_config.read_error;
    }
      (** [read] returns [None] for a carried group file ([Io_error]), or
          {!Keeper_group_config.parse_toml} refuses it. The template is not
          offered. *)
  | Group_not_carried of {
      template_id : Patchbay_first_class.slug;
      group_id : Patchbay_first_class.slug;
    }
      (** A folder template's patch names a group
          ({!Patchbay_reseat.named_groups}) and carries no
          [groups/<group_id>.toml]. *)
  | Card_refused of {
      template_id : Patchbay_first_class.slug;
      error : Patchbay_template_card.error;
    }
      (** {!Patchbay_template_card.parse_toml} refuses the folder's
          [card.toml]. The template is not offered. *)

type scan_result = {
  templates : template list;  (** Sorted by id. *)
  refused : refusal list;
      (** One per refused template and one per stray file, together in path
          order: a template stands at its [<id>.toml] or its [<id>/] folder. A
          broken template is reported here, never dropped. *)
}

val scan : files:string list -> read:(string -> string option) -> scan_result
(** [scan ~files ~read] reads every file under {!Common.patch_templates_dirname}
    among [files], paths relative to the embedded [config/] tree, through
    [read]. Each template is offered or refused, and each stray file is
    refused. *)

val shipped : unit -> scan_result
(** {!scan} over this build's embedded [config/] tree. *)

val to_refused_patch : refusal -> Patchbay_toml.refused_patch
(** The refusal in the form Query.patchbay lists it, shared with saved
    patches. A [.toml] file directly in the directory that [read] returns gets
    the reason a saved patch would get. A listed patch file that [read] does
    not return gets [Refused_io_error]; a patch scan skips a file that is gone
    when it reads it, so a saved patch has no such refusal. Any other stray
    file, which a patch scan would skip, gets [Refused_invalid_filename].
    {!Two_forms} gets [Refused_duplicate_id]. A refused group or card gets the
    reason its read error maps to, and a group that is not carried gets
    [Refused_invalid_graph]. [id_or_file] is the path for
    {!Invalid_file_name} and the template id otherwise. *)

(** Editable operator templates made from the effective Fusion policy. A disabled
    policy offers none. Invalid profiles or colliding template ids have an explicit refusal. *)
val fusion :
  reserved:string list -> (Fusion_policy.t, string) result ->
  Patchbay_toml.patch_doc list * Patchbay_toml.refused_patch list
