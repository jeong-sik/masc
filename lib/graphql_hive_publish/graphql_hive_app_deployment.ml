module W = Graphql_hive_schema_publish

type deployment =
  { target : Graphql_hive_settings.Target.t
  ; app_name : string
  ; app_version : string
  }

type document =
  { hash : string
  ; body : string
  }

let max_documents_per_request = 100

let create_mutation =
  {|mutation MascCreateAppDeployment($input: CreateAppDeploymentInput!) {
  createAppDeployment(input: $input) {
    ok { createdAppDeployment { status } }
    error { message details { appName appVersion } }
  }
}|}
;;

let add_documents_mutation =
  {|mutation MascAddDocumentsToAppDeployment($input: AddDocumentsToAppDeploymentInput!) {
  addDocumentsToAppDeployment(input: $input) {
    ok { appDeployment { status } }
    error { message details { index message } }
  }
}|}
;;

let activate_mutation =
  {|mutation MascActivateAppDeployment($input: ActivateAppDeploymentInput!) {
  activateAppDeployment(input: $input) {
    ok { isSkipped }
    error { message }
  }
}|}
;;

let request_body mutation { target; app_name; app_version } extra =
  let input =
    `Assoc
      ([ "target", `Assoc [ "byId", `String (Graphql_hive_settings.Target.to_string target) ]
       ; "appName", `String app_name
       ; "appVersion", `String app_version
       ]
       @ extra)
  in
  Yojson.Safe.to_string
    (`Assoc [ "query", `String mutation; "variables", `Assoc [ "input", input ] ])
;;

let create_body deployment = request_body create_mutation deployment []

let add_documents_body deployment documents =
  request_body
    add_documents_mutation
    deployment
    [ ( "documents"
      , `List
          (List.map
             (fun { hash; body } -> `Assoc [ "hash", `String hash; "body", `String body ])
             documents) )
    ]
;;

let activate_body deployment = request_body activate_mutation deployment []

type state =
  | Pending
  | Active
  | Retired

type rejection =
  { message : string
  ; details : string list
  }

type answer = (Masc_http_client.response, Masc_http_client.failure) result
type unanswered = rejection W.unanswered

let field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let string_field name json =
  match field name json with
  | Some (`String text) -> Some text
  | Some _ | None -> None
;;

let unreadable = Error (W.Stopped_by W.Unreadable_body)

(* A result type of these mutations holds [ok] or [error], the other null. *)
let read_payload ~retry_seconds ~mutation ~details answer =
  Result.bind (W.answered ~retry_seconds answer) (fun text ->
    match Yojson.Safe.from_string text with
    | exception Yojson.Json_error _ -> unreadable
    | json ->
      (match W.graphql_error_messages json with
       | _ :: _ as messages -> Error (W.Stopped_by (W.Errors_in_body messages))
       | [] ->
         (match Option.bind (field "data" json) (field mutation) with
          | None -> unreadable
          | Some payload ->
            (match field "error" payload, field "ok" payload with
             | Some (`Assoc _ as error), _ ->
               (match string_field "message" error with
                | None -> unreadable
                | Some message ->
                  let details =
                    Option.fold (field "details" error) ~none:[] ~some:details
                  in
                  Error (W.Stopped_by (W.Rejected { message; details })))
             | (Some `Null | None), Some (`Assoc _ as ok) -> Ok ok
             | _, _ -> unreadable))))
;;

let read_created ~retry_seconds answer =
  let details json =
    List.filter_map
      (fun name -> Option.map (fun text -> name ^ ": " ^ text) (string_field name json))
      [ "appName"; "appVersion" ]
  in
  Result.bind
    (read_payload ~retry_seconds ~mutation:"createAppDeployment" ~details answer)
    (fun ok ->
      match Option.bind (field "createdAppDeployment" ok) (string_field "status") with
      | Some "pending" -> Ok Pending
      | Some "active" -> Ok Active
      | Some "retired" -> Ok Retired
      | Some _ | None -> unreadable)
;;

let read_added ~retry_seconds ~documents answer =
  let details json =
    match field "index" json, string_field "message" json with
    | Some (`Int index), Some message ->
      let named =
        match List.find_opt (fun (at, _) -> at = index) (List.mapi (fun at d -> at, d) documents) with
        | Some (_, { hash; body = _ }) -> "document " ^ hash
        | None -> Printf.sprintf "document at %d" index
      in
      [ named ^ ": " ^ message ]
    | _, _ -> []
  in
  Result.map
    (fun (_ : Yojson.Safe.t) -> ())
    (read_payload ~retry_seconds ~mutation:"addDocumentsToAppDeployment" ~details answer)
;;

let read_activated ~retry_seconds answer =
  Result.map
    (fun (_ : Yojson.Safe.t) -> ())
    (read_payload
       ~retry_seconds
       ~mutation:"activateAppDeployment"
       ~details:(fun _ -> [])
       answer)
;;

let rejection_to_string { message; details } =
  String.concat "; " (List.map W.cut (message :: details))
;;

let stop_reason_to_string reason = W.describe_stop rejection_to_string reason
