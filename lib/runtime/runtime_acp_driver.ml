(** The closed ACP driver vocabulary, configuration values and profile types. *)

type driver =
  | Antigravity
  | Kimi_code
  | Mistral_vibe
  | Muse_code
  | Grok_build
[@@deriving eq, enumerate]

let all_drivers = all_of_driver

let install_client_of_driver = function
  | Antigravity -> Runtime_official_cli_install.Antigravity
  | Kimi_code -> Runtime_official_cli_install.Kimi_code
  | Mistral_vibe -> Runtime_official_cli_install.Mistral_vibe
  | Muse_code -> Runtime_official_cli_install.Muse_code
  | Grok_build -> Runtime_official_cli_install.Grok_build
;;

let driver_to_string = function
  | Antigravity -> "antigravity"
  | Kimi_code -> "kimi_code"
  | Mistral_vibe -> "mistral_vibe"
  | Muse_code -> "muse_code"
  | Grok_build -> "grok_build"
;;

let driver_label = function
  | Antigravity -> "Antigravity"
  | Kimi_code -> "Kimi Code"
  | Mistral_vibe -> "Mistral Vibe"
  | Muse_code -> "Muse Code"
  | Grok_build -> "Grok Build"
;;

let driver_of_string raw =
  List.find_opt (fun value -> String.equal (driver_to_string value) raw) all_drivers
;;

type contributor_mode =
  | Contributor_off
  | Contributor_on
[@@deriving eq, enumerate]

let all_contributor_modes = all_of_contributor_mode

let contributor_mode_to_string = function
  | Contributor_off -> "off"
  | Contributor_on -> "on"
;;

let contributor_mode_of_string raw =
  List.find_opt (fun value -> String.equal (contributor_mode_to_string value) raw) all_contributor_modes
;;

(* A runtime that does not declare [contributor-mode] runs its host with the
   mode off: the operator's interactive choice must not decide what a Keeper
   shares (see [muse_contributor_args]). *)
let default_contributor_mode = Contributor_off

let validate_contributor_mode ~driver (_ : contributor_mode) =
  match driver with
  | Muse_code -> Ok ()
  | (Antigravity | Kimi_code | Mistral_vibe | Grok_build) as other ->
    Error
      (Printf.sprintf
         "contributor-mode is valid only for driver muse_code; driver %s has no contributor mode"
         (driver_to_string other))
;;

type model_selection =
  | Keep_cli_default
  | Explicit_model of string
[@@deriving eq]

let keep_cli_default = Keep_cli_default

let model_selection_of_string raw =
  let trimmed = String.trim raw in
  if trimmed = "" || String.equal (String.lowercase_ascii trimmed) "default"
  then Keep_cli_default
  else Explicit_model trimmed
;;

let model_selection_to_string = function
  | Keep_cli_default -> "default"
  | Explicit_model m -> m
;;

(* The effort words of an ACP driver, for the [effort] key of its provider table
   in runtime.toml and for ACP session/new configOptions. The [reasoning-effort]
   key of a model takes the canonical words only, so there [off] is [none].
   Live-verified CLI configOptions (2026-11-23):
   - agy acp 1.5.14: thought_level = [low; medium; high; xhigh]
   - kimi acp 2.7.2: thinking = [low; high; max]
   - vibe-acp 3.1.0: thinking = [off; high]
   Muse Code takes effort as a setting of its process. [muse --help] and the
   protocol schema of muse 1.5.1 (2026-12-22) list the eight canonical values.
   [muse acp] starts with any string there, so a level it does not know is
   refused here, when runtime.toml loads. *)
let effort_of_driver_string ~driver (raw : string) : Llm_provider.Reasoning_effort.t option =
  let normalized = String.lowercase_ascii (String.trim raw) in
  match Llm_provider.Reasoning_effort.of_string normalized with
  | Some _ as eff -> eff
  | None ->
    (match driver, normalized with
     | Mistral_vibe, "off" -> Some Llm_provider.Reasoning_effort.None_
     | (Antigravity | Kimi_code | Mistral_vibe | Muse_code | Grok_build), _ -> None)
;;

let effort_values_for_log ~driver =
  match driver with
  | Mistral_vibe -> Llm_provider.Reasoning_effort.values_for_log ^ "/off"
  | Antigravity | Kimi_code | Muse_code | Grok_build ->
    Llm_provider.Reasoning_effort.values_for_log
;;

let resolve_effective_effort ?turn_effort ?model_effort ?provider_effort () =
  match turn_effort with
  | Some _ as eff -> eff
  | None ->
    (match model_effort with
     | Some _ as eff -> eff
     | None -> provider_effort)
;;

type mcp_wiring =
  | Session_new_http_mcp
  | Gemini_dir_mcp_config

type mcp_server_isolation =
  | Single_pinned_server of string
  | Shared_or_multi_server
[@@deriving eq]

type system_prompt_channel =
  | Meta_antigravity_append
  | Framed_in_first_prompt

type input_accounting =
  | Inclusive_of_cached
  | Exclusive_of_cached

type output_accounting =
  | Inclusive_of_thought
  | Exclusive_of_thought

type usage_channel =
  | Usage_over_acp
  | Usage_in_muse_session_journal
  | Usage_in_grok_prompt_meta

type usage_count_span =
  | Counts_per_prompt
  | Counts_per_session

type compaction_record =
  | Compaction_in_usage
  | Compaction_in_kimi_session_record

type mcp_identifier_syntax =
  | Mcp_call_wrapper
  | Mcp_paren_wrapper
  | Mcp_double_underscore
  | Mcp_dot_prefix
  | Mcp_underscore_prefix
  | Server_underscore_prefix
  | Implicit_vendor_mcp_kind
  | Grok_use_tool_wrapper
[@@deriving eq]

type bridge_naming =
  | Shared_name of string
  | Per_owner_name of string

(* How a host takes its reasoning effort: as an option of each session, or as
   a setting of its process. *)
type effort_channel =
  | Effort_in_session of { config_id : string }
  | Effort_at_start

(* How a host takes the point at which it compacts its own session, checked on
   2026-11-26 against Antigravity 1.5.18, Kimi Code 2.7.2, Mistral Vibe 3.1.0
   and Muse Code 1.4.25. *)
type compaction_point_channel =
  | Muse_compaction_settings
  | No_compaction_point

(* How much of one prompt message a host keeps whole. *)
type message_limit =
  | Keeps_messages_through of { max_bytes : int }
  | Message_limit_not_measured

type message_over_limit =
  { message_bytes : int
  ; max_bytes : int
  }

(* The largest message MASC sends to Antigravity, through [agy acp] or the
   CLI. agy wraps one message in a user step: [<USER_REQUEST>\n] (15 bytes)
   before it, then [\n</USER_REQUEST>] and agy's own metadata after it (403
   to 405 bytes on the CLI). It keeps the first 192,000 bytes of the step and
   replaces the rest with a [<truncated N bytes>] notice. The turn still
   succeeds, and nothing on the wire says a part was dropped (#41906).

   Measured on the steps agy stores ([transcript_full.jsonl]): the two
   [agy acp] 1.5.16 steps of 2026-11-25 end at byte 192,161 (192,000 kept and
   a 161-byte notice); on 2026-11-27, 1,492 of 1,557 Keeper CLI steps of
   11-19..27 were cut, the notice at byte offset 192,000 or 1 to 2 bytes
   before it (a UTF-8 boundary). 192,000 - 15 - 405 - 1 keeps the whole step
   at 191,999 bytes or less. Whether a step of exactly 192,000 bytes is cut
   was not measured. RFC-antigravity-runs-only-on-the-acp-driver 3.3, 4.3. *)
let antigravity_message_max_bytes = 191_579

type driver_profile =
  { driver : driver
  ; default_command : string
  ; default_args : string list
  ; env_set : (string * string) list
  ; default_strip_env : string list
  ; default_strip_env_prefixes : string list
  ; mcp_wiring : mcp_wiring
  ; bridge_naming : bridge_naming
  ; mcp_identifier_syntaxes : mcp_identifier_syntax list
  ; system_prompt_channel : system_prompt_channel
  ; input_accounting : input_accounting
  ; output_accounting : output_accounting
  ; usage_channel : usage_channel
  ; usage_count_span : usage_count_span
  ; compaction_record : compaction_record
  ; supports_skills_dir_flag : bool
  ; mode_for_native_none : string
  ; mode_for_native_read : string
  ; mode_for_native_full : string
  ; model_config_id : string
  ; effort_channel : effort_channel
  ; compaction_point : compaction_point_channel
  ; message_limit : message_limit
  }
