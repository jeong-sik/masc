(** Decode real worker tool descriptions, submit the normal TUI form and
    check the posted action with the host's admission contract. *)
open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
module Action = Masc.Lane_addon_action
module Transport = Mcp_protocol_eio.Stdio_transport
module Client = Mcp_protocol_eio.Generic_client.Make (Transport)

let ok = function Ok x -> x | Error message -> Alcotest.fail message

let decode ~name schema =
  let snapshot = Wire_lane_addons.decode_lane_addons
    (`Assoc ["instances", `List [`Assoc [
      "runtime_presence", `String "live"; "instance_id", `String "form-worker";
      "addon_id", `String name; "phase", `Assoc ["kind", `String "attached"];
      "action_schema", schema]]]) |> ok in
  List.hd snapshot.instances

let submit ?choice tools ~name ~payload =
  let tool = List.find (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name = name) tools in
  let schema = tool.input_schema in
  let instance = decode ~name schema in
  Option.iter (fun label ->
    Alcotest.(check bool) "the picker offers the command" true
      (List.mem_assoc label (Nav.addon_action_options instance.action_selector))) choice;
  let model = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let form = Nav.Addon_invoke_action
    { instance_id=instance.instance_id; action_selector=instance.action_selector } in
  let opened, _ = Nav_forms.open_inline_modal model form in
  let modal = Option.get opened.inline_modal in
  let fields = List.map (fun (field : Model.modal_form_field) ->
    match field.key, choice with
    | "addon_action_payload", _ -> {field with value = payload}
    | "addon_action_name", Some value -> {field with value}
    | _, (None | Some _) -> field) modal.fields in
  let _, commands = Update_nav_submit.submit_inline_modal ~now:(Clock.Mono.of_ns 1_000_000_000L)
    {opened with inline_modal=Some {modal with fields}} in
  match List.filter_map (function
    | Cmd.Http_post {req=Cmd.Post_lane_addon_action {instance_id;expected_incarnation;request_id;action};_} ->
        Alcotest.(check string) "the selected worker" instance.instance_id instance_id;
        Alcotest.(check string) "the same incarnation" instance_id expected_incarnation;
        Some (Action.arguments ~instance_id ~request_id ~action)
    | _ -> None) commands with
  | [posted] -> ok (Action.validate ~schema ~name posted)
  | _ -> Alcotest.fail "expected one action from the form"

let camera () =
  (* Use the worker's stdio ports over pipes. No web listener or camera. *)
  let preview = Camera_worker.Preview.create ~port:9999 ~monotonic_ms:(fun () -> 0)
    ~wall:(fun () -> 0.) ~token:(fun n -> String.make (2*n) 'a') ~on_change:ignore in
  Eio_main.run (fun env ->
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock 30. (fun () ->
      Eio.Switch.run (fun sw ->
        let requests, write = Eio_unix.pipe sw and read, responses = Eio_unix.pipe sw in
        Eio.Fiber.first
          (fun () ->
            Addon_worker.run (Camera_worker.server preview) ~stdin:requests ~stdout:responses;
            Alcotest.fail "camera worker ended early")
          (fun () ->
            let transport = Transport.create ~stdin:read ~stdout:write () in
            let client = Client.create ~transport ~clock () in
            ignore (ok (Client.initialize client ~client_name:"form" ~client_version:"1"));
            let name = "request_preview" in
            let tools = ok (Client.list_tools client) in
            let arguments = submit tools ~name ~payload:{|{"revision":0}|} in
            let reply = ok (Client.call_tool client ~name ~arguments ()) in
            let status = Yojson.Safe.Util.(Option.get reply.structured_content |> member "status" |> to_string) in
            Alcotest.(check string) "the camera accepts the selected action" "confirmed" status))))

let table () =
  let module Table = Trpg_table_worker in
  let manifest = ok (Table.Manifest.load ()) in
  let tools = ok (Table.Tools.all manifest.package) in
  (* The table uses kind for ordinary commands and action_id on a cable. *)
  let send ?choice payload =
    submit ?choice tools ~name:Table.Tools.act ~payload |> Yojson.Safe.Util.member "action" in
  let ordinary = send ~choice:"kind=resolve" "{}" in
  Alcotest.(check bool) "the table uses kind" true (ordinary = `Assoc ["kind", `String "resolve"]);
  let cabled = send ~choice:"action_id=resolve"
    {|{"refs":[],"subject_key":"s","source_event_id":"e","patch_id":"p","cable_id":"c"}|} in
  Alcotest.(check bool) "the cable uses action_id and omits kind" true
    (Yojson.Safe.Util.member "action_id" cabled = `String "resolve"
     && Yojson.Safe.Util.member "kind" cabled = `Null);
  let explicit = send ~choice:"action_id=resolve" {|{"kind":"export"}|} in
  Alcotest.(check bool) "a typed table command has no extra selector" true
    (explicit = `Assoc ["kind", `String "export"])

let unlisted () =
  let selector schema = (decode ~name:"custom" schema).action_selector in
  let envelope action = `Assoc ["type", `String "object"; "properties", `Assoc ["action", action]] in
  Alcotest.(check bool) "no advertised schema" true (selector `Null = Nav.No_action_schema);
  Alcotest.(check bool) "a malformed action is visible as such" true
    (selector (envelope (`Assoc ["type", `String "string"])) = Nav.Unrecognized_action_schema);
  let plain = `Assoc ["type", `String "object"; "properties", `Assoc [
    "kind", `Assoc ["type", `String "string"; "enum", `List [`String "optional"]]]] in
  Alcotest.(check bool) "a valid object with no required selection stays raw" true
    (selector (envelope plain) = Nav.Json_action)

let () = Alcotest.run "Lane action forms" ["submit", [
  Alcotest.test_case "Camera revision and default action" `Quick camera;
  Alcotest.test_case "Table command and cable schema" `Quick table;
  Alcotest.test_case "No, unreadable and raw schemas" `Quick unlisted;
]]
