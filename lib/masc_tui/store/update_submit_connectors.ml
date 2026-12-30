open Masc_tui_core
open Masc_tui_protocol
open Result.Syntax
module Form = Update_submit_form

let binding_target (form : Form.t) =
  let id = Form.text form "channel" in
  match Modal_form.connector_form_names_scope form.modal with
  | Some Wire_connectors.Channel_names -> Ok (Wire_connectors.Channel_target id)
  | Some Wire_connectors.Server_names -> Ok (Wire_connectors.Server_target id)
  | Some Wire_connectors.Person_names | None ->
      let kind = Form.text form "kind" in
      if String.equal (String.lowercase_ascii kind) "server" then
        Error
          (Say.make ~ko:"서버 전체 연결은 Discord에서 지원합니다."
             ~en:"Server binding is available for Discord.")
      else
        Error
          (Say.make
             ~ko:
               (Printf.sprintf
                  "대상 종류 \"%s\"을(를) 읽을 수 없습니다. channel 또는 server를 입력하세요" kind)
             ~en:
               (Printf.sprintf
                  "\"%s\" is not a target kind: use channel or server" kind))

let unmentioned_stance form =
  let typed = Form.text form "unmentioned" in
  match String.lowercase_ascii typed with
  | "" -> Ok None
  | "wake" -> Ok (Some Wire_connectors.Unmentioned_wake)
  | "passive" -> Ok (Some Wire_connectors.Unmentioned_passive)
  | "ignore" -> Ok (Some Wire_connectors.Unmentioned_ignore)
  | _ ->
      Error
        (Say.make
           ~ko:
             (Printf.sprintf
                "미호출 메시지 설정 \"%s\"을(를) 읽을 수 없습니다. passive, wake 또는 \
                 ignore를 입력하세요"
                typed)
           ~en:
             (Printf.sprintf
                "\"%s\" is not an unmentioned setting: use passive, wake or \
                 ignore"
                typed))

let bind (form : Form.t) =
  let* target, requested_unmentioned =
    Result.map_error (Say.resolve form.m.lang)
      (let* target = binding_target form in
       let* unmentioned = unmentioned_stance form in
       Ok (target, unmentioned))
  in
  Form.post_numbered form (fun modal_submission_id ->
    Cmd.Post_connector_bind
       {
         modal_submission_id;
         connector = Form.text form "connector";
         target;
         keeper_name = Form.text form "keeper";
         stance =
           {
             Wire_connectors.requested_trigger =
               Form.optional_text form "trigger";
             requested_unmentioned;
           };
       })

let discord_reply_held_back (held : Discord_reply_store.held_back) =
  let file_label = Wire_attachment.format_chip in
  match held with
  | Discord_reply_store.Not_composable ->
      Say.make ~ko:"앞선 답장의 결과를 먼저 확인하세요"
        ~en:"Check the earlier reply first"
  | Discord_reply_store.Upload_running ->
      Say.make ~ko:"업로드 중인 파일이 있어 아직 보낼 수 없습니다"
        ~en:"A file is still uploading"
  | Discord_reply_store.Upload_broken ->
      Say.make ~ko:"업로드에 실패한 파일이 있습니다. [Ctrl+D]로 뺀 뒤 보내세요"
        ~en:"A file failed to upload. Take it off with [Ctrl+D]"
  | Discord_reply_store.Unsendable error -> (
      match error with
      | Wire_discord_reply.Empty_reply ->
          Say.make ~ko:"답장 내용을 입력하세요" ~en:"Enter a reply"
      | Wire_discord_reply.Too_many_files ->
          let limit = Wire_discord_reply.max_files in
          Say.make
            ~ko:(Printf.sprintf "답장 하나에는 파일을 %d개까지 보냅니다" limit)
            ~en:(Printf.sprintf "One reply carries at most %d files" limit)
      | Wire_discord_reply.Repeated_file file ->
          Say.make
            ~ko:("같은 파일이 두 번 들어 있습니다: " ^ file_label file)
            ~en:("The same file is attached twice: " ^ file_label file)
      | Wire_discord_reply.Voice_needs_one_file ->
          Say.make ~ko:"음성 메시지는 음성 파일 1개로 보냅니다"
            ~en:"A voice message takes exactly one sound file"
      | Wire_discord_reply.Voice_carries_no_text ->
          Say.make ~ko:"음성 메시지에는 글을 함께 보낼 수 없습니다"
            ~en:"A voice message carries no text"
      | Wire_discord_reply.Voice_needs_audio file ->
          Say.make
            ~ko:
              ("음성 메시지는 MP3·WAV·OGG·MP4·WebM 음성만 보냅니다: "
              ^ file_label file)
            ~en:
              ("A voice message takes MP3, WAV, OGG, MP4 or WebM audio: "
              ^ file_label file))

let send_reply (form : Form.t) ~workspace (discord_replies, request) =
  let inline_modal =
    Some
      {
        form.modal with
        fields = [];
        active_field = 0;
        submitting = true;
        error = None;
      }
  in
  let nav = { form.m.nav with modal_edit_cursor = 0 } in
  ( { form.m with discord_replies; inline_modal; nav }
  , [
      Cmd.Http_post
        {
          epoch = form.m.epoch;
          req = Cmd.Post_discord_reply { request; workspace };
        };
    ] )

let new_reply (form : Form.t) ~workspace target =
  let field_key = Discord_reply_store.field_key in
  let* delivery =
    Form.text form (field_key Discord_reply_store.Delivery)
    |> Discord_reply_store.delivery_of_value
    |> Option.to_result ~none:Discord_reply_draft.discord_reply_unknown_delivery
  in
  Discord_reply_store.compose ~epoch:form.m.epoch ~workspace target
    ~content:(Form.raw_text form (field_key Discord_reply_store.Content))
    ~delivery form.m.discord_replies
  |> Result.map_error discord_reply_held_back

let reply_on_discord (form : Form.t) =
  let sent =
    let* target, workspace =
      Discord_reply_draft.discord_reply_form form.m form.modal.kind
      |> Option.to_result
           ~none:
             (Say.make ~ko:"작업 공간 확인 후 다시 시도하세요"
                ~en:"Retry after the workspace is identified")
    in
    if
      Discord_reply_store.can_compose
        (Discord_reply_draft.discord_reply_attempt form.m form.modal.kind)
    then
      let* composed = new_reply form ~workspace target in
      Ok (send_reply form ~workspace composed)
    else
      match
        Discord_reply_store.resume ~epoch:form.m.epoch ~workspace target
          form.m.discord_replies
      with
      | Some resumed -> Ok (send_reply form ~workspace resumed)
      | None -> Ok (form.m, [])
  in
  Result.map_error (Say.resolve form.m.lang) sent
