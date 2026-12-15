(* Asking a provider for its own usage windows without a model turn. See the
   [.mli]. *)

(* The same bound [masc runtime-probe] gives an account admission: the Codex
   read is initialize, account/read and one request, with no model work. An
   HTTP read is one GET under the same bound. *)
let read_timeout_s = 20.0

let codex_config (exec : Runtime_execution.codex_app_server) =
  let bound = Float.min read_timeout_s exec.timeout_s in
  { (Runtime_codex_app_server.default_config ()) with
    cli_path = exec.cli_path
  ; model = exec.model
  ; admission_timeout_s = bound
  }
;;

type http_read =
  { credential : Llm_provider.Provider_config.credential_source * Llm_provider.Secret.t
  ; usage_read : Runtime_schema.usage_read
  }

type antigravity_read =
  { cli_path : string
  ; oauth_source : string
  }

type how =
  | Codex of Runtime_execution.codex_app_server
  | Antigravity of antigravity_read
  | Muse of Runtime_execution.acp_client
  | Http of http_read

type readable =
  { scope : Runtime_quota_window.scope
  ; how : how
  }

(* An HTTP runtime whose provider declares [usage-read] is read with the key
   its execution was materialized with: the same load that froze the
   runtime's quota scope in [Runtime_instance.of_binding], so the
   windows land on the account the dispatch uses.  Re-resolving the
   credential here would re-run alias selection against the process
   environment of the read.  runtime.toml refuses [usage-read] on an
   official-client protocol; a Codex app-server, agy and the Muse Code CLI
   answer without a turn. Claude Code states its windows only
   during one, and the other ACP hosts state none outside one: Kimi Code
   2.8.1 and Mistral Vibe 3.1.0 have no usage command, and grok 1.0.92
   answers [usage] that it cannot show the plan's usage there yet. *)
let how_of_runtime (rt : Runtime_instance.t) =
  match rt.execution with
  | Runtime_execution.Agent_core sealed ->
    (* The read sends the key the operator declared; a
       process that does not share it reads nothing (plan D4). *)
    (match rt.provider.usage_read, Runtime_account_access.authorize_api sealed with
     | Some usage_read, Ok config ->
       Some (Http { credential = config.credential_source, config.api_key; usage_read })
     | None, (Ok (_ : Llm_provider.Provider_config.t) | Error (_ : Runtime_account_access.refusal))
     | Some (_ : Runtime_schema.usage_read), Error (_ : Runtime_account_access.refusal) -> None)
  | Runtime_execution.Codex_app_server codex -> Some (Codex codex)
  | Runtime_execution.Acp acp ->
    (match acp.driver with
     | Runtime_acp_client.Muse_code -> Some (Muse acp)
     | Runtime_acp_client.Antigravity ->
       (* The read seeds its HOME from the account's OAuth file; a binding
          that names none leaves agy on whatever sign-in its HOME holds. *)
       Option.map
         (fun oauth_source -> Antigravity { cli_path = acp.cli_path; oauth_source })
         acp.oauth_source
     | Runtime_acp_client.Kimi_code
     | Runtime_acp_client.Mistral_vibe
     | Runtime_acp_client.Grok_build -> None)
  | Runtime_execution.Claude_code _ -> None
;;

(* One runtime per account: every runtime of a quota scope shares the
   account, so reading it once answers for all of them. *)
let readable_scopes () =
  List.fold_left
    (fun acc (rt : Runtime_instance.t) ->
      let scope = Runtime_instance.quota_scope_of_runtime rt in
      if List.exists (fun r -> Runtime_quota_window.scope_equal r.scope scope) acc
      then acc
      else (
        match how_of_runtime rt with
        | Some how -> { scope; how } :: acc
        | None -> acc))
    []
    (Runtime.get_runtimes ())
  |> List.rev
;;

(* The windows reach the operator projection on every read, stamped with the
   time the answer arrived; whether the same answer also rests the scope is
   the caller's ([read_codex_after_spent_usage_refusal]). *)
let read_codex_report ~mgr ~clock ~cwd ~scope ~account codex =
  match
    Runtime_codex_app_server.read_rate_limits ~mgr ~clock ~cwd ~account (codex_config codex)
  with
  | Ok report ->
    let observed_at = Time_compat.now () in
    Runtime_provider_usage_window.record ~scope ~observed_at report;
    Ok (observed_at, report)
  | Error error -> Error (Runtime_codex_app_server.error_to_string error)
;;

(* The start read is a call of the operator, who reads
   every declared account for the operator projection, so its CLI starts only
   where the access allows one (plan D2-6). A refusal starts no process. *)
let read_codex ~mgr ~clock ~cwd ~scope (codex : Runtime_execution.codex_app_server) =
  match
    Runtime_account_access.authorize Runtime_account_access.Operator_call
      codex.account_home
  with
  | Error refusal -> Error (Runtime_account_access.refusal_to_string refusal)
  | Ok account ->
    Result.map
      (fun ((_ : float), (_ : Runtime_provider_usage_window.report)) -> ())
      (read_codex_report ~mgr ~clock ~cwd ~scope ~account codex)
;;

(* The read starts agy on the ACP binding's sign-in. Like the Muse read, it
   is a call of the operator for the operator projection (plan D2-6). A
   refusal starts no process. *)
let read_antigravity ~scope (antigravity : antigravity_read) =
  match
    Runtime_account_access.authorize_host_for
      Runtime_account_access.Operator_call
      (Runtime_account_access.Acp_client Runtime_acp_client.Antigravity)
  with
  | Error refusal -> Error (Runtime_account_access.refusal_to_string refusal)
  | Ok host ->
  match
    Runtime_antigravity_usage.read
      ~host
      ~cli_path:antigravity.cli_path
      ~oauth_source:antigravity.oauth_source
  with
  | Ok (report : Runtime_provider_usage_window.report) ->
    (match report.windows with
     | [] ->
       Log.Runtime_agent.info
         "provider usage read for %s (antigravity /usage) stated no windows"
         (Runtime_quota_window.scope_to_string scope)
     | _ :: _ -> ());
    Runtime_provider_usage_window.record ~scope ~observed_at:(Time_compat.now ()) report;
    Ok ()
  | Error error -> Error (Runtime_antigravity_usage.error_to_string error)
;;

(* The read runs the CLI on the operator's own Muse sign-in, a call of the
   operator for the operator projection. A refusal starts no process. The
   windows are recorded at the moment the host says it took them. *)
let read_muse ~scope (muse : Runtime_execution.acp_client) =
  match
    Runtime_account_access.authorize_host_for
      Runtime_account_access.Operator_call
      (Runtime_account_access.Acp_client Runtime_acp_client.Muse_code)
  with
  | Error refusal -> Error (Runtime_account_access.refusal_to_string refusal)
  | Ok (_ : Runtime_account_access.host_account) ->
    (match Runtime_muse_usage.read ~cli_path:muse.cli_path ~strip_env:muse.strip_env with
     | Ok (observed_at, report) ->
       Runtime_provider_usage_window.record ~scope ~observed_at report;
       Ok ()
     | Error error -> Error (Runtime_muse_usage.error_to_string error))
;;

type http_error =
  | Credential_unavailable
  | Credential_not_refreshed
  | Request_failed of Llm_provider.Http_client.http_error
  | Http_status of int
  | Body_not_json
  | Decode_failed of Runtime_provider_usage_window.decode_error

(* Neither the response body nor the key reaches the log: an HTTP error keeps
   only its status, and a JSON parse error only that it failed, because
   Yojson's message quotes the body. *)
let request_error_to_string : Llm_provider.Http_client.http_error -> string = function
  | HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
  | NetworkError { message; _ } -> "network: " ^ message
  | Connect_failed { message; _ } -> "connect failed: " ^ message
  | TimeoutError { message; _ } -> "timeout: " ^ message
  | AcceptRejected { reason } -> "rejected: " ^ reason
  | ProviderTerminal { message; _ } -> "provider terminal: " ^ message
  | ProviderFailure { kind; message } ->
    Llm_provider.Http_client.provider_failure_to_string ~kind ~message
;;

let http_error_to_string = function
  | Credential_unavailable -> "the runtime's credential is empty or could not be refreshed"
  | Credential_not_refreshed ->
    "the runtime's credential needs a refresh, which a read after a refusal does not do"
  | Request_failed error -> request_error_to_string error
  | Http_status status -> Printf.sprintf "status %d" status
  | Body_not_json -> "the body is not JSON"
  | Decode_failed error -> Runtime_provider_usage_window.decode_error_to_string error
;;

let decoder_of_shape : Runtime_schema.usage_read_shape -> _ = function
  | Openrouter_key -> Runtime_provider_usage_window.decode_openrouter_key
  | Zai_quota_limit -> Runtime_provider_usage_window.decode_zai_quota_limit
  | Kimi_coding_usages -> Runtime_provider_usage_window.decode_kimi_coding_usages
  | Ollama_balance -> Runtime_provider_usage_window.decode_ollama_balance
  | Deepseek_balance -> Runtime_provider_usage_window.decode_deepseek_balance
  | Opencode_go_usage -> Runtime_provider_usage_window.decode_opencode_go_usage
;;

let is_success_status status = status >= 200 && status < 300

let parse_json body =
  match Yojson.Safe.from_string body with
  | json -> Ok json
  | exception Yojson.Json_error _ -> Error Body_not_json
;;

let get_usage ~net ~clock ~api_key url =
  let headers =
    [ "Authorization", "Bearer " ^ Llm_provider.Secret.header_value api_key ]
  in
  Eio.Switch.run
  @@ fun sw ->
  match
    Llm_provider.Http_client.get_sync
      ~clock
      ~timeout_s:read_timeout_s
      ~sw
      ~net
      ~url
      ~headers
      ()
  with
  | Error error -> Error (Request_failed error)
  | Ok response when is_success_status response.status -> Ok response.body
  | Ok response -> Error (Http_status response.status)
;;

(* A refreshable credential (an OAuth token) is refreshed like a dispatch
   would; a static one is the key the execution was built with. *)
let api_key_of_credential : Llm_provider.Provider_config.credential_source * _ -> _ =
  function
  | Static_credential, api_key -> Ok api_key
  | Refreshable_credential refresh, _ ->
    Result.map_error (fun (_ : Llm_provider.Provider_config.credential_refresh_error) ->
      Credential_unavailable)
      (refresh ())
;;

let report_of_url ?(api_key_of = api_key_of_credential) ~fetch credential ~url decode =
  let open Result.Syntax in
  let* api_key = api_key_of credential in
  let* () =
    if Llm_provider.Secret.is_empty api_key then Error Credential_unavailable else Ok ()
  in
  let* body = fetch ~api_key url in
  let* json = parse_json body in
  decode json |> Result.map_error (fun error -> Decode_failed error)
;;

let usage_report ?api_key_of ~fetch { credential; usage_read } =
  report_of_url
    ?api_key_of
    ~fetch
    credential
    ~url:usage_read.url
    (decoder_of_shape usage_read.shape)
;;

let openrouter_credit_report ~fetch { credential; usage_read } =
  match usage_read.credit_url with
  | None -> Ok None
  | Some url ->
    Result.map Option.some
      (report_of_url
         ~fetch
         credential
         ~url
         Runtime_provider_usage_window.decode_openrouter_credits)
;;

let shape_label (http : http_read) =
  Runtime_schema.usage_read_shape_to_string http.usage_read.shape
;;

let record_http_report ~scope ~shape (report : Runtime_provider_usage_window.report) =
  (match report.windows with
   | [] ->
     Log.Runtime_agent.info
       "provider usage read for %s (shape %s) stated no windows"
       (Runtime_quota_window.scope_to_string scope)
       shape
   | _ :: _ -> ());
  Runtime_provider_usage_window.record ~scope ~observed_at:(Time_compat.now ()) report
;;

let read_http ~fetch ~scope http =
  let open Result.Syntax in
  let attempt read =
    match read () with
    | outcome -> `Returned outcome
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn -> `Raised exn
  in
  let primary =
    attempt (fun () ->
      let* report = usage_report ~fetch http in
      record_http_report ~scope ~shape:(shape_label http) report;
      Ok ())
  in
  let credit =
    attempt (fun () ->
      let* report = openrouter_credit_report ~fetch http in
      Option.iter (record_http_report ~scope ~shape:"openrouter-credits") report;
      Ok ())
  in
  match primary, credit with
  | `Raised exn, _ | _, `Raised exn -> raise exn
  | `Returned primary, `Returned credit ->
    (match primary, credit with
     | Ok (), Ok () -> Ok ()
     | Error error, _ | _, Error error -> Error error)
;;

(* One HTTP read, with its failure logged.  A read that raises logs only the
   exception's constructor: the request carried the key, and nothing bounds
   what an HTTP client's exception message quotes. *)
let read_http_logged ~fetch ~scope http =
  let scope_label = Runtime_quota_window.scope_to_string scope in
  match read_http ~fetch ~scope http with
  | Ok () -> ()
  | Error error ->
    Log.Runtime_agent.warn
      "provider usage read failed for %s (shape %s): %s"
      scope_label
      (shape_label http)
      (http_error_to_string error)
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Runtime_agent.warn
      "provider usage read raised for %s (shape %s): %s"
      scope_label
      (shape_label http)
      (Printexc.exn_slot_name exn)
;;

(* An official client's read, with its failure logged. *)
let read_client_logged ~scope read =
  let scope_label = Runtime_quota_window.scope_to_string scope in
  match read () with
  | Ok () -> ()
  | Error detail ->
    Log.Runtime_agent.warn "provider usage read failed for %s: %s" scope_label detail
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Runtime_agent.warn
      "provider usage read raised for %s: %s"
      scope_label
      (Printexc.to_string exn)
;;

(* One scope's read, with its failure logged.  A read that raises is logged
   with its scope too, so it never skips the scopes after it; only a
   cancellation passes through. *)
let read_scope ~codex ~antigravity ~muse ~fetch { scope; how } =
  match how with
  | Codex exec -> read_client_logged ~scope (fun () -> codex ~scope exec)
  | Antigravity exec -> read_client_logged ~scope (fun () -> antigravity ~scope exec)
  | Muse exec -> read_client_logged ~scope (fun () -> muse ~scope exec)
  | Http http -> read_http_logged ~fetch ~scope http
;;

let read_scopes ~codex ~antigravity ~muse ~fetch readables =
  List.iter (read_scope ~codex ~antigravity ~muse ~fetch) readables
;;

(* A static key that is empty never reaches a request ([usage_report]
   refuses it first) and stays empty while the runtime lives, so repeating
   its read would only repeat the warning the start read logged.  A
   refreshable credential may answer on a later read. *)
let may_answer (http : http_read) =
  match http.credential with
  | Llm_provider.Provider_config.Static_credential, api_key ->
    not (Llm_provider.Secret.is_empty api_key)
  | Llm_provider.Provider_config.Refreshable_credential _, _ -> true
;;

let repeat_period (http : http_read) =
  if may_answer http then http.usage_read.refresh_s else None
;;

(* The account's HTTP read as [readables] declares it, while it repeats. *)
let repeat_of readables scope =
  List.find_map
    (fun (readable : readable) ->
       match readable.how with
       | Http http when Runtime_quota_window.scope_equal readable.scope scope ->
         Option.map (fun period -> period, http) (repeat_period http)
       | Http _ | Codex _ | Antigravity _ | Muse _ -> None)
    readables
;;

let rec refresh_scope ~clock ~fetch ~catalogue scope period =
  Eio.Time.sleep clock period;
  match repeat_of (catalogue ()) scope with
  | None ->
    Log.Runtime_agent.info
      "provider usage refresh for %s stopped: the catalogue no longer holds a \
       usage-read.refresh-s it can answer"
      (Runtime_quota_window.scope_to_string scope)
  | Some (period, http) ->
    read_http_logged ~fetch ~scope http;
    refresh_scope ~clock ~fetch ~catalogue scope period
;;

let refresh_readables ~clock ~fetch ~catalogue =
  let repeating =
    List.filter_map
      (fun (readable : readable) ->
         match readable.how with
         | Http http -> Option.map (fun period -> readable.scope, period) (repeat_period http)
         | Codex _ | Antigravity _ | Muse _ -> None)
      (catalogue ())
  in
  Eio.Fiber.List.iter
    (fun (scope, period) -> refresh_scope ~clock ~fetch ~catalogue scope period)
    repeating
;;

let rec watch_readables ~clock ~codex ~antigravity ~muse ~fetch ~catalogue ~revision
    ~await_change =
  let current = revision () in
  Eio.Fiber.first
    (fun () -> ignore (await_change ~after:current))
    (fun () ->
      read_scopes ~codex ~antigravity ~muse ~fetch (catalogue ());
      refresh_readables ~clock ~fetch ~catalogue;
      Eio.Fiber.await_cancel ());
  watch_readables ~clock ~codex ~antigravity ~muse ~fetch ~catalogue ~revision
    ~await_change
;;

let watch_declared ~mgr ~net ~clock ~cwd =
  let codex ~scope exec = read_codex ~mgr ~clock ~cwd ~scope exec in
  let fetch ~api_key url = get_usage ~net ~clock ~api_key url in
  watch_readables ~clock ~codex ~antigravity:read_antigravity ~muse:read_muse ~fetch
    ~catalogue:readable_scopes ~revision:Runtime.catalogue_revision
    ~await_change:Runtime.await_catalogue_change
;;

(* Scopes a read is running for, each with the promise its end resolves.
   Keepers sharing one account are refused around the same moment; one read
   answers all of them. *)
type held =
  { scope : Runtime_quota_window.scope
  ; ended : unit Eio.Promise.t
  ; end_read : unit Eio.Promise.u
  }

let reading : held list Atomic.t = Atomic.make []

type claim =
  | Claimed of held
  | Running of unit Eio.Promise.t

let rec claim scope =
  let current = Atomic.get reading in
  match
    List.find_opt (fun held -> Runtime_quota_window.scope_equal held.scope scope) current
  with
  | Some running -> Running running.ended
  | None ->
    let ended, end_read = Eio.Promise.create () in
    let held = { scope; ended; end_read } in
    if Atomic.compare_and_set reading current (held :: current)
    then Claimed held
    else claim scope
;;

(* The entry leaves the list before its promise resolves, so a woken caller
   never finds the read it waited for still running. *)
let rec release held =
  let current = Atomic.get reading in
  let rest = List.filter (fun other -> other != held) current in
  if Atomic.compare_and_set reading current rest
  then ignore (Eio.Promise.try_resolve held.end_read () : bool)
  else release held
;;

type background =
  | Started
  | Already_reading
  | No_root_switch
  | Scheduling_failed

(* The caller is usually a turn that is about to end, and the read takes
   seconds (spawn, initialize, account/read, the request). A fiber on the
   turn's switch would be cancelled when the turn returns, so the read runs
   on the server's root switch, forked on the domain that owns it. *)
let start_background ~scope ~fork ~read =
  match claim scope with
  | Running _ -> Already_reading
  | Claimed held ->
    let entered = ref false in
    (match
       fork (fun () ->
         entered := true;
         Fun.protect ~finally:(fun () -> release held) read)
     with
     | () when !entered -> Started
     | () ->
       release held;
       Scheduling_failed
     | exception (Eio.Cancel.Cancelled _ as cancelled) ->
       if not !entered then release held;
       raise cancelled
     | exception exn ->
       if not !entered then release held;
       Log.Runtime_agent.warn
         "provider usage read could not be scheduled for %s: %s"
         (Runtime_quota_window.scope_to_string scope)
         (Printexc.exn_slot_name exn);
       Scheduling_failed)
;;

let read_client_in_background ~clock ~cwd ~scope read =
  let read_logged () =
    (* A read failure is only an unanswered observation; it must not fail
       the server's root switch or alter the original provider error. *)
    match read
            ~mgr:(Posix_spawn_process_mgr.foreground_mgr ~clock
              ~grace_seconds:Process_eio.child_exit_grace_seconds)
            ~clock ~cwd ~scope with
    | Ok () -> ()
    | Error detail ->
      Log.Runtime_agent.warn
        "provider usage read failed for %s: %s"
        (Runtime_quota_window.scope_to_string scope)
        detail
    | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
    | exception exn ->
      Log.Runtime_agent.warn
        "provider usage read raised for %s: %s"
        (Runtime_quota_window.scope_to_string scope)
        (Printexc.to_string exn)
  in
  match
    Eio_context.run_on_owner_domain (fun () ->
      match Eio_context.get_root_switch_opt () with
      | None -> No_root_switch
      | Some sw ->
        (* No request waits on this read. Keep [Pool_lane.with_background]
           inside [start_background]'s [Fun.protect] so any failure releases
           [held], and let [start_background]'s [entered] check map a
           cancelled root switch cleanly to [Scheduling_failed]. *)
        start_background ~scope
          ~fork:(fun body -> Eio.Fiber.fork ~sw body)
          ~read:(fun () -> Pool_lane.with_background read_logged))
  with
  | outcome -> outcome
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Runtime_agent.warn
      "provider usage read could not reach the root owner for %s: %s"
      (Runtime_quota_window.scope_to_string scope)
      (Printexc.exn_slot_name exn);
    Scheduling_failed
;;

module For_testing = struct
  let start_background = start_background
  let how_of_runtime = how_of_runtime
end


(* After an account refusal: the reads whose answer the walk reads.

   An HTTP 403 does not say why the account was refused. Kimi For Coding
   sends the same body type for a spent 5-hour window and for a client the
   plan does not admit. An HTTP 429 that states no wait does not say whether
   a throttle or a spent window refused it; Ollama Cloud answers a spent
   session window that way. The provider's usage endpoint answers the question
   with counts: a window that gates model calls and whose used count reached
   its limit is spent until its stated reset. Only that answer rests the
   scope; the status alone rests nothing. *)

type account_refusal_read =
  | Spent_until of float
  | Spent_without_reset
  | No_window_spent

(* Every value, or [None] when one of them is missing. *)
let all_stated values =
  List.fold_right
    (fun value acc ->
       match value, acc with
       | Some value, Some values -> Some (value :: values)
       | None, (Some _ | None) | Some _, None -> None)
    values
    (Some [])
;;

(* How long a refused call stays refused, from the spent gating windows.
   Within one limit every spent window refuses calls until it resets, so the
   limit has room again at the latest of their resets. A refusal that does not
   name its limit (a Codex spent-usage refusal: the read lists every metered
   limit of [rateLimitsByLimitId]) was refused by one of the spent limits, so
   it has room again no later than the earliest of those times. Resting until
   then never holds the scope past the refused limit's own reset: a limit
   spent for a week does not hold a call whose limit resets in an hour. A
   spent window that states no reset leaves that bound unknown, and the scope
   rests on the hard-quota fallback. *)
let account_refusal_read_of_report (report : Runtime_provider_usage_window.report) =
  let spent =
    List.filter
      (fun (window : Runtime_provider_usage_window.window) ->
         Runtime_provider_usage_window.gates_model_calls window
         && Runtime_provider_usage_window.window_is_spent window)
      report.windows
  in
  let room_of_limit limit_id =
    let resets =
      List.filter_map
        (fun (window : Runtime_provider_usage_window.window) ->
           if Option.equal String.equal window.limit_id limit_id
           then Some (Runtime_provider_usage_window.reset_for_routing window.resets_at)
           else None)
        spent
    in
    match all_stated resets with
    | None | Some [] -> None
    | Some (first :: rest) -> Some (Float.of_int (List.fold_left Int.max first rest))
  in
  match
    List.sort_uniq
      (Option.compare String.compare)
      (List.map (fun (window : Runtime_provider_usage_window.window) -> window.limit_id) spent)
  with
  | [] -> No_window_spent
  | _ :: _ as limit_ids ->
    (match all_stated (List.map room_of_limit limit_ids) with
     | None | Some [] -> Spent_without_reset
     | Some (first :: rest) -> Spent_until (List.fold_left Float.min first rest))
;;

let account_refusal_read_to_string = function
  | Spent_until resets_at -> Printf.sprintf "a gating window is spent until %.0f" resets_at
  | Spent_without_reset -> "a gating window is spent and states no reset"
  | No_window_spent -> "no gating window is spent"
;;

(* The refused call just used this credential. A token that needs a refresh
   is not refreshed on the failing path for a diagnostic read; the read is
   skipped instead. *)
let materialized_api_key : Llm_provider.Provider_config.credential_source * _ -> _ =
  function
  | Static_credential, api_key -> Ok api_key
  | Refreshable_credential _, _ -> Error Credential_not_refreshed
;;

(* A spent window whose stated reset is not after the moment the answer
   arrived (a zero, a stale backend, a skewed clock) names no rest. Planted
   as a window it would replace the refusal's observation with one already
   over, and the scope would look available on the next cycle; the turn
   driver drops a hint that is not ahead for the same reason
   ([Keeper_runtime_failure_route.usable_retry_after]). It stays a spent
   window without a reset. Returns the read as rested. *)
let rest_on_account_refusal_read ~scope ~observed_at read =
  let read =
    match read with
    | Spent_until resets_at when Float.compare resets_at observed_at <= 0 ->
      Log.Runtime_agent.info
        "provider usage read for %s states a spent window that reset at %.0f, not \
         after the answer at %.0f: the scope rests on the hard-quota fallback"
        (Runtime_quota_window.scope_to_string scope)
        resets_at
        observed_at;
      Spent_without_reset
    | Spent_until _ | Spent_without_reset | No_window_spent -> read
  in
  (match read with
   | Spent_until resets_at -> Runtime_quota_window.note_read_spent_until ~scope ~resets_at
   | Spent_without_reset -> Runtime_quota_window.note_read_without_reset_at ~now:observed_at ~scope
   | No_window_spent -> ());
  read
;;

let read_after_account_refusal ~fetch ~scope http =
  let open Result.Syntax in
  let* (report : Runtime_provider_usage_window.report) =
    usage_report ~api_key_of:materialized_api_key ~fetch http
  in
  let observed_at = Time_compat.now () in
  Runtime_provider_usage_window.record ~scope ~observed_at report;
  Ok (rest_on_account_refusal_read ~scope ~observed_at (account_refusal_read_of_report report))
;;

(* The refusal names no metered limit, and the read lists every one of them,
   so it rests the scope the way an HTTP refusal read does
   ({!account_refusal_read_of_report}). Without it the turn's observation
   ended at the hard-quota fallback and a lane asked an account spent for
   the week again every few minutes. *)
let read_codex_after_spent_usage_refusal ~clock ~cwd ~scope ~account codex =
  read_client_in_background ~clock ~cwd ~scope (fun ~mgr ~clock ~cwd ~scope ->
    Result.map
      (fun (observed_at, report) ->
        let read =
          rest_on_account_refusal_read ~scope ~observed_at
            (account_refusal_read_of_report report)
        in
        Log.Runtime_agent.info
          "Codex usage read for %s after a spent-usage refusal: %s"
          (Runtime_quota_window.scope_to_string scope)
          (account_refusal_read_to_string read))
      (read_codex_report ~mgr ~clock ~cwd ~scope ~account codex))
;;

let http_read_of_runtime (rt : Runtime_instance.t) =
  if Runtime_execution.is_person_execution rt.execution
  then None
  else
    match how_of_runtime rt with
    | Some (Http http) -> Some http
    | Some (Codex _ | Antigravity _ | Muse _) | None -> None
;;

type account_refusal_skip =
  | Scope_rest_dated
  | Scope_read_found_no_reset
  | Running_read_rested_nothing
  | No_net_or_clock

type account_refusal_outcome =
  | Read of account_refusal_read
  | Read_failed of http_error
  | Read_raised of string
  | Skipped of account_refusal_skip

let account_refusal_skip_to_string = function
  | Scope_rest_dated -> "the scope already rests until a stated reset"
  | Scope_read_found_no_reset -> "a read already found the scope spent with no reset"
  | Running_read_rested_nothing -> "the read that was running for the scope rested nothing"
  | No_net_or_clock -> "no Eio net or clock"
;;

let fetch_of_context () =
  match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
  | Some net, Some clock -> Some (fun ~api_key url -> get_usage ~net ~clock ~api_key url)
  | None, _ | _, None -> None
;;

let read_runtime_after_account_refusal ?fetch (rt : Runtime_instance.t) http =
  let scope = Runtime_instance.quota_scope_of_runtime rt in
  let outcome =
    (* A provider answer already rests the scope -- a sibling's read a moment
       ago dated it, or found it spent with no reset -- and another read has
       nothing to add. A refusal's own undated rest does not stop the read:
       the refusal that asks has usually just recorded one, and the read is
       what dates it. A read that failed left only that rest, so the next
       refusal reads again. *)
    match Runtime_quota_window.answered_rest ~scope ~now:(Time_compat.now ()) with
    | Some Runtime_quota_window.Stated_reset_ahead -> Skipped Scope_rest_dated
    | Some Runtime_quota_window.Read_found_no_reset -> Skipped Scope_read_found_no_reset
    | None ->
        let fetch =
          match fetch with
          | Some fetch -> Some fetch
          | None -> fetch_of_context ()
        in
        match fetch with
        | None -> Skipped No_net_or_clock
        | Some fetch ->
          (match claim scope with
           | Running ended ->
             (* A sibling on the same account is reading it now, and its
                answer is this walk's answer too. Waiting for it keeps this
                walk from dispatching again into a window the sibling is about
                to record. A read that rested nothing is not repeated: the
                same account would answer the same way. *)
             Eio.Promise.await ended;
             (match Runtime_quota_window.answered_rest ~scope ~now:(Time_compat.now ()) with
              | Some Runtime_quota_window.Stated_reset_ahead -> Skipped Scope_rest_dated
              | Some Runtime_quota_window.Read_found_no_reset -> Skipped Scope_read_found_no_reset
              | None -> Skipped Running_read_rested_nothing)
           | Claimed held ->
            Fun.protect
              ~finally:(fun () -> release held)
              (fun () ->
                match read_after_account_refusal ~fetch ~scope http with
                | Ok read -> Read read
                | Error error -> Read_failed error
                | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
                (* The request carried the key and nothing bounds what an
                   HTTP client's exception message quotes: keep the
                   constructor only. *)
                | exception exn -> Read_raised (Printexc.exn_slot_name exn)))
  in
  let scope_label = Runtime_quota_window.scope_to_string scope in
  (match outcome with
   | Read read ->
     Log.Runtime_agent.info
       "provider usage read after an account refusal for %s: %s"
       scope_label
       (account_refusal_read_to_string read)
   | Read_failed error ->
     Log.Runtime_agent.warn
       "provider usage read after an account refusal failed for %s: %s"
       scope_label
       (http_error_to_string error)
   | Read_raised name ->
     Log.Runtime_agent.warn
       "provider usage read after an account refusal raised for %s: %s"
       scope_label
       name
   | Skipped skip ->
     Log.Runtime_agent.info
       "provider usage not read after an account refusal for %s: %s"
       scope_label
       (account_refusal_skip_to_string skip));
  outcome
;;
