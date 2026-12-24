open Masc_tui_core
open Masc_tui_protocol
open Wire_lane_runs

let name (run : exact_lane_run) =
  match run.status with
  | Exact_output _ -> (Models_words.job run.lane).name
  | Task_verification _ -> Say.make ~ko:"일 검증" ~en:"Checking work"
  | Goal_verification _ -> Say.make ~ko:"목표 검증" ~en:"Checking a goal"

let output_status = function
  | Exact_running -> Say.make ~ko:"하는 중" ~en:"Running"
  | Exact_succeeded -> Say.make ~ko:"끝남" ~en:"Done"
  | Exact_cancelled -> Say.make ~ko:"취소됨" ~en:"Cancelled"
  | Exact_failed _ -> Say.make ~ko:"실패" ~en:"Failed"
  | Exact_completion_persistence_failed ->
      Say.make ~ko:"결과를 저장하지 못함" ~en:"Result not saved"
  | Exact_completion_durability_unknown ->
      Say.make ~ko:"저장됐는지 모름" ~en:"Unknown if saved"

let task_status = function
  | Task_review_running -> Say.make ~ko:"하는 중" ~en:"Running"
  | Task_review_approved -> Say.make ~ko:"승인" ~en:"Approved"
  | Task_review_rejected -> Say.make ~ko:"반려" ~en:"Rejected"
  | Task_review_infrastructure_unavailable ->
      Say.make ~ko:"검증할 수 없었음" ~en:"Could not check"
  | Task_review_not_reviewed -> Say.make ~ko:"검증하지 않음" ~en:"Not checked"
  | Task_review_commit_failed ->
      Say.make ~ko:"결과를 저장하지 못함" ~en:"Result not saved"
  | Task_review_execution_pending -> Say.make ~ko:"시작을 기다림" ~en:"Waiting to start"
  | Task_review_execution_repair_required ->
      Say.make ~ko:"사람이 고쳐야 함" ~en:"Needs a person"
  | Task_review_raised -> Say.make ~ko:"오류로 멈춤" ~en:"Stopped by an error"
  | Task_review_cancelled -> Say.make ~ko:"취소됨" ~en:"Cancelled"
  | Task_review_superseded -> Say.make ~ko:"새 검증으로 바뀜" ~en:"Replaced by a newer one"

let goal_status = function
  | Goal_review_running -> Say.make ~ko:"하는 중" ~en:"Running"
  | Goal_review_reviewed -> Say.make ~ko:"검증 끝남" ~en:"Checked"
  | Goal_review_committed -> Say.make ~ko:"반영됨" ~en:"Applied"
  | Goal_review_superseded -> Say.make ~ko:"새 검증으로 바뀜" ~en:"Replaced by a newer one"
  | Goal_review_deferred -> Say.make ~ko:"미룸" ~en:"Put off"
  | Goal_review_raised -> Say.make ~ko:"오류로 멈춤" ~en:"Stopped by an error"
  | Goal_review_cancelled -> Say.make ~ko:"취소됨" ~en:"Cancelled"

let status = function
  | Exact_output status -> output_status status
  | Task_verification status -> task_status status
  | Goal_verification status -> goal_status status

let note (run : exact_lane_run) =
  match run.status with
  | Exact_output (Exact_failed { code; detail }) ->
      Some (String.concat " · " (List.filter (fun s -> s <> "") [ code; detail ]))
  | Exact_output
      ( Exact_running | Exact_succeeded | Exact_cancelled
      | Exact_completion_persistence_failed | Exact_completion_durability_unknown )
  | Task_verification _ | Goal_verification _ ->
      run.subject_id

let matching ~query runs =
  List.filter
    (fun run ->
      let name = name run and status = status run.status in
      Models_words.matches ~query
        ([ run.lane; name.ko; name.en; status.ko; status.en ] @ Option.to_list (note run)))
    runs
