module R = Login_routes
module Login = Server_setup_account_login
module Access = Runtime_account_access
module Accounts = Authz_provider_account_state

open Authz_types
open Result.Syntax

type caller = {
  trusted : Authz_zone.trusted;
  who : Auth_gate.authenticated;
  person : Login.person;
  now : float;
}

let caller (t : R.t) ~expected gate =
  let* trusted = Authz_zone.read t.zone |> Result.map_error R.zone_uncertain in
  let now = Ptime.to_float_s (t.now ()) in
  let* who = Auth_preview.patch_reader trusted ~now_ms:(int_of_float (now *. 1000.)) gate in
  match who.principal with
  | Principal.Human user_id when Auth_gate.is_human_member who ->
      let* () = R.require_expected_user expected user_id in
      let* {Auth_preview.namespace; user_id} = Auth_preview.with_namespace trusted user_id in
      Ok {trusted; who; person = {Login.zone = t.zone; user_id; namespace}; now}
  | Principal.Human _ | Principal.Service _ ->
      Error (R.json R.Forbidden_403 ["error", `String "A personal workspace login is required."])

let state caller = (caller.trusted :> Authz_zone.snapshot).Authz_zone.state

let denied = "You cannot ask this Runtime for a patch plan."
let unsupported = "This Runtime cannot offer only the two patch planning tools."

let allowed caller runtime_id =
  let owner = caller.person.user_id in
  let* account = Authz_turn_facts.own_model caller.trusted ~owner
      ~pat:caller.who.pat_binding ~runtime_id ~now:caller.now
    |> Result.map_error (fun _ -> denied)
  in
  let* () = Authz_provider_account.availability (state caller) ~user_id:owner account
    |> Result.map_error (fun _ -> denied)
  in
  Ok account

(* The clients which both accept dynamic tools and exclude their own.
   The same decision is required after resolving the account for the call. *)
let supports_planning = function
  | Runtime_schema.Claude_code_runtime | Codex_app_server_runtime -> true
  | Acp_runtime | Messages_api | Chat_completions_api | Ollama_api
  | Gemini_api | Vertex_gemini_api -> false

(* A selector needs the model and its ability to run the planner, never
   key state, account paths, other accounts, or another person's grants. *)
let availability config state (runtime : Authz_runtime_state.runtime) =
  let unavailable = "unavailable" in
  match config, Accounts.find state.Authz_state.provider_accounts runtime.provider_account_id with
  | Ok config, Some account ->
      let integration = match account.kind with
        | Accounts.Login {integration_id} | Key {integration_id; generation=_} -> integration_id
      in
      (match Runtime_person_template.question config ~template:(Integration_id.to_string integration)
               ~provider_id:(Provider_account_id.to_string runtime.provider_account_id) runtime.asked with
       | Error _ -> unavailable
       | Ok question ->
           if supports_planning question.template.api_format then "available" else "unsupported")
  | Error _, _ | Ok _, None -> unavailable

let choices ~base_path caller =
  let config = Server_runtime_setup_actions.config ~base_path in
  let records = state caller in
  let project (id, (runtime : Authz_runtime_state.runtime)) =
    match allowed caller id with
    | Error _ -> None
    | Ok _ ->
        Some (`Assoc [
          "runtime_id", `String (Runtime_id.to_string id);
          "model", `String runtime.asked.model;
          "availability", `String (availability config records runtime)
        ])
  in
  let choices = List.filter_map project (Authz_runtime.owned records caller.person.user_id) in
  R.json R.Ok_200 ["runtimes", `List choices]

type authorized = {
  current : unit -> (caller, string) result;
  runtime_id : Runtime_id.t;
  provider_account_id : Provider_account_id.t;
  owner : User_id.t;
}

let admit ~current ~runtime_id =
  let* caller = current () in
  let* provider_account_id = allowed caller runtime_id in
  Ok {current; runtime_id; provider_account_id; owner = caller.person.user_id}

let refresh request =
  let* caller = request.current () in
  let* account = allowed caller request.runtime_id in
  if User_id.equal request.owner caller.person.user_id
     && Provider_account_id.equal account request.provider_account_id then Ok caller
  else Error denied

let isolated ~env request (runtime : Runtime_instance.t) ~prompt ~tools =
  let access = Access.Own_account {user_id = request.owner; provider_account_id = request.provider_account_id} in
  let native = Runtime_native_tools.Native_none in
  let* () = Access.authorize_native_for access native |> Result.map_error (fun _ -> denied) in
  let* instructions = Prompt_registry.render_prompt_template Prompt_names.patch_assistant_system []
      |> Result.map_error (fun _ -> "Patch planning instructions are unavailable.") in
  Server_private_turn.with_directory ~unavailable:"Could not open a private turn directory." (fun cwd ->
    let clock = Eio.Stdenv.clock env in
    let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock
        ~grace_seconds:Process_eio.child_exit_grace_seconds in
    let dir = Eio.Path.(Eio.Stdenv.fs env / cwd) in
    let authorize_input () = Result.map ignore (refresh request) in
    let failed = "The selected Runtime could not finish the planning turn." in
    match runtime.execution with
    | Runtime_execution.Claude_code execution ->
        let* account = Access.authorize access execution.account_home |> Result.map_error (fun _ -> denied) in
        let config =
          { (Runtime_claude_command.default_config ~cwd) with
            cli_path = execution.cli_path; model = execution.model; native;
            system_prompt = Some (Runtime_claude_command.Replace_for_session instructions);
            admission_timeout_s = execution.timeout_s }
        in
        Runtime_claude_code.run_turn ~mgr ~clock ~cwd:dir ~account ~authorize_input ~dynamic_tools:tools
          ?reasoning_effort:(Option.map Runtime_claude_command.cli_admitted_reasoning_effort runtime.model.reasoning_effort)
          ~session_mode:Runtime_claude_turn.Start_unsaved config ~prompt ~images:[]
        |> Result.map (fun (answer : Runtime_claude_turn.turn_result) -> answer.text)
        |> Result.map_error (fun _ -> failed)
    | Codex_app_server execution ->
        let* account = Access.authorize access execution.account_home |> Result.map_error (fun _ -> denied) in
        let config =
          { (Runtime_codex_config.default_config ()) with
            cli_path = execution.cli_path; model = execution.model; native;
            context_window = Some (Runtime_instance.max_context_of_runtime runtime);
            developer_instructions = Some instructions;
            admission_timeout_s = execution.timeout_s }
        in
        (* The adapter checks isolatedDynamicTools on thread/start. Do not
           inject a history or a saved thread before the last grant check. *)
        Runtime_codex_app_server.run_turn ~mgr ~clock ~cwd:dir ~account ~dynamic_tools:tools
          ~on_turn_starting:(fun ~thread_id:_ -> authorize_input ())
          ?reasoning_effort:runtime.model.reasoning_effort
          ~thread:Runtime_codex_config.Ephemeral config ~prompt ~images:[]
        |> Result.map (fun (answer : Runtime_codex_turn.turn_result) -> answer.text)
        |> Result.map_error (fun failure ->
          if failure = Runtime_codex_error.Thread_not_isolated then
            "Codex did not confirm tool isolation. No plan was sent."
          else failed)
    | Acp _ | Agent_core _ -> Error unsupported)

let turn ~env ~base_path request ~prompt ~tools =
  let* _ = refresh request in
  Runtime_account_call.one_call_of request.provider_account_id
    ~busy:"A call on this account is running. Try again after it finishes." (fun in_call ->
      let* caller = refresh request in
      let* prepared = Login.person_runtime in_call caller.person ~base_path (Login.Recorded request.runtime_id)
        |> Result.map_error (fun _ -> "Could not prepare the selected personal Runtime.") in
      if not (Provider_account_id.equal request.provider_account_id prepared.provider_account_id
              && Runtime_id.equal request.runtime_id prepared.runtime_id) then Error denied
      else if not (supports_planning prepared.runtime.Runtime_instance.provider.api_format) then Error unsupported
      else isolated ~env request prepared.runtime ~prompt ~tools)
