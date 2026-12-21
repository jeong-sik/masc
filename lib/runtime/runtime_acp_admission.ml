module Acp = Runtime_acp_client
module Usage = Runtime_provider_usage_window

(* Protocol identifiers, not the translated group name or the position of
   a group in one report. The CLI's /usage names buckets but does not list
   their model IDs. Decode only the exact IDs offered by the bundled ACP
   bindings. In particular there is no default group for a new model. *)
type pool = Gemini | Third_party

let model_pool : Acp.model_selection -> pool option = function
  | Explicit_model ("claude-opus-5-5-high" | "claude-sonnet-5-5-high") ->
    Some Third_party
  | Explicit_model
      ( "gemini-4-neon-medium" | "gemini-4-neon-high" | "gemini-4-carbon-high"
      | "gemini-4-argon-high" | "gemini-4-hydrogen-high" | "gemini-4-hydrogen-xhigh"
      | "gemini-3.8-flash-high" ) -> Some Gemini
  | Keep_cli_default | Explicit_model _ -> None
;;

let bucket_pool (row : Usage.recorded) =
  if row.source <> Usage.Antigravity_usage_read || Option.is_none row.window.model_group
  then None
  else
    let decode kind pool = if row.window.kind = kind then Some pool else None in
    match row.window.limit_id with
    | Some "3p-weekly" -> decode Usage.Seven_day Third_party
    | Some "3p-5h" -> decode Usage.Five_hour Third_party
    | Some "gemini-weekly" -> decode Usage.Seven_day Gemini
    | Some "gemini-5h" -> decode Usage.Five_hour Gemini
    | Some _ | None -> None
;;

let check_pool ~now ~scope pool =
  let applies row = bucket_pool row = Some pool in
  match Runtime_provider_usage_limits.latest_spent_reset ~now ~applies (Usage.state ~scope) with
  | None -> Ok ()
  | Some reset ->
    (* HardQuota would rest the account, including the other pool. *)
    Error
      (Agent_core.Error.Provider
         (Llm_provider.Error.RateLimit
            { provider = "acp"
            ; retry_after = Some (reset -. now)
            ; detail = "Antigravity reports no remaining quota for this model group"
            }))
;;

let check_quota ~now ~scope (config : Runtime_execution.acp_client) =
  match config.driver, config.oauth_source with
  | Antigravity, Some _ ->
    (match model_pool config.model with
     | None -> Ok ()
     | Some pool -> check_pool ~now ~scope pool)
  | Antigravity, None
  | (Kimi_code | Mistral_vibe | Muse_code | Grok_build), _ -> Ok ()
;;
