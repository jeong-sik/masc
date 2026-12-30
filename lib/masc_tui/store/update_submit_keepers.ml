open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

let create_group form =
  let group = Keeper_group_form.creation ~raw_text:(Form.raw_text form) in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_keeper_group_create { modal_submission_id; group })

let path_and_root (ws : Wire_common.expected_workspace) =
  (ws.base_path, ws.masc_root)

let name_typed form ~key ~keeper ~before =
  Form.require
    (String.equal (Form.text form key) keeper)
    (Printf.sprintf "Type exact keeper name '%s' to confirm %s" keeper before)

let change_lifecycle (form : Form.t) ~keeper =
  let confirmed ~before op =
    let* () = name_typed form ~key:"confirm_keeper" ~keeper ~before in
    Ok (op, form.m)
  in
  let* op, m =
    match String.lowercase_ascii (Form.text form "lifecycle_action") with
    | "boot" -> Ok (Wire_keeper_lifecycle.Keeper_boot, form.m)
    | "pause" -> Ok (Wire_keeper_lifecycle.Keeper_pause, form.m)
    | "resume" ->
        let operator_operation_id, m =
          Resume_ops.get_or_create_resume_op_id ~keeper form.m
        in
        Ok (Wire_keeper_lifecycle.Keeper_resume { operator_operation_id }, m)
    | "shutdown" as before ->
        confirmed ~before Wire_keeper_lifecycle.Keeper_shutdown
    | "reset" as before -> confirmed ~before Wire_keeper_lifecycle.Keeper_reset
    | _ ->
        Error "Action must be one of: boot, pause, resume, shutdown, reset"
  in
  let req_seq, m = Model.next_keeper_lifecycle_seq m in
  Form.post_numbered { form with m } (fun modal_submission_id ->
      Cmd.Post_keeper_lifecycle
        {
          keeper;
          op;
          expected_workspace =
            Option.map path_and_root (Model.expected_workspace_of m);
          req_seq;
          modal_submission_id = Some modal_submission_id;
        })

let purge form ~keeper =
  let* () =
    name_typed form ~key:"confirm_purge_keeper" ~keeper
      ~before:"permanent purge"
  in
  let* expected_workspace =
    Form.expected_workspace form ~before:"purging a keeper"
  in
  Form.post_numbered form (fun submission_id ->
      Cmd.Post_keeper_purge
        { keeper; expected_workspace = path_and_root expected_workspace; submission_id })

let control form ~keeper action =
  let before =
    match action with
    | Nav.Keeper_act_shutdown -> "shutdown"
    | Nav.Keeper_act_reset -> "reset"
    | Nav.Keeper_act_apply_purge -> "purging its checkpoints"
    | Nav.Keeper_act_delete_history -> "deleting its history"
  in
  let* () = name_typed form ~key:"confirm" ~keeper ~before in
  let lifecycle action =
    Form.post form
      (Cmd.Post_keeper_control_lifecycle
         { keeper; action; expected_workspace = None })
  in
  match action with
  | Nav.Keeper_act_shutdown -> lifecycle `Shutdown
  | Nav.Keeper_act_reset -> lifecycle `Reset
  | Nav.Keeper_act_apply_purge ->
      Form.post form
        (Cmd.Post_keeper_checkpoints { keeper; action = `Apply_purge })
  | Nav.Keeper_act_delete_history ->
      let snapshot_ids =
        String.split_on_char ',' (Form.text form "snapshot_ids")
        |> List.map String.trim
        |> List.filter (fun id -> not (String.equal id ""))
      in
      let* () =
        Form.require
          (not (List.is_empty snapshot_ids))
          "At least one snapshot_id is required"
      in
      Form.post form
        (Cmd.Post_keeper_checkpoints
           { keeper; action = `Delete_history snapshot_ids })

let clear_conversation form ~keeper =
  let* () = name_typed form ~key:"confirm" ~keeper ~before:"clearing its conversation" in
  let* preserve_system_prompt =
    String.lowercase_ascii (Form.text form "preserve_system_prompt")
    |> bool_of_string_opt
    |> Option.to_result
         ~none:"preserve_system_prompt must be 'true' or 'false'"
  in
  Form.post form
    (Cmd.Post_keeper_clear
       { keeper; reason = Form.text form "reason"; preserve_system_prompt })

let write_operator_note (form : Form.t) ~keeper =
  let text = Form.text form "text" in
  let max_bytes = Wire_keeper_control.operator_note_max_bytes in
  let* () =
    Form.require
      (String.length text <= max_bytes)
      (Printf.sprintf "The words exceed the server's limit of %d bytes" max_bytes)
  in
  let modal_submission_id, m =
    Model.modal_mark_submitting_with_id form.modal form.m
  in
  Ok
    (Work_decisions.post_keeper_operator_note ~keeper ~text
       ~modal_submission_id:(Some modal_submission_id) m)

let save_github_token form ~keeper =
  (* The token is never put into the notice or the log. *)
  Form.close_and_post form
    (Say.make
       ~ko:("GitHub PAT 저장 요청 전송 중: " ^ keeper)
       ~en:("Submitting masked GitHub PAT for " ^ keeper))
    (Cmd.Post_github_token
       {
         keeper;
         token = Form.text form "token";
         hostname = Form.optional_text form "hostname";
       })
