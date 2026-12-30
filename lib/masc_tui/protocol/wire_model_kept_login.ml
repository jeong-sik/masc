let path = "/api/v1/runtime/models/logins/remove"

let body ~service ~login : Yojson.Safe.t =
  `Assoc [ ("service", `String service); ("kept_login", `String login) ]

type removed = { service : string; login : string }

let decode_removed ~service ~login json =
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields ~context:"account home removal"
      ~required:[ "ok"; "removed"; "service"; "kept_login" ] ~optional:[] json
  in
  match List.assoc_opt "ok" fields, List.assoc_opt "removed" fields,
        List.assoc_opt "service" fields, List.assoc_opt "kept_login" fields with
  | Some (`Bool true), Some (`String "account_home"), Some (`String name), Some (`String id)
    when String.equal name service && String.equal id login
         && not (String.equal (String.trim service) "")
         && not (String.equal (String.trim login) "") ->
      Ok { service; login }
  | _ -> Error "No matching login folder removal receipt"
