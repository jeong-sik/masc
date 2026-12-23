module Http = Http_server_eio
module Item = Settings_item
module Capture = Server_settings_capture
module Plan = Server_settings_plan
module Apply = Server_settings_apply

let ( let* ) = Result.bind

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

let round_to_string = function
  | Item.First -> "first"
  | Item.After_keepers_start -> "after_keepers_start"
;;

let survey_row_to_yojson (item, held) =
  let held =
    match held with
    | Ok count -> [ "documents", `Int count; "error", `Null ]
    | Error error ->
      [ "documents", `Null; "error", `String (Capture.error_to_string error) ]
  in
  `Assoc
    ([ "item", `String (Item.to_string item)
     ; "selected_by_default", `Bool (Item.selected_by_default item)
     ; "round", `String (round_to_string (Item.round item))
     ]
     @ held)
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
  | Settings_arrival.Patch_enabled enabled ->
    `Assoc [ "kind", `String "patch_enabled"; "enabled", `Bool enabled ]
  | Settings_arrival.Addon_enabled enabled ->
    `Assoc [ "kind", `String "addon_enabled"; "enabled", `Bool enabled ]
  | Settings_arrival.Auto_sync enabled ->
    `Assoc [ "kind", `String "auto_sync"; "enabled", `Bool enabled ]
  | Settings_arrival.Next_due due_at ->
    `Assoc
      [ "kind", `String "next_due"; "due_at", `String (Time_codec.rfc3339_of_unix due_at) ]
  | Settings_arrival.Activation_mode mode ->
    `Assoc
      [ "kind", `String "activation_mode"
      ; "mode", Option.fold ~none:`Null ~some:Keeper_activation_mode.to_yojson mode
      ]
  | Settings_arrival.Goals_dropped goals ->
    `Assoc
      [ "kind", `String "goals_dropped"
      ; "goals", `List (List.map (fun goal -> `String goal) goals)
      ]
  | Settings_arrival.Tables_of_this_server tables ->
    `Assoc
      [ "kind", `String "tables_of_this_server"
      ; "tables", `List (List.map (fun table -> `String table) tables)
      ]
;;

let note_to_yojson = function
  | Plan.Needs_group group ->
    `Assoc [ "kind", `String "needs_group"; "group", `String group ]
  | Plan.Needs_services services ->
    `Assoc
      [ "kind", `String "needs_services"
      ; "services", `List (List.map (fun service -> `String service) services)
      ]
  | Plan.Allows_every_tool -> `Assoc [ "kind", `String "allows_every_tool" ]
  | Plan.Everyone_reads_transcripts -> `Assoc [ "kind", `String "everyone_reads_transcripts" ]
  | Plan.Approval_rules_off -> `Assoc [ "kind", `String "approval_rules_off" ]
  | Plan.Runs_without_asking -> `Assoc [ "kind", `String "runs_without_asking" ]
;;

let standing_to_yojson = function
  | Plan.Add -> `Assoc [ "kind", `String "add" ]
  | Plan.Same -> `Assoc [ "kind", `String "same" ]
  | Plan.Change { diff } -> `Assoc [ "kind", `String "change"; "diff", `String diff ]
  | Plan.Refused reason -> `Assoc [ "kind", `String "refused"; "reason", `String reason ]
;;

let plan_row_to_yojson (row : Plan.row) =
  `Assoc
    [ "item", `String (Item.to_string row.item)
    ; "name", `String (Settings_bundle.Document_name.to_string row.name)
    ; "standing", standing_to_yojson row.standing
    ; "seen", Option.fold ~none:`Null ~some:(fun digest -> `String digest) row.seen
    ; "changes", `List (List.map change_to_yojson row.changes)
    ; "notes", `List (List.map note_to_yojson row.notes)
    ]
;;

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

(* The object's fields, exactly those of [names]. *)
let exact_fields names = function
  | `Assoc fields
    when List.equal
           String.equal
           (List.sort String.compare names)
           (List.sort String.compare (List.map fst fields)) ->
    Ok (fun name -> List.assoc name fields)
  | _ -> Error ("expected an object with exactly: " ^ String.concat ", " names)
;;

let requested_object names body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error "expected a JSON object"
  | json -> exact_fields names json
;;

let bundle_of_yojson json =
  Settings_bundle.of_yojson json |> Result.map_error Settings_bundle.error_to_string
;;

let requested_bundle body =
  let* field = requested_object [ "bundle" ] body in
  bundle_of_yojson (field "bundle")
;;

let chosen_of_yojson json : (Apply.chosen, string) result =
  let* field = exact_fields [ "item"; "name"; "seen" ] json in
  let* item = item_of_yojson (field "item") in
  match field "name", field "seen" with
  | `String name, `Null -> Ok { Apply.item; name; seen = None }
  | `String name, `String digest -> Ok { Apply.item; name; seen = Some digest }
  | _ -> Error "name is a text, and seen is a text or null"
;;

let requested_apply body =
  let* field = requested_object [ "bundle"; "selected" ] body in
  let* bundle = bundle_of_yojson (field "bundle") in
  let* chosen =
    match field "selected" with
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
  in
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

let bundled_skills = Server_runtime_config_root_bootstrap.builtin_skills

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
         let keeper_caller = Server_routes_http_routes_activity.http_keeper_caller () in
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
;;
