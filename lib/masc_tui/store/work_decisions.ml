open Masc_tui_core
open Masc_tui_protocol

let verification_workspace_changed =
  Say.make ~ko:"작업공간이 바뀌었습니다. 반려 사유를 보관했습니다. 검증 요청을 다시 확인해 주세요."
    ~en:"Workspace changed. The reason is still here. Review the verification request again."

let same_verification_workspace (target : Nav.verification_target) ~base_path ~masc_root =
  String.equal base_path target.workspace_base_path
  && String.equal masc_root target.workspace_masc_root

let check_verification_verdict_precondition (m : Model.t)
    (v : Wire_verification.verification_request) : (Wire_common.expected_workspace, Say.t) result =
  let open Result.Syntax in
  let* () =
    match Rbac.decide m.auth_session Rbac.Admin_only with
    | Rbac.Allowed -> Ok ()
    | Rbac.Denied reason -> Error (Rbac.deny_reason_say reason)
  in
  let* () = Work_store.verification_read_allows_verdict m.work in
  let* v =
    List.find_opt
      (fun (current : Wire_verification.verification_request) ->
        String.equal current.request_id v.request_id
        && String.equal current.task_id v.task_id)
      (Work_store.verifications_list m.work)
    |> Option.to_result
         ~none:(Say.make ~ko:"현재 검증 목록에 요청이 없습니다"
                  ~en:"Verification request is absent from the current list")
  in
  let review_check =
    match v.review_observation with
    | None -> Ok ()
    | Some obs -> (
        match obs.state with
        | Wire_verification.Review_approved ->
            Error
              (Say.make ~ko:"이미 승인된 검증 요청입니다"
                 ~en:"Verification request is already approved")
        | Wire_verification.Review_rejected ->
            Error
              (Say.make ~ko:"이미 반려된 검증 요청입니다"
                 ~en:"Verification request is already rejected")
        | Wire_verification.Review_superseded ->
            Error
              (Say.make ~ko:"판정 전에 바뀐 검증 요청입니다"
                 ~en:"Verification request changed before its verdict")
        | Wire_verification.Review_failed
        | Wire_verification.Review_cancelled
        | Wire_verification.Review_unobserved
        | Wire_verification.Review_running
        | Wire_verification.Review_unavailable
        | Wire_verification.Review_not_reviewed
        | Wire_verification.Review_execution_pending
        | Wire_verification.Review_execution_repair_required
        | Wire_verification.Review_commit_failed ->
            Ok ())
  in
  let* () = review_check in
  Model.expected_workspace_of m
  |> Option.to_result ~none:(Say.make
       ~ko:"서버의 작업공간을 확인한 뒤 검증을 판정하세요"
       ~en:"Load the server workspace before deciding a verification")

let post_keeper_operator_note ~keeper ~text ~modal_submission_id (m : Model.t) =
  let keeper_context = Keeper_context_store.start_operator_note_write ~keeper m.keeper_context in
  ( { m with keeper_context },
    [Cmd.Http_post { epoch = m.epoch;
                     req = Cmd.Post_keeper_operator_note { keeper; text; modal_submission_id } }] )

let approve_verification_request ~now (m : Model.t)
    (v : Wire_verification.verification_request) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason ->
      Notice.denied ~now reason m
  | Rbac.Allowed -> (
      match check_verification_verdict_precondition m v with
      | Error msg -> (Model.with_toast ~now ~level:Model.Toast_info msg m, [])
      | Ok expected_workspace ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("검증 승인 전송: " ^ v.task_title)
                 ~en:("Approving verification: " ^ v.task_title))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_verification_verdict
                      {
                        expected_workspace;
                        task_id = v.task_id;
                        verification_id = v.request_id;
                        verdict = Wire_verification.Verdict_approve;
                        notes = None;
                      };
                };
            ] ))

let reject_verification_request ~now (m : Model.t)
    (v : Wire_verification.verification_request) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason ->
      Notice.denied ~now reason m
  | Rbac.Allowed -> (
      match check_verification_verdict_precondition m v with
      | Error msg -> (Model.with_toast ~now ~level:Model.Toast_info msg m, [])
      | Ok workspace ->
          Nav_forms.open_inline_modal m
            (Nav.Verification_reject
               { task_id = v.task_id; verification_id = v.request_id;
                 workspace_base_path = workspace.base_path;
                 workspace_masc_root = workspace.masc_root }))

(* Use the same target when the form opens and when the operator submits.
   A new observation belongs to a criterion, independently of its phase. *)
let goal_measure_target (m : Model.t) : (Nav.goal_measure_target, Say.t) result =
  let open Result.Syntax in
  let* () =
    match Rbac.decide m.auth_session Rbac.Workspace_write with
    | Rbac.Allowed -> Ok ()
    | Rbac.Denied reason -> Error (Rbac.deny_reason_say reason)
  in
  if Observed.is_stale (Work_store.goals_read m.work) then
    Error (Say.make ~ko:"목표를 다시 읽은 뒤 기록하세요."
             ~en:"Refresh goals before recording a value.")
  else
    match Work_store.selected_goal m.work, Model.expected_workspace_of m with
    | None, _ ->
        Error (Say.make ~ko:"기록할 목표를 선택하세요." ~en:"Select a goal to measure.")
    | Some _, None ->
        Error (Say.make ~ko:"서버의 작업 공간을 먼저 확인하세요."
                 ~en:"Load the server workspace before recording a value.")
    | Some { criterion_revision = None; _ }, Some _ ->
        Error (Say.make ~ko:"목표의 성공 기준을 다시 읽어 주세요."
                 ~en:"Reload the goal criterion before recording a value.")
    | Some { id; criterion_revision = Some criterion_revision; _ }, Some workspace ->
        Ok { Nav.goal_id = id; criterion_revision;
             workspace_base_path = workspace.base_path; workspace_masc_root = workspace.masc_root }

let request_goal_transition ~now (m : Model.t) ~level ~toast goal action =
  let refuse detail = Model.with_toast ~now ~level:Model.Toast_warning detail m, [] in
  match Model.expected_workspace_of m with
  | None ->
      refuse (Say.make ~ko:"목표를 변경하려면 서버 작업 공간 정보가 필요합니다."
                ~en:"Goal transitions need the server workspace identity.")
  | Some expected_workspace ->
      match Wire_goal_transition.for_goal ~goal ~action ~expected_workspace with
      | Error detail -> refuse detail
      | Ok request ->
          let req = Cmd.Post_goal_transition { request; modal_submission_id = None } in
          Model.with_toast ~now ~level toast m, [Cmd.Http_post { epoch = m.epoch; req }]

let request_goal_complete_guarded ~now (m : Model.t) (g : Wire_goals.goal) =
  match Rbac.decide m.auth_session Rbac.Workspace_write with
  | Rbac.Denied reason ->
      Notice.denied ~now reason m
  | Rbac.Allowed ->
  match g.phase with
  | Wire_goals.Executing ->
      request_goal_transition ~now m ~level:Model.Toast_info
        ~toast:(Say.make ~ko:("목표 완료 검증 요청 · " ^ g.title)
                  ~en:("Requesting goal completion verification · " ^ g.title))
        g Wire_goals.Request_complete
  | Wire_goals.Verifying ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"목표가 이미 검증 진행 중입니다"
             ~en:"Goal is already verifying")
          m
      , [] )
  | Wire_goals.Awaiting_confirmation ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"검증 완료 — [a] 키로 최종 완료 확정하세요"
             ~en:"Verification passed — press [a] to confirm completion")
          m
      , [] )
  | Wire_goals.Paused _ ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"일시정지된 목표입니다 — 먼저 [a]로 재개하세요"
             ~en:"Goal is paused — press [a] to resume first")
          m
      , [] )
  | Wire_goals.Blocked _ ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"차단된 목표입니다 — 먼저 [a]로 차단 해제하세요"
             ~en:"Goal is blocked — press [a] to unblock first")
          m
      , [] )
  | Wire_goals.Completed ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"이미 완료된 목표입니다 ([a] 다시 열기)"
             ~en:"Goal is already completed ([a] to reopen)")
          m
      , [] )
  | Wire_goals.Dropped ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"이미 중단된 목표입니다 ([a] 다시 열기)"
             ~en:"Goal is already dropped ([a] to reopen)")
          m
      , [] )
