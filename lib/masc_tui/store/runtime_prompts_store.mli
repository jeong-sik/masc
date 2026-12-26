(** Prompts, presets and background requests: filtering, the selected row, and their reads. *)

open Masc_tui_core
open Masc_tui_protocol

val toggle_pp_customized_only : Runtime_state.t -> Runtime_state.t
(** Toggle [pp_customized_only] while preserving the currently selected
    prompt key if it remains visible, clamping [pp_selected_index] and
    [pp_scroll_offset] cleanly otherwise. *)

val pp_hidden_default_count : Runtime_state.t -> int
(** Count untouched default items currently hidden by [pp_customized_only] in
    [Sec_prompts]. Returns [0] when
    [not t.pp_customized_only], when [String.trim t.filter_query <> ""], on
    [Sec_presets]/[Sec_async_requests], or when zero customized/missing items
    exist so all defaults are shown via graceful fallback. *)

val apply_async_requests :
  observed_at:Clock.Mono.t -> Wire_async_requests.async_requests_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_prompts_catalog :
  observed_at:Clock.Mono.t -> Wire_prompts.prompts_catalog -> Runtime_state.t -> Runtime_state.t

val apply_presets_listing :
  observed_at:Clock.Mono.t -> Wire_presets.presets_listing -> Runtime_state.t -> Runtime_state.t

val apply_preset_detail :
  observed_at:Clock.Mono.t ->
  name:string ->
  Wire_presets.preset_detail ->
  Runtime_state.t ->
  Runtime_state.t

val preset_detail_for : name:string -> Runtime_state.t -> Wire_presets.preset_detail option

val restore_out : Runtime_state.t -> string option
(** The preset whose restore the server has not answered yet. *)

val filtered_prompts : Runtime_state.t -> Wire_prompts.prompt_item list

val selected_prompt_item : Runtime_state.t -> Wire_prompts.prompt_item option

val saved_text_in_force : Wire_prompts.prompt_item -> Wire_prompts.saved_text option
(** What is saved for the prompt, unless the server holds it back. *)

val find_prompt : key:string -> Runtime_state.t -> Wire_prompts.prompt_item option

val find_saved_text : key:string -> Runtime_state.t -> Wire_prompts.saved_text option
(** What is saved for a key, held back or without a prompt too. *)

val filtered_presets : Runtime_state.t -> Wire_presets.preset_manifest list

val selected_preset_manifest : Runtime_state.t -> Wire_presets.preset_manifest option

val select_preset_by_name : string -> Runtime_state.t -> Runtime_state.t

val filtered_async_requests : Runtime_state.t -> Wire_async_requests.async_request_row list

val selected_async_request : Runtime_state.t -> Wire_async_requests.async_request_row option

val pp_section_len : Runtime_state.t -> int
