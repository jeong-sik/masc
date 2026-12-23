(** What an import of a settings file would do here
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 4.1).

    Reads this server's settings and writes nothing. Nothing is remembered
    either: an apply sends the file again, with the [seen] of the rows the
    operator chose. *)

type standing =
  | Add  (** There is none here. *)
  | Same  (** What would be written is what is here. *)
  | Change of { diff : string }  (** Secrets are masked in it. *)
  | Refused of string

type missing =
  | Key_file
  | Environment of string  (** The variable, which is not set for this process. *)
  | Login  (** The client's own folder, where a person signs in. *)

type note =
  | Needs_group of string  (** The Keeper's group is in the file and not here. *)
  | Needs_services of string list
      (** Services the group requires, declared in the file and not here. *)
  | Allows_every_tool  (** The Keeper runs with [always_allow = true]. *)
  | Everyone_reads_transcripts
      (** [keeper_readers.operator_keepers] is ["everyone"]. *)
  | Approval_rules_off
      (** The patch holds approval rules and arrives off, so nothing asks until
          it is turned on. *)
  | Runs_without_asking  (** The approval mode lets calls run unasked. *)
  | Already_registered  (** The declaration of a Keeper that was started here changes. *)
  | Starts_at_once
      (** Nothing holds it back: what the document sets going is off here now
          and runs as soon as it is written. *)
  | Accounts_not_ready of (string * missing) list
      (** By provider, what this machine does not have for it. *)

type row =
  { item : Settings_item.t
  ; name : Settings_bundle.Document_name.t
      (** The document, or the folder of a Skill or a preset, which is chosen
          and written whole. *)
  ; standing : standing
  ; seen : string option
      (** Which text, or folder, was here when it was compared; [None] when
          there was none. *)
  ; changes : Settings_arrival.change list
  ; notes : note list
  }

type write =
  | Document of
      { here : string option  (** The text {!row.seen} is of. *)
      ; text : string
      }
  | Skill of
      { installed_revision : string option
      ; package : Builtin_skill_package.package
      }
  | Preset of
      { replaces : string option  (** The {!preset_revision} of the one here. *)
      ; snapshot : Prompt_preset.snapshot
      }

type judged =
  { row : row
  ; to_write : write option  (** [None] unless the row is [Add] or [Change]. *)
  }

val judge
  :  config:Workspace.config
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_bundle.t
  -> Settings_item.t
  -> judged list
(** The rows of one item, against what this server holds of it now. *)

val preset_revision : (string * string) list -> string
(** The digest of a preset's files by path; {!row.seen} of a preset. *)

val patch_submission : id:string -> string -> (string, string) result
(** The text a patch is given to its store with. One without approval rules
    says so, because the store refuses a patch that leaves out rules the stored
    one has. *)

val digest : string -> string
(** What {!row.seen} says of a text. A Skill folder has its revision there. *)

val plan
  :  config:Workspace.config
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_bundle.t
  -> row list
(** One row per document or folder, in the order an import writes them. An item whose
    own settings here do not read is refused row by row with that reason. *)
