open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

let login_input typed =
  let key pressed = Wire_setup_login.Setup_login_key pressed in
  match String.lowercase_ascii typed with
  | "" | "key:enter" -> key Wire_setup_login.Login_key_enter
  | "key:up" -> key Wire_setup_login.Login_key_up
  | "key:down" -> key Wire_setup_login.Login_key_down
  | "key:tab" -> key Wire_setup_login.Login_key_tab
  | "key:eof" -> key Wire_setup_login.Login_key_eof
  | _ -> Wire_setup_login.Setup_login_text typed

let answer_login (form : Form.t) ~login_id =
  let* () =
    Form.require
      (Runtime_accounts_store.is_setup_login ~login_id form.m.runtime)
      "This login is no longer the latest one — start it again"
  in
  let runtime =
    Runtime_accounts_store.mark_setup_login_input_ready false form.m.runtime
  in
  Form.post
    { form with m = { form.m with runtime } }
    (Cmd.Post_setup_login_input
       { login_id; input = login_input (Form.text form "setup_login_input") })

let call_tool (form : Form.t) ~tool_name =
  let tool_name =
    match tool_name with
    | Some name -> name
    | None -> Form.text form "tool_name"
  in
  let* arguments = Form.json_object form "args_json" ~called:"arguments" in
  let runtime, rpc_id = Runtime_mcp_store.next_mcp_rpc_id form.m.runtime in
  let req =
    Cmd.Post_mcp_tools_call
      { rpc_id; tool_name; arguments = `Assoc arguments }
  in
  let runtime =
    {
      runtime with
      (* A new call: the previous call's result is not this one's. *)
      mcp_call_result =
        Observed.reserve
          (Cmd.read_of_post ~epoch:form.m.epoch ~now:form.now req)
          Observed.unreported;
      mcp_call_form = Some (rpc_id, form.modal.kind);
    }
  in
  Form.post { form with m = { form.m with runtime } } req

let skill_kind form =
  match String.lowercase_ascii (Form.text form "kind") with
  | "instruction" -> Ok `Instruction
  | "composition" ->
      Error
        "Only 'instruction' skills are supported (composition skills are \
         retired)"
  | _ -> Error "Kind must be 'instruction'"

let preview_skill (form : Form.t) =
  let written =
    let* () = Form.required_fields_filled form in
    skill_kind form
  in
  (* The preview on the screen was of the text before. *)
  let runtime =
    { form.m.runtime with skill_editor_preview = Observed.absent }
  in
  let m = { form.m with runtime } in
  match written with
  | Error reason ->
      let modal = { form.modal with skill_preview_id = None } in
      Form.refuse { form with modal; m } reason
  | Ok kind ->
      let preview_id, m = Model.next_modal_submission_id m in
      let modal =
        { form.modal with skill_preview_id = Some preview_id; error = None }
      in
      ( { m with inline_modal = Some modal }
        |> Model.with_toast ~now:form.now ~level:Model.Toast_info
             (Say.make ~ko:"스킬 미리보기 검증 중…"
                ~en:"Validating skill preview…")
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req =
                Cmd.Post_skill_editor_preview_new
                  {
                    preview_id;
                    source_id = Form.text form "source_id";
                    package_id = Form.text form "package_id";
                    kind;
                    source_text = Form.raw_text form "source_text";
                  };
            };
        ] )

let create_skill form =
  let* kind = skill_kind form in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_skill_editor_create
        {
          modal_submission_id;
          source_id = Form.text form "source_id";
          package_id = Form.text form "package_id";
          kind;
          source_text = Form.raw_text form "source_text";
        })

(* The skill as it was when the form opened. It is an error once the catalog
   names another source or revision under [reference]. *)
let skill_as_opened (form : Form.t) reference =
  match
    ( form.modal.skill_target_at_open,
      Runtime_skills_store.skill_write_reference ~reference form.m.runtime )
  with
  | Some opened, Some current when Yojson.Safe.equal opened current ->
      Ok opened
  | (Some _ | None), (Some _ | None) ->
      Error
        "Skill source unavailable or changed. Refresh Skills and reopen the \
         form."

let save_skill form ~reference =
  let* reference_json = skill_as_opened form reference in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_skill_editor_save
        {
          modal_submission_id;
          reference;
          reference_json;
          source_text = Form.raw_text form "source_text";
        })

let delete_skill (form : Form.t) ~reference =
  let* () =
    Form.require
      (String.equal (String.uppercase_ascii (Form.text form "confirm")) "DELETE")
      "Type DELETE to confirm skill deletion"
  in
  let* reference_json = skill_as_opened form reference in
  let modal_submission_id, m =
    Model.modal_mark_submitting_with_id form.modal form.m
  in
  Ok
    ( m
    , [
        Cmd.Http_delete
          {
            epoch = m.epoch;
            req =
              Cmd.Delete_skill_editor
                {
                  modal_submission_id;
                  reference;
                  reference_json;
                  confirmed = true;
                };
          };
      ] )

let override_prompt (form : Form.t) =
  let* prompt =
    Option.to_result form.modal.prompt_as_read
      ~none:"The prompt was not read. Refresh Prompts and reopen the form."
  in
  Form.post_numbered form (fun modal_submission_id ->
      Cmd.Post_prompt_override
        {
          modal_submission_id = Some modal_submission_id;
          write =
            Wire_prompts.Save { prompt; value = Form.raw_text form "value" };
        })

let create_preset form =
  Form.post form
    (Cmd.Post_preset_create
       {
         name = Form.text form "name";
         description = Form.text form "description";
       })
