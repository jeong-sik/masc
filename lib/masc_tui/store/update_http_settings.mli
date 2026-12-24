(** The branches of [Update_http.apply_http_reply] for settings: preferences, the
    config form, prompts, presets, parameters, the skill editor and async
    requests.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val tui_preferences :
  now:Clock.Mono.t ->
  (Wire_config.tui_preferences, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val config_schema :
  now:Clock.Mono.t ->
  target:Wire_config.config_target ->
  meta:(string * Wire_config.field_entity_meta) list ->
  (Wire_config.config_schema, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val config_patch :
  now:Clock.Mono.t ->
  target:Wire_config.config_target ->
  dry_run:bool ->
  ops:Wire_config.patch_op list ->
  (Wire_config.patch_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val skill_editor_sources :
  now:Clock.Mono.t ->
  (string list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val skill_editor_tools :
  now:Clock.Mono.t ->
  (Wire_skills.skill_authoring_tool list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val skills_refreshed :
  now:Clock.Mono.t ->
  (Wire_skills.skill_refresh_receipt, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val async_requests :
  now:Clock.Mono.t ->
  (Wire_async_requests.async_requests_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val prompts :
  now:Clock.Mono.t ->
  (Wire_prompts.prompts_catalog, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val presets :
  now:Clock.Mono.t ->
  (Wire_presets.presets_listing, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val preset_detail :
  now:Clock.Mono.t ->
  name:string ->
  (Wire_presets.preset_detail, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val preset_restore :
  now:Clock.Mono.t ->
  name:string ->
  (Wire_presets.preset_restore_report, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val runtime_params :
  now:Clock.Mono.t ->
  (Wire_runtime_params.runtime_params_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
