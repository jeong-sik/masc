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
    | Cmd.Http_post {req=Cmd.Post_lane_addon_action {instance_id;expected_incarnation;request_id;action;_};_} ->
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

let instance_id = "dispute-worker"
let now = Clock.Mono.of_ns 1_500_000_000L

let post = function
  | [Cmd.Http_post {req=Cmd.Post_lane_addon_action {request_id;submission_id;_};_}] ->
      request_id, submission_id
  | _ -> Alcotest.fail "expected exactly one post"

let lookup request = function
  | [Cmd.Http_get {req=Cmd.Get_lane_addon_action_status {instance_id=worker;request_id;submission_id};_}] ->
      Alcotest.(check (pair string string)) "original worker and request" (instance_id,request) (worker,request_id);
      submission_id
  | _ -> Alcotest.fail "expected exactly one status lookup, without another post"

let step (m : Model.t) request_id submission_id operation result =
  let reply = Msg.Reply_lane_addon_action_receipt {instance_id;request_id;submission_id;operation;result} in
  Update.step ~now m (Msg.Http_reply {epoch=m.epoch;reply})
let reply m id n op result = fst (step m id n op result)
let payload = {|{"revision":7,"kind":"dispute"}|}
let action = Yojson.Safe.from_string payload
let initial () = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()

let read id ?(worker=instance_id) ?(input=action) state result =
  let receipt : Action.receipt = {instance_id;incarnation=worker;request_id=id;
    requester="operator";executor=None;input_sha256="";action=input;state;result;detail=None} in
  Wire_lane_addons.decode_addon_action_receipt ~instance_id ~request_id:id (Action.to_json receipt)
  |> Result.map_error (fun reason -> Msg.Decode_error reason)

module Slash = Masc_tui_keymap.Slash
let slash m text = match Slash.parse text with
  | Ok parsed -> Update.execute_slash ~now m parsed
  | Error _ -> Alcotest.fail "expected a valid slash command"
let missing = Error (Msg.Http_error {status=400;body="";api_error=None})

let run = "/addon act " ^ instance_id ^ " " ^ payload
let worker = { (decode ~name:"test" (`Assoc [])) with instance_id }

let refresh (m : Model.t) instances =
  let empty = Wire_lane_addons.decode_lane_addons (`Assoc ["instances",`List []]) |> ok in
  Update.step ~now m (Msg.Http_reply {epoch=m.epoch;reply=Msg.Reply_lane_addons (Ok {empty with instances})})

let submit_form (model : Model.t) form key payload =
  let opened, _ = Nav_forms.open_inline_modal model form in
  let modal = Option.get opened.inline_modal in
  let fields = List.map (fun (field : Model.modal_form_field) ->
    if String.equal field.key key then {field with value=payload} else field) modal.fields in
  Update_nav_submit.submit_inline_modal ~now {opened with inline_modal=Some {modal with fields}}

let late_refusal () =
  let sending, commands = slash (initial ()) run in
  let id, first = post commands in
  let second, commands = slash sending ("/addon act " ^ instance_id ^ {| {"kind":"another"}|}) in
  let other, visit = post commands in
  let retired = reply second id first `Post missing in
  Alcotest.(check bool) "the first refusal retires only its own request" true
    (match retired.runtime.addon_pending_actions, retired.runtime.addon_action_visit with
     | [item], Some (current, Submit_action) -> item.request = other && current = visit
     | _ -> false);
  let _, commands = slash retired run in
  Alcotest.(check bool) "an explicitly refused action can start again" true (fst (post commands) <> id);
  let checking, commands = slash sending run in
  let recovering, commands = step checking id (lookup id commands) `Lookup missing in
  let same, retry = post commands in
  Alcotest.(check string) "recovery keeps the request id" id same;
  let unresolved = reply recovering id retry `Post missing in
  let still_unresolved = reply unresolved id first `Post missing in
  let _, commands = slash still_unresolved run in
  ignore (lookup id commands)

let refusal_during_repeat () =
  let sending, commands = slash (initial ()) run in
  let id, first = post commands in
  let menu = Nav.Addon_invoke_action {instance_id; action_selector=Nav.Json_action} in
  let checking, commands = submit_form sending menu "addon_action_payload" payload in
  let visit = lookup id commands in
  let refused = reply checking id first `Post missing in
  let editor = Option.get refused.inline_modal in
  Alcotest.(check bool) "the refusal settles the repeat and reopens its editor" true
    (not editor.submitting && Option.is_some editor.error &&
     refused.runtime.addon_action_visit = None && refused.runtime.addon_pending_actions = []);
  let late, commands = step refused id visit `Lookup (Error (Msg.Transport (Health.Other_io "late read"))) in
  Alcotest.(check bool) "the stale lookup cannot consume the draft or replace the refusal" true
    (commands = [] && late.inline_modal == refused.inline_modal && late.toast == refused.toast);
  let _, commands = Update_nav_submit.submit_inline_modal ~now late in
  let next, _ = post commands in
  Alcotest.(check bool) "the next deliberate submission sends the original input under a fresh id" true
    (next <> id && match commands with
     | [Cmd.Http_post {req=Cmd.Post_lane_addon_action {action=sent;_};_}] -> sent = ok (Action.canonical action)
     | _ -> false)

let terminal_reply_and_failed_lookup () =
  let sending, commands = slash (initial ()) run in
  let id, first = post commands in
  let menu = Nav.Addon_invoke_action {instance_id; action_selector=Nav.Json_action} in
  let checking, commands = submit_form sending menu "addon_action_payload" payload in
  let visit = lookup id commands in
  let lost = Error (Msg.Transport (Health.Other_io "check unavailable")) in
  let failed = reply checking id visit `Lookup lost in
  let draft = Option.get failed.inline_modal in
  Alcotest.(check bool) "only the failed read on this draft awaits correction" true
    (not draft.submitting && draft.addon_check_failed_for = Some (instance_id, id));
  let refused = reply failed id first `Post missing in
  let editor = Option.get refused.inline_modal in
  Alcotest.(check bool) "a later refusal replaces that notice without losing the input" true
    (Option.is_none editor.addon_check_failed_for && Option.is_some editor.error &&
     editor.fields = draft.fields && refused.runtime.addon_pending_actions = []);
  let _, commands = Update_nav_submit.submit_inline_modal ~now refused in
  Alcotest.(check bool) "the editor is ready for a fresh request" true (fst (post commands) <> id);
  let confirmed = read id Confirmed (Some (`Assoc ["exported", `Bool true])) in
  let accept model =
    let accepted, commands = step model id first `Post confirmed in
    Alcotest.(check bool) "settling a prior action cannot issue a new one" true
      (List.for_all (function Cmd.Http_get _ -> true | _ -> false) commands);
    accepted in
  List.iter (fun model ->
    let accepted = accept model in
    let receipt = Option.get (Observed.to_option accepted.runtime.addon_last_action_receipt) in
    Alcotest.(check bool) "the confirmed result closes only the matching unedited draft" true
      (receipt.request_id = id && receipt.state = Confirmed && Option.is_none accepted.inline_modal &&
       accepted.runtime.addon_pending_actions = [] && accepted.runtime.addon_action_visit = None);
    let late, commands = step accepted id visit `Lookup lost in
    Alcotest.(check bool) "the failed read cannot displace a confirmed receipt" true
      (commands = [] && late.toast == accepted.toast && Option.is_none late.inline_modal))
    [checking; failed];
  let other = {|{"kind":"another"}|} in
  let changed = Modal_form.modal_update_active_field (Fun.const other) draft in
  let edited = {failed with inline_modal=Some changed} in
  let closed = {failed with inline_modal=None} in
  let reopened, _ = Nav_forms.open_inline_modal closed menu in
  let notify (model : Model.t) (result, level) =
    let after, commands = step model id first `Post result in
    Alcotest.(check bool) "a checked action reports its outcome without touching the current editor" true
      (after.inline_modal == model.inline_modal && after.runtime.addon_action_visit = None &&
       after.runtime.addon_pending_actions = [] && after.toast != model.toast &&
       Option.exists (fun (notice : Model.toast) -> notice.level = level) after.toast &&
       not (List.exists (function Cmd.Http_post _ -> true | _ -> false) commands));
    if level = Model.Toast_success then
      let receipt = Option.get (Observed.to_option after.runtime.addon_last_action_receipt) in
      Alcotest.(check bool) "the completion remains available after the notification" true
        (receipt.request_id = id && receipt.state = Confirmed)
  in
  List.iter (fun model -> List.iter (notify model)
    [confirmed, Model.Toast_success; missing, Model.Toast_error;
     read id Failed_before_effect None, Model.Toast_error]) [edited; closed; reopened];
  let checking, commands = slash sending run in
  let failed_check = reply checking id (lookup id commands) `Lookup lost in
  notify failed_check (confirmed, Model.Toast_success);
  let checking_other, commands = slash closed ("/addon status " ^ instance_id ^ " another-id") in
  let owner = lookup "another-id" commands in
  let reported = accept checking_other in
  Alcotest.(check bool) "the newer manual read retains its notification" true
    (reported.runtime.addon_action_visit =
       Some (owner, Check_action { worker = instance_id; request = "another-id" }) &&
     reported.toast == checking_other.toast &&
     Option.is_none (Observed.to_option reported.runtime.addon_last_action_receipt));
  let stopped, _ = slash closed ("/addon forget " ^ instance_id ^ " " ^ id ^ " --allow-duplicate") in
  let discarded = accept stopped in
  Alcotest.(check bool) "forget also releases the notification" true
    (stopped.runtime.addon_action_visit = None && discarded.toast == stopped.toast &&
     Option.is_none (Observed.to_option discarded.runtime.addon_last_action_receipt));
  let next, commands = Update_nav_submit.submit_inline_modal ~now edited in
  let other_id, owner = post commands in
  let after = accept next in
  Alcotest.(check bool) "a newer submission owns its form and notification" true
    (after.inline_modal == next.inline_modal && after.toast == next.toast &&
     after.runtime.addon_action_visit = Some (owner, Submit_action) &&
     match after.runtime.addon_pending_actions with
     | [item] -> item.request = other_id
     | _ -> false);
  List.iter (fun result ->
    let after = reply edited id first `Post result in
    Alcotest.(check bool) "a new edit cannot be consumed or marked refused by the old reply" true
      (Option.is_none changed.addon_check_failed_for && after.inline_modal == edited.inline_modal);
    let _, commands = Update_nav_submit.submit_inline_modal ~now after in
    Alcotest.(check bool) "the edited input is posted only when submitted" true
      (match commands with
       | [Cmd.Http_post {req=Cmd.Post_lane_addon_action {action=sent;_};_}] -> sent = Yojson.Safe.from_string other
       | _ -> false)) [missing; confirmed]

let refresh_after_failed_lookup () =
  let sending, commands = slash (initial ()) run in
  let id, first = post commands in
  let ack model = reply model id first `Post (read id Queued None) in
  let lost = Error (Msg.Transport (Health.Other_io "temporary read failure")) in
  let missed model =
    let menu = Nav.Addon_invoke_action {instance_id; action_selector=Nav.Json_action} in
    let checking, commands = submit_form model menu "addon_action_payload" payload in
    reply checking id (lookup id commands) `Lookup lost in
  let automatic model result =
    let refreshed, commands = refresh model [worker] in
    let number = lookup id commands in
    Alcotest.(check int) "a rack read" Runtime_state.action_refresh_id number;
    let after, follow = step refreshed id number `Lookup result in
    Alcotest.(check bool) "the read cannot resume the failed submission" true (follow = []);
    after in
  let confirmed = read id Confirmed (Some (`Assoc ["exported", `Bool true])) in
  List.iter (fun waiting ->
    let live = automatic (automatic waiting lost) (read id Running None) in
    let draft = Option.get live.inline_modal in
    let changed = Modal_form.modal_update_active_field (Fun.const "{}") draft in
    let edited = {live with inline_modal=Some changed} in
    let closed = {live with inline_modal=None} in
    List.iter (fun (model : Model.t) ->
      let after = automatic model confirmed in
      let receipt = Option.get (Observed.to_option after.runtime.addon_last_action_receipt) in
      Alcotest.(check bool) "a late receipt resolves a missed check while keeping the draft" true
        (receipt.request_id = id && receipt.state = Confirmed &&
         after.runtime.addon_pending_actions = [] && after.runtime.addon_action_visit = None &&
         Option.exists (fun (t : Model.toast) -> t.level = Model.Toast_success) after.toast &&
         match model.inline_modal, after.inline_modal with
         | None, None -> true
         | Some before, Some kept ->
             kept.fields = before.fields && not kept.submitting && kept.error = None &&
             kept.addon_check_failed_for = None
         | _ -> false);
      let repeated, commands = step after id Runtime_state.action_refresh_id `Lookup confirmed in
      Alcotest.(check bool) "the same completion is not announced twice" true
        (commands = [] && repeated.toast == after.toast))
      [live; edited; closed];
    let unknown = automatic closed (read id Outcome_unknown None) in
    Alcotest.(check bool) "the uncertain result is announced and stays tracked" true
      (Option.exists (fun (t : Model.toast) -> t.level = Model.Toast_warning) unknown.toast &&
       match unknown.runtime.addon_pending_actions with
       | [{ progress = Uncertain_result; _ }] -> true
       | _ -> false);
    let _, commands = slash unknown run in
    ignore (lookup id commands))
    [missed (ack sending); ack (missed sending)]

let concurrent_status () =
  let sending, commands = slash (initial ()) run in
  let id, first = post commands in
  let queued = reply sending id first `Post (read id Queued None) in
  let polling, commands = refresh queued [worker] in
  let automatic = lookup id commands in
  let checking, commands = slash polling ("/addon status " ^ instance_id ^ " " ^ id) in
  let manual = lookup id commands in
  let lost = Error (Msg.Transport (Health.Other_io "status unavailable")) in
  let confirmed = read id Confirmed (Some (`Assoc ["exported", `Bool true])) in
  let receive model number answer =
    let next, commands = step model id number `Lookup answer in
    Alcotest.(check bool) "neither read starts an action" true (commands = []);
    next in
  let progress = receive checking automatic (read id Running None) in
  let mismatched = receive progress automatic (read id ~input:(`Assoc []) Confirmed (Some (`Assoc []))) in
  Alcotest.(check bool) "progress and unrelated input cannot answer the manual request" true
    (mismatched.runtime.addon_action_visit = checking.runtime.addon_action_visit &&
     List.length mismatched.runtime.addon_pending_actions = 1);
  let settled = receive checking automatic confirmed in
  let late_error error =
    let after = receive settled manual error in
    Alcotest.(check bool) "a failed manual read stays in history alongside the confirmation" true
      (after.toast == settled.toast && Option.is_some after.toast &&
       Incidents.count after.incidents = Incidents.count settled.incidents + 1 &&
       match after.incidents.entries with
       | { source = Health.Source_runtime "addons"; status = Health.Resolved; _ } :: _ -> true
       | _ -> false);
    let quiet = receive after automatic error in
    Alcotest.(check bool) "a stale refresh cannot duplicate a manual incident" true
      (Incidents.count quiet.incidents = Incidents.count after.incidents && quiet.toast == settled.toast);
    quiet in
  let unavailable = Error (Msg.Http_error {status=503;body="";api_error=None}) in
  List.iter (fun (model : Model.t) ->
    let receipt = Option.get (Observed.to_option model.runtime.addon_last_action_receipt) in
    Alcotest.(check bool) "the matching completion wins in either order" true
      (receipt.request_id = id && receipt.state = Confirmed &&
       model.runtime.addon_pending_actions = [] && model.runtime.addon_action_visit = None &&
       Option.exists (fun (t : Model.toast) -> t.level = Model.Toast_success) model.toast))
    [late_error lost; late_error unavailable; receive (receive checking manual lost) automatic confirmed;
     receive mismatched manual confirmed];
  let forget_during_read model number =
    let forgotten, _ = slash model ("/addon forget " ^ instance_id ^ " " ^ id ^ " --allow-duplicate") in
    let stale = receive forgotten number confirmed in
    Alcotest.(check bool) "forget releases the read and prevents a follow-up submission" true
      (stale.runtime.addon_action_visit = None && stale.toast == forgotten.toast) in
  forget_during_read checking manual;
  let repeating, commands = slash queued run in
  forget_during_read repeating (lookup id commands);
  let expired = Error (Msg.Http_error {status=401;body="";api_error=None}) in
  let signed_out, _ = step settled id manual `Lookup expired in
  Alcotest.(check bool) "an obsolete lookup still reports a revoked session" false
    (Rbac.is_authenticated signed_out.auth_session);
  let mismatch = Error (Msg.Workspace_mismatch { expected_instance=Some "before";
    observed_instance=Some "after"; observed_workspace_sha256=None; message="changed" }) in
  let _, commands = step settled id automatic `Lookup mismatch in
  Alcotest.(check bool) "an obsolete refresh can still require a workspace handshake" true
    (List.exists (function Cmd.Http_get { req=Cmd.Get_health; _ } -> true | _ -> false) commands)

let retired_worker () =
  let sending, commands = slash (initial ()) run in
  let id, first = post commands in
  let acknowledged = reply sending id first `Post (read id Queued None) in
  let tracked (m : Model.t) = Runtime_addons_store.unlisted_actions ~session:m.auth_session m.runtime in
  let retiring = { worker with runtime_presence = Addon_retained } in
  let replacement = { worker with instance_id = "replacement" } in
  List.iter (fun instances ->
    let model, commands = refresh acknowledged instances in
    Alcotest.(check bool) "no automatic lookup or resubmission for a retired worker" true (commands = []);
    Alcotest.(check bool) "manual recovery retains the original coordinates" true
      (match tracked model with
       | [item] -> item.worker = instance_id && item.request = id
       | _ -> false);
    Alcotest.(check bool) "pending requests stay private while reauthenticating" true
      (tracked {model with auth_session=Rbac.Probing_health} = []);
    let manual, commands = slash model ("/addon status " ^ instance_id ^ " " ^ id) in
    let missed = reply manual id (lookup id commands) `Lookup missing in
    let _, commands = refresh missed [worker] in
    ignore (lookup id commands);
    let stopped, commands = slash missed ("/addon forget " ^ instance_id ^ " " ^ id ^ " --allow-duplicate") in
    Alcotest.(check bool) "forgetting stops tracking without a remote operation" true
      (tracked stopped = [] && stopped.runtime.addon_pending_actions = [] && commands = []))
    [[]; [retiring; replacement]; [replacement]]

let receipt_recovery () =
  let menu = Nav.Addon_invoke_action {instance_id; action_selector=Nav.Json_action} in
  let command = Nav.Addon_act_form {instance_id;expected_incarnation=instance_id} in
  let sending, commands = submit_form (initial ()) menu "addon_action_payload" payload in
  let id, first = post commands in
  let read = read id in
  let lost = reply sending id first `Post (Error (Msg.Transport (Health.Other_io "lost"))) in
  Alcotest.(check bool) "lost response keeps the entered action"
    true (Option.exists (fun (m : Model.inline_modal_state) ->
      not m.submitting && List.exists (fun (f : Model.modal_form_field) -> f.value=payload) m.fields) lost.inline_modal);
  let checking, commands = submit_form lost command "action" {|{"kind":"dispute","revision":7.0}|} in
  let second = lookup id commands in
  let late = reply checking id first `Post (read Queued None) in
  Alcotest.(check bool) "late post cannot close the other form" true
    (Option.exists (fun (m : Model.inline_modal_state) -> m.submitting && m.submission_id=second) late.inline_modal);
  let success = Some (`Assoc ["disputed",`Bool true]) in
  let acknowledged = reply sending id first `Post (read Queued None) in
  let refreshed, reads = refresh acknowledged [worker] in
  let background = lookup id reads in
  let done_, commands = step refreshed id background `Lookup (read Confirmed success) in
  Alcotest.(check bool) "an observation refresh removes settled actions without execution"
    true (done_.runtime.addon_pending_actions = [] && commands = []);
  let still_checking, _ = step checking id background `Lookup (read Confirmed success) in
  Alcotest.(check bool) "a background reply cannot consume the explicit repeat"
    true (List.length still_checking.runtime.addon_pending_actions = 1);
  let rejected = reply late id second `Lookup (read ~input:(`Assoc []) Confirmed success) in
  let again model =
    let m, commands = Update_nav_submit.submit_inline_modal ~now model in
    m, lookup id commands in
  let verifying, third = again rejected in
  let running = reply verifying id third `Lookup (read Running None) in
  Alcotest.(check bool) "a repeat does not masquerade as a new accepted action" true
    (Option.exists (fun (modal : Model.inline_modal_state) -> not modal.submitting) running.inline_modal);
  let repeat, fourth = again running in
  let _, commands = step repeat id fourth `Lookup (read Confirmed success) in
  Alcotest.(check bool) "a repeat after an acknowledged action completes posts a fresh request" true
    (fst (post commands) <> id);
  let _, commands = step { repeat with inline_modal = None } id fourth `Lookup (read Confirmed success) in
  Alcotest.(check bool) "closing the form cancels the continuation" true (commands = []);
  let _, commands = step checking id second `Lookup missing in
  Alcotest.(check string) "the host decides admission under the same id when the first reply was lost"
    id (fst (post commands));
  let completed, commands = step checking id second `Lookup (read Confirmed success) in
  Alcotest.(check bool) "recovering the lost result never resubmits" true (commands = []);
  Alcotest.(check bool) "verified result closes the submitting form" true (Option.is_none completed.inline_modal);
  let receipt = Option.get (Observed.to_option completed.runtime.addon_last_action_receipt) in
  Alcotest.(check bool) "the first action's result remains available" true
    (receipt.request_id=id && receipt.state=Confirmed && receipt.result_json=success);
  let _, commands = submit_form completed menu "addon_action_payload" payload in
  Alcotest.(check bool) "after completion a deliberate new action gets its own id" true (fst (post commands) <> id);
  let status, commands = slash { lost with inline_modal=None } ("/addon status " ^ instance_id ^ " " ^ id) in
  let check_id = lookup id commands in
  let _, commands = step status id check_id `Lookup missing in
  let writes = List.exists (function Cmd.Http_post {req=Cmd.Post_lane_addon_action _;_} -> true | _ -> false) in
  Alcotest.(check bool) "a plain status lookup cannot retry admission" false (writes commands);
  let unknown = reply verifying id third `Lookup (read Outcome_unknown None) in
  let next, lookup_id = again unknown in
  let missing_result, commands = step next id lookup_id `Lookup missing in
  Alcotest.(check bool) "a missing receipt cannot replay an unknown outcome" false (writes commands);
  let forget = "/addon forget " ^ instance_id ^ " " ^ id in
  Alcotest.(check bool) "duplicate risk requires explicit acknowledgement" true (Result.is_error (Slash.parse forget));
  let forgotten, commands = slash {missing_result with inline_modal=None} (forget ^ " --allow-duplicate") in
  Alcotest.(check bool) "stopping local tracking has no remote effects" true (commands = []);
  let _, commands = slash forgotten ("/addon act " ^ instance_id ^ " " ^ payload) in
  Alcotest.(check bool) "the operator may now start a new action" true (fst (post commands) <> id);
  Alcotest.(check bool) "a retired worker cannot settle this action" true
    (Result.is_error (read ~worker:"other" Confirmed success));
  Alcotest.(check bool) "confirmation needs its result" true (Result.is_error (read Confirmed None));
  let refused = reply sending id first `Post (read Failed_before_effect None) in
  let _, commands = Update_nav_submit.submit_inline_modal ~now refused in
  Alcotest.(check bool) "a pre-effect failure keeps the editor and permits a fresh attempt" true
    (fst (post commands) <> id)

let () = Alcotest.run "Lane action forms" ["submit", [
  Alcotest.test_case "Manual status and rack refresh share the confirmed result" `Quick concurrent_status;
  Alcotest.test_case "A refresh reports the result of a missed check" `Quick refresh_after_failed_lookup;
  Alcotest.test_case "Final result and failed check in either order" `Quick terminal_reply_and_failed_lookup;
  Alcotest.test_case "First refusal settles an in-flight repeat" `Quick refusal_during_repeat;
  Alcotest.test_case "Late refusal and overlapping recovery" `Quick late_refusal;
  Alcotest.test_case "Manual recovery outside the current worker list" `Quick retired_worker;
  Alcotest.test_case "One receipt across menu and command, failure and re-entry" `Quick receipt_recovery;
  Alcotest.test_case "Camera revision and default action" `Quick camera;
  Alcotest.test_case "Table command and cable schema" `Quick table;
  Alcotest.test_case "No, unreadable and raw schemas" `Quick unlisted;
]]
