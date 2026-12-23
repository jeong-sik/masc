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
  | Not_importable_yet  (** This release exports the item and cannot write it. *)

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

type row =
  { item : Settings_item.t
  ; name : Settings_bundle.Document_name.t
  ; standing : standing
  ; seen : string option
      (** The SHA-256 of the text here when it was compared; [None] when there
          was none. *)
  ; changes : Settings_arrival.change list
  ; notes : note list
  }

type judged =
  { row : row
  ; here : string option  (** The text {!row.seen} is of. *)
  ; to_write : string option
      (** The text that would be written; [None] unless the row is [Add] or
          [Change]. *)
  }

val judge
  :  config:Workspace.config
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_bundle.t
  -> Settings_item.t
  -> judged list
(** The rows of one item, against what this server holds of it now. *)

val digest : string -> string
(** What {!row.seen} says of a text. *)

val plan
  :  config:Workspace.config
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_bundle.t
  -> row list
(** One row per document, in the order an import writes them. An item whose
    own settings here do not read is refused row by row with that reason. *)
