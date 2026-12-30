module Observation = Exact_lane_slot_observation
module Cli = Keeper_lane_cli_oneshot
type t = { owner : Runtime_schema.exact_lane_owner option; mutable visits : Observation.live list option }
let create ?owner () = {owner;visits=None}
let key : t Eio.Fiber.key = Eio.Fiber.create_key ()
let with_capture capture run = Eio.Fiber.with_binding key capture run
let project capture f =
  Option.map (List.rev_map (fun (row : Observation.live) ->
    match capture.owner with
    | None -> f row
    | Some owner -> f { row with visit = Observation.with_owner owner row.visit }))
    capture.visits
let observations capture = project capture (fun row -> row.visit)
let live_observations capture = project capture Fun.id
let record observations = match Eio.Fiber.get key with
  | None -> ()
  | Some capture -> capture.visits <- Some
      (List.rev_append observations (Option.value capture.visits ~default:[]))
let without_response visit = record [ { Observation.visit; receipt = None } ]
let flow attempt run = match run () with
  | result -> record (Observation.of_result result); result
  | exception exn ->
    let backtrace=Printexc.get_raw_backtrace () in
    record (Observation.of_evidence (Agent_core.Exact_output.flow_attempt_evidence attempt));
    Printexc.raise_with_backtrace exn backtrace
let slot_of_failure = function
  | Cli.Unknown_runtime {runtime_id} | Not_an_official_client {runtime_id}
  | Execution_failed {runtime_id;_} | Invalid_json_output {runtime_id;_}
  | Invalid_domain_output {runtime_id;_} | Held {runtime_id;_} -> runtime_id
let cli_outcome ~slot_id outcome = match Eio.Fiber.get key with
  | None -> ()
  | Some capture ->
    let rec update = function
      | [] -> []
      | (row : Observation.live) :: rest ->
        let visit = row.visit in
        if visit.slot_id = slot_id then
          let decided =
            Observation.cli ~slot_id ~started_at:visit.started_at ~finished_at:visit.finished_at
              ~generation_dispatched:visit.generation_dispatched ~outcome
          in
          { row with visit = decided } :: rest
        else row :: update rest in
    capture.visits <- Option.map update capture.visits
let http_not_sent ~slot_id rejection = without_response (Observation.http_not_sent ~slot_id rejection)
let cli_not_run failure =
  without_response (Observation.cli ~slot_id:(slot_of_failure failure) ~started_at:None ~finished_at:None
    ~generation_dispatched:false
    ~outcome:(Observation.Cli_failed (Keeper_exact_walk_failure.cli_observation failure)))

(* One selection invokes at most one runner. Keep the usage next to the
   invocation so overlapping walks of the same runtime cannot exchange
   reports. An interim count is a snapshot, never a delta. *)
let run_selected_cli ?runner ?(codex_tools = `Default) ?(images = []) ~base_dir
      ~(runtime : Runtime_instance.t) ~system_prompt ~requirement ~prompt () =
  let started_at = ref None and receipt = ref None in
  let observe = function
    | Cli.Dispatching _ -> started_at := Some (Time_compat.now ())
    | Cli.Raw_response _ -> ()
  in
  let on_usage (usage : Panel_types.usage) =
    receipt :=
      match usage.attempts with
      | [ Reported { input; output } ] -> Some (Observation.Client_total { input; output })
      | [] | [ (Not_invoked | Unreported | Partial _) ] | _ :: _ :: _ -> None
  in
  let selected =
    match runner with
    | Some injected -> injected
    | None -> Cli.reporting_runner ~on_usage ~codex_tools ~base_dir ~images
  in
  let finish ~finished_at outcome =
    let generation_dispatched = Option.is_some !started_at in
    let visit =
      Observation.cli ~slot_id:runtime.id ~started_at:!started_at ~finished_at
        ~generation_dispatched ~outcome
    in
    record [ { Observation.visit; receipt = !receipt } ]
  in
  let completed outcome =
    finish ~finished_at:(Option.map (fun _ -> Time_compat.now ()) !started_at) outcome
  in
  match Cli.run_selected ~runner:selected ~observe ~base_dir ~runtime ~system_prompt
          ~requirement ~prompt () with
  | Ok value -> completed Unresolved; Ok value
  | Error failure ->
    completed (Cli_failed (Keeper_exact_walk_failure.cli_observation failure));
    Error failure
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    if Option.is_some !started_at then finish ~finished_at:None Unresolved;
    Printexc.raise_with_backtrace exn backtrace
;;
