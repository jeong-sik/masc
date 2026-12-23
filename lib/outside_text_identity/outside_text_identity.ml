module Laws = Outside_text_laws

type t = (Authz_types.User_id.t, string) Laws.identity

let kind : t -> string = function
  | Laws.Slack_account _ -> "slack_account"
  | Laws.Discord_account _ -> "discord_account"
  | Laws.Masc_person _ -> "masc_person"
  | Laws.Operator_console -> "operator_console"
  | Laws.Bot_app _ -> "bot_app"
  | Laws.Web_domain _ -> "web_domain"
  | Laws.Addon_output _ -> "addon_output"
  | Laws.Workspace -> "workspace"
  | Laws.Unknown_writer -> "unknown"
;;

let to_json (identity : t) : Yojson.Safe.t =
  let fields : (string * Yojson.Safe.t) list =
    match identity with
    | Laws.Slack_account (team, user) ->
      let team = match team with Some team -> `String team | None -> `Null in
      [ "team", team; "user", `String user ]
    | Laws.Discord_account user -> [ "user", `String user ]
    | Laws.Masc_person person ->
      [ "person", `String (Authz_types.User_id.to_string person) ]
    | Laws.Bot_app app -> [ "app", `String app ]
    | Laws.Web_domain domain -> [ "domain", `String domain ]
    | Laws.Addon_output (installation, output) ->
      [ "installation", `String installation; "output", `String output ]
    | Laws.Operator_console | Laws.Workspace | Laws.Unknown_writer -> []
  in
  `Assoc (("kind", `String (kind identity)) :: fields)
;;

let of_json (json : Yojson.Safe.t) : (t, string) result =
  let ( let* ) = Result.bind in
  match json with
  | `Assoc fields ->
    let text name =
      match List.assoc_opt name fields with
      | Some (`String value) -> Ok value
      | Some
          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null )
      | None ->
        Error (Printf.sprintf "writer identity needs a string %s" name)
    in
    let* kind = text "kind" in
    (match kind with
     | "slack_account" ->
       let* user = text "user" in
       (match List.assoc_opt "team" fields with
        | Some (`String team) -> Ok (Laws.Slack_account (Some team, user))
        | Some `Null -> Ok (Laws.Slack_account (None, user))
        | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) | None ->
          Error "writer identity needs a team, a string or null")
     | "discord_account" ->
       let* user = text "user" in
       Ok (Laws.Discord_account user)
     | "masc_person" ->
       let* person = text "person" in
       (match Authz_types.User_id.of_string person with
        | Ok person -> Ok (Laws.Masc_person person)
        | Error error -> Error ("writer identity person: " ^ Authz_id.error_to_string error))
     | "operator_console" -> Ok Laws.Operator_console
     | "bot_app" ->
       let* app = text "app" in
       Ok (Laws.Bot_app app)
     | "web_domain" ->
       let* domain = text "domain" in
       Ok (Laws.Web_domain domain)
     | "addon_output" ->
       let* installation = text "installation" in
       let* output = text "output" in
       Ok (Laws.Addon_output (installation, output))
     | "workspace" -> Ok Laws.Workspace
     | "unknown" -> Ok Laws.Unknown_writer
     | other -> Error ("unknown writer identity kind: " ^ other))
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "writer identity must be an object"
;;
