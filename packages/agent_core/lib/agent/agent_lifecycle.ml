(** Lifecycle types and pure helpers for the Agent module.

    Extracted from agent.ml to reduce file size while maintaining
    backward compatibility via type re-export in agent.ml.
    No dependency on Agent.t — all functions take explicit parameters. *)

module Law = Agent_lifecycle_laws

type lifecycle_status =
  | Accepted
  | Ready
  | Running
  | Completed
  | Failed
[@@deriving show, yojson]

(* ── Transition guards ─────────────────────────── *)

type transition_error =
  | InvalidTransition of
      { from_status : lifecycle_status
      ; to_status : lifecycle_status
      }
  | AlreadyTerminal of { status : lifecycle_status }

(* Keep the public status type and its generated show and JSON functions
   independent of the name of the extracted module. *)
let status (s : lifecycle_status) : Law.status =
  match s with
  | Accepted -> Accepted
  | Ready -> Ready
  | Running -> Running
  | Completed -> Completed
  | Failed -> Failed
;;

let of_status (s : Law.status) : lifecycle_status =
  match s with
  | Accepted -> Accepted
  | Ready -> Ready
  | Running -> Running
  | Completed -> Completed
  | Failed -> Failed
;;

let is_terminal s = Law.terminal (status s)
let valid_transitions s = List.map of_status (Law.successors (status s))

let transition ~from ~to_ =
  match Law.decide (status from) (status to_) with
  | Move | Refresh -> Ok to_
  | Closed -> Error (AlreadyTerminal { status = from })
  | Invalid -> Error (InvalidTransition { from_status = from; to_status = to_ })
;;

let transition_error_to_string = function
  | InvalidTransition { from_status; to_status } ->
    Printf.sprintf
      "invalid lifecycle transition: %s -> %s"
      (show_lifecycle_status from_status)
      (show_lifecycle_status to_status)
  | AlreadyTerminal { status } ->
    Printf.sprintf "lifecycle already terminal: %s" (show_lifecycle_status status)
;;

type lifecycle_snapshot =
  { current_run_id : string option
  ; agent_name : string
  ; worker_id : string option
  ; runtime_actor : string option
  ; status : lifecycle_status
  ; requested_provider : string option
  ; requested_model : string option
  ; resolved_provider : string option
  ; resolved_model : string option
  ; last_error : string option
  ; accepted_at : float option
  ; ready_at : float option
  ; first_progress_at : float option
  ; started_at : float option
  ; last_progress_at : float option
  ; finished_at : float option
  }
[@@deriving yojson]

let typed_provider_runtime_name (cfg : Llm_provider.Provider_config.t option) =
  Option.map Provider_runtime_binding.provider_id_of_provider_config cfg
;;

let hook_decision_to_string = function
  | Hooks.Continue -> "continue"
  | Hooks.AdjustParams _ -> "adjust_params"
  | Hooks.ElicitInput _ -> "elicit_input"
  | Hooks.ElicitToolApproval _ -> "elicit_tool_approval"
  | Hooks.Nudge _ -> "nudge"
  | Hooks.HookFailed _ -> "hook_failed"
  | Hooks.Block _ -> "block"
;;

(** Build a new lifecycle snapshot, merging with a previous one.
    Pure function — caller handles the mutation on Agent.t. *)
let build_snapshot
      ~agent_name
      ~(model : Types.model)
      ?provider_config
      ?previous
      ?current_run_id
      ?worker_id
      ?runtime_actor
      ?last_error
      ?accepted_at
      ?ready_at
      ?first_progress_at
      ?started_at
      ?last_progress_at
      ?finished_at
      status
  =
  let pick fallback next = Law.Snapshot.prefer next fallback in
  let owner field = Law.Snapshot.owner agent_name (Option.bind previous field) in
  let requested_provider = typed_provider_runtime_name provider_config in
  { current_run_id =
      pick (Option.bind previous (fun s -> s.current_run_id)) current_run_id
  ; agent_name
  ; worker_id = owner (fun s -> s.worker_id) worker_id
  ; runtime_actor = owner (fun s -> s.runtime_actor) runtime_actor
  ; status
  ; requested_provider
  ; requested_model = Some (Types.model_to_string model)
  ; resolved_provider = requested_provider
  ; resolved_model =
      Option.map (fun _provider_config -> Types.model_to_string model) provider_config
  ; last_error = pick (Option.bind previous (fun s -> s.last_error)) last_error
  ; accepted_at = pick (Option.bind previous (fun s -> s.accepted_at)) accepted_at
  ; ready_at = pick (Option.bind previous (fun s -> s.ready_at)) ready_at
  ; first_progress_at =
      Law.Snapshot.prefer
        (Option.bind previous (fun s -> s.first_progress_at))
        first_progress_at
  ; started_at = pick (Option.bind previous (fun s -> s.started_at)) started_at
  ; last_progress_at =
      pick (Option.bind previous (fun s -> s.last_progress_at)) last_progress_at
  ; finished_at = pick (Option.bind previous (fun s -> s.finished_at)) finished_at
  }
;;
