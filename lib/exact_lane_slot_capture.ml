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
let without_response visit = record [ { Observation.visit; http_status = None } ]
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
let cli_capture () =
  let started=ref [] in
  let observe event =
    match event with
    | Cli.Dispatching {runtime_id} -> started := (runtime_id,Time_compat.now ())::!started
    | Raw_response _ -> () in
  let finish ~slot_id ~outcome =
    let started_at=List.assoc_opt slot_id !started in
    started := List.remove_assoc slot_id !started;
    without_response (Observation.cli ~slot_id ~started_at
      ~finished_at:(Option.map (fun _ -> Time_compat.now ()) started_at)
      ~generation_dispatched:(Option.is_some started_at) ~outcome) in
  let failed failure = finish ~slot_id:(slot_of_failure failure)
    ~outcome:(Observation.Cli_failed (Keeper_exact_walk_failure.cli_observation failure)) in
  let interrupted () = List.iter (fun (slot_id,at) ->
    without_response (Observation.cli ~slot_id ~started_at:(Some at) ~finished_at:None
      ~generation_dispatched:true ~outcome:Unresolved)) !started in
  observe,finish,failed,interrupted
let captured_cli ~runtime_id run =
  let observe,finish,failed,interrupted=cli_capture () in
  match run ~observe with
  | Ok value -> finish ~slot_id:runtime_id ~outcome:Unresolved; Ok value
  | Error failure -> failed failure; Error failure
  | exception exn ->
    let backtrace=Printexc.get_raw_backtrace () in
    interrupted (); Printexc.raise_with_backtrace exn backtrace

let run_selected_cli ?runner ~base_dir ~(runtime : Runtime_instance.t) ~system_prompt
      ~requirement ~prompt () =
  captured_cli ~runtime_id:runtime.id (fun ~observe ->
    Cli.run_selected ?runner ~observe ~base_dir ~runtime ~system_prompt ~requirement ~prompt ())
