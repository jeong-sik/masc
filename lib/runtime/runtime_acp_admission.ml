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
  match Usage.state ~scope with
  | Not_reported_since_start | Reported_no_windows _ -> Ok ()
  | Reported (first, rest) ->
    (* Each bucket independently forbids these calls until its own reset.
       An undated refusal cannot shorten a known wait. Recheck the snapshot
       at the last stated reset, without predicting when the pool reopens. *)
    let latest until row =
      if bucket_pool row <> Some pool then until
      else
        match Usage.scope_room ~coverage:One_spent_window_refuses ~now [row] with
        | Spent_until reset -> Some (Option.fold ~none:reset ~some:(Float.max reset) until)
        | No_gating_window | Room_left | Spent_without_reset -> until
    in
    (match List.fold_left latest None (first :: rest) with
     | Some reset ->
       (* HardQuota would rest the account, including the other pool. *)
       Error
         (Agent_core.Error.Provider
            (Llm_provider.Error.RateLimit
               { provider = "acp"
               ; retry_after = Some (reset -. now)
               ; detail = "Antigravity reports no remaining quota for this model group"
               }))
     | None -> Ok ())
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
