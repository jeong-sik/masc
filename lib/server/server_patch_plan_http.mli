(** A plan is never published here. A proposal goes back to the editor,
    where it can be reviewed and taken into a draft. *)

val choices_path : string
val review_path : string
val rehearse_path : string
val path : string

type follow_up = { history : Server_patch_plan.exchange list; proposal_toml : string option }

val run :
  env:Eio_unix.Stdenv.base ->
  base_path:string ->
  current:(unit -> (Server_patch_plan_runtime.caller, Login_routes.answer) result) ->
  body:string -> Login_routes.answer

(** Read a person's selected cables without starting a model turn. *)
val review :
  base_path:string ->
  current:(unit -> (Server_patch_plan_runtime.caller, Login_routes.answer) result) ->
  body:string -> Login_routes.answer

(** Route an example through the editor's checked draft without running its
    effects. With [compare_saved] also decide on the checked revision, using
    the same event and roster. Requires a patch editor, never a model account. *)
val rehearse :
  base_path:string ->
  current:(unit -> (Server_patch_plan_runtime.caller, Login_routes.answer) result) ->
  body:string -> Login_routes.answer

(** The same request and storage boundary with an already authorized
    invocation. Tests supply a scripted client in place of an external turn. *)
val plan :
  base_path:string ->
  current:(unit -> (Server_patch_plan_runtime.caller, string) result) ->
  turn:(prompt:string -> tools:Runtime_official_client_tool.dynamic_tool list ->
        (string, string) result) ->
  patch_id:string -> expected_revision:Agent_core_sha256.t option ->
  draft_toml:string -> follow_up:follow_up option -> plan:string -> Login_routes.answer
