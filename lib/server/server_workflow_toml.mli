(** One editable operator workflow. The file is an input to preview and
    apply, never a second store or a file watched by the scheduler. *)

type delivery =
  | Queue of Schedule_supported_kinds.keeper_wake_urgency option
  | Patchbay

type schedule =
  { id : string
  ; keeper : string
  ; delivery : delivery
  ; recurrence : Schedule_domain.recurrence option
  }

type action =
  { schedule_id : string
  ; installation_id : string
  ; rule : Schedule_domain.recurrence
  }

type t =
  { documents : Settings_bundle.t
  ; schedules : schedule list
  ; actions : action list
  ; outputs : Server_workflow_model_rules.t list
  }
(** [documents] contains named TOML documents and subscriptions. [schedules]
    names existing recurring wakes to route without copying messages, reply
    addresses, actors, or the schedule ledger into the file. An omitted
    recurrence preserves the stored timing. An [action] edits only the
    recurrence of an existing Add-on action, never its payload or target.
    [outputs] describes the chosen Add-on model tables or a transfer to a
    walk. It does not carry the rest of the runtime configuration. *)

val make
  :  (Settings_item.t * (string * string) list) list
  -> schedule list
  -> action list
  -> Server_workflow_model_rules.t list
  -> (t, string) result
(** The parsed file and a generated draft share the same checks on names
    and duplicates. Document names include the extension. *)

val parse : string -> (t, string) result
(** Rejects unknown fields, repeated documents or schedules, and an empty
    file. The stores validate the actual documents on preview and again
    on apply. *)

val document_items : Settings_item.t list
(** The settings documents the workflow may carry, excluding schedules. *)

val read_patch : Settings_bundle.document -> (Patchbay_toml.patch_doc, string) result
(** Read a patch document with exactly the id used for the write. *)

val render : t -> (string, string) result
(** Writes full TOML documents as single values so their comments, quoting
    and any keys named like workflow fields survive an edit. *)

val delivery_name : delivery -> string
val urgency_name : delivery -> string option
