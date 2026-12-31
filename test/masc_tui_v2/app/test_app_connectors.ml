open Masc_tui_core
open Masc_tui_store
open Masc_tui_protocol.Wire_connectors

let channel = "123"
let owner = "sol"
let stance = { requested_trigger = Some "mention_only"; requested_unmentioned = Some Unmentioned_ignore }

let committed ?(action = "bind") ?(keeper = owner) ?(id = channel)
    ?(kind = "server") ?(trigger = "mention_only") ?(unmentioned = "ignore")
    ?(connector = "discord") () =
  `Assoc ([ "state", `String "committed"; "action", `String action; "connector", `String connector
          ; "target_kind", `String kind; "target_id", `String id; "keeper_name", `String keeper ]
          @ if connector = "discord" && action = "bind" then
              [ "trigger", `String trigger; "unmentioned", `String unmentioned ]
            else [])

let target ?(kind = "server") ?(keeper = owner) ?(trigger = "mention_only") () =
  `Assoc [ "target_kind", `String kind; "target_id", `String channel; "keeper_name", `String keeper
         ; "trigger", `String trigger; "unmentioned", `String "ignore" ]

let status ?(connector = "discord") ?(readable = true) ?(diagnostic = `String "gateway offline") ?(extra = []) change rows =
  let key = if String.equal connector "discord" then "configured_targets" else "configured_bindings" in
  `Assoc ([ "binding_change", change; "channel", `String connector; "available", `Bool false
          ; "connected", `Bool false; "status", `String "offline"; "error", diagnostic
          ; "binding_source", `String "persisted"; "binding_store_read_ok", `Bool readable
          ; "binding_store_error", `String (if readable then "" else "unavailable")
          ; key, `List rows ] @ extra)

let bindings () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let base = { base with nav = { base.nav with workspace = Nav.Runtime };
                        runtime = Runtime_state.set_tab Nav.Runtime_connectors base.runtime } in
  let editing, _ = Nav_forms.open_inline_modal base Nav.Connector_form in
  let modal = Option.get editing.inline_modal in
  let modal_submission_id, pending = Model.modal_mark_submitting_with_id modal editing in
  let bind = Cmd.Post_connector_bind { connector = "discord"; target = Server_target channel;
                                         keeper_name = owner; stance; modal_submission_id } in
  let unbind = Cmd.Post_connector_unbind { connector = "discord"; target = Server_target channel;
                                            keeper_name = owner } in
  Test_app_writes.with_writes @@ fun post ->
  let check m req response expected level keep =
    let reply, after, cmds = post m req response in
    let observation = match reply with
      | Msg.Reply_binding_change { result; _ } -> Result.to_option result
      | _ -> Alcotest.fail "expected a binding result" in
    Alcotest.(check bool) "report the write and later observation independently" true
      (observation = expected
       && (match after.toast with Some toast -> toast.level = level | None -> false)
       && List.exists (function
            | Cmd.Http_get { req = Cmd.Get_connectors generation; _ } ->
                generation = after.runtime.connector_generation && generation <> m.runtime.connector_generation
            | _ -> false) cmds
       && not (List.exists (function Cmd.Http_post _ -> true | _ -> false) cmds)
       && match after.inline_modal with
          | None -> not keep
          | Some current -> keep && not current.submitting && current.fields = modal.fields)
  in
  let saved = committed () in
  let row = target () in
  check pending bind (status saved [ row ]) (Some Binding_as_written) Model.Toast_success false;
  check pending bind (status ~diagnostic:`Null saved [ row ]) (Some Binding_as_written) Model.Toast_success false;
  check pending bind (status saved [ target ~keeper:"other" () ]) (Some Binding_now_different) Model.Toast_warning false;
  check pending bind (status saved [ target ~trigger:"all" () ]) (Some Binding_now_different) Model.Toast_warning false;
  check pending bind (status ~readable:false saved []) (Some Binding_read_unconfirmed) Model.Toast_warning false;
  check pending bind (status saved [ row; row ]) (Some Binding_read_unconfirmed) Model.Toast_warning false;
  List.iter (fun response -> check pending bind response None Model.Toast_warning true)
    [ `Null; `Assoc [ "ok", `Bool true ]
    ; `Assoc [ "channel", `String "discord"; "status", `String "connected"; "error", `Null ]
    ; status ~extra:[ "binding_change", committed ~keeper:"other" () ] saved [ row ]
    ; status ~extra:[ "success", `Bool false ] saved [ row ]
    ; status (committed ~keeper:"other" ()) [ row ]; status (committed ~id:"other" ()) [ row ]
    ; status (committed ~action:"unbind" ()) []; status (committed ~kind:"channel" ()) [ row ]
    ; status (committed ~trigger:"all" ()) [ row ]; status (committed ~unmentioned:"passive" ()) [ row ] ];
  let _, next = Model.modal_mark_submitting_with_id modal pending in
  let _, late, _ = post next bind (status saved [ row ]) in
  Alcotest.(check bool) "a previous bind cannot dismiss its successor" true
    (late.inline_modal = next.inline_modal);
  let removed = committed ~action:"unbind" () in
  check base unbind (status removed [ target ~kind:"channel" () ]) (Some Binding_as_written) Model.Toast_success false;
  check base unbind (status ~diagnostic:`Null removed []) (Some Binding_as_written) Model.Toast_success false;
  check base unbind (status removed [ row ]) (Some Binding_now_different) Model.Toast_warning false;
  check base unbind (status ~readable:false removed []) (Some Binding_read_unconfirmed) Model.Toast_warning false;
  check base unbind (status saved []) None Model.Toast_warning false;
  let telegram = Cmd.Post_connector_unbind { connector = "telegram"; keeper_name = owner;
                                             target = Channel_target channel } in
  let removed = committed ~action:"unbind" ~connector:"telegram" ~kind:"channel" () in
  check base telegram (status ~connector:"telegram" removed []) (Some Binding_as_written) Model.Toast_success false;
  check base telegram (status ~connector:"telegram" removed [ `Assoc [] ])
    (Some Binding_read_unconfirmed) Model.Toast_warning false

let connector_reads () =
  let module Bus = Masc_tui_app.Executor_bus in
  let keys generation =
    let req = Cmd.Get_connectors generation in
    Bus.get_request_keys ~epoch:Epoch.initial ~path:(Cmd.get_request_path req)
      ~requested_at:Clock.Mono.zero req
  in
  let before, earlier = keys 0 and after, later = keys 1 in
  let repeat, same = keys 1 in
  Alcotest.(check bool) "old reads cannot coalesce with the post-save HTTP request or UI answer" true
    (before <> after && not (Bus.equal_bus_key earlier later));
  Alcotest.(check bool) "two current readers still share the same request" true
    (Option.is_some after && after = repeat && Bus.equal_bus_key later same)

let suites =
  [ "bindings", [ Alcotest.test_case "connector writes and persisted reads" `Quick bindings;
                   Alcotest.test_case "connector list read ownership" `Quick connector_reads ] ]
