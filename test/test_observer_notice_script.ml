(** The observer-notice scripts (RFC a-notice-names-the-read-that-changed
    §5.2), which the Dashboard harness also plays. A step lists what the
    server takes in (its inputs) and what the Dashboard receives (its frames).
    This test derives each step's notices from its inputs through the server's
    own parser ({!Server_observation_input.of_event}) and mapping
    ({!Server_dashboard_observation_broadcast.observations}), so a script can
    neither name a notice the server does not send nor leave one out.

    A notice marked [via] comes from a worker that recomputes a read model and
    publishes only when its answer changed (the Shell, the tool list, the
    telemetry stream). The script declares it; it is not derived here. A step
    inside a replay gap reaches no reader, so only its inputs are checked. *)

open Alcotest
open Masc

module Input = Server_observation_input
module Broadcast = Server_dashboard_observation_broadcast
module Json = Yojson.Safe.Util

let script_dir = "../dashboard/src/core/observer-notice-scripts"

let read_script file = Yojson.Safe.from_file (Filename.concat script_dir file)

let steps_of json = Json.member "steps" json |> Json.to_list

let step_id step = Json.member "id" step |> Json.to_string

(* S2 is S1 with the steps of each insert placed after the step it names, as
   the Dashboard's parser builds it. *)
let with_inserts base inserts =
  List.fold_left
    (fun steps insert ->
      let after = Json.member "after" insert |> Json.to_string in
      let added = steps_of insert in
      if not (List.exists (fun step -> String.equal (step_id step) after) steps)
      then failf "S2 inserts after %s, which S1 does not have" after;
      List.concat_map
        (fun step -> if String.equal (step_id step) after then step :: added else [ step ])
        steps)
    base inserts

let scripts () =
  let s1 = steps_of (read_script "s1.json") in
  let s2 = read_script "s2.json" in
  check string "S2 is built on S1" "S1" (Json.member "base" s2 |> Json.to_string);
  [ "S0", steps_of (read_script "s0.json")
  ; "S1", s1
  ; "S2", with_inserts s1 (Json.member "inserts" s2 |> Json.to_list) ]

let field_text json name = Json.member name json |> Json.to_string

let is_disruption step = Json.member "disruption" step <> `Null

let during_gap step =
  match Json.member "during_gap" step with
  | `Bool during -> during
  | `Null -> false
  | other -> failf "%s: during_gap is %s" (step_id step) (Yojson.Safe.to_string other)

(* One notice, written the way the server writes it. Reading the script's
   notice through the shared topic contract also refuses a topic or scope the
   contract does not have. *)
let notice_json payload =
  Yojson.Safe.to_string (Sse_event.dashboard_observation_changed_payload_to_json payload)

let script_notice ~step frame =
  let scope =
    match Json.member "keeper" frame with
    | `Null -> `String "workspace"
    | `String keeper -> `List [ `String "keeper"; `String keeper ]
    | other -> failf "%s: notice keeper is %s" step (Yojson.Safe.to_string other)
  in
  let wire = `Assoc [ "topic", Json.member "topic" frame; "scope", scope ] in
  match Sse_event.dashboard_observation_changed_payload_of_json wire with
  | Ok payload -> notice_json payload
  | Error detail -> failf "%s: %s is not a notice the server can send: %s" step
                      (Yojson.Safe.to_string wire) detail

let agent_core_change ~step = function
  | "Tool_completed" -> Input.Tool_completed
  | "Tool_called" -> Input.Tool_called
  | "Turn_completed" -> Input.Turn_completed
  | other -> failf "%s: no Agent_core change %s in this test" step other

let audit_event ~step = function
  | "Pending" -> Keeper_approval.Audit.Pending
  | "Resolved" -> Keeper_approval.Audit.Resolved
  | other -> failf "%s: no audit event %s in this test" step other

(* An input that reaches the server only through an in-process hook. *)
let hook_input ~step input =
  let text name = field_text input name in
  match text "tag" with
  | "Agent_core" ->
      Input.Agent_core
        { keeper = Some (text "keeper"); change = agent_core_change ~step (text "change") }
  | "Board" -> Input.Board
  | "Keeper_approval_audit" ->
      Input.Keeper_approval_audit
        { keeper = text "keeper"; event = audit_event ~step (text "event") }
  | "Keeper_tool_call" -> Input.Keeper_tool_call { keeper = text "keeper" }
  | "Telemetry_sample" -> Input.Telemetry_sample
  | "Workspace_agent_signal" -> Input.Workspace_agent_signal { agent = text "agent" }
  | other -> failf "%s: no input %s in this test" step other

let external_event payload : Sse.external_event =
  { ext_payload = payload; ext_frame = ""; ext_event_id = 1; ext_about = Sse.About.Workspace }

(* Raw events that reach the reader but are not observation inputs, each
   written as its producer sends it ([Keeper_turn_broadcast.succeeded]). They
   name no read model, so they make no notice. A script row of such a type is
   let through without parsing, which holds only while the server reads no row
   of that type: [test_reader_only_events_are_not_inputs] fails first when it
   starts to. *)
let reader_only_samples =
  [ `Assoc
      [ "type", `String Keeper_turn_broadcast.succeeded_event
      ; "name", `String "k1"
      ; "ts_unix", `Float 1797000000.
      ; "elapsed_ms", `Int 1200
      ]
  ]

let reader_only_events = List.map (fun sample -> field_text sample "type") reader_only_samples

let raw_input ~step event =
  match Input.of_event (external_event event), Json.member "type" event with
  | Some input, _ -> Some input
  | None, `String kind when List.exists (String.equal kind) reader_only_events -> None
  | None, _ -> failf "%s: the server does not read %s as an input" step
                 (Yojson.Safe.to_string event)

(* [observed] is what [observations] is given, [commits] the notices a
   producer commits itself, and [raw] the raw events, which may also reach the
   reader. *)
type inputs = {
  observed : Input.t list;
  commits : string list;
  raw : Yojson.Safe.t list;
}

let inputs_of step =
  let id = step_id step in
  List.fold_right
    (fun cell acc ->
      match field_text cell "kind" with
      | "raw_event" ->
          let event = Json.member "event" cell in
          let observed =
            match raw_input ~step:id event with
            | Some input -> input :: acc.observed
            | None -> acc.observed
          in
          { acc with observed; raw = event :: acc.raw }
      | "input" ->
          { acc with observed = hook_input ~step:id (Json.member "input" cell) :: acc.observed }
      | "direct_commit" ->
          let frame = `Assoc [ "topic", Json.member "topic" cell ] in
          { acc with commits = script_notice ~step:id frame :: acc.commits }
      | other -> failf "%s: no input kind %s" id other)
    (Json.member "inputs" step |> Json.to_list)
    { observed = []; commits = []; raw = [] }

let is_dataset_event event =
  match Json.member "type" event with
  | `String kind -> String.equal kind Workspace_dataset_event.event_type
  | _ -> false

(* A dataset frame names the dataset and, for a Keeper's dataset, the Keeper. *)
let dataset_name event =
  Yojson.Safe.to_string
    (`Assoc [ "dataset", Json.member "dataset" event; "keeper", Json.member "keeper" event ])

let frames_of kind step =
  List.filter
    (fun frame -> String.equal (field_text frame "kind") kind)
    (Json.member "frames" step |> Json.to_list)

let sorted = List.sort String.compare

(* The workers that recompute a read model and announce it themselves. *)
let via_workers = [ "shell"; "tools"; "telemetry" ]

(* A declared notice still has to be one the server can send, from a worker
   that sends notices. *)
let check_via ~step frame =
  match Json.member "via" frame with
  | `Null -> ()
  | `String worker when List.exists (String.equal worker) via_workers ->
      ignore (script_notice ~step frame : string)
  | other -> failf "%s: no worker %s announces notices" step (Yojson.Safe.to_string other)

let check_step script step =
  let id = step_id step in
  let label what = Printf.sprintf "%s %s: %s" script id what in
  let inputs = inputs_of step in
  List.iter (check_via ~step:id) (frames_of "notice" step);
  if not (during_gap step) then begin
    let derived =
      List.concat_map Broadcast.observations inputs.observed |> List.map notice_json
    in
    let declared =
      frames_of "notice" step
      |> List.filter (fun frame -> Json.member "via" frame = `Null)
      |> List.map (script_notice ~step:id)
    in
    check (list string) (label "the notices are the ones its inputs make")
      (List.sort_uniq String.compare (derived @ inputs.commits))
      (sorted declared);
    let datasets = List.filter is_dataset_event inputs.raw in
    check (list string) (label "each dataset event reaches the reader")
      (sorted (List.map dataset_name datasets))
      (sorted (List.map dataset_name (frames_of "dataset" step)));
    let others = List.filter (fun event -> not (is_dataset_event event)) inputs.raw in
    List.iter
      (fun frame ->
        let event = Json.member "event" frame in
        if not (List.exists (Yojson.Safe.equal event) others) then
          failf "%s: the raw frame %s is not one of its inputs" id (Yojson.Safe.to_string event))
      (frames_of "raw" step);
    check bool (label "a Board frame comes from a Board input")
      (List.mem Input.Board inputs.observed)
      (frames_of "board" step <> [])
  end

let test_every_step_names_what_its_inputs_make () =
  List.iter
    (fun (script, steps) ->
      List.iter (fun step -> if not (is_disruption step) then check_step script step) steps)
    (scripts ())

let test_reader_only_events_are_not_inputs () =
  List.iter
    (fun sample ->
      match Input.of_event (external_event sample) with
      | None -> ()
      | Some _ ->
          failf "the server reads %s as an input now; take it off the reader-only list"
            (Yojson.Safe.to_string sample))
    reader_only_samples

let () =
  run "observer_notice_script"
    [ ( "names"
      , [ test_case "every step's notices are the ones its inputs make" `Quick
            test_every_step_names_what_its_inputs_make
        ; test_case "a reader-only event is not an input" `Quick
            test_reader_only_events_are_not_inputs ] ) ]
