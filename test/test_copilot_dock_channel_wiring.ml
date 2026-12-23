(* Tests for dashboard Copilot Dock -> keeper chat stream wiring.

   Verifies the shared contract from the HTTP parser down to the
   typed direct message that the direct-delivery stream
   receives:
   - copilot channel label + operator workspace id parse without requiring
     an external user id;
   - [turn_instructions] and [surface_context] are forwarded as turn
     instructions;
   - the chat history surface is recorded as [Surface_ref.Gate];
   - external connector traffic still gets contextualized messages and
     External speaker authority;
   - the turn's tool approval gate follows who started it: the operator and a
     connector person get one, a request another Keeper sent gets none. *)

open Alcotest
open Masc

module Server_keeper_chat_request = Server_keeper_chat_request
module Server_routes_http_keeper_stream = Server_routes_http_keeper_stream

let surface : Masc.Surface_ref.t testable =
  testable
    (fun fmt t -> Format.pp_print_string fmt (Masc.Surface_ref.lane_label t))
    Masc.Surface_ref.equal

let parse_ok body =
  match Server_routes_http_keeper_stream.For_testing.parse_request ~media_store:(Agent_core.History.Memory_store.create ()) body with
  | Ok payload -> payload
  | Error err -> fail ("expected parse to succeed: " ^ err)

let contains needle haystack = Astring.String.is_infix ~affix:needle haystack

let test_copilot_parse_accepts_operator_workspace () =
  let body =
    {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","turn_instructions":"focus on overview"}|}
  in
  let payload = parse_ok body in
  check string "channel" "copilot" payload.channel;
  check string "workspace id" "session-7" payload.channel_workspace_id;
  check string "user id optional" "" payload.channel_user_id;
  check (option string) "turn instructions" (Some "focus on overview")
    payload.turn_instructions;
  check bool "connector context" true
    (Server_routes_http_keeper_stream.For_testing.has_connector_context payload);
  check bool "external speaker" false
    (Server_routes_http_keeper_stream.For_testing.has_external_speaker payload)

let test_copilot_surface_is_gate_label () =
  let payload =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7"}|}
  in
  let chat_surface = Server_routes_http_keeper_stream.For_testing.chat_surface_of_request payload in
  check surface "chat surface"
    (Masc.Surface_ref.Gate
       {
         label = "copilot";
         address = [ ("connector", "copilot"); ("workspace_id", "session-7") ];
       })
    chat_surface;
  let speaker = Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request payload in
  check string "authority label" "owner"
    (Keeper_chat_store.authority_label speaker.speaker_authority);
  check (option string) "speaker id" None speaker.speaker_id

let test_copilot_message_is_not_contextualized () =
  let payload =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7"}|}
  in
  let message = Server_routes_http_keeper_stream.For_testing.message_for_request payload in
  check bool "no external channel envelope" false
    (contains "[External channel context]" message);
  check string "message verbatim" "hello" message

let test_copilot_direct_message_carries_turn_contract () =
  let payload =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","turn_instructions":"focus on overview"}|}
  in
  let message = Server_routes_http_keeper_stream.For_testing.direct_message_of_request payload in
  check string "name" "luna"
    (Keeper_invocation_contract.direct_message_target_name message);
  check string "message" "hello"
    (Keeper_invocation_contract.direct_message_prompt message);
  check bool "direct_reply" true
    (Keeper_invocation_contract.direct_message_direct_reply message);
  check (option string) "turn_instructions" (Some "focus on overview")
    (Keeper_invocation_contract.direct_message_turn_instructions message);
  check string "channel" "copilot"
    (Keeper_invocation_contract.direct_message_channel message)

let test_surface_context_is_formatted_as_turn_instructions () =
  let payload =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","surface_context":{"label":"Overview","route":"/overview","scene":"fleet view","fields":[{"k":"run","v":"2/5"},{"k":"alert","v":"1"}]}}|}
  in
  let instructions = Server_routes_http_keeper_stream.For_testing.turn_instructions_for_request payload in
  check bool "instructions produced" true (Option.is_some instructions);
  let text = Option.value ~default:"" instructions in
  check bool "contains label" true (contains "Surface label: Overview" text);
  check bool "contains route" true (contains "Route: /overview" text);
  check bool "contains scene" true (contains "Scene: fleet view" text);
  check bool "contains field" true (contains "run: 2/5" text);
  let message = Server_routes_http_keeper_stream.For_testing.direct_message_of_request payload in
  check bool "turn_instructions in direct message" true
    (Option.is_some
       (Keeper_invocation_contract.direct_message_turn_instructions message))

let test_turn_instructions_and_surface_context_combine () =
  let payload =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"copilot","channel_workspace_id":"session-7","turn_instructions":"focus","surface_context":{"label":"Overview","route":"/overview","scene":"fleet view","fields":[]}}|}
  in
  let instructions = Server_routes_http_keeper_stream.For_testing.turn_instructions_for_request payload in
  let text = Option.value ~default:"" instructions in
  check bool "starts with explicit instructions" true
    (Astring.String.is_prefix ~affix:"focus" text);
  check bool "includes formatted surface context" true
    (contains "[Co-view context]" text)

let test_external_connector_still_contextualized () =
  let payload =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello","channel":"discord","channel_user_id":"user-42","channel_user_name":"Alice","channel_workspace_id":"workspace-9"}|}
  in
  check bool "has external speaker" true
    (Server_routes_http_keeper_stream.For_testing.has_external_speaker payload);
  let chat_surface = Server_routes_http_keeper_stream.For_testing.chat_surface_of_request payload in
  check surface "surface"
    (Masc.Surface_ref.Gate
       {
         label = "discord";
         address = [ ("connector", "discord"); ("workspace_id", "workspace-9") ];
       })
    chat_surface;
  let speaker = Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request payload in
  check string "authority" "external"
    (Keeper_chat_store.authority_label speaker.speaker_authority);
  check (option string) "speaker id" (Some "user-42") speaker.speaker_id;
  let message = Server_routes_http_keeper_stream.For_testing.message_for_request payload in
  check bool "context envelope present" true
    (contains "[External channel context]" message);
  let direct_message = Server_routes_http_keeper_stream.For_testing.direct_message_of_request payload in
  check bool "direct message is contextualized" true
    (contains "[External channel context]"
       (Keeper_invocation_contract.direct_message_prompt direct_message));
  check string "channel" "discord"
    (Keeper_invocation_contract.direct_message_channel direct_message)

let test_dashboard_without_channel_is_owner () =
  let payload = parse_ok {|{"request_id":"req-copilot-fixture","name":"luna","message":"hello"}|} in
  check bool "no connector context" false
    (Server_routes_http_keeper_stream.For_testing.has_connector_context payload);
  let chat_surface = Server_routes_http_keeper_stream.For_testing.chat_surface_of_request payload in
  check surface "surface" (Masc.Surface_ref.Dashboard { session_id = None }) chat_surface;
  let speaker = Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request payload in
  check string "authority" "owner"
    (Keeper_chat_store.authority_label speaker.speaker_authority);
  let message = Server_routes_http_keeper_stream.For_testing.direct_message_of_request payload in
  check string "empty channel" ""
    (Keeper_invocation_contract.direct_message_channel message)

(* The Owner operation runner records [chat_speaker_of_request] and the turn
   builds its approval gate from that speaker. A Keeper's masc_keeper_msg and
   an agent session's MCP call both arrive on the agent channel with no
   connector speaker; only the typed [sender] the durable source carries tells
   them apart. test_keeper_owner covers a caller that gives a registered
   Keeper's name. *)
let gets_approval_gate payload =
  Server_routes_http_keeper_stream.For_testing.approval_gate_for_speaker
    (Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request payload)
    ~create:(fun () -> ())
  |> Option.is_some

let test_approval_gate_follows_who_started_the_turn () =
  let dashboard =
    parse_ok {|{"request_id":"req-copilot-fixture","name":"luna","message":"run it"}|}
  in
  let agent_session =
    { dashboard with
      Server_keeper_chat_request.channel = "agent"
    ; sender = Server_keeper_chat_request.Agent_session "codex-session"
    }
  in
  let sender =
    match Keeper_identity.Keeper_id.of_string "masc-the-leader" with
    | Some keeper_id -> keeper_id
    | None -> fail "fixture Keeper id must parse"
  in
  let sent_by_keeper =
    { agent_session with Server_keeper_chat_request.sender = Server_keeper_chat_request.Sender_keeper sender }
  in
  let connector_person =
    parse_ok
      {|{"request_id":"req-copilot-fixture","name":"luna","message":"run it","channel":"discord","channel_user_id":"user-42","channel_user_name":"Alice","channel_workspace_id":"workspace-9"}|}
  in
  check bool "operator on the dashboard gets a gate" true
    (gets_approval_gate dashboard);
  check bool "agent session over MCP gets a gate" true
    (gets_approval_gate agent_session);
  check bool "person on a connector gets a gate" true
    (gets_approval_gate connector_person);
  check bool "request another Keeper sent gets none" false
    (gets_approval_gate sent_by_keeper)

let () =
  run "copilot_dock_channel_wiring"
    [
      ( "parse",
        [
          test_case "copilot context parses without user id" `Quick
            test_copilot_parse_accepts_operator_workspace;
        ] );
      ( "surface",
        [
          test_case "copilot records Gate surface and Owner speaker" `Quick
            test_copilot_surface_is_gate_label;
          test_case "external connector keeps External speaker" `Quick
            test_external_connector_still_contextualized;
          test_case "dashboard without channel records Dashboard surface" `Quick
            test_dashboard_without_channel_is_owner;
        ] );
      ( "approval gate",
        [
          test_case "gate follows who started the turn" `Quick
            test_approval_gate_follows_who_started_the_turn;
        ] );
      ( "prompt",
        [
          test_case "copilot message is not contextualized" `Quick
            test_copilot_message_is_not_contextualized;
          test_case "turn contract is typed at the HTTP boundary" `Quick
            test_copilot_direct_message_carries_turn_contract;
          test_case "surface_context formatted as turn instructions" `Quick
            test_surface_context_is_formatted_as_turn_instructions;
          test_case "turn_instructions and surface_context combine" `Quick
            test_turn_instructions_and_surface_context_combine;
        ] );
    ]
