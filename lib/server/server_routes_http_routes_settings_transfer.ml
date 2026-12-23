module Http = Http_server_eio
module Item = Settings_item
module Capture = Server_settings_capture
module Plan = Server_settings_plan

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
  | _ -> Error "items: expected strings"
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
;;

let standing_to_yojson = function
  | Plan.Add -> `Assoc [ "kind", `String "add" ]
  | Plan.Same -> `Assoc [ "kind", `String "same" ]
  | Plan.Change { diff } -> `Assoc [ "kind", `String "change"; "diff", `String diff ]
  | Plan.Refused reason -> `Assoc [ "kind", `String "refused"; "reason", `String reason ]
  | Plan.Not_importable_yet -> `Assoc [ "kind", `String "not_importable_yet" ]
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

let requested_bundle body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error "expected a JSON object"
  | `Assoc [ ("bundle", json) ] ->
    Settings_bundle.of_yojson json |> Result.map_error Settings_bundle.error_to_string
  | _ -> Error "expected one field, bundle"
;;

(* The files are read on the I/O pool and the document is written out on the
   CPU pool, so neither holds up the other requests. *)
let respond reqd read =
  let result = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ read in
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
;;
