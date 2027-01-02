(** The branches of [Update_http.apply_http_reply] for the tabs of one Keeper: its
    turns, prompts, tools, checkpoints, metrics, sandbox logs and what it
    waits for.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val keeper_context_turn_records :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_turn_records.turn_records_page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_provider_input :
  now:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  (Wire_turn_records.provider_input_manifest, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_provider_input_part :
  now:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  part:Wire_turn_records.provider_input_part ->
  (Wire_turn_records.provider_input_part_content, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_cache_outcome :
  now:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  (Keeper_cache_outcome_reading.reading, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_next_request :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_turn_forecast.next_request_forecast, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_prompt_captures :
  now:Clock.Mono.t ->
  keeper:string ->
  generation:int ->
  (Wire_prompt_capture.prompt_capture_index, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_prompt_capture :
  now:Clock.Mono.t ->
  keeper:string ->
  generation:int ->
  turn_ref:string ->
  (Wire_prompt_capture.prompt_capture, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_prompt_diff :
  now:Clock.Mono.t ->
  keeper:string ->
  generation:int ->
  from_ref:string ->
  to_ref:string ->
  (Wire_prompt_capture.prompt_diff, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_turn_transcript :
  now:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  (Wire_turn_records.turn_transcript, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_tool_stats :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_tool_calls.keeper_tool_stats, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_tool_calls :
  now:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string option ->
  (Wire_keeper_tool_calls.keeper_tool_calls_page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_turn_flow :
  now:Clock.Mono.t ->
  generation:int ->
  keeper:string ->
  turn_ref:string ->
  (Wire_turn_records.turn_flow, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_causal_waterfall :
  now:Clock.Mono.t ->
  keeper:string ->
  turn_ref:string ->
  generation:int ->
  (Wire_causal_waterfall.waterfall, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_checkpoints :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_checkpoints.keeper_checkpoints_inventory, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_operator_note_loaded :
  now:Clock.Mono.t ->
  keeper:string ->
  modal_prefill_id:int option ->
  requested_at:Clock.Mono.t ->
  (Wire_keeper_control.keeper_operator_note, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_operator_note_saved :
  now:Clock.Mono.t ->
  keeper:string ->
  modal_submission_id:int option ->
  (Wire_keeper_control.keeper_operator_note, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_tool_result :
  now:Clock.Mono.t ->
  keeper:string ->
  execution_id:string ->
  (Wire_keeper_tool_calls.tool_result_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_metrics :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_metrics.keeper_metrics_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_sandbox_logs :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_metrics.keeper_sandbox_logs, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_board_attention_status :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_board_attention.board_attention_status, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_git_checkouts :
  now:Clock.Mono.t ->
  keeper:string ->
  generation:int ->
  (Wire_keeper_git_changes.work_folders, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_git_changes :
  now:Clock.Mono.t ->
  keeper:string ->
  folder:string ->
  generation:int ->
  (Wire_keeper_git_changes.folder_changes, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_waiting_inventory :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_waiting.keeper_waiting_inventory, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
