open Result.Syntax
module Claim = Keeper_official_client_claim
module Connection = Runtime_acp_connection
module Host = Keeper_official_client_host
module Response_clock = Keeper_official_client_attempt.Response_clock
module Session = Keeper_acp_session

type settings =
  { skills_dirs : string list
  ; mode : string
  ; model : Runtime_acp_driver.model_selection
  ; effort : Llm_provider.Reasoning_effort.t option
  }

type otherwise =
  | Fail
  | Start_over of
      { outgrown : Connection.session_context option -> Keeper_acp_rollover.rollover option }

type resume =
  { session_id : string
  ; delivery : Host.resume_delivery
  ; resend : unit -> Host.resume_delivery
  ; otherwise : otherwise
  }

type plan =
  | Start of Keeper_acp_start_range.t
  | Resume of resume

type start_from =
  | Planned of Keeper_acp_start_range.t
  | Outgrown of
      { session_id : string
      ; rollover : Keeper_acp_rollover.rollover
      }
  | Lost

type turn =
  { host : Keeper_acp_host.host
  ; settings : settings
  ; claim : Claim.t
  ; response_clock : Response_clock.t
  ; before_send : (unit -> (unit, string) result) option
  ; compose_start : start_from -> (Keeper_acp_start_range.opening, Agent_core.Error.t) result
  }

type input =
  | Opening of Keeper_acp_start_range.opening
  | Delta of Host.resume_delivery

type opened =
  { session : Session.t
  ; input : input
  ; refresh : Runtime_acp_compaction.t -> Host.resume_delivery option
  }

let close (entry : Keeper_acp_host.pool_entry) session_id =
  if (Connection.capabilities entry.client).close_session && Connection.is_alive entry.client
  then
    ignore
      (Runtime_acp_session.close_session entry.client ~session_id
       : (unit, Runtime_acp_error.error) result)
;;

let leave_if_broken turn error =
  if Keeper_acp_error.should_evict_on_session_setup_error error then turn.host.leave ()
;;

let failed turn ~at error =
  Response_clock.record turn.response_clock at;
  Claim.fails_as turn.claim (Keeper_acp_error.session_failure_of_acp_error error);
  Keeper_acp_error.acp_error_to_core_error ~response_clock:turn.response_clock error
;;

let refused turn error =
  let at = Time_compat.now () in
  leave_if_broken turn error;
  failed turn ~at error
;;

let start ({ host = { entry; _ }; settings; before_send; _ } as turn) from =
  let* opening = turn.compose_start from in
  let system_prompt_append = opening.message.system_prompt_append in
  let+ session =
    Session.start entry.session ~close:(close entry) ~open_session:(fun () ->
      Runtime_acp_session.new_session
        entry.client
        ~cwd:entry.acp_cwd
        ?before_send
        ?system_prompt_append
        ~mcp_server:entry.mcp_server
        ~additional_directories:settings.skills_dirs
        ~mode:settings.mode
        ~model:settings.model
        ?effort:settings.effort
        ())
    |> Result.map_error (refused turn)
  in
  { session; input = Opening opening; refresh = (fun _ -> None) }
;;

(* The host answered that it would not resume, and did not break: the session
   may still be in the store that [session/load] reads. *)
let may_still_load : Runtime_acp_error.error -> bool = function
  | Rpc_error _ | Protocol_error _ -> true
  | Invalid_config _ | Login_missing | Spawn_refused _ | Host_turn_failed _ | Timeout _
  | Process_exited _ | Client_closed | Message_over_client_limit _ -> false
;;

(* [None] from a host that can do neither. *)
let reopen { host = { entry; _ }; settings = { skills_dirs; mode; model; effort }; _ } ~session_id =
  let can = Connection.capabilities entry.client in
  let load () =
    Runtime_acp_session.load_session
      entry.client
      ~session_id
      ~cwd:entry.acp_cwd
      ~mcp_server:entry.mcp_server
      ~additional_directories:skills_dirs
      ~mode
      ~model
      ?effort
      ()
  in
  if can.resume_session
  then (
    match
      Runtime_acp_session.resume_session
        entry.client
        ~session_id
        ~cwd:entry.acp_cwd
        ~mcp_server:entry.mcp_server
        ~additional_directories:skills_dirs
        ~mode
        ~model
        ?effort
        ()
    with
    | Error error
      when can.load_session && may_still_load error && Connection.is_alive entry.client ->
      Some (load ())
    | (Ok _ | Error _) as answer -> Some answer)
  else if can.load_session
  then Some (load ())
  else None
;;

let unresumable turn =
  Error Keeper_official_client_session_refusal.(core_error Gate_continuation_unresumable)
  |> Claim.before_dispatch turn.claim
;;

let go_on ({ host = { entry; _ }; settings; _ } as turn) { session_id; delivery; resend; otherwise } =
  (* Resolve after both session/load replay and any wait for admission. *)
  let held session =
    let refresh observed =
      if Session.refresh_required session observed then Some (resend ()) else None
    in
    { session; input = Delta delivery; refresh }
  in
  match Session.current entry.session with
  | Some session when String.equal session_id (Session.info session).session_id ->
    let latest = Connection.latest_session_context entry.client ~session_id in
    Session.observe_latest session latest;
    let outgrown =
      match otherwise with
      | Fail -> None
      | Start_over { outgrown } -> outgrown latest
    in
    (match outgrown with
     | Some rollover -> start turn (Outgrown { session_id; rollover })
     | None ->
       Session.reconfigure
         entry.client
         session
         ~mode:settings.mode
         ~model:settings.model
         ?effort:settings.effort
         ()
       |> Result.map (fun () -> held session)
       |> Result.map_error (refused turn))
  | Some _ | None ->
    Session.close_current entry.session ~close:(close entry);
    (match reopen turn ~session_id, otherwise with
     | Some (Ok info), (Fail | Start_over _) -> Ok (held (Session.resume entry.session info))
     | None, Fail -> unresumable turn
     | None, Start_over _ -> start turn Lost
     | Some (Error error), Fail ->
       leave_if_broken turn error;
       unresumable turn
     | Some (Error error), Start_over _ ->
       let at = Time_compat.now () in
       leave_if_broken turn error;
       if Connection.is_alive entry.client
       then start turn Lost
       else
         (* Only here is the refusal the turn's result, so only here does its
            time go on the clock. *)
         Error (failed turn ~at error))
;;

let open_session turn = function
  | Start range -> start turn (Planned range)
  | Resume resume -> go_on turn resume
;;
