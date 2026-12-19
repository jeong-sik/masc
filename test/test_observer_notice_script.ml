(** The observer-notice scripts (RFC a-notice-names-the-read-that-changed
    §5.2), which the Dashboard harness also plays. A step lists what the
    server takes in (its inputs) and what the Dashboard receives (its frames).
    This test derives each step's notices from its inputs through the server's
    own parser ({!Server_observation_input.of_event}) and mapping
    ({!Server_dashboard_observation_broadcast.observations}), so a script can
    neither name a notice the server does not send nor leave out one that
    reaches the reader. Its raw and dataset frames are the raw events the
    Dashboard's stream lets through ({!Server_account_dashboard_bridge}).

    A notice marked [via] comes from a worker that recomputes a read model and
    publishes only when its answer changed (the Shell, the tool list, the
    telemetry stream). A dataset frame marked [via] comes from a watcher that
    announces the patchbay when a group lamp or a Keeper's cable rows changed.
    The script declares both; they are not derived here. A step inside a
    replay gap reaches no reader, so only its inputs are checked.

    {!Observer_notice_computed} does each step that names a [change] for real
    and compares what the server makes with the same inputs. *)

open Alcotest
open Masc
open Observer_notice_steps

module Broadcast = Server_dashboard_observation_broadcast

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

(* Whether the Dashboard's stream carries an event. One about a Keeper goes to
   that Keeper's readers; one about the workspace passes only by its name. *)
let event_reaches_reader (event : Sse.external_event) =
  match event.ext_about with
  | Sse.About.Keeper keeper -> reads_keeper (Authz_types.Engine_name.to_string keeper)
  | (Sse.About.Workspace | Sse.About.Operators) as about ->
      Server_account_dashboard_bridge.observer_event_visible_to ~state:Authz_state.empty
        (Masc_test_deps.operator_caller ()) ~about event.ext_payload

let notice_reaches_reader (notice : Sse_event.Types.dashboard_observation_changed_payload) =
  match notice.scope with
  | `Keeper keeper | `Operation { Sse_event.Types.keeper_name = keeper; _ } -> reads_keeper keeper
  | `Workspace | `Artifact _ -> true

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

(* The dataset each watcher announces when what it compares changed
   ({!Patchbay_lamp_watch}, {!Patchbay_cable_line_watch}). *)
let dataset_of_watcher = function
  | "patchbay_lamp" | "patchbay_cable_line" ->
      Some (Workspace_dataset_event.dataset_name Workspace_dataset_event.Patchbay)
  | _ -> None

(* A declared dataset frame still names the dataset its watcher announces, for
   the whole workspace. *)
let check_dataset_via ~step frame =
  match Json.member "via" frame with
  | `Null -> ()
  | `String watcher -> (
      match dataset_of_watcher watcher with
      | None -> failf "%s: no watcher %s announces a dataset" step watcher
      | Some dataset ->
          check string (Printf.sprintf "%s: the dataset %s announces" step watcher)
            dataset (field_text frame "dataset");
          check bool (Printf.sprintf "%s: %s announces for the whole workspace" step watcher)
            true (Json.member "keeper" frame = `Null))
  | other -> failf "%s: no watcher %s announces a dataset" step (Yojson.Safe.to_string other)

let check_step script step =
  let id = step_id step in
  let label what = Printf.sprintf "%s %s: %s" script id what in
  let inputs = inputs_of step in
  let observed = inputs.parsed @ inputs.hooked in
  List.iter (check_via ~step:id) (frames_of "notice" step);
  List.iter (check_dataset_via ~step:id) (frames_of "dataset" step);
  if not (during_gap step) then begin
    let derived =
      List.concat_map Broadcast.observations observed
      |> List.filter notice_reaches_reader |> List.map notice_json
    in
    let declared =
      frames_of "notice" step
      |> List.filter (fun frame -> Json.member "via" frame = `Null)
      |> List.map (script_notice ~step:id)
    in
    check (list string) (label "the notices are the ones its inputs make")
      (List.sort_uniq String.compare (derived @ inputs.commits))
      (sorted declared);
    let datasets, others =
      List.filter event_reaches_reader inputs.raw
      |> List.map (fun (event : Sse.external_event) -> event.ext_payload)
      |> List.partition is_dataset_event
    in
    check (list string) (label "the dataset frames are the dataset events the stream carries")
      (sorted (List.map dataset_name datasets))
      (sorted
         (List.map dataset_name
            (List.filter (fun frame -> Json.member "via" frame = `Null) (frames_of "dataset" step))));
    check (list string) (label "the raw frames are the other events the stream carries")
      (sorted (List.map Yojson.Safe.to_string others))
      (sorted
         (List.map
            (fun frame -> Yojson.Safe.to_string (Json.member "event" frame))
            (frames_of "raw" step)));
    check bool (label "a Board frame comes from a Board input")
      (List.mem Input.Board observed)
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
      match Input.of_event (external_event ~about:Sse.About.Workspace sample) with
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
            test_reader_only_events_are_not_inputs ] )
    ; ( "changes"
      , [ test_case "every change makes what its step says" `Quick
            Observer_notice_computed.test_every_change_makes_what_its_step_says ] ) ]
