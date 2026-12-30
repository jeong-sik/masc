open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let run_next () =
  Test_app_writes.with_writes @@ fun post ->
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let keeper = "chosen" and request_id = "queued-1" in
  let operation interrupt_token = Cmd.Post_keeper_run_next { keeper; request_id; interrupt_token } in
  let answer ?(name=keeper) ?(id=request_id) ?(extra=[]) ?(prioritized=true) signalled =
    `Assoc ([ "keeper_name", `String name; "request_id", `String id;
              "prioritized", `Bool prioritized; "signalled", `Bool signalled;
              "detail", `String "queued" ] @ extra)
  in
  let check req response expected level =
    let reply, after, commands = post model req response in
    Alcotest.(check bool) "priority and interruption are different outcomes" true
      (match reply, after.toast with
       | Msg.Reply_keeper_run_next { keeper=k; request_id=id; result }, Some toast ->
           String.equal k keeper && String.equal id request_id
           && Result.to_option result = expected && toast.level = level
       | _ -> false);
    Alcotest.(check bool) "read actual order and turn without replaying a write" true
      (List.mem (Cmd.Http_get { epoch = model.epoch; req = Cmd.Get_chat_queue { keeper } }) commands
       && List.mem (Cmd.Http_get { epoch = model.epoch; req = Cmd.Get_keeper_turns }) commands
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands))
  in
  let open Wire_keeper_control in
  let plain = operation None in
  let stop = operation (Some "e8d25854-3ec0-4f8b-a63c-fab04bf3ded2") in
  let incident_id = "incident-1" in
  let error = [ "error_code", `String "interrupt_failed"; "incident_id", `String incident_id ] in
  check plain (answer false) (Some Prioritized) Model.Toast_info;
  check stop (answer false) (Some Prioritized) Model.Toast_info;
  check stop (answer true) (Some Interrupt_signalled) Model.Toast_info;
  check stop (answer ~extra:error false) (Some (Interrupt_failed { incident_id })) Model.Toast_warning;
  check plain (answer true) None Model.Toast_warning;
  List.iter (fun response -> check stop response None Model.Toast_warning)
    [ `Assoc [ "ok", `Bool true ]; answer ~name:"another" false; answer ~id:"other" true;
      answer ~prioritized:false false; answer ~extra:error true;
      answer ~extra:["error_code", `String "interrupt_failed"] false;
      answer ~extra:["incident_id", `String incident_id] false;
      answer ~extra:["ok", `Bool false] false ]

let suites =
  [ "keeper_controls",
    [ Alcotest.test_case "queue priority and interruption results" `Quick run_next ] ]
