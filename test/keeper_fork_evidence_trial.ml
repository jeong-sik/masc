open Keeper_fork_workload
open Result.Syntax

module Decode = Json_decode_fields

type source = { id : string; text : string }
type stage = { id : string; instruction : string; sources : source list }
type t = { id : string; goal : string; stages : stage list; digest : string }

let nonblank json field =
  let* value = Decode.required_string_field json field in
  if String.trim value = "" then Error (field ^ " cannot be blank") else Ok value
;;

let members json ~field ~decode ~id =
  let* values = Decode.required_list_field json field in
  let* entries = Decode.decode_list field decode values in
  let ids = List.map id entries in
  if entries = [] then Error (field ^ " cannot be empty")
  else if List.length (List.sort_uniq String.compare ids) <> List.length ids
  then Error (field ^ " must have unique IDs")
  else Ok entries
;;

let source_of_json json =
  let* _ = Decode.object_fields ~context:"source" ~required:["id"; "text"] json in
  let* id = nonblank json "id" in
  let* text = nonblank json "text" in
  Ok ({id; text} : source)
;;

let stage_of_json json =
  let* _ = Decode.object_fields ~context:"stage" ~required:["id"; "instruction"; "sources"] json in
  let* id = nonblank json "id" in
  let* instruction = nonblank json "instruction" in
  let* sources = members json ~field:"sources" ~decode:source_of_json ~id:(fun (s : source) -> s.id) in
  Ok ({id; instruction; sources} : stage)
;;

let of_json json =
  let* _ = Decode.object_fields ~context:"case" ~required:["case_id"; "goal"; "stages"] json in
  let* id = nonblank json "case_id" in
  let* goal = nonblank json "goal" in
  let* stages = members json ~field:"stages" ~decode:stage_of_json ~id:(fun (s : stage) -> s.id) in
  Ok {id; goal; stages; digest=F.digest json}
;;

let identity case = case.id, case.digest

let requests case = function
  | Single_request -> [None, "all"]
  | Serial_forks | Independent_forks ->
    List.concat_map (fun (stage : stage) ->
      List.map (fun (source : source) -> Some stage.id, source.id) stage.sources) case.stages
;;

let turn_id arm_id stage = arm_id ^ "/" ^ Option.value stage ~default:""

let request_id ~arm_id ~stage ~call =
  let original = input Independent 0 in
  F.thought_id ~keeper:original.keeper ~trace:original.trace ~turn:(turn_id arm_id stage) ~call
;;

let str value = `String value
let int value = `Int value
let obj fields = `Assoc fields
let list encode values = `List (List.map encode values)
let optional encode = function None -> `Null | Some value -> encode value

let source_json (source : source) = obj ["id", str source.id; "text", str source.text]

let stage_fields (stage : stage) = ["id", str stage.id; "instruction", str stage.instruction]

let stage_json (stage : stage) =
  obj (stage_fields stage @ ["sources", list source_json stage.sources])
;;

let answer_json (source_id, text) = obj ["source_id", str source_id; "text", str text]

let call (delivery : delivery) =
  match delivery.source with
  | Thought {call;_} -> call
  | Panel _ | Panel_delivery _ | Dialogue _ -> failwith "unexpected evidence request"
;;

let delivery_json (stage, accepted_ms, (delivery : delivery)) =
  let outcome = match delivery.reply with
    | Answer draft ->
      ["status", str "answered"; "runtime", str draft.runtime;
       "reported_input_tokens", optional int draft.input_tokens;
       "reported_output_tokens", optional int draft.output_tokens]
    | Failed reason ->
      ["status", str "failed"; "reason", str reason;
       "reported_input_tokens", `Null; "reported_output_tokens", `Null] in
  obj (["stage_id", optional str stage; "call_id", str (call delivery);
        "request_id", str delivery.request_id; "parent_queue_receipt", str delivery.receipt;
        "parent_intake_ms", `Float accepted_ms] @ outcome)
;;

type outcome =
  | Complete of (string * string) list
  | Failed_request
  | Timed_out
  | Harness_error of string

let status = function
  | Complete _ -> "awaiting-blind-score"
  | Failed_request -> "failed"
  | Timed_out -> "timed-out"
  | Harness_error _ -> "harness-error"
;;

let run ?deadline_s env ~case ~trial ~run_id ~runtime ~max_output_tokens
    ~new_candidate_id ~worker ~record ~blind =
  if trial < 1 then invalid_arg "invalid trial number";
  let fork_jobs = List.length (requests case Independent_forks) in
  let default_deadline = run_deadline_s ~jobs:fork_jobs ~delay:0. ~spacing:0. ~uses_model:true in
  let deadline = Option.value deadline_s ~default:default_deadline in
  let candidate position mode =
    let id = new_candidate_id () in
    let input_ready_at = Eio.Time.now env#clock in
    let starts = ref [] in
    let timer = Mtime_clock.counter () in
    let elapsed_ms () = Mtime.Span.to_float_ns (Mtime_clock.count timer) /. 1e6 in
    let observed = ref [] in
    (* Stages run one after another. Only work within a stage can overlap. *)
    let peak = ref 0 in
    let submit ~stage ~subject ~dependencies requests =
      let requests = Array.of_list requests in
      let jobs = Array.length requests in
      let turn = turn_id id stage in
      let question index (input : F.input) =
        let call, context = requests.(index) in
        match input.source with
        | Thought r ->
          {input with parent=turn; persona=""; task=None; basis=None;
                      source=Thought {r with turn; call}; subject; context}
        | Panel _ | Panel_delivery _ | Dialogue _ -> failwith "unexpected evidence input" in
      let model : model = worker question in
      (* An interrupted worker may never reach the parent. Its own ID is
         still needed to attribute any billable provider attempts. *)
      let compute ~base_path (row : S.row) =
        let call_id = match row.input.source with
          | Thought r -> r.call
          | Panel _ | Panel_delivery _ | Dialogue _ -> failwith "unexpected worker input" in
        starts := obj ["stage_id", optional str stage; "call_id", str call_id;
                       "request_id", str row.id; "worker_start_ms", `Float (elapsed_ms ())]
                  :: !starts;
        model.compute ~base_path row
      in
      let model = {model with compute; correct=None} in
      let current = ref [] in
      let observe_delivery (delivery : delivery) =
        observed := (stage, elapsed_ms (), delivery) :: !observed;
        current := delivery :: !current in
      let remaining = deadline -. (elapsed_ms () /. 1000.) in
      if remaining <= 0. then raise Eio.Time.Timeout;
      let metrics = run ~emit:ignore ~observe_delivery ~model ~deadline_s:remaining env
          ~jobs ~delay:0. ~spacing:0. ~varied:false ~trial dependencies in
      peak := max !peak metrics.peak_active;
      if metrics.failed > 0 then None
      else
        List.sort (fun a b -> Int64.compare a.ticket b.ticket) !current
        |> List.map (fun d -> match d.reply with
            | Answer draft -> call d, draft.text
            | Failed _ -> failwith "evidence failure was counted as an answer")
        |> Option.some
    in
    let rec staged dependencies previous = function
      | [] -> Complete previous
      | (stage : stage) :: rest ->
        let subject = case.goal ^ "\n\nFollow the current stage instruction for the supplied source." in
        let requests = List.map (fun (source : source) ->
          let context = obj (stage_fields stage @
             ["source", source_json source; "previous_answers", list answer_json previous]) in
          source.id, Yojson.Safe.to_string context) stage.sources in
        match submit ~stage:(Some stage.id) ~subject ~dependencies requests with
        | None -> Failed_request
        | Some answers -> staged dependencies answers rest
    in
    let single () =
      let subject = case.goal ^ "\n\nPerform the stages in order and return the final stage's deliverable." in
      let context = Yojson.Safe.to_string (obj ["stages", list stage_json case.stages]) in
      match submit ~stage:None ~subject ~dependencies:Independent ["all", context] with
      | None -> Failed_request
      | Some answers -> Complete answers
    in
    let outcome =
      try
        match mode with
        | Single_request -> single ()
        | Serial_forks -> staged Serial [] case.stages
        | Independent_forks -> staged Independent [] case.stages
      with
      | Eio.Time.Timeout -> Timed_out
      | (Failure _ | Unix.Unix_error _ | Sys_error _ | Eio.Io _
        | Fun.Finally_raised (Failure _ | Unix.Unix_error _ | Sys_error _ | Eio.Io _)) as error ->
        Harness_error (Printexc.to_string error) in
    let last_parent_ms = match !observed with
      | [] -> None | (_, ms, _) :: _ -> Some ms in
    let candidate = match outcome with
      | Complete answers ->
        Some (id, obj ["case_id", str case.id; "candidate_id", str id;
                       "text", str (String.concat "\n\n" (List.map snd answers))])
      | Failed_request | Timed_out | Harness_error _ -> None in
    let error_fields = match outcome with
      | Harness_error detail -> ["harness_error", str detail]
      | Complete _ | Failed_request | Timed_out -> [] in
    let run_elapsed_ms = elapsed_ms () in
    let run_finished_at = Eio.Time.now env#clock in
    let peak_active = match outcome with
      | Complete _ | Failed_request -> Some !peak
      | Timed_out | Harness_error _ -> None in
    let observation released_at =
      obj (["run_id", str run_id; "loopback_runtime", str runtime;
                            "batch_released_at", `Float released_at;
                            "requested_max_output_tokens", int max_output_tokens;
                            "case_id", str case.id; "manifest_json_sha256", str case.digest;
                            "trial", int trial; "position", int position; "mode", str (mode_name mode);
                            "arm_id", str id; "input_ready_at", `Float input_ready_at;
                            "run_finished_at", `Float run_finished_at;
                            "peak_active", optional int peak_active;
                            "worker_starts", `List (List.rev !starts);
                            "status", str (status outcome); "planned_requests", int (match mode with
                                  | Single_request -> 1 | Serial_forks | Independent_forks -> fork_jobs);
                            "budget_ms", `Float (deadline *. 1000.); "run_elapsed_ms", `Float run_elapsed_ms;
                            "last_parent_intake_ms", optional (fun value -> `Float value) last_parent_ms;
                            "candidate_id", optional (fun (id, _) -> str id) candidate;
                            "candidate_sha256", optional (fun (_, row) -> str (F.digest row)) candidate;
                            "deliveries", list delivery_json (List.rev !observed)] @ error_fields) in
    observation, candidate
  in
  let arms = List.mapi (fun i mode -> candidate (i + 1) mode) (comparison_order ~trial) in
  List.filter_map snd arms
  |> List.sort (fun (left, _) (right, _) -> String.compare left right)
  |> List.iter (fun (_, json) -> blind json);
  let released_at = Eio.Time.now env#clock in
  List.iter (fun (observation, _) -> record (observation released_at)) arms
;;
