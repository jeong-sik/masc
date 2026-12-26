(** A plan is never published here. A proposal goes back to the editor,
    where it can be reviewed and taken into a draft. *)

val choices_path : string
val path : string

val run :
  env:Eio_unix.Stdenv.base ->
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
  draft_toml:string -> plan:string -> Login_routes.answer
