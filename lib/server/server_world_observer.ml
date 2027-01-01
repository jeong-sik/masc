module Evidence = Server_world_evidence
module Ledger = Server_world_memory
module Access = Server_auth_context
module Refusal = Server_refusal
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk
module Exact = Agent_core.Exact_output
module Failure = Exact_lane_failure

open Result.Syntax

let unavailable message = Refusal.make Refusal.Code.Service_unavailable message
let withheld message = Refusal.make Refusal.Code.Conflict message

let proceed _ =
  Eio.Fiber.check ();
  Ok ()
;;

(* Only typed provider input refusals allow another pass on smaller pages.
   A verdict, malformed output or an unavailable account is never a size
   estimate. Keep diagnostics free of questions, model text and error bodies. *)
let http_failure = function
  | Exact.Flow_semantic_candidates_exhausted _ -> Failure.Output_unusable
  | Exact.Flow_execution_terminal { cause; _ } ->
    (match cause with
     | Exact.Flow_exact_execution_failed { cause; _ } -> Failure.execution cause.cause
     | Exact.Flow_candidates_exhausted { rejection; _ } -> Failure.candidate rejection
     | Exact.Flow_attempt_already_started _ | Exact.Flow_attempt_start_failed _
     | Exact.Flow_measurement_start_failed _ | Exact.Flow_before_measurement_dispatch_callback_failed _
     | Exact.Flow_measurement_terminal_callback_failed _ | Exact.Flow_before_dispatch_callback_failed _
     | Exact.Flow_before_advance_callback_failed _ -> Failure.Transient)
;;

let classify = function
  | Slots.Http_failed { slot_id; error } -> slot_id, http_failure error
  | Slots.Http_unfit { slot_id; _ } -> slot_id, Failure.Configuration_refused
  | Slots.Cli_failed { runtime_id; failure } -> runtime_id, Failure.cli_failure failure
  | Slots.Cli_rejected { runtime_id; _ } -> runtime_id, Failure.Output_unusable
  | Slots.Cli_unfit { runtime_id } -> runtime_id, Failure.Configuration_refused
  | Slots.Cli_seats_unpublished { runtime_id; _ } -> runtime_id, Failure.Configuration_refused
;;

let log_failure prompt failed =
  let slot, why = classify failed in
  let reason =
    match why with
    | Failure.Transient -> "transient"
    | Failure.Auth_refused -> "authentication"
    | Failure.Configuration_refused -> "configuration"
    | Failure.Input_refused _ -> "input"
    | Failure.Output_unusable -> "unusable output"
    | Failure.Output_limit -> "output limit"
  in
  Log.Server.warn "world observer stage=%s model=%s failure=%s" prompt slot reason
;;

let refused_size passed =
  let refused = function
    | Walk.Held _ -> false
    | Walk.Failed { failure; _ } ->
      (match snd (classify failure) with
       | Failure.Input_refused (Request_body | Context_overflow | Input_capacity) -> true
       | Failure.Input_refused Invalid_request | Failure.Transient | Failure.Auth_refused
       | Failure.Configuration_refused | Failure.Output_unusable | Failure.Output_limit -> false)
  in
  not (List.is_empty passed) && List.for_all refused passed
;;

type error = Too_large | Refused of Refusal.t

let stopped (stop : (_, Refusal.t, Refusal.t) Slots.stop) =
  match stop with
  | Wait_ended refusal | Record_failed refusal -> Some refusal
  | Http_unstartable _ | Http_stopped { error = Exact.Flow_semantic_candidates_exhausted _; _ } ->
    None
  | Http_stopped { error = Exact.Flow_execution_terminal { cause; _ }; _ } ->
    (match cause with
     | Flow_before_measurement_dispatch_callback_failed { cause; _ }
     | Flow_measurement_terminal_callback_failed { cause; _ }
     | Flow_before_dispatch_callback_failed { cause; _ }
     | Flow_before_advance_callback_failed { cause; _ } -> Some cause
     | Flow_attempt_already_started _ | Flow_attempt_start_failed _ | Flow_measurement_start_failed _
     | Flow_candidates_exhausted _ | Flow_exact_execution_failed _ -> None)
;;

type activity = Choosing | Waiting | Measuring | Requesting

let call ~net ~clock ~base_path ~slots ~check ~await_stop ~report (step : _ Evidence.step) =
  Eio.Fiber.check ();
  let report = report step.stage in
  report Choosing;
  (* A permit won concurrently with a stop still reaches the preflight.
     Keep the withdrawal even if the source becomes readable again. *)
  let retired = ref None in
  let await_stop () =
    let refusal = await_stop () in
    retired := Some refusal;
    refusal
  in
  let start activity =
    match !retired with
    | Some refusal -> Error refusal
    | None ->
      let+ () = check () in
      report activity
  in
  let* system =
    Prompt_registry.render_prompt_template step.prompt []
    |> Result.map_error (fun _ -> Refused (unavailable "월드 해설 프롬프트를 읽을 수 없습니다."))
  in
  let requirement =
    Exact.make_output_requirement ~schema:step.schema ~minimum_guarantee:Exact.Json_syntax
  in
  let validate_http success =
    match step.decode (Exact.flow_success_output success).output with
    | Ok answer -> Exact.Accept answer
    | Error why -> Exact.Reject_and_advance why
  in
  match
    Slots.walk
      ~codex_tools:`None
      ~await_stop
      ~on_wait:(fun _ -> report Waiting)
      ~net ~clock ~base_dir:base_path
      ~caller:Standalone_lane.Keeper_work
      ~messages:[ Llm_provider.Types.system_msg system; Llm_provider.Types.user_msg step.message ]
      ~requirement
      ~cli_request:(Some { Slots.system_prompt = system; prompt = step.message })
      ~before_measurement_dispatch:(fun _ -> start Measuring)
      ~on_measurement_terminal:proceed
      ~before_dispatch:(fun _ -> start Requesting)
      ~validate_http
      ~validate_cli:step.decode
      ~before_cli_visit:(fun ~runtime_id:_ -> start Requesting)
      ~on_failed:(fun ~failed ->
        log_failure step.prompt failed;
        report Choosing;
        proceed ())
      ~on_advance:(fun ~failed:_ ~next:_ -> proceed ())
      slots
  with
  | Walk.Answered { value = Slots.Http_answered { slot_id; success }; _ } ->
    Ok (slot_id, success.accepted)
  | Walk.Answered { value = Slots.Cli_answered { runtime_id; accepted }; _ } ->
    Ok (runtime_id, accepted)
  | Walk.Stopped { slot; stop; _ } ->
    (match stopped stop with
     | Some refusal -> Error (Refused refusal)
     | None ->
       Log.Server.warn "world observer stage=%s model=%s dispatch stopped" step.prompt (Slots.id slot);
       Error (Refused (unavailable "해설 요청이 중단되었습니다.")))
  | Walk.Exhausted { standing; passed } ->
    (* Only a failure at the end of the walk has not reached [on_failed]. *)
    (match List.rev passed with
     | Walk.Failed { failure; _ } :: _ -> log_failure step.prompt failure
     | Walk.Held _ :: _ | [] -> ());
    (match standing with
     | Walk.Every_slot_resting ->
       Error (Refused (unavailable "현재 해설을 맡을 모델이 모두 쉬고 있습니다."))
     | Walk.Not_every_slot_resting when refused_size passed -> Error Too_large
     | Walk.Not_every_slot_resting ->
       Error (Refused (unavailable "이 장면의 근거를 인용한 해설을 받지 못했습니다.")))
;;

let observe ~base_path ~net ~clock ~slots ~check ~await_stop ~report scene =
  let ask (step : _ Evidence.step) =
    call ~net ~clock ~base_path ~slots ~check:(fun () -> check step.coverage)
      ~await_stop:(await_stop step.coverage) ~report step in
  let rec choose page =
    match ask (Evidence.select scene page) with
    | Ok (runtime, ns) -> Ok ([ runtime ], ns)
    | Error (Refused _ as error) -> Error error
    | Error Too_large ->
      (match Evidence.split page with
       | None -> Error Too_large
       | Some (left, right) ->
         let* names, a = choose left in
         let+ more, b = choose right in
         names @ more, a @ b)
  in
  let* selectors, selected =
    match Evidence.catalog scene with
    | None -> Ok ([], [])
    | Some catalog ->
      let* selectors, selected = choose catalog in
      if List.is_empty selected then Error (Refused (withheld "질문에 맞는 기록을 찾지 못했습니다. 대상을 직접 골라 보세요."))
      else Ok (selectors, Evidence.with_links scene selected)
  in
  let* narrator, draft = ask (Evidence.narrate scene selected) in
  (* Each walk has released its seat before the next begins. A well-formed
     negative verdict is terminal, never a reason to shop for another vote. *)
  let review = Evidence.review scene draft in
  let* reviewer, verdict = ask review in
  match verdict with
  | Evidence.Supported ->
    let+ () = check review.coverage |> Result.map_error (fun error -> Refused error) in
    Evidence.publish scene ~selectors ~narrator ~reviewer draft
  | Evidence.Unsupported -> Error (Refused (withheld "해설과 인용한 기록이 맞지 않아 답을 표시하지 않았습니다."))
  | Evidence.Insufficient -> Error (Refused (withheld "인용한 기록만으로는 답을 뒷받침할 수 없습니다. 다른 근거를 골라 보세요."))
;;

let invalid _ = Refusal.make Refusal.Code.Invalid_request "장면과 질문을 확인해 주세요."
let changed () = withheld "선택한 기억이 달라졌거나 확인되지 않습니다. 다시 읽은 뒤 질문해 주세요."

let no_access () = withheld "해설을 요청할 권한을 확인할 수 없습니다."

let admitted (caller : Auth_gate.authenticated) =
  Eio.Fiber.check ();
  match Access.active_binding_state ~permission:World_access.ask_observer caller.binding with
  | None -> Error (no_access ())
  | Some state -> Ok state
;;

let read_memory ~state ~caller read =
  let reads_keeper keeper = Access.can_read_keeper_private ~state caller ~keeper in
  read ~reads_keeper
  |> Result.map_error (function
    | Ledger.Invalid -> invalid ()
    | Changed -> changed ()
    | Unavailable -> unavailable "공유 기억을 읽을 수 없습니다.")
;;

(* The queue can outlive a session, or a fact can change while all models
   are busy. Subscribe before re-reading. A publication is a reason to
   check, never a verdict. In particular, signing in elsewhere need not
   reload an entire history. The zone and database writers only signal. *)
let await_stop ~base_path ~clock ~caller ~uses_memory ~curator_directory ~recheck coverage () =
  let change = Change_signal.create () in
  let dirty = Atomic.make uses_memory in
  let notify () = Change_signal.announce change in
  let memory () = Atomic.set dirty true; notify () in
  let unwatch_auth = Authz_zone.subscribe (fun publication ->
    if uses_memory && Personal_keepers_view.affects_readers publication then memory ()
    else notify ()) in
  let unwatch_memory =
    if uses_memory then World_memory_db.subscribe_commits ~base_path memory else ignore
  in
  let unwatch_curator =
    match curator_directory with
    | None -> ignore
    | Some expected ->
      Workspace_memory_changed.subscribe (fun ~directory ->
        if String.equal expected directory then memory ())
  in
  Fun.protect ~finally:(fun () -> unwatch_auth (); unwatch_memory (); unwatch_curator ()) (fun () ->
    let inspect () =
      (* Take this flag before the authorization snapshot. A publication
         concurrent with either read must still require a fresh snapshot. *)
      let reload = Atomic.exchange dirty false in
      let* state = admitted caller in
      let* () = if reload then recheck ~state coverage else Ok () in
      Ok (Access.multi_account_binding_expires_at ~state caller.binding)
    in
    let rec wait () =
      match inspect () with
      | Error refusal -> refusal
      | Ok None -> Change_signal.await change; wait ()
      | Ok (Some expiry) ->
        (* Use the authorization clock, including when it differs from the
           process clock. A timer only wakes us to consult the zone again. *)
        match Runtime_account_access.current_multi_account_zone () with
        | None -> no_access ()
        | Some (_, now_ms) ->
          let remaining = expiry -. (float_of_int (now_ms ()) /. 1000.) in
          if remaining > 0. then
            Eio.Fiber.first (fun () -> Change_signal.await change)
              (fun () -> Eio.Time.sleep clock remaining);
          wait ()
    in
    wait ())
;;

let answer ~base_path ~caller ?(report = fun _ _ -> ()) body =
  let* request = Evidence.read body |> Result.map_error invalid in
  let references = Evidence.references request in
  let target = Evidence.target request in
  let* state = admitted caller in
  let* ledger = read_memory ~state ~caller (fun ~reads_keeper ->
    Ledger.read ~base_path ~reads_keeper ~target ~period:(Evidence.period request) references) in
  let* scene = Evidence.prepare request ledger |> Result.map_error invalid in
  (* A model can wait for a seat, retry on another provider or finish after
     access was withdrawn. Never replace an old question's evidence in place. *)
  let recheck ~state coverage =
    read_memory ~state ~caller (fun ~reads_keeper ->
      Ledger.recheck ~base_path ~reads_keeper ~target references ledger coverage)
  in
  let check coverage =
    let* state = admitted caller in
    recheck ~state coverage
  in
  let* order =
    Runtime_order_slots.resolve ~order:None
    |> Result.map_error (fun _ -> unavailable "기본 모델 순서를 확인할 수 없습니다.")
  in
  match Slots.of_resolved_lane order, Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
  | [], _, _ -> Error (unavailable "기본 모델 순서에 내부 작업을 받을 모델이 없습니다.")
  | _ :: _, None, _ | _ :: _, _, None -> Error (unavailable "모델 호출을 준비하고 있습니다.")
  | (_ :: _ as slots), Some net, Some clock ->
    let uses_memory = not (List.is_empty references) || Option.is_some (Evidence.period request) in
    let curator_directory =
      if Ledger.observes_curator ledger
      then Some (Fs_compat.realpath_lenient (Workspace_memory_ledger.directory ~base_path))
      else None
    in
    let await_stop = await_stop ~base_path ~clock ~caller ~uses_memory ~curator_directory ~recheck in
    observe ~base_path ~net ~clock ~slots ~check ~await_stop ~report scene
    |> Result.map_error (function
      | Refused refusal -> refusal
      | Too_large ->
        Refusal.make ~status:`Payload_too_large Refusal.Code.Invalid_request
          "모델이 이 장면을 한 번에 읽을 수 없습니다. 기록을 선택해 범위를 좁혀 주세요.")
;;
