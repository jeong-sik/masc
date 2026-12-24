(** Replaces credentials in text and JSON before a transcript shows them. *)

open Masc_tui_core
open Masc_tui_protocol

val scrub_secrets_in_text_with : replacement:string -> string -> string
val scrub_secrets_in_text : string -> string
val scrub_json_secrets : Yojson.Safe.t -> Yojson.Safe.t

val prompt_diff_rows :
  width:int ->
  lang:Say.lang ->
  selected_block:Prompt_block_id.t option ->
  Wire_prompt_capture.prompt_diff ->
  (Keeper_context_store.prompt_diff_line_tone * string) list
(** Redact each whole logical line before wrapping it for display and scrolling. *)

val starts_at_exact : string -> int -> string -> bool
