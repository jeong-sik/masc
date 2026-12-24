(** The observer-notice scripts as the OCaml tests read them (RFC
    a-notice-names-the-read-that-changed §5.2): the steps in order, and each
    step's inputs as the values the server handles. *)

open Alcotest
open Masc

module Input = Server_observation_input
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

(* S1 comes as S2, which holds all of its steps. *)
let scripts () =
  let s1 = steps_of (read_script "s1.json") in
  let s2 = read_script "s2.json" in
  check string "S2 is built on S1" "S1" (Json.member "base" s2 |> Json.to_string);
  [ "S0", steps_of (read_script "s0.json")
  ; "S2", with_inserts s1 (Json.member "inserts" s2 |> Json.to_list) ]

let field_text json name = Json.member name json |> Json.to_string

(* The Dashboard of the scripts belongs to someone who may read these Keepers. *)
let reads_keeper name = List.exists (String.equal name) [ "k1"; "k2"; "k3" ]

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

let audit_event ~step = function
  | "Pending" -> Keeper_approval.Audit.Pending
  | "Resolved" -> Keeper_approval.Audit.Resolved
  | other -> failf "%s: no audit event %s in this test" step other

(* An input the script gives as the server's own value. It reaches the server
   only through an in-process hook. *)
let hook_input ~step input =
  let text name = field_text input name in
  match text "tag" with
  | "Keeper_approval_audit" ->
      Input.Keeper_approval_audit
        { keeper = text "keeper"; event = audit_event ~step (text "event") }
  | "Keeper_tool_call" -> Input.Keeper_tool_call { keeper = text "keeper" }
  | "Workspace_agent_signal" -> Input.Workspace_agent_signal { agent = text "agent" }
  | other -> failf "%s: no input %s in this test" step other

let external_event ~about payload : Sse.external_event =
  { ext_payload = payload; ext_frame = ""; ext_event_id = 1; ext_about = about }

(* What an event is about decides who receives it. The script writes the Keeper
   beside the event, as its frames do; an event without one is about the
   workspace. *)
let about_of ~step cell =
  match Json.member "keeper" cell with
  | `Null -> Sse.About.Workspace
  | keeper ->
      (match Authz_types.Engine_name.of_string (Json.to_string keeper) with
       | Ok keeper -> Sse.About.Keeper keeper
       | Error error -> failf "%s: %s" step (Authz_id.error_to_string error))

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

let raw_input ~step (event : Sse.external_event) =
  match Input.of_event event, Json.member "type" event.ext_payload with
  | Some input, _ -> Some input
  | None, `String kind when List.exists (String.equal kind) reader_only_events -> None
  | None, _ -> failf "%s: the server does not read %s as an input" step
                 (Yojson.Safe.to_string event.ext_payload)

(* [parsed] and [hooked] are what [observations] is given: what the server reads
   from the raw events, and the inputs that come without one ([hook_input]).
   [commits] are the notices a producer commits itself, [raw] the raw
   events. A Board write is in none of them ([writes_board]). *)
type inputs = {
  parsed : Input.t list;
  hooked : Input.t list;
  commits : string list;
  raw : Sse.external_event list;
}

let board_write = "board_write"

(* No worker of the server takes a Board write as an input. Its JSON-RPC
   notification goes to the clients, and the script writes it as the [board]
   frame. *)
let writes_board step =
  List.exists
    (fun cell -> String.equal (field_text cell "kind") board_write)
    (Json.member "inputs" step |> Json.to_list)

let inputs_of step =
  let id = step_id step in
  List.fold_right
    (fun cell acc ->
      match field_text cell "kind" with
      | "raw_event" ->
          let event =
            external_event ~about:(about_of ~step:id cell) (Json.member "event" cell)
          in
          let parsed =
            match raw_input ~step:id event with
            | Some input -> input :: acc.parsed
            | None -> acc.parsed
          in
          { acc with parsed; raw = event :: acc.raw }
      | "input" ->
          { acc with hooked = hook_input ~step:id (Json.member "input" cell) :: acc.hooked }
      | "direct_commit" ->
          let frame = `Assoc [ "topic", Json.member "topic" cell ] in
          { acc with commits = script_notice ~step:id frame :: acc.commits }
      | kind when String.equal kind board_write -> acc
      | other -> failf "%s: no input kind %s" id other)
    (Json.member "inputs" step |> Json.to_list)
    { parsed = []; hooked = []; commits = []; raw = [] }
