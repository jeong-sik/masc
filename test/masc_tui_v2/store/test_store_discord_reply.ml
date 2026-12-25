open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

;;

(* A Keeper chat with one recorded Discord row, its reply form open. *)
let discord_reply_form content =
  let row =
    match Wire_chat_history.decode_chat_history
            (Yojson.Safe.from_string
               {|[{"id":"row","role":"user","content":"question","ts":1.0,
                   "speaker_name":"nickname","speaker_authority":"external",
                   "external_message_id":"100003",
                   "surface":{"kind":"discord","guild_id":"100000",
                              "channel_id":"100002","parent_channel_id":"100001",
                              "thread_id":"100002"}}]|})
    with
    | Ok [ row ] -> row
    | _ -> Alcotest.fail "Discord chat source failed decoding"
  in
  let keeper = "alpha" in
  let start = Model.initial ~auth_session:Rbac.admin_session () in
  let start =
    { start with
      nav = { start.nav with workspace = Nav.Keepers; zoomed = true };
      fleet =
        start.fleet
        |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper keeper ]
        |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper
             { messages = [ row ]; has_more = false; next_cursor = None };
      server_identity =
        { start.server_identity with workspace =
            Some { instance_id = Some "server"; base_path = "/workspace";
                   masc_root = "/workspace/.masc"; workspace_sha256 = None } };
      drafts = start.drafts |> Drafts.set_active_keeper keeper
                            |> Drafts.set_current_text "local Keeper draft" }
  in
  let palette, _ = Update.execute_slash ~now:t0 start Slash.Discord_reply in
  let form, _ =
    Update.step ~now:t0 palette (Msg.Key_event (key Keymap.Input.Enter))
  in
  match form.inline_modal with
  | Some modal ->
      { form with inline_modal =
          Some (Modal_form.modal_update_active_field (fun _ -> content) modal) }
  | None -> Alcotest.fail "Discord source did not open its reply form"

let discord_press ?ctrl m k =
  Update.step ~now:t0 m (Msg.Key_event (key ?ctrl k))

let discord_enter m = discord_press m Keymap.Input.Enter

let discord_drop m = fst (discord_press ~ctrl:true m (Keymap.Input.Char "d"))

let discord_requests cmds =
  List.filter_map
    (function
      | Cmd.Http_post { req = Cmd.Post_discord_reply { request; workspace }; _ } ->
          Some (request, workspace)
      | _ -> None)
    (Cmd.flatten cmds)

let discord_posted cmds =
  match discord_requests cmds with
  | [ item ] -> item
  | _ -> Alcotest.fail "expected exactly one Discord HTTP request"

let discord_received m request workspace result =
  Update.step ~now:t1 m
    (Msg.Http_reply { epoch = m.Model.epoch;
                      reply = Msg.Reply_discord_reply { request; workspace; result } })
  |> fst

let discord_status_error status =
  Msg.Http_error { status; body = ""; api_error = None }

let discord_sent_body = function
  | Wire_discord_reply.Send { body; _ } -> body
  | Wire_discord_reply.Status _ -> Alcotest.fail "expected Send"

let discord_sent_ids request =
  Wire_discord_reply.body_files (discord_sent_body request)
  |> List.map (fun (a : Wire_attachment.t) -> a.attachment_id)

let discord_modal_kind (m : Model.t) =
  match m.inline_modal with
  | Some modal -> modal.kind
  | None -> Alcotest.fail "the Discord reply form is not open"

let discord_attempt m =
  Discord_reply_draft.discord_reply_attempt m (discord_modal_kind m)

(* Each file on the form of this kind: its attachment id once it is uploaded. *)
let discord_files_on kind m =
  Discord_reply_draft.discord_reply_files m kind
  |> List.map (fun (file : Discord_reply_store.file) ->
         match file.upload with
         | Discord_reply_store.Uploading -> "uploading"
         | Discord_reply_store.Uploaded a -> a.attachment_id
         | Discord_reply_store.Upload_failed _ -> "failed")

let discord_form_files m = discord_files_on (discord_modal_kind m) m

let discord_field field (m : Model.t) =
  match m.inline_modal with
  | Some modal ->
      Modal_form.modal_field_raw_value
        ~key:(Discord_reply_store.field_key field) modal
  | None -> Alcotest.fail "the Discord reply form is not open"

let discord_active_field (m : Model.t) =
  match m.inline_modal with
  | Some modal -> modal.active_field
  | None -> Alcotest.fail "the Discord reply form is not open"

let discord_error (m : Model.t) =
  match m.inline_modal with
  | Some modal -> modal.error
  | None -> Alcotest.fail "the Discord reply form is not open"

let discord_attachment ?(mime_type = "image/png") tag : Wire_attachment.t =
  let id = "att_" ^ String.make 64 tag in
  { id; attachment_id = id; sha256 = None;
    url = "/api/v1/attachments/" ^ id; mime_type;
    kind = Wire_attachment.Kind_image; bytes = 8; width = None; height = None;
    filename = Some "shot.png"; origin = None; retention = None }

let with_discord_media_file_named prefix f =
  let path = Filename.temp_file prefix ".png" in
  Fun.protect
    ~finally:(fun () -> Sys.remove path)
    (fun () ->
      Out_channel.with_open_bin path (fun channel ->
          Out_channel.output_string channel "\x89PNG\r\n\x1a\n");
      f path)

let with_discord_media_file f = with_discord_media_file_named "masc_tui_discord_" f

let discord_uploads cmds =
  List.filter_map
    (function
      | Cmd.Upload_attachment_file
          { target = Cmd.Upload_for_discord_reply { upload_id }; path; _ } ->
          Some (upload_id, path)
      | _ -> None)
    (Cmd.flatten cmds)

let discord_clipboard_uploads cmds =
  List.filter_map
    (function
      | Cmd.Paste_clipboard_image
          { target = Cmd.Upload_for_discord_reply { upload_id }; _ } ->
          Some upload_id
      | _ -> None)
    (Cmd.flatten cmds)

(* Pastes the path on the form and returns the upload the paste started. *)
let discord_attach m path =
  let m, cmds = Update.step ~now:t0 m (Msg.Paste_text path) in
  match discord_uploads cmds with
  | [ (upload_id, uploaded_path) ] ->
      Alcotest.(check string) "uploads the pasted file" path uploaded_path;
      (m, upload_id)
  | _ -> Alcotest.fail "expected exactly one Discord reply upload"

let discord_uploaded ?epoch (m : Model.t) upload_id result =
  Update.step ~now:t1 m
    (Msg.Attachment_uploaded
       { epoch = Option.value epoch ~default:m.epoch;
         target = Cmd.Upload_for_discord_reply { upload_id };
         filename = Some "shot.png"; result })
  |> fst

let discord_attached m path attachment =
  let m, upload_id = discord_attach m path in
  discord_uploaded m upload_id (Ok attachment)

let discord_check_held label m =
  Alcotest.(check int) label 0 (List.length (discord_requests (snd (discord_enter m))))

(* A toast that is new, or none: a toast made earlier may have run out. *)
let discord_toast_unchanged ~before ~after =
  Option.is_none after || after = before

let test_discord_reply_waits_for_its_files () =
  with_discord_media_file @@ fun path ->
  let a = discord_attachment 'a' in
  let uploading, upload_id = discord_attach (discord_reply_form "see this") path in
  Alcotest.(check string) "the path is not typed into the reply" "see this"
    (discord_field Discord_reply_store.Content uploading);
  Alcotest.(check (list string)) "the file is on the form" [ "uploading" ]
    (discord_form_files uploading);
  discord_check_held "an uploading file holds the reply" uploading;
  let failed = discord_uploaded uploading upload_id (Error "too large") in
  Alcotest.(check (list string)) "a failed upload stays on the form" [ "failed" ]
    (discord_form_files failed);
  discord_check_held "a failed file holds the reply" failed;
  let cleared = discord_drop failed in
  Alcotest.(check (list string)) "Ctrl+D takes the file off" []
    (discord_form_files cleared);
  let text_only, _ = discord_posted (snd (discord_enter cleared)) in
  Alcotest.(check (list string)) "then the text goes alone" []
    (discord_sent_ids text_only);
  let ready = discord_uploaded uploading upload_id (Ok a) in
  let request, _ = discord_posted (snd (discord_enter ready)) in
  Alcotest.(check (list string)) "an uploaded file goes with the reply"
    [ a.attachment_id ] (discord_sent_ids request);
  Alcotest.(check string) "beside its text" "see this"
    (Wire_discord_reply.body_content (discord_sent_body request));
  let twice = discord_attached ready path a in
  discord_check_held "the same attachment twice holds the reply" twice

let test_discord_reply_removes_the_newest_failed_file () =
  with_discord_media_file @@ fun path ->
  let a = discord_attachment 'a' and c = discord_attachment 'c' in
  let settle m result =
    let m, upload_id = discord_attach m path in
    discord_uploaded m upload_id result
  in
  let m = settle (discord_reply_form "see this") (Ok a) in
  let m = settle m (Error "too large") in
  let m = settle m (Ok c) in
  Alcotest.(check (list string)) "three files, the middle one failed"
    [ a.attachment_id; "failed"; c.attachment_id ] (discord_form_files m);
  let m = discord_drop m in
  Alcotest.(check (list string)) "the failed file goes before the newest one"
    [ a.attachment_id; c.attachment_id ] (discord_form_files m);
  let m = discord_drop m in
  Alcotest.(check (list string)) "with none failed the newest file goes"
    [ a.attachment_id ] (discord_form_files m);
  let m, _stuck = discord_attach m path in
  let m = settle m (Ok c) in
  Alcotest.(check (list string)) "an upload that never finishes is on the form"
    [ a.attachment_id; "uploading"; c.attachment_id ] (discord_form_files m);
  let m = discord_drop m in
  let m = discord_drop m in
  Alcotest.(check (list string)) "and it does not trap the files behind it"
    [ a.attachment_id ] (discord_form_files m)

let test_discord_reply_clipboard_image () =
  let form = discord_reply_form "see this" in
  let pressed, cmds = discord_press ~ctrl:true form (Keymap.Input.Char "v") in
  match discord_clipboard_uploads cmds with
  | [ upload_id ] ->
      Alcotest.(check (list string)) "the clipboard file is on the form"
        [ "uploading" ] (discord_form_files pressed);
      discord_check_held "so the reply waits for it" pressed;
      let failed =
        discord_uploaded pressed upload_id (Error "no image on the clipboard")
      in
      Alcotest.(check (list string)) "a clipboard without an image stays as a failed file"
        [ "failed" ] (discord_form_files failed);
      Alcotest.(check bool) "and the operator is told" true
        (failed.toast <> pressed.toast);
      discord_check_held "it holds the reply until it is taken off" failed;
      let cleared = discord_drop failed in
      Alcotest.(check (list string)) "Ctrl+D takes it off" []
        (discord_form_files cleared);
      let request, _ = discord_posted (snd (discord_enter cleared)) in
      Alcotest.(check (list string)) "and the text goes alone" []
        (discord_sent_ids request)
  | _ -> Alcotest.fail "expected exactly one clipboard upload"

let with_discord_spaced_media_file f =
  with_discord_media_file_named "masc tui spaced " f

let test_discord_reply_refuses_several_pasted_paths () =
  with_discord_media_file @@ fun first ->
  with_discord_media_file @@ fun second ->
  with_discord_spaced_media_file @@ fun spaced ->
  let form = discord_reply_form "see this" in
  List.iter
    (fun (label, text) ->
      let pasted, cmds = Update.step ~now:t0 form (Msg.Paste_text text) in
      Alcotest.(check int) (label ^ " starts no upload") 0
        (List.length (discord_uploads cmds));
      Alcotest.(check string) (label ^ " is not put into the reply") "see this"
        (discord_field Discord_reply_store.Content pasted);
      Alcotest.(check (list string)) (label ^ " adds no file") []
        (discord_form_files pasted);
      Alcotest.(check bool) (label ^ " is answered") true
        (pasted.toast <> form.toast))
    [ ("two paths on one line", first ^ " " ^ second);
      ("two paths on two lines", first ^ "\n" ^ second);
      ("two quoted paths", "'" ^ first ^ "' '" ^ second ^ "'");
      ("two paths with spaces on two lines", spaced ^ "\n" ^ first);
      ("two paths with blank lines between", first ^ "\r\n\r\n" ^ spaced ^ "\n") ];
  let one_with_spaces, cmds = Update.step ~now:t0 form (Msg.Paste_text spaced) in
  (match discord_uploads cmds with
   | [ (_, uploaded) ] ->
       Alcotest.(check string) "one path with spaces is one file, not several"
         spaced uploaded
   | _ -> Alcotest.fail "one path with spaces must start exactly one upload");
  Alcotest.(check (list string)) "and it waits on the form" [ "uploading" ]
    (discord_form_files one_with_spaces);
  List.iter
    (fun (label, text) ->
      let pasted, cmds = Update.step ~now:t0 form (Msg.Paste_text text) in
      Alcotest.(check int) (label ^ " starts no upload") 0
        (List.length (discord_uploads cmds));
      Alcotest.(check (list string)) (label ^ " adds no file") []
        (discord_form_files pasted);
      Alcotest.(check int) (label ^ " is still pasted into the reply")
        (String.length "see this" + String.length text)
        (String.length (discord_field Discord_reply_store.Content pasted)))
    [ ("ordinary text", "some more words");
      ("a path and a line of text", first ^ "\nnot a file at all");
      ("a line of text and a path", "not a file at all\n" ^ first) ]

let test_pasted_media_files () =
  with_discord_media_file @@ fun first ->
  with_discord_spaced_media_file @@ fun spaced ->
  let escaped = String.concat "\\ " (String.split_on_char ' ' spaced) in
  let files = Alcotest.(check (list string)) in
  files "an escaped space stays inside its word" [ spaced; first ]
    (Wire_attachment.pasted_media_files (escaped ^ " " ^ first));
  files "a quoted path stays one word" [ spaced; first ]
    (Wire_attachment.pasted_media_files ("'" ^ spaced ^ "' " ^ first));
  files "a path with spaces left as they are is one line" [ spaced ]
    (Wire_attachment.pasted_media_files spaced);
  files "lines are read whole, spaces and all" [ spaced; first ]
    (Wire_attachment.pasted_media_files (spaced ^ "\n" ^ first));
  files "blank lines and CRLF between them are skipped" [ spaced; first ]
    (Wire_attachment.pasted_media_files ("\n" ^ spaced ^ "\r\n\r\n" ^ first ^ "\n"));
  files "a line that is no file makes it plain text" []
    (Wire_attachment.pasted_media_files (spaced ^ "\nnot a file at all"));
  files "so does one that is no file anywhere in the lines" []
    (Wire_attachment.pasted_media_files ("not a file at all\n" ^ first));
  files "one word that is no file makes it plain text" []
    (Wire_attachment.pasted_media_files (first ^ " more words"));
  files "plain text names no file" []
    (Wire_attachment.pasted_media_files "just words");
  files "blank text names no file" []
    (Wire_attachment.pasted_media_files " \n\r\n ")

let test_discord_reply_voice_message () =
  with_discord_media_file @@ fun path ->
  let sound = discord_attachment ~mime_type:"audio/ogg" 'b' in
  let attached = discord_attached (discord_reply_form "") path sound in
  let on_delivery = fst (discord_press attached Keymap.Input.Tab) in
  let voice = fst (discord_press on_delivery Keymap.Input.Right) in
  Alcotest.(check string) "the picker offers a voice message"
    (Discord_reply_store.delivery_value Wire_discord_reply.As_voice_message)
    (discord_field Discord_reply_store.Delivery voice);
  Alcotest.(check string) "and wraps back to files"
    (Discord_reply_store.delivery_value Wire_discord_reply.As_files)
    (discord_field Discord_reply_store.Delivery
       (fst (discord_press voice Keymap.Input.Right)));
  let sending, cmds = discord_enter voice in
  let request, workspace = discord_posted cmds in
  Alcotest.(check bool) "sends one voice message" true
    (Wire_discord_reply.body_delivery (discord_sent_body request)
     = Wire_discord_reply.As_voice_message);
  Alcotest.(check (list string)) "of that file" [ sound.attachment_id ]
    (discord_sent_ids request);
  Alcotest.(check int) "sending puts the focus back on the text" 0
    (discord_active_field sending);
  let refused =
    discord_received sending request workspace (Error (discord_status_error 400))
  in
  Alcotest.(check int) "a refusal puts the focus back on the text" 0
    (discord_active_field refused);
  Alcotest.(check string) "and gives the voice way back"
    (Discord_reply_store.delivery_value Wire_discord_reply.As_voice_message)
    (discord_field Discord_reply_store.Delivery refused);
  Alcotest.(check (list string)) "with its sound file" [ sound.attachment_id ]
    (discord_form_files refused);
  let again, _ = discord_posted (snd (discord_enter refused)) in
  Alcotest.(check bool) "which goes out as a voice message again" true
    (Wire_discord_reply.body_delivery (discord_sent_body again)
     = Wire_discord_reply.As_voice_message);
  let refocused =
    match sending.inline_modal with
    | Some modal ->
        { sending with inline_modal = Some { modal with active_field = 1 } }
    | None -> Alcotest.fail "the Discord reply form is not open"
  in
  let delivered =
    discord_received refocused request workspace
      (Ok (Wire_discord_reply.Delivered "100004"))
  in
  Alcotest.(check int) "a result puts the focus back on the text" 0
    (discord_active_field delivered);
  let typed_after = fst (discord_press delivered (Keymap.Input.Char "x")) in
  Alcotest.(check string) "so the next text lands in the reply" "x"
    (discord_field Discord_reply_store.Content typed_after);
  Alcotest.(check string) "and not in the way to send"
    (Discord_reply_store.delivery_value Wire_discord_reply.As_files)
    (discord_field Discord_reply_store.Delivery typed_after);
  let by_hand =
    match voice.inline_modal with
    | Some modal ->
        { voice with inline_modal =
            Some (Modal_form.modal_update_active_field (fun _ -> "ogg") modal) }
    | None -> Alcotest.fail "the Discord reply form is not open"
  in
  discord_check_held "an unknown way to send is not guessed" by_hand;
  let pressed = fst (discord_press by_hand Keymap.Input.Right) in
  Alcotest.(check string) "an arrow does not turn it into another way" "ogg"
    (discord_field Discord_reply_store.Delivery pressed);
  Alcotest.(check bool) "it is reported" true
    (Option.is_some (discord_error pressed))

let test_discord_reply_late_upload_results () =
  with_discord_media_file @@ fun path ->
  let a = discord_attachment 'a' in
  let uploading, upload_id = discord_attach (discord_reply_form "see this") path in
  let kind = discord_modal_kind uploading in
  let renewed = { uploading with epoch = Epoch.next uploading.epoch } in
  let late = discord_uploaded ~epoch:uploading.epoch renewed upload_id (Ok a) in
  Alcotest.(check (list string))
    "an upload of the old connection does not fill the file" [ "failed" ]
    (discord_form_files late);
  discord_check_held "and the reply does not leave without it" late;
  let ready = discord_uploaded uploading upload_id (Ok a) in
  let renewed_ready = { ready with epoch = Epoch.next ready.epoch } in
  Alcotest.(check (list string))
    "an uploaded file of the old connection is no longer trusted" [ "failed" ]
    (discord_form_files renewed_ready);
  discord_check_held "so it holds the reply too" renewed_ready;
  let closed = fst (discord_press uploading Keymap.Input.Escape) in
  let arrived = discord_uploaded closed upload_id (Ok a) in
  Alcotest.(check (list string)) "a closed form keeps no file" []
    (discord_files_on kind arrived);
  Alcotest.(check bool) "and a file that went nowhere is not announced" true
    (discord_toast_unchanged ~before:closed.toast ~after:arrived.toast);
  let hidden = { uploading with inline_modal = None } in
  let arrived_hidden = discord_uploaded hidden upload_id (Ok a) in
  Alcotest.(check (list string))
    "a result for a form that is off screen settles no file" [ "uploading" ]
    (discord_files_on kind arrived_hidden);
  Alcotest.(check bool) "and is not announced" true
    (discord_toast_unchanged ~before:hidden.toast ~after:arrived_hidden.toast);
  let reopened, _ = Nav_forms.open_inline_modal arrived_hidden kind in
  Alcotest.(check (list string)) "a reopened form starts with no file" []
    (discord_form_files reopened)

let test_discord_reply_refused_keeps_the_reply () =
  let open Wire_discord_reply in
  with_discord_media_file @@ fun path ->
  let a = discord_attachment 'a' in
  let ready = discord_attached (discord_reply_form "see this") path a in
  let sending, cmds = discord_enter ready in
  let request, workspace = discord_posted cmds in
  let _, operation_id = identity request in
  let refused =
    discord_received sending request workspace (Ok (Refused Discord_rejected))
  in
  Alcotest.(check bool) "a refused reply can be written again" true
    (Discord_reply_store.can_compose (discord_attempt refused));
  Alcotest.(check string) "with its text" "see this"
    (discord_field Discord_reply_store.Content refused);
  Alcotest.(check (list string)) "and its files" [ a.attachment_id ]
    (discord_form_files refused);
  Alcotest.(check int) "with the focus on the text" 0 (discord_active_field refused);
  let again, _ = discord_posted (snd (discord_enter refused)) in
  Alcotest.(check (list string)) "the files go out again" [ a.attachment_id ]
    (discord_sent_ids again);
  Alcotest.(check bool) "as a new operation" false
    (snd (identity again) = operation_id);
  let delivered =
    discord_received sending request workspace (Ok (Delivered "100004"))
  in
  Alcotest.(check string) "a delivered reply keeps no text" ""
    (discord_field Discord_reply_store.Content delivered);
  Alcotest.(check (list string)) "and no file" [] (discord_form_files delivered)

let test_discord_reply_recovers_its_files () =
  let open Wire_discord_reply in
  with_discord_media_file @@ fun path ->
  let a = discord_attachment 'a' in
  let ready = discord_attached (discord_reply_form "see this") path a in
  let sending, cmds = discord_enter ready in
  let request, workspace = discord_posted cmds in
  let target, operation_id = identity request in
  let status = Status { target; operation_id } in
  let rejected =
    discord_received sending request workspace (Error (discord_status_error 400))
  in
  Alcotest.(check (list string)) "a first refusal gives the files back"
    [ a.attachment_id ] (discord_form_files rejected);
  let corrected, _ = discord_posted (snd (discord_enter rejected)) in
  Alcotest.(check bool) "the corrected reply is a new operation" false
    (snd (identity corrected) = operation_id);
  let unobserved =
    discord_received sending request workspace
      (Error (Msg.Transport Health.Timeout))
  in
  Alcotest.(check bool) "an unobserved operation cannot be dropped" false
    (Discord_reply_store.can_discard (discord_attempt unobserved));
  let kept = discord_drop unobserved in
  Alcotest.(check bool) "and Ctrl+D keeps it" true
    (fst (discord_posted (snd (discord_enter kept))) = status);
  let blocked, blocked_cmds =
    Update.step ~now:t0 unobserved (Msg.Paste_text path)
  in
  Alcotest.(check int) "a reply that waits for its receipt takes no new file" 0
    (List.length (discord_uploads blocked_cmds));
  Alcotest.(check (list string)) "and shows none" [] (discord_form_files blocked);
  let checking, _ = discord_enter unobserved in
  let absent =
    discord_received checking status workspace (Error (discord_status_error 404))
  in
  Alcotest.(check bool) "an operation that can still be resent is not dropped" false
    (Discord_reply_store.can_discard (discord_attempt absent));
  Alcotest.(check bool) "Enter resends it" true
    (Discord_reply_store.can_resend (discord_attempt absent));
  let kept_absent = discord_drop absent in
  Alcotest.(check bool) "and Ctrl+D keeps it" true
    (fst (discord_posted (snd (discord_enter kept_absent))) = request);
  let retrying, cmds = discord_enter absent in
  Alcotest.(check bool) "the replay is the same operation with the same files"
    true
    (fst (discord_posted cmds) = request);
  let refused =
    discord_received retrying request workspace (Error (discord_status_error 400))
  in
  Alcotest.(check bool) "a refused replay is not yet known to be unrecorded"
    false
    (Discord_reply_store.can_discard (discord_attempt refused));
  let rechecking, cmds = discord_enter refused in
  Alcotest.(check bool) "so it reads the receipt" true
    (fst (discord_posted cmds) = status);
  let unrecorded =
    discord_received rechecking status workspace (Error (discord_status_error 404))
  in
  Alcotest.(check bool) "the refused body is not sent again" true
    (fst (discord_posted (snd (discord_enter unrecorded))) = status);
  Alcotest.(check bool) "it will never be sent again, so it can be dropped" true
    (Discord_reply_store.can_discard (discord_attempt unrecorded));
  Alcotest.(check bool) "and dropping it gives the text and files back" true
    (Discord_reply_store.discard_outcome (discord_attempt unrecorded)
     = Some Discord_reply_store.Refills_form);
  let dropped = discord_drop unrecorded in
  Alcotest.(check bool) "dropping it opens the form again" true
    (Discord_reply_store.can_compose (discord_attempt dropped));
  Alcotest.(check string) "with the text it sent" "see this"
    (discord_field Discord_reply_store.Content dropped);
  Alcotest.(check (list string)) "and its files" [ a.attachment_id ]
    (discord_form_files dropped);
  let rewritten, _ = discord_posted (snd (discord_enter dropped)) in
  Alcotest.(check bool) "which go out as a new operation" false
    (snd (identity rewritten) = operation_id)

let test_discord_reply_reconnect_then_drop () =
  let open Wire_discord_reply in
  with_discord_media_file @@ fun path ->
  let a = discord_attachment 'a' in
  let ready = discord_attached (discord_reply_form "see this") path a in
  let sending, cmds = discord_enter ready in
  let request, workspace = discord_posted cmds in
  let target, operation_id = identity request in
  let status = Status { target; operation_id } in
  let unobserved =
    discord_received sending request workspace
      (Error (Msg.Transport Health.Timeout))
  in
  let checking, _ = discord_enter unobserved in
  let absent =
    discord_received checking status workspace (Error (discord_status_error 404))
  in
  Alcotest.(check bool) "before a reconnect the same operation is resent" true
    (Discord_reply_store.can_resend (discord_attempt absent));
  let renewed = { absent with epoch = Epoch.next absent.epoch } in
  Alcotest.(check bool) "after a reconnect nothing can be resent" false
    (Discord_reply_store.can_resend (discord_attempt renewed));
  Alcotest.(check bool) "Enter then only reads the receipt" true
    (fst (discord_posted (snd (discord_enter renewed))) = status);
  Alcotest.(check bool) "and dropping it empties the form" true
    (Discord_reply_store.discard_outcome (discord_attempt renewed)
     = Some Discord_reply_store.Empties_form);
  let dropped = discord_drop renewed in
  Alcotest.(check bool) "the form takes a new reply" true
    (Discord_reply_store.can_compose (discord_attempt dropped));
  Alcotest.(check string) "with no text" ""
    (discord_field Discord_reply_store.Content dropped);
  Alcotest.(check (list string)) "and no file" [] (discord_form_files dropped)

let test_discord_reply_source_and_receipt () =
  let open Wire_discord_reply in
  let form = discord_reply_form "  reply  " in
  let enter = discord_enter in
  let posted = discord_posted in
  let received = discord_received in
  let other_workspace =
    { form with server_identity =
        { form.server_identity with workspace =
            Some { instance_id = Some "other"; base_path = "/other";
                   masc_root = "/other/.masc"; workspace_sha256 = None } } }
  in
  Alcotest.(check bool) "a reply form cannot send in a different workspace" false
    (List.exists
        (function Cmd.Http_post { req = Cmd.Post_discord_reply _; _ } -> true | _ -> false)
        (Cmd.flatten (snd (enter other_workspace))));
  let sending, cmds = enter form in
  let request, workspace = posted cmds in
  let target, operation_id = identity request in
  Alcotest.(check string) "exact original" "100003" target.origin.original_message_id;
  Alcotest.(check string) "exact thread" "100002" target.origin.channel_id;
  let content = body_content (discord_sent_body request) in
  Alcotest.(check string) "keeps reply whitespace" "  reply  " content;
  Alcotest.(check string) "keeps the existing Keeper draft"
    "local Keeper draft" (Drafts.current_draft sending.drafts).text;
  let reject = Msg.Http_error { status = 400; body = "too long"; api_error = None } in
  let rejected = received sending request workspace (Error reject) in
  Alcotest.(check (option string)) "initial rejection restores editable content" (Some content)
    (Option.map Modal_form.modal_active_field_value rejected.inline_modal);
  let unobserved = received sending request workspace (Error (Msg.Transport Health.Timeout)) in
  let checking, cmds = enter unobserved in
  let status, _ = posted cmds in
  Alcotest.(check bool) "timeout does a read-only check" true
    (status = Status { target; operation_id });
  let missing = Msg.Http_error { status = 404; body = ""; api_error = None } in
  let absent = received checking status workspace (Error missing) in
  let retrying, cmds = enter absent in
  Alcotest.(check bool) "same operation and exact body are replayed" true
    (fst (posted cmds) = request);
  let conflicted = received retrying request workspace
      (Error (Msg.Http_error { status = 409; body = ""; api_error = None })) in
  Alcotest.(check bool) "a replay conflict still checks the old operation" true
    (fst (posted (snd (enter conflicted))) = status);
  let epoch = Epoch.next sending.epoch in
  let resume store =
    match Discord_reply_store.resume ~epoch ~workspace target store with
    | Some resumed -> resumed
    | None -> Alcotest.fail "no request resumes the operation"
  in
  let check, resumed = resume sending.discord_replies in
  Alcotest.(check bool) "reconnect keeps the original receipt ID" true
    (resumed = status);
  let absent_after_reconnect =
    Discord_reply_store.observe ~epoch ~workspace status (Error `Absent) check |> Option.get
  in
  Alcotest.(check bool) "reconnect may query but cannot replay the old payload" true
    (snd (resume absent_after_reconnect) = status);
  Alcotest.(check bool) "after a reconnect nothing is kept, and dropping says so" true
    (Discord_reply_store.discard_outcome
       (Discord_reply_store.find ~epoch ~workspace target absent_after_reconnect)
     = Some Discord_reply_store.Empties_form);
  (match Discord_reply_store.discard ~epoch ~workspace target absent_after_reconnect with
   | Some (_, None) -> ()
   | Some (_, Some _) | None -> Alcotest.fail "dropping after a reconnect keeps no body");
  let delivered = received checking status workspace (Ok (Delivered "100004")) in
  let attempt = Discord_reply_draft.discord_reply_attempt delivered (Option.get form.inline_modal).kind in
  Alcotest.(check bool) "server's delivered ID unlocks a fresh compose" true
    (Discord_reply_store.can_compose attempt)

let suites =
  [ ( "discord_reply"
    , [ Alcotest.test_case "recorded origin and safe receipt recovery" `Quick
            test_discord_reply_source_and_receipt
      ; Alcotest.test_case "the reply waits for every attached file" `Quick
            test_discord_reply_waits_for_its_files
      ; Alcotest.test_case "one sound file goes as a voice message" `Quick
            test_discord_reply_voice_message
      ; Alcotest.test_case "a late upload fills no other form or connection" `Quick
            test_discord_reply_late_upload_results
      ; Alcotest.test_case "Ctrl+D takes off the newest failed file first" `Quick
            test_discord_reply_removes_the_newest_failed_file
      ; Alcotest.test_case "a clipboard image is a file the reply waits for" `Quick
            test_discord_reply_clipboard_image
      ; Alcotest.test_case "several pasted paths are refused, not typed into the reply"
            `Quick test_discord_reply_refuses_several_pasted_paths
      ; Alcotest.test_case "a paste is a list of files only when every word is a file"
            `Quick test_pasted_media_files
      ; Alcotest.test_case "dropping after a reconnect empties the form" `Quick
            test_discord_reply_reconnect_then_drop
      ; Alcotest.test_case "a refused reply gives its text and files back" `Quick
            test_discord_reply_refused_keeps_the_reply
      ; Alcotest.test_case "files survive a refusal and an unrecorded operation can be dropped"
            `Quick test_discord_reply_recovers_its_files
      ] )
  ]
