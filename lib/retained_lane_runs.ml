type t =
  | Exact_run of Exact_lane_run_registry.run
  | Task_verification_run of Verification_run_registry.run
  | Goal_verification_run of Goal_verification_run_registry.run

let page_default = 50
let page_max = 200

type run_kind = Exact_output | Task_verification | Goal_verification
[@@deriving enumerate]

let run_kind_label = function
  | Exact_output -> "exact_output"
  | Task_verification -> "task_verification"
  | Goal_verification -> "goal_verification"
;;

let run_kind_of_string value =
  match
    List.find_opt
      (fun kind -> String.equal (run_kind_label kind) value)
      all_of_run_kind
  with
  | Some kind -> Ok kind
  | None ->
    Error (Printf.sprintf
      "unknown standalone run kind %S; expected exact_output, task_verification, or goal_verification"
      value)
;;

(* The run list's [status] query. Only [running] exists: the Quotas now tab
   asks for the runs still open, and a client that filtered one page of
   recent runs would lose a long run behind newer ones (Quotas RFC D13). *)
type status_filter = Running_only

let status_filter_of_string = function
  | "running" -> Ok Running_only
  | value -> Error (Printf.sprintf "unknown run status %S; expected running" value)
;;

let kind_of = function
  | Exact_run _ -> Exact_output
  | Task_verification_run _ -> Task_verification
  | Goal_verification_run _ -> Goal_verification
;;

let id_of = function
  | Exact_run run -> run.Exact_lane_run_registry.run_id
  | Task_verification_run run -> run.Verification_run_registry.verification_id
  | Goal_verification_run run -> run.Goal_verification_run_registry.run_id
;;

let is_running = function
  | Exact_run run ->
    (match run.Exact_lane_run_registry.status with
     | Exact_lane_run_registry.Running -> true
     | Exact_lane_run_registry.Completed _
     | Exact_lane_run_registry.Completion_persistence_failed _ -> false)
  | Task_verification_run run ->
    (match run.Verification_run_registry.status with
     | Verification_run_registry.Running -> true
     | Verification_run_registry.Completed _ -> false)
  | Goal_verification_run run ->
    (match run.Goal_verification_run_registry.status with
     | Goal_verification_run_registry.Running -> true
     | Goal_verification_run_registry.Completed _ -> false)
;;

let lane_of = function
  | Exact_run run ->
    Exact_lane_run_registry.lane_id run.Exact_lane_run_registry.lane
  | Task_verification_run _ | Goal_verification_run _ ->
    Lane_run_identity.to_id Lane_run_identity.Verifier
;;

let started_at_of = function
  | Exact_run run -> run.Exact_lane_run_registry.started_at
  | Task_verification_run run -> run.Verification_run_registry.started_at
  | Goal_verification_run run -> run.Goal_verification_run_registry.started_at
;;

let goal_reviews () =
  Goal_verification_run_registry.list_runs (Goal_verification_run_registry.global ())
  |> List.filter_map (function
    | Goal_verification_run_registry.Review run -> Some run
    | Goal_verification_run_registry.Scan_skipped _ -> None)
;;

let registered () =
  ( Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
  , Verification_run_registry.list_runs (Verification_run_registry.global ())
  , goal_reviews () )
;;

let of_registries ~exact_runs ~verification_runs ~goal_verification_runs =
  List.map (fun run -> Exact_run run) exact_runs
  @ List.map (fun run -> Task_verification_run run) verification_runs
  @ List.map (fun run -> Goal_verification_run run) goal_verification_runs
;;

let newer_first left right =
  match Float.compare (started_at_of right) (started_at_of left) with
  | 0 -> String.compare (id_of right) (id_of left)
  | order -> order
;;

let is_older_than ~before run =
  match before with
  | None -> true
  | Some (started_at, run_id) ->
    Float.compare (started_at_of run) started_at < 0
    || (Float.equal (started_at_of run) started_at
        && String.compare (id_of run) run_id < 0)
;;

let take_page ~limit runs =
  let rec loop taken count = function
    | [] -> List.rev taken, false
    | _ :: _ when count >= limit -> List.rev taken, true
    | run :: rest -> loop (run :: taken) (count + 1) rest
  in
  if limit <= 0 then [], false else loop [] 0 runs
;;

type page = { runs : t list; total : int; has_more : bool }

let select_page
      ~limit
      ~before
      ~lane
      ~run_kind
      ~status
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs
  =
  let all =
    of_registries ~exact_runs ~verification_runs ~goal_verification_runs
    |> List.filter (fun run ->
      match status with
      | None -> true
      | Some Running_only -> is_running run)
    |> List.filter (fun run ->
      match run_kind with
      | None -> true
      | Some kind -> kind_of run = kind)
  in
  let relevant =
    match lane with
    | None -> all
    | Some lane_id ->
      List.filter (fun run -> String.equal (lane_of run) lane_id) all
  in
  let candidates =
    relevant |> List.filter (is_older_than ~before) |> List.sort newer_first
  in
  let runs, has_more = take_page ~limit candidates in
  { runs; total = List.length relevant; has_more }
;;

type row =
  { run_id : string
  ; run_kind : run_kind
  ; lane : string
  ; subject_id : string option
  ; status : Lane_run_status.t
  ; failure : Lane_run_status.failure option
  ; started_at : float
  }

let row run =
  let status, failure =
    match run with
    | Exact_run run -> Lane_run_status.of_exact run.Exact_lane_run_registry.status
    | Task_verification_run run ->
      Lane_run_status.of_task run.Verification_run_registry.status, None
    | Goal_verification_run run ->
      Lane_run_status.of_goal run.Goal_verification_run_registry.status, None
  in
  let subject_id =
    match run with
    | Exact_run _ -> None
    | Task_verification_run run -> Some run.Verification_run_registry.task_id
    | Goal_verification_run run -> Some run.Goal_verification_run_registry.goal_id
  in
  { run_id = id_of run
  ; run_kind = kind_of run
  ; lane = lane_of run
  ; subject_id
  ; status
  ; failure
  ; started_at = started_at_of run
  }
;;

let rows_with ~limit ~exact_runs ~verification_runs ~goal_verification_runs =
  (select_page
     ~limit
     ~before:None
     ~lane:None
     ~run_kind:None
     ~status:None
     ~exact_runs
     ~verification_runs
     ~goal_verification_runs)
    .runs
  |> List.map row
;;

let rows ~limit =
  let exact_runs, verification_runs, goal_verification_runs = registered () in
  rows_with ~limit ~exact_runs ~verification_runs ~goal_verification_runs
;;
