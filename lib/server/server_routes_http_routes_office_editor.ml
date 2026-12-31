module Attachments = Server_routes_http_routes_attachments
module Http = Http_server_eio
module Setting = Office_editor_setting

type connected =
  { editor : Public_base_url.t
  ; masc : Public_base_url.t
  ; secret : Office_editor.Secret.t
  }

type connection =
  | Not_set_up
  | Connected of connected
  | Misconfigured of string

type addresses =
  { of_the_editor : Public_base_url.t
  ; of_masc : Public_base_url.t
  }

let addresses () =
  let open Result.Syntax in
  let* editor = Setting.address Setting.Editor in
  let* masc = Setting.address Setting.Masc_for_the_editor in
  match editor, masc with
  | None, (Some _ | None) -> Ok None
  | Some _, None ->
    Error (Setting.toml_key Setting.Masc_for_the_editor ^ " is not set in runtime.toml")
  | Some of_the_editor, Some of_masc -> Ok (Some { of_the_editor; of_masc })
;;

let shared_secret ~base_path =
  let toml_key = Setting.secret_file_toml_key in
  match Setting.secret_file () with
  | None -> Error (toml_key ^ " is not set in runtime.toml")
  | Some path ->
    let open Result.Syntax in
    let* text = Secret_file.read ~base_path ~toml_key path in
    Office_editor.Secret.of_string text
    |> Option.to_result
         ~none:
           (Printf.sprintf
              "%s holds fewer than %d bytes"
              toml_key
              Office_editor.Secret.minimum_bytes)
;;

let connection ~base_path =
  match addresses () with
  | Error detail -> Misconfigured detail
  | Ok None -> Not_set_up
  | Ok (Some { of_the_editor; of_masc }) ->
    (match shared_secret ~base_path with
     | Error detail -> Misconfigured detail
     | Ok secret -> Connected { editor = of_the_editor; masc = of_masc; secret })
;;

(* A browser sends the dashboard's cookies to every port of its host, so an
   editor there would receive them. *)
let receives_the_dashboards_cookies (editor : Public_base_url.t) =
  match Server_request_authority.current () with
  | None -> false
  | Some authority ->
    String.equal editor.origin.authority.host (Server_request_authority.host authority)
;;

let connection_for_dashboard ~base_path =
  match connection ~base_path with
  | Connected { editor; _ } when receives_the_dashboards_cookies editor ->
    Misconfigured
      (Setting.toml_key Setting.Editor
       ^ " has the dashboard's host name; the editor needs another one")
  | (Connected _ | Not_set_up | Misconfigured _) as connection -> connection
;;

let editor_for_dashboard () =
  match addresses () with
  | Ok (Some { of_the_editor; of_masc = _ })
    when not (receives_the_dashboards_cookies of_the_editor) -> Some of_the_editor
  | Ok (Some _ | None) | Error _ -> None
;;

let answer ?(status = `OK) request reqd json =
  Server_no_store.json_with_cors ~status request reqd json
;;

let refuse request reqd status detail = answer ~status request reqd (Server_refusal.json detail)

let when_connected connection request reqd use =
  match connection with
  | Connected connected -> use connected
  | Not_set_up -> refuse request reqd `Not_found "no Excel editor is set up"
  | Misconfigured detail -> refuse request reqd `Service_unavailable detail
;;

(* Nobody sees the answer to a call of the editor itself, so the log keeps why it
   was refused. *)
let when_the_editor_is_connected ~base_path request reqd use =
  let connection = connection ~base_path in
  let refused detail = Log.Server.error "a call of the Excel editor was refused: %s" detail in
  (match connection with
   | Connected _ -> ()
   | Not_set_up -> refused "no Excel editor is set up"
   | Misconfigured detail -> refused detail);
  when_connected connection request reqd use
;;

let state_path = "/api/v1/office-editor"
let edits_prefix = state_path ^ "/edits/"

let workspace state = (Mcp_server.workspace_config state).base_path

let show_state state request reqd =
  let fields =
    match connection_for_dashboard ~base_path:(workspace state) with
    | Not_set_up -> [ "state", `String "not_set_up" ]
    | Connected { editor; _ } -> [ "state", `String "ready"; "editor", `String editor.text ]
    | Misconfigured detail -> [ "state", `String "misconfigured"; "detail", `String detail ]
  in
  answer request reqd (`Assoc fields)
;;

let unreadable request reqd error =
  Log.Server.error
    "an attachment to edit was not read: %s"
    (Attachment_store.get_error_to_string error);
  refuse request reqd `Service_unavailable "attachment unreadable"
;;

(* The edited copy is an attachment every member can read, so the original has
   to be one too. A [Durable] attachment never becomes an [Ephemeral] one. *)
let opens_for_editing (meta : Attachment_store.meta) =
  match meta.retention with
  | Attachment_store.Ephemeral _ ->
    Error
      ( `Forbidden
      , "only a file that every member can read opens for editing: its edited copy is one" )
  | Attachment_store.Durable
    when meta.content = Attachment_store.Known (Attachment_store.Document Document_format.Xlsx) ->
    Ok ()
  | Attachment_store.Durable ->
    Error (`Unsupported_media_type, "only .xlsx files open for editing")
;;

let started connected request reqd (meta : Attachment_store.meta) =
  let edit : Office_editor.edit =
    { document = meta.sha256
    ; key = Random_id.hex ~bytes:Agent_core_sha256.digest_size
    ; title =
        Option.value
          meta.filename
          ~default:(meta.id ^ Document_format.extension Document_format.Xlsx)
    ; editor_name =
        Option.value
          (Server_auth.sanitized_dashboard_actor_for_request request)
          ~default:"operator"
    }
  in
  answer
    ~status:`Created
    request
    reqd
    (`Assoc
      [ "ticket", `String (Office_editor.ticket ~secret:connected.secret edit)
      ; "editor", `String connected.editor.text
      ; ( "configuration"
        , Office_editor.configuration ~secret:connected.secret ~masc:connected.masc edit )
      ])
;;

(* The workbook a member names by its digest at the end of the path, when it may
   be opened for editing. *)
let with_workbook ~prefix state request reqd use =
  let base_path = workspace state in
  when_connected (connection_for_dashboard ~base_path) request reqd (fun connected ->
    let store = Attachment_store.create ~base_path in
    let path = Http.Request.path request in
    let start = String.length prefix in
    match Agent_core_sha256.of_hex (String.sub path start (String.length path - start)) with
    | Error (_ : Agent_core_sha256.hex_error) ->
      refuse request reqd `Bad_request "name the attachment by its SHA-256 digest"
    | Ok sha256 ->
      (match
         Systhread_host.run ~label:__FUNCTION__ (fun () ->
           Attachment_store.get_meta_by_sha256 store ~sha256)
       with
       | Error error -> unreadable request reqd error
       | Ok None -> refuse request reqd `Not_found "attachment not found"
       | Ok (Some meta) ->
         (match Attachments.authorize_http_read_meta ~store ~meta with
          | Error error -> unreadable request reqd error
          | Ok false -> refuse request reqd `Forbidden "this attachment is not yours to read"
          | Ok true ->
            (match opens_for_editing meta with
             | Ok () -> use connected ~base_path meta
             | Error (status, detail) -> refuse request reqd status detail))))
;;

let start_edit state request reqd =
  with_workbook ~prefix:edits_prefix state request reqd (fun connected ~base_path:_ meta ->
    started connected request reqd meta)
;;

let with_bytes ~base_path ~sha256 request reqd use =
  match
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      Attachment_store.get_bytes_by_sha256 (Attachment_store.create ~base_path) ~sha256)
  with
  | Error error -> unreadable request reqd error
  | Ok None -> refuse request reqd `Not_found "attachment not found"
  | Ok (Some bytes) -> use bytes
;;

let described_losses ({ features; gone } : Document_renderer.workbook_losses) =
  let texts values = `List (List.map (fun value -> `String value) values) in
  let loss ({ feature; had; lost; examples } : Document_renderer.workbook_loss) =
    `Assoc
      [ "feature", `String (Workbook_feature.to_string feature)
      ; "had", `Int had
      ; "lost", `Int lost
      ; "examples", `List (List.map texts examples)
      ]
  in
  `Assoc [ "features", `List (List.map loss features); "gone", texts gone ]
;;

let try_a_save state request reqd =
  with_workbook
    ~prefix:Office_editor.Trial.prefix
    state
    request
    reqd
    (fun { editor; masc; secret } ~base_path (meta : Attachment_store.meta) ->
       with_bytes ~base_path ~sha256:meta.sha256 request reqd (fun before ->
         match
           Server_office_editor_client.losses
             ~secret
             ~editor
             ~masc
             ~base_path
             ~document:meta.sha256
             ~before
             ()
         with
         | Ok losses -> answer request reqd (described_losses losses)
         | Error (Server_office_editor_client.Not_saved detail) ->
           Log.Server.warn "a workbook was not saved for a trial: %s" detail;
           refuse request reqd `Service_unavailable detail
         | Error (Server_office_editor_client.Not_compared error) ->
           let status, json =
             Server_refusal.to_status_and_json
               (match error with
                | Document_renderer.Export_refused reason ->
                  Server_document_renderer_refusal.refused reason
                | Document_renderer.Export_unavailable reason ->
                  Server_document_renderer_refusal.unavailable reason)
           in
           answer ~status request reqd json))
;;

(* What the editor's server asks for, by the ticket in the address. *)
let with_ticket ~prefix request reqd use =
  match
    Office_editor.ticket_at ~prefix request.Httpun.Request.target, Server_auth.current_server_state ()
  with
  | None, (Some _ | None) -> refuse request reqd `Not_found "unknown edit"
  | Some _, None -> refuse request reqd `Service_unavailable "workspace unavailable"
  | Some ticket, Some state ->
    let base_path = workspace state in
    when_the_editor_is_connected ~base_path request reqd (fun connected ->
      use connected ~base_path ~ticket)
;;

let not_admitted request reqd refusal =
  refuse request reqd `Forbidden (Office_editor.refusal_to_string refusal)
;;

let authorization request = Http.Request.header request "authorization"

let hand_over ~content_type bytes reqd =
  Http.Response.bytes
    ~content_type
    ~headers:[ "cache-control", "no-store"; "x-content-type-options", "nosniff" ]
    bytes
    reqd
;;

let hand_over_workbook ~base_path ~sha256 request reqd =
  with_bytes ~base_path ~sha256 request reqd (fun bytes ->
    hand_over ~content_type:(Document_format.wire_mime Document_format.Xlsx) bytes reqd)
;;

let serve_document request reqd =
  with_ticket
    ~prefix:Office_editor.documents_prefix
    request
    reqd
    (fun { secret; masc; editor = _ } ~base_path ~ticket ->
       match
         Office_editor.admit_read ~secret ~masc ~authorization:(authorization request) ~ticket
       with
       | Error refusal -> not_admitted request reqd refusal
       | Ok { document; _ } -> hand_over_workbook ~base_path ~sha256:document request reqd)
;;

let serve_trial request reqd =
  let running =
    Option.bind
      (Office_editor.Trial.file_at request.Httpun.Request.target)
      (fun (name, file) ->
         Server_office_editor_client.workbook_of_trial name
         |> Option.map (fun sha256 -> name, file, sha256))
  in
  match running, Server_auth.current_server_state () with
  | None, (Some _ | None) -> refuse request reqd `Not_found "no such trial runs"
  | Some _, None -> refuse request reqd `Service_unavailable "workspace unavailable"
  | Some (name, file, sha256), Some state ->
    let base_path = workspace state in
    when_the_editor_is_connected ~base_path request reqd (fun { secret; masc; editor = _ } ->
      match file with
      | Office_editor.Trial.Workbook -> hand_over_workbook ~base_path ~sha256 request reqd
      | Office_editor.Trial.Script ->
        (match
           Office_editor.Trial.admit_script
             ~secret
             ~masc
             ~authorization:(authorization request)
             name
         with
         | Error refusal -> not_admitted request reqd refusal
         | Ok () ->
           hand_over
             ~content_type:"text/plain; charset=utf-8"
             (Office_editor.Trial.script ~masc name)
             reqd))
;;

(* A copy that cannot be read says so in its own place and hides no other. *)
let described_save store (save : Office_edit_saves.save) =
  let attachment =
    match save.outcome with
    | Office_edit_saves.Failed _ | Office_edit_saves.Unchanged -> []
    | Office_edit_saves.Saved sha256 ->
      (match Attachment_store.get_meta_by_sha256 store ~sha256 with
       | Ok (Some meta) -> [ "attachment", Attachment_store.meta_to_wire_json meta ]
       | Ok None -> [ "attachment_error", `String "the saved attachment is gone" ]
       | Error error ->
         Log.Server.error
           "an edited copy was not read: %s"
           (Attachment_store.get_error_to_string error);
         [ "attachment_error", `String "the saved attachment could not be read" ])
  in
  `Assoc (Office_edit_saves.save_fields save @ attachment)
;;

let described ~base_path edit =
  Office_edit_saves.read ~base_path ~edit
  |> Result.map (fun ({ being_edited; closings; saves } : Office_edit_saves.t) ->
    let store = Attachment_store.create ~base_path in
    `Assoc
      [ "being_edited", `Bool being_edited
      ; "closings", `Int closings
      ; "saves", `List (List.map (described_save store) saves)
      ])
;;

let list_saves state request reqd =
  let base_path = workspace state in
  (* A dashboard's GET may name its workspace in the query. *)
  match
    Office_editor.ticket_at ~prefix:Office_editor.saves_prefix (Http.Request.path request)
  with
  | None -> refuse request reqd `Not_found "unknown edit"
  | Some ticket ->
    when_connected (connection ~base_path) request reqd (fun { secret; _ } ->
      match Office_editor.edit_of_ticket ~secret ticket with
      | Error refusal -> not_admitted request reqd refusal
      | Ok edit ->
        (match
           Systhread_host.run ~label:__FUNCTION__ (fun () -> described ~base_path edit)
         with
         | Error detail ->
           Log.Server.error "the saves of an edit were not read: %s" detail;
           refuse request reqd `Service_unavailable "the saves of this edit could not be read"
         | Ok saves -> answer request reqd saves))
;;

(* Beside the original in a list of files, the copy is told by its name. *)
let edited_title title =
  let extension = Filename.extension title in
  Filename.remove_extension title ^ "-edited" ^ extension
;;

(* The saved file, as a new attachment, kept as long as an uploaded one: a
   person edited it. The original's own bytes are no edited copy. *)
let taken_from_the_editor ~base_path (edit : Office_editor.edit) file =
  match Server_office_editor_client.saved_file file with
  | Error detail -> Office_edit_saves.Failed detail
  | Ok body ->
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      if Agent_core_sha256.equal (Agent_core_sha256.digest_string body) edit.document
      then Office_edit_saves.Unchanged
      else (
        match
          Attachment_store.put
            ~declared_mime:(Document_format.wire_mime Document_format.Xlsx)
            ~filename:(edited_title edit.title)
            ~origin:Attachment_store.User_upload
            ~created_by:edit.editor_name
            ~retention:Attachment_store.Durable
            (Attachment_store.create ~base_path)
            ~bytes:body
        with
        | Ok (meta : Attachment_store.meta) -> Office_edit_saves.Saved meta.sha256
        | Error error -> Office_edit_saves.Failed (Attachment_store.put_error_to_string error)))
;;

(* The editor's server reads [error]: with 0 it forgets the file, with any
   other it keeps the file on its side. *)
let heard request reqd = answer request reqd (`Assoc [ "error", `Int 0 ])
let not_heard request reqd = answer request reqd (`Assoc [ "error", `Int 1 ])

(* A server error makes it send the save of a closed editor again. *)
let ask_again request reqd =
  refuse request reqd `Service_unavailable "the saved file was not kept"
;;

let recorded ~base_path ~heard_at edit event =
  match
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      Office_edit_saves.append ~base_path ~edit ~heard_at event)
  with
  | Ok () -> true
  | Error detail ->
    Log.Server.error "what the editor said of a workbook was not recorded: %s" detail;
    false
;;

let hear_news request reqd =
  let heard_at = Time_compat.now () in
  with_ticket
    ~prefix:Office_editor.saves_prefix
    request
    reqd
    (fun { secret; editor; masc = _ } ~base_path ~ticket ->
       (* The editor warns its reader when masc does not hear that it opened. *)
       let heard_when_recorded edit event =
         if recorded ~base_path ~heard_at edit event
         then heard request reqd
         else ask_again request reqd
       in
       match Office_editor.news ~secret ~editor ~authorization:(authorization request) ~ticket with
       | Error refusal ->
         Log.Server.warn
           "a message about an edited workbook was refused: %s"
           (Office_editor.refusal_to_string refusal);
         not_admitted request reqd refusal
       | Ok (edit, Office_editor.Being_edited) ->
         heard_when_recorded edit Office_edit_saves.Opened
       | Ok (edit, Office_editor.Closed_unchanged) ->
         heard_when_recorded edit Office_edit_saves.Closed
       | Ok (edit, Office_editor.Not_saved { edited_at; still_open }) ->
         let detail = "the editor could not write the file" in
         Log.Server.error "an edited workbook was not saved: %s" detail;
         let (_ : bool) =
           recorded
             ~base_path
             ~heard_at
             edit
             (Office_edit_saves.File
                { edited_at; still_open; outcome = Office_edit_saves.Failed detail })
         in
         not_heard request reqd
       | Ok (edit, Office_editor.Saved { file; edited_at; still_open }) ->
         let outcome = taken_from_the_editor ~base_path edit file in
         let event = Office_edit_saves.File { edited_at; still_open; outcome } in
         (match outcome with
          | Office_edit_saves.Saved _ | Office_edit_saves.Unchanged ->
            heard_when_recorded edit event
          | Office_edit_saves.Failed detail ->
            Log.Server.error "an edited workbook was not saved: %s" detail;
            let (_ : bool) = recorded ~base_path ~heard_at edit event in
            ask_again request reqd))
;;

(* The signed copy of the message is in the header; the body says the same
   and is read to leave the connection ready for the next request. *)
let receive_save request reqd =
  Http.Request.read_body_async_with_limit
    reqd
    ~max_bytes:(Http.Request.max_body_bytes ())
    ~on_error:(function
      | Http.Request.Too_large _ -> refuse request reqd `Payload_too_large "message too large"
      | Http.Request.Internal _ -> refuse request reqd `Bad_request "message unreadable")
    ~on_body:(fun (_ : string) -> hear_news request reqd)
;;

let add_routes router =
  let from_the_editor = Server_route.Self_authenticated Route_access.Signed_office_editor in
  router
  |> Server_route.get (Server_route.Permission Attachments.read_permission) state_path show_state
  |> Server_route.prefix_post
       (Server_route.Permission Attachments.upload_permission)
       edits_prefix
       start_edit
  |> Server_route.prefix_post
       (Server_route.Permission Attachments.upload_permission)
       Office_editor.Trial.prefix
       try_a_save
  |> Server_route.prefix_get
       (Server_route.Permission Attachments.read_permission)
       Office_editor.saves_prefix
       list_saves
  |> Server_route.prefix_get from_the_editor Office_editor.documents_prefix serve_document
  |> Server_route.prefix_get from_the_editor Office_editor.Trial.prefix serve_trial
  |> Server_route.prefix_post from_the_editor Office_editor.saves_prefix receive_save
;;
