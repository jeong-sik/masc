(** A model may inspect the caller's catalogue and propose a change of
    connections. It has no save, enable, roster or instruction operation. *)

type proposal = {
  draft : Patchbay_toml.patch_doc;
  changes : Patchbay_cable_changes.t;
  explanation : string;
}

type answer =
  | Proposed of { proposal : proposal; note : string option }
      (** A final explanation or question can qualify a partial proposal. *)
  | Replied of string

type catalog = {
  index : Yojson.Safe.t;
  schedules : (string * string option) list;
  finished_goals : Patchbay_first_class.module_addr list;
  at : Patchbay_first_class.module_addr -> Patchbay_offered_in_jacks.jacks option;
}

(** Both tools and the final handoff go through [read] again. [check] is
    the non-publishing check against the selected revision. Every proposal
    describes a change to the input draft, never to an earlier suggestion.
    A failed turn returns no proposal, including one accepted before failure. *)
val ask :
  read:(unit -> (catalog, string) result) ->
  check:(Patchbay_toml.patch_doc -> (Patchbay_toml.patch_doc, string) result) ->
  turn:(prompt:string -> tools:Runtime_official_client_tool.dynamic_tool list ->
        (string, string) result) ->
  plan:string ->
  Patchbay_toml.patch_doc ->
  (answer, string) result
