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
[@@deriving enumerate]

let status_filter_label = function
  | Running_only -> "running"
;;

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

type intended_status =
  | Intended_succeeded
  | Intended_cancelled
  | Intended_failed
[@@deriving enumerate]

let intended_status_label = function
  | Intended_succeeded -> "succeeded"
  | Intended_cancelled -> "cancelled"
  | Intended_failed -> "failed"
;;

type persistence_failure =
  { intended_status : intended_status
  ; intended_failure : Lane_run_status.failure option
  ; error : string
  ; state : Exact_lane_run_registry.persistence_state
  }

type row =
  { run_id : string
  ; run_kind : run_kind
  ; lane : string
  ; subject_id : string option
  ; status : Lane_run_status.t
  ; failure : Lane_run_status.failure option
  ; started_at : float
  ; actor : string
  ; elapsed_s : float option
  ; selected_slot : string option
  ; completion_origin : Exact_lane_run_registry.completion_origin option
  ; usage : Exact_lane_run_registry.usage option
  ; persistence_failure : persistence_failure option
  ; slot_observations :
      (Exact_lane_slot_observation.t list, string) result option option
  }

let intended_of_exact_outcome = function
  | Exact_lane_run_registry.Succeeded -> Intended_succeeded, None
  | Exact_lane_run_registry.Cancelled -> Intended_cancelled, None
  | Exact_lane_run_registry.Failed { code; detail } ->
    Intended_failed, Some { Lane_run_status.code; detail }
;;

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
  let actor =
    match run with
    | Exact_run run -> run.Exact_lane_run_registry.actor
    | Task_verification_run run -> run.Verification_run_registry.authority_actor
    | Goal_verification_run run -> run.Goal_verification_run_registry.authority_actor
  in
  let elapsed_s, selected_slot, completion_origin, usage, persistence_failure =
    match run with
    | Exact_run run ->
      (match run.Exact_lane_run_registry.status with
       | Exact_lane_run_registry.Running -> None, None, None, None, None
       | Exact_lane_run_registry.Completed
           { origin; elapsed_s; selected_slot; usage; _ } ->
         elapsed_s, selected_slot, Some origin, usage, None
       | Exact_lane_run_registry.Completion_persistence_failed
           { intended_outcome; elapsed_s; selected_slot; usage; failure; _ } ->
         let intended_status, intended_failure =
           intended_of_exact_outcome intended_outcome
         in
         ( elapsed_s
         , selected_slot
         , Some Exact_lane_run_registry.Producer
         , usage
         , Some
             { intended_status
             ; intended_failure
             ; error = failure.detail
             ; state = failure.state
             } ))
    | Task_verification_run run ->
      (match run.Verification_run_registry.status with
       | Verification_run_registry.Running -> None, None, None, None, None
       | Verification_run_registry.Completed { evaluator_runtime; elapsed_s; _ } ->
         Some elapsed_s, evaluator_runtime, None, None, None)
    | Goal_verification_run run ->
      (match run.Goal_verification_run_registry.status with
       | Goal_verification_run_registry.Running -> None, None, None, None, None
       | Goal_verification_run_registry.Completed { evaluator_runtime; elapsed_s; _ } ->
         Some elapsed_s, evaluator_runtime, None, None, None)
  in
  let slot_observations =
    match run with
    | Exact_run run -> Some run.Exact_lane_run_registry.slot_observations
    | Task_verification_run _ | Goal_verification_run _ -> None
  in
  { run_id = id_of run
  ; run_kind = kind_of run
  ; lane = lane_of run
  ; subject_id
  ; status
  ; failure
  ; started_at = started_at_of run
  ; actor
  ; elapsed_s
  ; selected_slot
  ; completion_origin
  ; usage
  ; persistence_failure
  ; slot_observations
  }
;;

type lookup_result =
  | Lookup_found of t
  | Lookup_not_found
  | Lookup_ambiguous

let lookup_with ~run_id ~exact_runs ~verification_runs ~goal_verification_runs =
  let matches =
    of_registries ~exact_runs ~verification_runs ~goal_verification_runs
    |> List.filter (fun run -> String.equal (id_of run) run_id)
  in
  match matches with
  | [] -> Lookup_not_found
  | [ run ] -> Lookup_found run
  | _ :: _ :: _ -> Lookup_ambiguous
;;

let lookup ~run_id =
  let exact_runs =
    match Exact_lane_run_registry.get (Exact_lane_run_registry.global ()) ~run_id with
    | Some run -> [ run ]
    | None -> []
  in
  lookup_with
    ~run_id
    ~exact_runs
    ~verification_runs:
      (Verification_run_registry.list_runs (Verification_run_registry.global ()))
    ~goal_verification_runs:(goal_reviews ())
;;

type payload =
  { input_json : Yojson.Safe.t
  ; output_json : Yojson.Safe.t option
  ; input_availability : Exact_lane_run_registry.payload_availability
  ; output_availability : Exact_lane_run_registry.payload_availability option
  }

let verifier_input_json ~kind ~subject_key ~subject_id fields =
  `Assoc
    [ "kind", `String "exact"
    ; ( "payload"
      , `Assoc
          ([ "kind", `String kind; subject_key, `String subject_id ] @ fields) )
    ]
;;

let payload_of = function
  | Exact_run run ->
    let output_json =
      match run.Exact_lane_run_registry.status with
      | Exact_lane_run_registry.Running -> None
      | Exact_lane_run_registry.Completed { output; _ }
      | Exact_lane_run_registry.Completion_persistence_failed { output; _ } ->
        Some output
    in
    { input_json = Exact_lane_run_registry.input_to_yojson run.input
    ; output_json
    ; input_availability = run.input_availability
    ; output_availability = run.output_availability
    }
  | Task_verification_run run ->
    let output_json, output_availability =
      match run.Verification_run_registry.status with
      | Verification_run_registry.Running -> None, None
      | Verification_run_registry.Completed _ ->
        ( Some (Verification_run_registry.run_to_yojson run)
        , Some Exact_lane_run_registry.Available )
    in
    { input_json =
        verifier_input_json
          ~kind:(run_kind_label Task_verification)
          ~subject_key:"task_id"
          ~subject_id:run.task_id
          [ "producer", `String run.producer
          ; ( "authority_kind"
            , `String
                (Verification_run_registry.authority_kind_to_string
                   run.authority_kind) )
          ; "authority_actor", `String run.authority_actor
          ]
    ; output_json
    ; input_availability = Exact_lane_run_registry.Available
    ; output_availability
    }
  | Goal_verification_run run ->
    let output_json, output_availability =
      match run.Goal_verification_run_registry.status with
      | Goal_verification_run_registry.Running -> None, None
      | Goal_verification_run_registry.Completed _ ->
        ( Some (Goal_verification_run_registry.run_to_yojson run)
        , Some Exact_lane_run_registry.Available )
    in
    { input_json =
        verifier_input_json
          ~kind:(run_kind_label Goal_verification)
          ~subject_key:"goal_id"
          ~subject_id:run.goal_id
          [ "review_kind", `String "proof"
          ; "request_id", `String run.request_id
          ; "criterion", Goal_store.criterion_to_yojson run.criterion
          ; "authority_actor", `String run.authority_actor
          ]
    ; output_json
    ; input_availability = Exact_lane_run_registry.Available
    ; output_availability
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
