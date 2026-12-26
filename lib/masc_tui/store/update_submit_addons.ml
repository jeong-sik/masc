open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

let attach (form : Form.t) =
  let manifest_path = Form.text form "addon_manifest_path" in
  let* expected_execution_revision =
    match form.modal.addon_preview_at_open with
    | None -> Ok None
    | Some preview when String.equal preview.manifest_path manifest_path ->
        Ok (Some preview.execution_revision)
    | Some _ -> Error "The manifest path changed. Preview the other package before attaching."
  in
  let* binding =
    Form.json_object form "addon_binding_json" ~called:"binding"
  in
  Form.post form
    (Cmd.Post_lane_addon_attach
       {
         manifest_path;
         expected_execution_revision;
         run_id = Form.text form "addon_run_id";
         binding = `Assoc binding;
         from_modal = true;
       })

let detach form ~instance_id =
  let* () =
    Form.require
      (String.equal (Form.text form "confirm_addon_detach") instance_id)
      (Printf.sprintf "Type exact instance ID '%s' to confirm" instance_id)
  in
  Form.post form (Cmd.Post_lane_addon_detach { instance_id })

(* The name chosen in the form goes in unless the payload names an action. *)
let invoke_action (form : Form.t) ~instance_id =
  let* payload =
    Form.json_object form "addon_action_payload" ~called:"action payload"
  in
  let action =
    match Form.optional_text form "addon_action_name" with
    | Some name when not (List.mem_assoc "action" payload) ->
        ("action", `String name) :: payload
    | Some _ | None -> payload
  in
  Form.post form
    (Cmd.Post_lane_addon_action
       {
         instance_id;
         expected_incarnation = instance_id;
         request_id =
           Printf.sprintf "tui-addon-act-%Ld" (Clock.Mono.to_ns form.now);
         action = `Assoc action;
       })

let act (form : Form.t) ~instance_id ~expected_incarnation =
  let* action = Form.json_object form "action" ~called:"action" in
  let runtime, request_id =
    Runtime_addons_store.next_addon_request_id form.m.runtime
  in
  Form.post
    { form with m = { form.m with runtime } }
    (Cmd.Post_lane_addon_act
       {
         instance_id;
         expected_incarnation;
         request_id;
         action = `Assoc action;
       })

let save_declaration form ~file_name ~mode ~expected_source_revision =
  let file_name =
    match mode with
    | `Save -> file_name
    | `Create -> Form.text form "file_name"
  in
  let* () =
    Form.require
      (Filename.check_suffix file_name ".toml")
      "file_name must end with .toml"
  in
  let* expected_source_revision =
    match (mode, expected_source_revision) with
    | `Create, (Some _ | None) -> Ok None
    | `Save, Some revision when Wire_common.is_lowercase_sha256_hex revision ->
        Ok (Some revision)
    | `Save, (Some _ | None) ->
        Error
          "Save requires a valid 64-hex expected_source_revision (reload \
           declaration)"
  in
  Form.post form
    (Cmd.Post_lane_addon_declaration_save
       {
         mode;
         file_name;
         source_text = Form.raw_text form "source_text";
         expected_source_revision;
       })

(* A scroll takes a distance and no element, every other action the reverse. A
   fill may clear the field, so its text is sent when blank too. *)
let interact_with_browser form ~client_id ~tab_id ~expected_url =
  let action = String.lowercase_ascii (Form.text form "action") in
  let* distance =
    match Form.optional_text form "y" with
    | None -> Ok None
    | Some typed ->
        int_of_string_opt typed
        |> Option.to_result ~none:"y must be an integer"
        |> Result.map Option.some
  in
  let selector, y =
    if String.equal action "scroll" then (None, distance)
    else (Form.optional_text form "selector", None)
  in
  let typed = Form.raw_text form "text" in
  let text =
    if
      String.equal action "fill" || not (String.equal (String.trim typed) "")
    then Some typed
    else None
  in
  Form.post form
    (Cmd.Post_browser_interact
       {
         client_id;
         tab_id;
         expected_url;
         action;
         selector;
         text;
         x = None;
         y;
       })
