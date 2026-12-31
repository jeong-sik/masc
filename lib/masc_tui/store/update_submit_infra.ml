open Result.Syntax
module Form = Update_submit_form

let add_repository form =
  Form.post_numbered form (fun modal_submission_id ->
    Cmd.Post_repo_add
       {
         modal_submission_id;
         url = Form.text form "url";
         branch = Form.optional_text form "branch";
       })

(* Closes the form on the right panel, which shows what [req] reads. *)
let read_into_right_panel (form : Form.t) infra req =
  let nav =
    { form.m.nav with overlay = None; filter_focused = false; pane_index = 1 }
  in
  Ok
    ( { form.m with nav; infra; inline_modal = None }
    , [ Cmd.Http_get { epoch = form.m.epoch; req } ] )

let open_file (form : Form.t) =
  let query = Form.text form "query" in
  let path =
    match Infra_lists.code_fuzzy_matches ~query form.m with
    | first :: _ -> first
    | [] -> query
  in
  let infra =
    form.m.infra
    |> Infra_store.set_code_active_file (Some path)
    |> Infra_store.set_code_right_mode Infra_store.Code_file
  in
  read_into_right_panel form infra
    (Cmd.Get_workspace_file { scope = form.m.infra.code.scope; path })

let search_code (form : Form.t) =
  let query = Form.text form "query" in
  let bytes = String.length query in
  let* () =
    Form.require
      (bytes >= 2 && bytes <= 200)
      "Query must be between 2 and 200 bytes"
  in
  let infra = Infra_store.begin_workspace_search ~query form.m.infra in
  read_into_right_panel form infra
    (Cmd.Get_workspace_search
       { scope = infra.code.scope; query; generation = infra.search_generation })
