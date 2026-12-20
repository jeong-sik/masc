(* RFC a-turn-that-read-others-text-asks-before-acting-outward §3.4, layer 1:
   a tool call names what it does and whose text its result brings in. *)

open Masc

module E = Keeper_tool_effect
module V = Keeper_tool_effect_vocabulary
module L = Outside_text_laws
module Sandbox = Keeper_types_profile_sandbox

let kind = function
  | L.Within -> "within"
  | L.Answers_here -> "answers_here"
  | L.Posts_elsewhere -> "posts_elsewhere"
  | L.Hands_off -> "hands_off"
  | L.Persists -> "persists"
  | L.Writes_outside -> "writes_outside"
  | L.Sends_to_network -> "sends_to_network"
  | L.Runs_code -> "runs_code"

let writer = function
  | L.Workspace -> "workspace"
  | L.Unknown_writer -> "unknown"
  | L.Slack_account _ | L.Discord_account _ | L.Masc_person _ | L.Operator_console
  | L.Bot_app _ | L.Web_domain _ | L.Addon_output _ -> "named"

let show = function
  | E.Unresolved -> "unresolved"
  | E.Known { effect_kind; writers } ->
    let effect_kind =
      match effect_kind with
      | E.Before_call k -> kind k
      | E.At_handler -> "at_handler"
    in
    let writers =
      match writers with
      | E.Before_call ws -> "[" ^ String.concat "," (List.map writer ws) ^ "]"
      | E.At_handler -> "at_handler"
    in
    effect_kind ^ " " ^ writers

let check expected actual = Alcotest.(check string) expected expected (show actual)

let descriptor internal =
  match Keeper_tool_descriptor.descriptors_for_internal internal with
  | d :: _ -> d
  | [] -> Alcotest.failf "no descriptor for %s" internal

let test_command_result_follows_network_mode () =
  let execute = descriptor "tool_execute" in
  let check_source profile mode =
    let open Sandbox in
    let expected =
      match profile, mode with
      | (Docker | Micro_vm), Network_none -> [L.Workspace]
      | (Docker | Micro_vm), (Network_inherit | Network_policy)
      | Remote_ssh, (Network_none | Network_inherit | Network_policy) -> [L.Unknown_writer]
    in
    let actual = E.of_call ~sandbox:(profile, mode) execute (`Assoc []) in
    Alcotest.(check bool)
      (sandbox_profile_to_string profile ^ " / " ^ network_mode_to_string mode)
      true
      (actual = E.Known { effect_kind = E.Before_call L.Runs_code; writers = E.Before_call expected })
  in
  List.iter
    (fun profile -> List.iter (check_source profile) Sandbox.all_network_modes)
    Sandbox.all_sandbox_profiles

let test_a_dispatch_reads_its_vocabulary () =
  let keeper name = descriptor (Keeper_tool_name.to_string name) in
  let call d = E.of_call ~sandbox:Sandbox.(Docker, Network_none) d (`Assoc []) in
  check "hands_off []" (call (keeper Keeper_tool_name.Keeper_delegate));
  check "within []" (call (keeper Keeper_tool_name.Keeper_list));
  check "within [unknown]" (call (keeper Keeper_tool_name.Keeper_delegate_status));
  let listed = keeper Keeper_tool_name.Keeper_list in
  check "unresolved"
    (call { listed with Keeper_tool_descriptor.internal_name = "masc_keeper_not_a_tool" })

let slack ~thread =
  match
    Keeper_continuation_channel.slack ~sender_team_id:(Some "T1") ~team_id:(Some "T1")
      ~channel_id:"C1" ~thread_ts:thread ~user_id:"U1"
  with
  | Ok channel -> channel
  | Error message -> Alcotest.fail message

let to_slack ~channel ~thread =
  Keeper_surface_post.To_slack { channel_id = channel; thread_ts = thread; blocks = None }

let test_a_post_answers_only_its_own_conversation () =
  let lands ~continuation target = kind (E.post_effect ~continuation target) in
  let here = Some (slack ~thread:(Some "1.0")) in
  let same expected actual = Alcotest.(check string) expected expected actual in
  same "answers_here" (lands ~continuation:here (to_slack ~channel:"C1" ~thread:(Some "1.0")));
  same "posts_elsewhere" (lands ~continuation:here (to_slack ~channel:"C1" ~thread:None));
  same "posts_elsewhere" (lands ~continuation:here (to_slack ~channel:"C2" ~thread:(Some "1.0")));
  same "posts_elsewhere" (lands ~continuation:None (to_slack ~channel:"C1" ~thread:(Some "1.0")));
  same "posts_elsewhere" (lands ~continuation:here Keeper_surface_post.To_dashboard);
  let dashboard =
    match Keeper_continuation_channel.dashboard ~thread_id:"t1" with
    | Ok channel -> Some channel
    | Error message -> Alcotest.fail message
  in
  same "answers_here" (lands ~continuation:dashboard Keeper_surface_post.To_dashboard);
  let own_queue =
    match Keeper_continuation_channel.keeper ~keeper_name:"k1" with
    | Ok channel -> channel
    | Error message -> Alcotest.fail message
  in
  let asks ~continuation asked = kind (E.ask_effect ~continuation ~asked) in
  same "answers_here" (asks ~continuation:here (slack ~thread:(Some "1.0")));
  same "posts_elsewhere" (asks ~continuation:dashboard own_queue)

let test_an_input_decides_the_kind () =
  let json fields = `Assoc fields in
  check "posts_elsewhere []"
    (V.peer_artifact
       (json [ "action", `String "to_storage"; "storage", `String "team"; "path", `String "out/a.txt" ]));
  check "persists []"
    (V.peer_artifact (json [ "action", `String "to_host"; "path", `String "out/a.txt" ]));
  check "unresolved" (V.peer_artifact (json [ "action", `String "to_somewhere" ]));
  check "sends_to_network at_handler"
    (V.browser_act (json [ "action", `String "open_tab"; "url", `String "https://example.com" ]));
  check "writes_outside at_handler"
    (V.browser_act (json [ "action", `String "close_tab"; "tabId", `Int 3 ]));
  check "writes_outside [unknown]" E.attached_service;
  check "within [workspace]" (V.image_read (json [ "path", `String "shots/a.png" ]));
  check "within [workspace]"
    (V.image_read (json [ "path", `String "shots/a.png"; "query", `String "what is shown?" ]));
  check "within [unknown]" (V.image_read (json [ "attachment_id", `String "att_00" ]));
  check "within [unknown]" (V.image_read (json [ "artifact", `String "00" ]));
  check "within [unknown]" (V.image_read (json [ "path", `String " " ]));
  (* The analysis reads the stored image a handle names beside a path. *)
  check "within [unknown]"
    (V.image_read (json [ "path", `String "shots/a.png"; "attachment_id", `String "att_00" ]));
  check "within [unknown]"
    (V.image_read (json [ "path", `String "shots/a.png"; "artifact", `String "00" ]));
  let call internal fields = E.of_call ~sandbox:Sandbox.(Docker, Network_none) (descriptor internal) (json fields) in
  check "within [workspace]" (call "keeper_image_read" [ "path", `String "shots/a.png" ]);
  check "within [unknown]" (call "keeper_analyze_image" [ "attachment_id", `String "att_00" ])

let () =
  Alcotest.run "keeper_tool_effect"
    [ ( "effect"
      , [ Alcotest.test_case "command result follows network mode" `Quick
            test_command_result_follows_network_mode
        ; Alcotest.test_case "a dispatch reads its vocabulary" `Quick
            test_a_dispatch_reads_its_vocabulary
        ; Alcotest.test_case "a post answers only its own conversation" `Quick
            test_a_post_answers_only_its_own_conversation
        ; Alcotest.test_case "an input decides the kind" `Quick test_an_input_decides_the_kind
        ] )
    ]
