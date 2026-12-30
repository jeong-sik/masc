(** A model may inspect the caller's catalogue and propose a change of
    connections. It has no save, enable, roster or instruction operation. *)

type catalog = {
  index : Yojson.Safe.t;
  schedules : (string * string option) list;
  finished_goals : Patchbay_first_class.module_addr list;
  at : Patchbay_first_class.module_addr -> Patchbay_offered_in_jacks.jacks option;
  members : Patchbay_first_class.slug -> string list;
      (** The members of a group that the person can see. *)
}

type proposal = {
  draft : Patchbay_toml.patch_doc;
  changes : Patchbay_cable_changes.t;
  since_previous : Patchbay_cable_changes.t option;
      (** Relative to the last proposal shown to the person. Its removed
          ids belong to that proposal, added ids to this one. *)
  explanation : string;
  evidence : Server_patch_plan_sources.t;
}

type answer =
  | Proposed of { proposal : proposal; note : string option; catalog : catalog }
      (** [catalog] is the last validation snapshot, for deriving available
          event examples only. It is never returned to the browser. *)
  | Replied of string
  | Restored of string
      (** The checked step undid the whole pending edit. Keep the dialogue
          but start the next request from the untouched editor document. *)

type exchange = { request : string; answer : string }

(** A private turn works on a checked suggestion but reports changes to the
    editor's original draft. Only a removed, currently offered original
    cable can be restored by id. The server copies the original settings.
    No server-side conversation is stored. *)
type edit

val start : Patchbay_toml.patch_doc -> edit

val require_source : catalog -> Patchbay_first_class.out_jack -> (unit, string) result
(** The same visible and actively produced output for proposing and previewing. *)

(** Check the offered ports, identity and deliverability of a previous
    suggestion before starting another turn. Only its cables may carry over. *)
val resume :
  read:(unit -> (catalog, string) result) ->
  check:(Patchbay_toml.patch_doc -> (Patchbay_toml.patch_doc, string) result) ->
  history:exchange list -> preview:Patchbay_signal.cable list option ->
  Patchbay_toml.patch_doc -> (edit, string) result

(** Recheck just the cables a person kept. Preserve their temporary ids
    so the browser can compare the checked result with its selection. *)
val review_selection :
  read:(unit -> (catalog, string) result) ->
  check:(Patchbay_toml.patch_doc -> (Patchbay_toml.patch_doc, string) result) ->
  Patchbay_toml.patch_doc -> Patchbay_signal.cable list ->
  (Patchbay_toml.patch_doc * Patchbay_cable_changes.t, string) result

(** Both tools and the final handoff go through [read] again. [check] is
    the non-publishing check against the selected revision.
    A failed turn returns no proposal, including one accepted before failure. *)
val ask :
  read:(unit -> (catalog, string) result) ->
  check:(Patchbay_toml.patch_doc -> (Patchbay_toml.patch_doc, string) result) ->
  turn:(prompt:string -> tools:Runtime_official_client_tool.dynamic_tool list ->
        (string, string) result) ->
  plan:string ->
  edit ->
  (answer, string) result
