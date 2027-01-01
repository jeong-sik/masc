(** Writes the chosen documents of a settings file here
    (RFC a-servers-settings-move-in-one-file, 4.2).

    Each document goes through the save its own screen uses. Nothing is rolled
    back: the documents belong to several stores with locks of their own, so
    the answer says per document what happened, and the same file can be sent
    again for the rest. *)

type outcome =
  | Written
  | Unchanged  (** What would be written is already here. *)
  | Refused of string
  | Conflict  (** The document here is no longer the one the preview showed. *)
  | Unconfirmed of string
      (** It may be written. The save could not tell, or the file does not
          show it. *)

val schedule_failure : Schedule_service.service_error -> outcome
(** Translate the schedule store's comparison and durability results for
    both new imports and edits to an existing wake. *)

val record
  :  config:Workspace.config
  -> agent:string
  -> item:string
  -> name:string
  -> outcome
  -> unit
(** One line of the audit log. A reason is not in it: it can quote what was
    read. *)

type chosen =
  { item : Settings_item.t
  ; name : string
  ; seen : string option  (** {!Server_settings_plan.row.seen} of the preview. *)
  }

type applied =
  { chosen : chosen
  ; outcome : outcome
  }

val apply
  :  ?before_replace_patch:Patchbay_patch_store.replacement_check
  -> config:Workspace.config
  -> agent:string
  -> keeper_caller:Keeper_access.caller
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_bundle.t
  -> chosen list
  -> applied list
(** In the order of {!Settings_item.all}, so what a document names is written
    before it. The rows of an item are judged again right before its first
    write. [agent] is the administrator who asked, and [keeper_caller] the same
    person as the Keeper rules see them; each outcome is recorded in the audit
    log under that name, without any text of a document. *)
