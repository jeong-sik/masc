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
  Form.post_numbered form (fun id ->
     Cmd.Post_lane_addon_attach
       {
         manifest_path;
         expected_execution_revision;
         run_id = Form.text form "addon_run_id";
         binding = `Assoc binding;
         submission_id = Some id;
       })

let detach (form : Form.t) ~target =
  let say ko en = Say.resolve form.m.lang (Say.make ~ko ~en) in
  let id = Nav.addon_removal_id target in
  let* () = Form.require (String.equal (Form.text form "confirm_addon_detach") id)
      (say ("확인하려면 " ^ id ^ " 입력") ("Type " ^ id ^ " to confirm.")) in
  let* () = match target with
    | Nav.Detach_worker _ -> Ok ()
    | Nav.Remove_inactive _ ->
        let rt = form.m.runtime in
        let* () = Form.require
            (not (Observed.is_stale rt.lane_addons)
             && Option.exists (fun (selected, _) -> selected = target)
                  (Result.to_option (Addon_inspector_reads.selected_removal rt)))
            (say "설치가 바뀌었습니다. 목록에서 다시 선택하세요."
               "Installation changed. Select it again in the list.") in
        let inspected = match rt.addon_detail, Runtime_addon_rows.target rt with
          | Some (Impact (held, slot)), Some current when Wire_addon_impact.equal_target held current ->
              (match Runtime_addon_detail.display slot with
               | Current _ | Unavailable _ -> true
               | Checking | Not_read | Outdated -> false)
          | (Some (Impact _ | Journal _) | None), _ -> false
        in
        Form.require inspected
          (say "연결을 확인하고 있습니다. 확인이 끝나면 다시 누르세요."
             "Reading the current connections. Confirm once that read finishes.")
  in
  Form.post form (Cmd.Post_lane_addon_detach target)

let action_number modal m =
  match modal with
  | Some modal -> Model.modal_mark_submitting_with_id modal m
  | None -> Model.next_modal_submission_id m

let action_input action = action |> Yojson.Safe.to_string |> Agent_core_sha256.digest_string

let post_action ?modal ~instance_id ~expected_incarnation ~request action (m : Model.t) =
  let submission_id, m = action_number modal m in
  let pending = m.runtime.addon_pending_actions in
  let request_id, addon_pending_actions = match request with
    | `New ->
        let request_id = "tui-addon-" ^ Random_id.uuid_v7 () in
        let item : Runtime_state.pending_action =
          { worker = instance_id; request = request_id; input = action_input action;
            progress = Awaiting_receipt (Some submission_id) } in
        request_id, item :: pending
    | `Recover (item : Runtime_state.pending_action) ->
        let recovery (other : Runtime_state.pending_action) =
          if String.equal other.request item.request && String.equal other.worker item.worker
          then { other with progress = Awaiting_receipt None } else other in
        item.request, List.map recovery pending in
  let runtime = { m.runtime with addon_pending_actions; addon_action_visit = Some (submission_id, Submit_action) } in
  { m with runtime }, [Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_lane_addon_action
    { instance_id; expected_incarnation; request_id; submission_id; action } }]

let submit_action ?modal ~instance_id ~expected_incarnation action (m : Model.t) =
  let* action = Lane_action_wire.canonical action in
  let input = action_input action in
  let same (item : Runtime_state.pending_action) =
    String.equal item.worker instance_id && Agent_core_sha256.equal input item.input in
  match List.find_opt same m.runtime.addon_pending_actions with
  | None -> Ok (post_action ?modal ~instance_id ~expected_incarnation ~request:`New action m)
  | Some previous ->
      let submission_id, m = action_number modal m in
      let intent = Runtime_state.Repeat_action { previous; expected_incarnation; action; from_form = Option.is_some modal } in
      let runtime = { m.runtime with addon_action_visit = Some (submission_id, intent) } in
      Ok ({ m with runtime }, [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_action_status
        { instance_id; request_id = previous.request; submission_id } }])

let submit_from_form (form : Form.t) ~instance_id ~expected_incarnation action =
  submit_action ~modal:form.modal ~instance_id ~expected_incarnation (`Assoc action) form.m

(* The name chosen in the form goes in unless the payload names an action. *)
let invoke_action (form : Form.t) ~instance_id ~action_selector =
  let* payload =
    Form.json_object form "addon_action_payload" ~called:"action payload"
  in
  let options = Nav.addon_action_options action_selector in
  let has_selector = List.exists (fun (_, (choice : Nav.addon_action_choice)) ->
    List.mem_assoc choice.action_field payload) options in
  let* action =
    match Form.optional_text form "addon_action_name" with
    | None -> Ok payload
    | Some _ when has_selector -> Ok payload
    | Some label ->
        (match List.assoc_opt label options with
         | Some { action_field; action_value } -> Ok ((action_field, `String action_value) :: payload)
         | None ->
             Error (Say.resolve form.m.lang
               (Say.make ~ko:"목록에서 명령을 고르거나 비우고 JSON을 입력하세요."
                  ~en:"Choose a listed action or leave it blank to send JSON.")))
  in
  submit_from_form form ~instance_id ~expected_incarnation:instance_id action

let act (form : Form.t) ~instance_id ~expected_incarnation =
  let* action = Form.json_object form "action" ~called:"action" in
  submit_from_form form ~instance_id ~expected_incarnation action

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
  let* source_text =
    Addon_declaration_draft.source_text ~lang:form.m.lang ~fields:form.modal.fields
      ~read:(Form.text form) (Form.raw_text form "source_text")
  in
  Form.post_numbered form (fun submission_id ->
    Cmd.Post_lane_addon_declaration_save
       {
         submission_id;
         mode;
         file_name;
         source_text;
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
  Form.post_numbered form (fun id ->
    Cmd.Post_browser_interact
       {
         modal_submission_id = Some id;
         client_id;
         tab_id;
         expected_url;
         action;
         selector;
         text;
         x = None;
         y;
       })
