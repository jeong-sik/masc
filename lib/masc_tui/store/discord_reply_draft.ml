open Masc_tui_core
open Masc_tui_protocol

(* The target and workspace of a reply form that names the workspace in view. *)
let discord_reply_form (m : Model.t) kind =
  match Model.expected_workspace_of m, Discord_reply_store.target_of_form kind with
  | Some current_workspace, Some (target, workspace) when current_workspace = workspace ->
      Some (target, workspace)
  | Some _, (Some _ | None) | None, (Some _ | None) -> None

let discord_reply_attempt (m : Model.t) kind =
  Option.bind (discord_reply_form m kind) (fun (target, workspace) ->
      Discord_reply_store.find ~epoch:m.epoch ~workspace target m.discord_replies)

let discord_reply_files (m : Model.t) kind =
  match discord_reply_form m kind with
  | Some (target, workspace) ->
      Discord_reply_store.files ~epoch:m.epoch ~workspace target
        m.discord_replies
  | None -> []

let discord_reply_fields_holding body fields =
  List.map
    (fun (f : Model.modal_form_field) ->
      match Discord_reply_store.field_of_key f.key with
      | Some Discord_reply_store.Content ->
          { f with value = Wire_discord_reply.body_content body }
      | Some Discord_reply_store.Delivery ->
          { f with
            value =
              Discord_reply_store.delivery_value
                (Wire_discord_reply.body_delivery body)
          }
      | None -> f)
    fields

let discord_reply_unknown_delivery =
  let allowed = String.concat " | " Discord_reply_store.delivery_values in
  Say.make
    ~ko:("첨부 보내기 방식은 " ^ allowed ^ " 중 하나입니다")
    ~en:("Send attachments as one of " ^ allowed)

let discord_reply_fields attempt (modal : Model.inline_modal_state) =
  if not (Discord_reply_store.can_compose attempt) then []
  else
    match Discord_reply_store.refused_body attempt with
    | None -> modal.fields
    | Some body -> discord_reply_fields_holding body modal.fields

(* A path pasted on the reply form and a pasted clipboard image upload through
   the composer's own commands. The file is on the form before its upload
   starts, so the reply waits for it. *)
let attach_to_discord_reply ~now (m : Model.t) (modal : Model.inline_modal_state)
    ~name ~upload =
  Notice.if_allowed ~now Rbac.Workspace_write m (fun m ->
    let started =
      Option.bind (discord_reply_form m modal.kind) (fun (target, workspace) ->
          Discord_reply_store.begin_upload ~epoch:m.epoch ~workspace target ~name
            m.discord_replies)
    in
    match started with
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make ~ko:"지금은 이 답장에 파일을 붙일 수 없습니다"
               ~en:"This reply takes no file now")
            m
        , [] )
    | Some (discord_replies, upload_id) ->
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:(Printf.sprintf "첨부 업로드 중: %s…" name)
               ~en:(Printf.sprintf "Uploading attachment: %s…" name))
            { m with
              discord_replies
            ; inline_modal = Some { modal with error = None }
            }
        , [ upload (Cmd.Upload_for_discord_reply { upload_id }) ] ))

(* An upload fills only the form file that waits for it. When no file does, the
   result is dropped. *)
let finish_discord_reply_upload ~upload_id result (m : Model.t) =
  (* The form may have left the screen by any path that clears the modal, not
     only Esc. A result that arrives then belongs to nothing on screen. *)
  match m.inline_modal with
  | None -> (false, m)
  | Some modal -> (
      match discord_reply_form m modal.kind with
      | None -> (false, m)
      | Some _ -> (
          match
            Discord_reply_store.finish_upload ~epoch:m.epoch ~upload_id result
              m.discord_replies
          with
          | None -> (false, m)
          | Some discord_replies ->
              (* A refusal to send that named this upload no longer holds. *)
              let inline_modal = Some { modal with error = None } in
              (true, { m with discord_replies; inline_modal })))

(* Ctrl+D takes one file off the reply form. After the server answered that it
   has no record of the operation, it drops that operation instead. *)
let remove_from_discord_reply ~now (m : Model.t)
    (modal : Model.inline_modal_state) =
  match discord_reply_form m modal.kind with
  | None -> (m, [])
  | Some (target, workspace) -> (
      match
        Discord_reply_store.discard ~epoch:m.epoch ~workspace target
          m.discord_replies
      with
      | Some (discord_replies, body) ->
          let fresh = Modal_form.inline_modal_for modal.kind in
          let modal =
            match body with
            | None -> fresh
            | Some body ->
                { fresh with
                  fields = discord_reply_fields_holding body fresh.fields
                }
          in
          let modal_edit_cursor =
            String.length (Modal_form.modal_active_field_value modal)
          in
          ( { m with
              discord_replies
            ; inline_modal = Some modal
            ; nav = { m.nav with modal_edit_cursor }
            }
          , [] )
      | None -> (
          match
            Discord_reply_store.remove_file ~epoch:m.epoch ~workspace target
              m.discord_replies
          with
          | None ->
              if
                Discord_reply_store.can_resend
                  (discord_reply_attempt m modal.kind)
              then
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:"먼저 Enter로 같은 작업을 다시 보내세요"
                       ~en:"Resend the same operation with Enter first")
                    m
                , [] )
              else (m, [])
          | Some (discord_replies, gone) ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:("첨부 제거됨: " ^ gone.name)
                     ~en:("Removed attachment: " ^ gone.name))
                  { m with
                    discord_replies
                  ; inline_modal = Some { modal with error = None }
                  }
              , [] )))
