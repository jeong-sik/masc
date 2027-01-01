module Http = Http_server_eio
module Item = Settings_item
module Capture = Server_settings_capture
module Plan = Server_settings_plan
module Apply = Server_settings_apply
module Secrets = Server_settings_secrets

open Result.Syntax

let error_status = function
  | Capture.Invalid_base_path _ -> `Bad_request
  | Capture.Config_root_unavailable _
  | Capture.Read_failed _
  | Capture.Refused_document _
  | Capture.Invalid_bundle _ -> `Code 422
  | Capture.Lock_failed _ -> `Conflict
  | Capture.Owner_unread _ -> `Service_unavailable
;;

let failure message = `Assoc [ "ok", `Bool false; "error", `String message ]

let survey_row_to_yojson (item, held) =
  let held =
    match held with
    | Ok count -> [ "documents", `Int count; "error", `Null ]
    | Error error ->
      [ "documents", `Null; "error", `String (Capture.error_to_string error) ]
  in
  `Assoc (("item", `String (Item.to_string item)) :: held)
;;

let secret_place_to_yojson = function
  | Capture.Provider_inline_key provider ->
    `Assoc [ "kind", `String "provider_inline_key"; "provider", `String provider ]
  | Capture.Provider_header { provider; header } ->
    `Assoc
      [ "kind", `String "provider_header"
      ; "provider", `String provider
      ; "header", `String header
      ]
  | Capture.Repository_url repository ->
    `Assoc [ "kind", `String "repository_url"; "repository", `String repository ]
;;

let receipt_to_yojson (receipt : Capture.receipt) =
  `Assoc
    [ "ok", `Bool true
    ; "bundle", Settings_bundle.to_yojson receipt.bundle
    ; "secret_places", `List (List.map secret_place_to_yojson receipt.secret_places)
    ; "lock_warnings", `List (List.map (fun warning -> `String warning) receipt.lock_warnings)
    ]
;;

let item_of_yojson = function
  | `String text ->
    Option.to_result ~none:("unknown settings item: " ^ text) (Item.of_string text)
  | _ -> Error "an item is named by a text"
;;

let requested_items body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error "expected a JSON object"
  | `Assoc [ ("items", `List (_ :: _ as items)) ] ->
    List.fold_right
      (fun json chosen ->
        let* chosen = chosen in
        let* item = item_of_yojson json in
        Ok (item :: chosen))
      items
      (Ok [])
  | _ -> Error "expected one field, items, with at least one item"
;;

let change_to_yojson = function
  | Settings_arrival.Next_due due_at ->
    `Assoc
      [ "kind", `String "next_due"; "due_at", `String (Time_codec.rfc3339_of_unix due_at) ]
  | Settings_arrival.Goals_dropped goals ->
    `Assoc
      [ "kind", `String "goals_dropped"
      ; "goals", `List (List.map (fun goal -> `String goal) goals)
      ]
  | Settings_arrival.Key_files_of_this_server providers ->
    `Assoc
      [ "kind", `String "key_files_of_this_server"
      ; "providers", `List (List.map (fun provider -> `String provider) providers)
      ]
  | Settings_arrival.Tables_of_this_server tables ->
    `Assoc
      [ "kind", `String "tables_of_this_server"
      ; "tables", `List (List.map (fun table -> `String table) tables)
      ]
  | Settings_arrival.Settings_left_out settings ->
    `Assoc
      [ "kind", `String "settings_left_out"
      ; "settings", `List (List.map (fun setting -> `String setting) settings)
      ]
;;

(* What a document needs beside it is in the same file, and an apply names what
   was left out. An account can need this machine. *)
let note_to_yojson = function
  | Plan.Needs_group (_ : string)
  | Plan.Needs_keeper (_ : string)
  | Plan.Needs_services (_ : string list) -> None
  | Plan.Accounts_not_ready missing ->
    let row (provider, missing) =
      let of_kind kind fields =
        `Assoc (("provider", `String provider) :: ("missing", `String kind) :: fields)
      in
      match missing with
      | Plan.Key_file -> of_kind "key_file" []
      | Plan.Environment name -> of_kind "environment" [ "variable", `String name ]
      | Plan.Login -> of_kind "login" []
    in
    Some
      (`Assoc
          [ "kind", `String "accounts_not_ready"; "accounts", `List (List.map row missing) ])
;;

let standing_to_yojson = function
  | Plan.Add -> `Assoc [ "kind", `String "add" ]
  | Plan.Same -> `Assoc [ "kind", `String "same" ]
  | Plan.Change { diff } -> `Assoc [ "kind", `String "change"; "diff", `String diff ]
  | Plan.Refused reason -> `Assoc [ "kind", `String "refused"; "reason", `String reason ]
;;

let plan_row_fields (row : Plan.row) =
    [ "item", `String (Item.to_string row.item)
    ; "name", `String (Settings_bundle.Document_name.to_string row.name)
    ; "standing", standing_to_yojson row.standing
    ; "seen", Option.fold ~none:`Null ~some:(fun digest -> `String digest) row.seen
    ; "changes", `List (List.map change_to_yojson row.changes)
    ; "notes", `List (List.filter_map note_to_yojson row.notes)
    ]
;;

let plan_row_to_yojson row = `Assoc (plan_row_fields row)

let plan_to_yojson rows =
  `Assoc [ "ok", `Bool true; "rows", `List (List.map plan_row_to_yojson rows) ]
;;

let outcome_to_yojson = function
  | Apply.Written -> `Assoc [ "kind", `String "written" ]
  | Apply.Unchanged -> `Assoc [ "kind", `String "unchanged" ]
  | Apply.Refused reason -> `Assoc [ "kind", `String "refused"; "reason", `String reason ]
  | Apply.Conflict -> `Assoc [ "kind", `String "conflict" ]
  | Apply.Unconfirmed reason ->
    `Assoc [ "kind", `String "unconfirmed"; "reason", `String reason ]
;;

let applied_to_yojson rows =
  `Assoc
    [ "ok", `Bool true
    ; ( "rows"
      , `List
          (List.map
             (fun ({ chosen; outcome } : Apply.applied) ->
               `Assoc
                 [ "item", `String (Item.to_string chosen.item)
                 ; "name", `String chosen.name
                 ; "outcome", outcome_to_yojson outcome
                 ])
             rows) )
    ]
;;

let requested_fields ?(optional = []) required body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error "expected a JSON object"
  | json -> Json_decode_fields.object_fields ~context:"request" ~required ~optional json
;;

let requested_object names body =
  let+ fields = requested_fields names body in
  fun name -> List.assoc name fields
;;

let bundle_of_yojson json =
  Settings_bundle.of_yojson json |> Result.map_error Settings_bundle.error_to_string
;;

let requested_bundle body =
  let* field = requested_object [ "bundle" ] body in
  bundle_of_yojson (field "bundle")
;;

let chosen_of_yojson json : (Apply.chosen, string) result =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"selected document"
      ~required:[ "item"; "name"; "seen" ]
      json
  in
  let field name = List.assoc name fields in
  let* item = item_of_yojson (field "item") in
  match field "name", field "seen" with
  | `String name, `Null -> Ok { Apply.item; name; seen = None }
  | `String name, `String seen ->
    (* Another text than a digest is no document that changed here. *)
    let+ digest =
      Agent_core_sha256.of_hex seen
      |> Result.map_error (fun error ->
        "seen is the digest the preview gave: " ^ Agent_core_sha256.hex_error_to_string error)
    in
    { Apply.item; name; seen = Some (Agent_core_sha256.to_hex digest) }
  | _ -> Error "name is a text, and seen is a text or null"
;;

let selections = function
  | `List (_ :: _ as rows) ->
    List.fold_right
      (fun row rest ->
        let* rest = rest in
        let* chosen = chosen_of_yojson row in
        let same (other : Apply.chosen) =
          other.item = chosen.item && String.equal other.name chosen.name
        in
        if List.exists same rest
        then Error ("chosen twice: " ^ chosen.name)
        else Ok (chosen :: rest))
      rows
      (Ok [])
  | _ -> Error "selected must be a list of at least one document"
;;

let requested_apply body =
  let* field = requested_object [ "bundle"; "selected" ] body in
  let* bundle = bundle_of_yojson (field "bundle") in
  let* chosen = selections (field "selected") in
  Ok (bundle, chosen)
;;

let answer reqd result =
  let status, body =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      match result with
      | Ok (to_yojson, value) -> `OK, Yojson.Safe.to_string (to_yojson value)
      | Error (status, message) -> status, Yojson.Safe.to_string (failure message))
  in
  Http.Response.with_scoped_headers
    (("cache-control", "no-store") :: Http.Response.scoped_headers ())
    (fun () ->
      Http.Response.bytes ~status ~content_type:Http.Response.json_content_type body reqd)
;;

(* The files are read on the I/O pool and the document is written out on the
   CPU pool, so neither holds up the other requests. *)
let respond reqd read =
  answer reqd (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ read)
;;

let survey_to_yojson rows =
  `Assoc [ "ok", `Bool true; "items", `List (List.map survey_row_to_yojson rows) ]
;;

(* The secrets of the file. A passphrase is a field of the body and is in no answer
   and no log. *)

let secret_groups = function
  | `List (_ :: _ as names) ->
    List.fold_right
      (fun name rest ->
        let* rest = rest in
        match name with
        | `String text ->
          (match Settings_secrets.group_of_string text with
           | Some group -> Ok (group :: rest)
           | None -> Error ("unknown group: " ^ text))
        | _ -> Error "a group is a text")
      names
      (Ok [])
  | _ -> Error "groups must be a list of at least one group"
;;

let passphrase_of_yojson = function
  | `String text -> Settings_secrets.passphrase_of_string text
  | _ -> Error "passphrase must be a text"
;;

let secret_transfer_slots = Eio.Semaphore.make 1

let on_cpu name work =
  Eio.Semaphore.acquire secret_transfer_slots;
  Fun.protect
    ~finally:(fun () -> Eio.Semaphore.release secret_transfer_slots)
    (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name work)
;;

let export_secrets ~config body =
  let bad result = Result.map_error (fun message -> `Bad_request, message) result in
  let* field = requested_object [ "groups"; "passphrase" ] body |> bad in
  let* groups = secret_groups (field "groups") |> bad in
  let* passphrase = passphrase_of_yojson (field "passphrase") |> bad in
  let* { Secrets.secrets; left_out } =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Secrets.read ~config groups)
    |> Result.map_error (fun message -> `Internal_server_error, message)
  in
  let names = List.map Settings_secrets.name secrets in
  let* () =
    match
      List.find_opt
        (fun name -> List.compare_length_with (List.filter (String.equal name) names) 1 > 0)
        names
    with
    | None -> Ok ()
    | Some name -> bad (Error (Printf.sprintf "two secrets have the name %s" name))
  in
  let file = on_cpu __FUNCTION__ (fun () -> Settings_secrets.seal passphrase secrets) in
  let left_out_row ({ name; reason } : Secrets.left_out) =
    `Assoc [ "name", `String name; "reason", `String reason ]
  in
  Ok
    (`Assoc
        [ "ok", `Bool true
        ; "file", file
        ; "names", `List (List.map (fun name -> `String name) names)
        ; "left_out", `List (List.map left_out_row left_out)
        ])
;;

let opened_secrets field =
  let* passphrase = passphrase_of_yojson (field "passphrase") in
  on_cpu __FUNCTION__ (fun () -> Settings_secrets.unseal passphrase (field "file"))
  |> Result.map_error Settings_secrets.open_error_to_string
;;

(* The server reads references and the tokens of its connectors when it starts. *)
let waits_for_a_restart = function
  | Settings_secrets.References _
  | Settings_secrets.Discord_token _
  | Settings_secrets.Telegram_token _
  | Settings_secrets.Slack_app _ -> true
  | Settings_secrets.Env _
  | Settings_secrets.File _
  | Settings_secrets.Provider_key _ -> false
;;

let secret_row_to_yojson ({ secret; standing } : Secrets.row) =
  let standing =
    match standing with
    | Secrets.Add -> [ "kind", `String "add" ]
    | Secrets.Same -> [ "kind", `String "same" ]
    | Secrets.Refused reason -> [ "kind", `String "refused"; "reason", `String reason ]
  in
  `Assoc
    [ "group", `String Settings_secrets.(group_to_string (group secret))
    ; "name", `String (Settings_secrets.name secret)
    ; "standing", `Assoc standing
    ; "restart_required", `Bool (waits_for_a_restart secret)
    ]
;;

let preview_secrets ~config body =
  let+ secrets =
    let* field = requested_object [ "file"; "passphrase" ] body in
    opened_secrets field
  in
  let rows =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Secrets.plan ~config secrets)
  in
  `Assoc [ "ok", `Bool true; "rows", `List (List.map secret_row_to_yojson rows) ]
;;

let apply_secrets ~config ~agent body =
  let* field = requested_object [ "file"; "passphrase"; "selected" ] body in
  let* selected =
    match field "selected" with
    | `List (_ :: _ as names) ->
      List.fold_right
        (fun name rest ->
          let* rest = rest in
          match name with
          | `String name when not (List.mem name rest) -> Ok (name :: rest)
          | _ -> Error "selected must be names, each once")
        names
        (Ok [])
    | _ -> Error "selected must be a list of at least one name"
  in
  let+ secrets = opened_secrets field in
  let row ({ name; outcome } : Secrets.applied) =
    `Assoc [ "name", `String name; "outcome", outcome_to_yojson outcome ]
  in
  `Assoc
    [ "ok", `Bool true
    ; "rows", `List (List.map row (Secrets.apply ~config ~agent secrets selected))
    ]
;;

let bundled_skills = Server_runtime_config_root_bootstrap.builtin_skills

let secret_routes router =
  let route path respond router =
    Server_route.post
      (Server_route.Token_permission Masc_domain.CanAdmin)
      path
      (fun state agent _request reqd ->
        let config = Mcp_server.workspace_config state in
        Http.Request.read_body_async reqd (fun body ->
          respond ~config ~agent body |> Result.map (fun json -> Fun.id, json) |> answer reqd))
      router
  in
  let bad result = Result.map_error (fun message -> `Bad_request, message) result in
  router
  |> route "/api/v1/settings/transfer/secrets/export" (fun ~config ~agent:(_ : string) body -> export_secrets ~config body)
  |> route "/api/v1/settings/transfer/secrets/preview" (fun ~config ~agent:(_ : string) body ->
    preview_secrets ~config body |> bad)
  |> route "/api/v1/settings/transfer/secrets/apply" (fun ~config ~agent body -> apply_secrets ~config ~agent body |> bad)
;;

let workflow_file = function
  | `String text -> Server_workflow_toml.parse text
  | _ -> Error "toml must be a string"
;;

let draft_text = function
  | `String s when not (String.equal (String.trim s) "") -> Ok s
  | _ -> Error "expected non-empty text"
;;

let requested_draft body =
  let* field = requested_object [ "patch"; "wake"; "schedules" ] body in
  let text = draft_text in
  let target row =
    let* fields = Json_decode_fields.object_fields ~context:"schedule"
        ~required:[ "id"; "keeper" ] row in
    let* id = text (List.assoc "id" fields) in
    let+ keeper = text (List.assoc "keeper" fields) in
    id, keeper
  in
  let* patch_id = text (field "patch") in
  let* mode = text (field "wake") in
  let* wake =
    Patchbay_first_class.wake_mode_of_string mode |> Option.to_result ~none:"unknown wake mode"
  in
  match field "schedules" with
  | `List names ->
    let+ targets = Masc_result_list.map target names in
    patch_id, wake, targets
  | _ -> Error "expected schedules"
;;

let output_options ((outputs : Server_workflow_outputs.choices), keepers) =
  let row (choice : Server_workflow_outputs.choice) =
    `Assoc [ "installation_id", `String choice.lane.declaration_id
           ; "output", `String choice.lane.output
           ; "run_id", `String choice.run_id; "enabled", `Bool choice.enabled
           ; "patch_only", `Bool choice.patch_only ]
  in
  `Assoc [ "ok", `Bool true; "outputs", `List (List.map row outputs.available)
         ; "unreadable", `Int outputs.unreadable
         ; "keepers", `List (List.map (fun name -> `String name) keepers) ]
;;

let requested_output_draft body =
  let* fields = requested_fields ~optional:[ "patch_only" ]
    [ "patch"; "keeper"; "instructions"; "installation_id"; "output"; "run_id"; "enabled" ] body in
  let* patch_only =
    match List.assoc_opt "patch_only" fields with
    | None -> Ok false
    | Some (`Bool current) -> Ok current
    | Some _ -> Error "patch_only must be a boolean"
  in
  let field key = List.assoc key fields in
  let text key = draft_text (field key) in
  let* declaration_id = text "installation_id" in
  let* output = text "output" in
  let* lane = Runtime_schema.addon_lane ~declaration_id ~output in
  let* run_id = text "run_id" in
  let* enabled = match field "enabled" with
    | `Bool value -> Ok value
    | _ -> Error "expected the current job's enabled flag" in
  let* patch_id = text "patch" in
  let* keeper = text "keeper" in
  let+ instructions = text "instructions" in
  patch_id, keeper, instructions, { Server_workflow_outputs.lane; run_id; enabled; patch_only }
;;

let workflow_choice (c : Server_workflow_schedules.choice) =
  `Assoc [ "id", `String c.schedule.id; "keeper", `String c.schedule.keeper
         ; "delivery", `String (Server_workflow_toml.delivery_name c.schedule.delivery)
         ; "recurrence", Schedule_domain.recurrence_to_yojson c.recurrence
         ; "has_reply", `Bool c.has_reply
         ; "urgency", Option.fold ~none:`Null ~some:(fun u -> `String u)
             (Server_workflow_toml.urgency_name c.schedule.delivery) ]
;;

let workflow_plan (file : Server_workflow_toml.t) rows =
  let patches =
    match Settings_bundle.find_section file.documents Item.Patches with
    | None -> []
    | Some section ->
      List.filter_map (fun (doc : Settings_bundle.document) ->
        match Server_workflow_toml.read_patch doc with
        | Error _ -> None
        | Ok patch ->
          Some (`Assoc [ "name", `String (Settings_bundle.Document_name.to_string doc.name)
                       ; "enabled", `Bool patch.enabled
                       ; "operator_authority", `Bool (Patchbay_toml.has_operator_authority patch)
                       ; "cables", `Int (List.length patch.cables) ]))
        section.documents
  in
  let rows =
    Server_workflow_settings.in_save_order file rows
    |> List.map (fun (group, row) -> `Assoc (("save_group", `String group) :: plan_row_fields row))
  in
  `Assoc [ "ok", `Bool true; "rows", `List rows; "patches", `List patches ]
;;

let workflow_routes router =
  let module Workflow = Server_workflow_settings in
  let route path handle router =
    Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) path
      (fun state agent _request reqd ->
        let config = Mcp_server.workspace_config state in
        let keeper_caller = Server_auth_context.keeper_caller () in
        Http.Request.read_body_async reqd (handle reqd ~config ~agent ~keeper_caller))
      router
  in
  let bad result = Result.map_error (fun reason -> `Bad_request, reason) result in
  let as_file text = `Assoc [ "ok", `Bool true; "toml", `String text ] in
  let exported (file : Workflow.exported) =
    `Assoc [ "ok", `Bool true; "toml", `String file.toml; "omitted", `Int file.omitted
           ; "schedules", `List (List.map workflow_choice file.choices)
           ; "lock_warnings", `List (List.map (fun w -> `String w) file.lock_warnings) ]
  in
  router
  |> route "/api/v1/settings/workflow/export" (fun reqd ~config ~agent:_ ~keeper_caller body ->
    respond reqd (fun () ->
      let* items = requested_items body |> bad in
      let+ file = Workflow.export ~config ~keeper_caller items |> bad in
      exported, file))
  |> route "/api/v1/settings/workflow/draft" (fun reqd ~config ~agent:_ ~keeper_caller body ->
    respond reqd (fun () ->
      let* patch_id, wake, targets = requested_draft body |> bad in
      let+ toml = Workflow.draft ~config ~keeper_caller ~patch_id ~wake targets |> bad in
      as_file, toml))
  |> route "/api/v1/settings/workflow/output-options" (fun reqd ~config ~agent:_ ~keeper_caller:_ body ->
    respond reqd (fun () ->
      let* _ = requested_object [] body |> bad in
      let+ options = Workflow.output_options ~config |> bad in
      output_options, options))
  |> route "/api/v1/settings/workflow/output-draft" (fun reqd ~config ~agent:_ ~keeper_caller:_ body ->
    respond reqd (fun () ->
      let* patch_id, keeper, instructions, choice = requested_output_draft body |> bad in
      let+ toml = Workflow.draft_output ~config ~patch_id ~keeper ~instructions choice |> bad in
      as_file, toml))
  |> route "/api/v1/settings/workflow/preview" (fun reqd ~config ~agent:_ ~keeper_caller body ->
    respond reqd (fun () ->
      let* field = requested_object [ "toml" ] body |> bad in
      let* file = workflow_file (field "toml") |> bad in
      let+ rows = Workflow.preview ~config ~keeper_caller file |> bad in
      workflow_plan file, rows))
  |> route "/api/v1/settings/workflow/apply" (fun reqd ~config ~agent ~keeper_caller body ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      let* field = requested_object [ "toml"; "selected" ] body in
      let* file = workflow_file (field "toml") in
      let+ selected = selections (field "selected") in
      file, selected)
    |> bad
    |> Result.map (fun (file, selected) ->
      applied_to_yojson, Workflow.apply ~config ~agent ~keeper_caller file selected)
    |> answer reqd)
;;

let add_routes router =
  router
  |> Server_route.get
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/settings/transfer/items"
       (fun state _agent _request reqd ->
         let config = Mcp_server.workspace_config state in
         respond reqd (fun () ->
           Ok (survey_to_yojson, Capture.survey ~config ~bundled_skills:(bundled_skills ()))))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/settings/transfer/export"
       (fun state _agent _request reqd ->
         let config = Mcp_server.workspace_config state in
         Http.Request.read_body_async reqd (fun body ->
           respond reqd (fun () ->
             let* items =
               requested_items body
               |> Result.map_error (fun message -> `Bad_request, message)
             in
             Capture.capture
               ~config
               ~masc_version:(Build_identity.current ()).Build_identity.release_version
               ~bundled_skills:(bundled_skills ())
               items
             |> Result.map (fun receipt -> receipt_to_yojson, receipt)
             |> Result.map_error (fun error ->
               error_status error, Capture.error_to_string error))))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/settings/transfer/preview"
       (fun state _agent _request reqd ->
         let config = Mcp_server.workspace_config state in
         Http.Request.read_body_async reqd (fun body ->
           respond reqd (fun () ->
             requested_bundle body
             |> Result.map (fun bundle ->
               plan_to_yojson, Plan.plan ~config ~bundled_skills:(bundled_skills ()) bundle)
             |> Result.map_error (fun message -> `Bad_request, message))))
  |> Server_route.post
       (Server_route.Token_permission Masc_domain.CanAdmin)
       "/api/v1/settings/transfer/apply"
       (fun state agent _request reqd ->
         let config = Mcp_server.workspace_config state in
         let keeper_caller = Server_auth_context.keeper_caller () in
         Http.Request.read_body_async reqd (fun body ->
           (* The saves run on this fiber, as they do for their own screens. *)
           Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> requested_apply body)
           |> Result.map (fun (bundle, chosen) ->
             ( applied_to_yojson
             , Apply.apply
                 ~config
                 ~agent
                 ~keeper_caller
                 ~bundled_skills:(bundled_skills ())
                 bundle
                 chosen ))
           |> Result.map_error (fun message -> `Bad_request, message)
           |> answer reqd))
  |> workflow_routes
  |> secret_routes
;;
