open Result.Syntax

type form = { payload : Yojson.Safe.t; has_occurrence : bool }

type input = Ssl_check | Submission of form

module Fields = Map.Make (String)

let is_form body =
  (* No JSON value can start with a form key and a literal '='. *)
  match String.index_opt body '=' with
  | Some i when i > 0 ->
      String.for_all (function
        | 'A'..'Z' | 'a'..'z' | '0'..'9' | '_' | '%' | '-' | '.' | '~' -> true
        | _ -> false) (String.sub body 0 i)
  | Some _ | None -> false

let decode_component raw =
  let hex = function '0'..'9' | 'a'..'f' | 'A'..'F' -> true | _ -> false in
  let rec valid i =
    if i = String.length raw then true
    else if raw.[i] <> '%' then valid (i+1)
    else i+2 < String.length raw && hex raw.[i+1] && hex raw.[i+2] && valid (i+3)
  in
  if not (valid 0) then Error "invalid Slack form escape"
  else
    let decoded = Uri.pct_decode (String.map (function '+' -> ' ' | c -> c) raw) in
    if String.is_valid_utf_8 decoded && not (String.contains decoded '\000') then Ok decoded
    else Error "invalid Slack form text"

let fields body =
  let rec add acc = function
    | [] -> Ok acc
    | field :: rest ->
        match String.index_opt field '=' with
        | None -> Error "missing Slack form value"
        | Some i ->
            let* name = decode_component (String.sub field 0 i) in
            let* value = decode_component (String.sub field (i+1) (String.length field-i-1)) in
            if name = "" || Fields.mem name acc then Error "ambiguous Slack form field"
            else add (Fields.add name value acc) rest
  in
  add Fields.empty (String.split_on_char '&' body)

let slash fields command =
  if String.length command < 2 || command.[0] <> '/'
     || String.exists (fun c -> c <= ' ' || c = '\127') command
  then Error "invalid Slack slash command"
  else
    let kept =
      ["api_app_id"; "team_id"; "team_domain"; "enterprise_id"; "channel_id";
       "channel_name"; "user_id"; "user_name"; "command"; "text"; "is_enterprise_install"]
      |> List.filter_map (fun name ->
        Option.map (fun value -> name, `String value) (Fields.find_opt name fields))
    in
    Ok { payload = `Assoc (("type", `String "slash_command") :: kept);
         has_occurrence = Option.value ~default:"" (Fields.find_opt "trigger_id" fields) <> "" }

let string fields name =
  match List.assoc_opt name fields with
  | Some (`String s) when not (String.contains s '\000') -> Some s
  | Some _ | None -> None

let present fields name =
  Option.fold ~none:false ~some:(fun s -> String.trim s <> "") (string fields name)

let strings fields names =
  List.filter_map (fun name ->
    Option.map (fun value -> name, `String value) (string fields name)) names

let nested fields key =
  match List.assoc_opt key fields with Some (`Assoc obj) -> obj | Some _ | None -> []

let action ~legacy = function
  | `Assoc a when present a (if legacy then "name" else "action_id") ->
      let kept = strings a ["type"; "action_id"; "block_id"; "action_ts"; "name"; "value"] in
      let value = function
        | `String s when not (String.contains s '\000') -> Some (`String s)
        | _ -> None in
      let option = function
        | `Assoc fields -> Option.map (fun v -> `Assoc ["value", `String v]) (string fields "value")
        | _ -> None in
      let select project key =
        match List.assoc_opt key a with
        | Some `Null -> Some (key, `Null)
        | Some raw -> Option.map (fun v -> key,v) (project raw)
        | None -> None in
      let many project = function
        | `List items ->
            let values = List.filter_map project items in
            if List.length values = List.length items then Some (`List values) else None
        | _ -> None in
      (* A deselection is observable. A missing or malformed selector
         must never become a request to clear a previous choice. *)
      let attrs =
        List.filter_map (select value) ["selected_user"; "selected_channel"; "selected_conversation";
                                        "selected_date"; "selected_time"]
        @ List.filter_map (select option) ["selected_option"]
        @ List.filter_map (select (many value)) ["selected_users"; "selected_channels"; "selected_conversations"]
        @ List.filter_map (select (many option)) ["selected_options"] in
      Ok (`Assoc (kept @ attrs), present a "action_ts")
  | _ -> Error "missing Slack action identity"

let actions fields =
  match string fields "type", List.assoc_opt "actions" fields with
  | Some (("block_actions" | "interactive_message") as kind), Some (`List (_::_ as values)) ->
      let rec collect acc occurrence = function
        | [] -> Ok (["actions", `List (List.rev acc)], occurrence)
        | a :: rest ->
            let* item, timed = action ~legacy:(kind = "interactive_message") a in
            collect (item::acc) (occurrence || timed) rest
      in
      collect [] false values
  | Some ("shortcut" | "message_action"), None when present fields "callback_id" ->
      Ok ([], false)
  | _ -> Error "unsupported Slack interaction"

let interaction raw =
  let* json = try Ok (Yojson.Safe.from_string raw)
    with Yojson.Json_error _ -> Error "invalid Slack interaction JSON" in
  let* _ = Lane_addon_json.canonical json in
  match json with
  | `Assoc fields ->
      let* items, timed = actions fields in
      let kept = strings fields ["type"; "api_app_id"; "callback_id"; "action_ts"; "message_ts"] in
      (* Workspace membership comes only from the payload's team. A user
         on a connected channel can belong to a different team. *)
      let ids =
        ["team"; "channel"; "enterprise"; "user"; "view"]
        |> List.filter_map (fun key ->
          let obj = nested fields key in
          if present obj "id" then
            let names = if key = "view" then ["id"; "callback_id"] else ["id"; "name"; "domain"] in
            Some (key, `Assoc (strings obj names))
          else None)
      in
      let container = strings (nested fields "container")
        ["type"; "channel_id"; "message_ts"; "thread_ts"; "view_id"] in
      let context = if container = [] then [] else ["container", `Assoc container] in
      Ok { payload = `Assoc (kept @ ids @ context @ items);
           has_occurrence = timed || present fields "trigger_id" || present fields "action_ts" }
  | _ -> Error "expected Slack interaction object"

let decode_form body =
  if not (is_form body) then Error "expected Slack form"
  else
    let* values = fields body in
    match Fields.find_opt "ssl_check" values with
    | Some "1" when Fields.for_all (fun k _ -> k = "ssl_check" || k = "token") values ->
        Ok Ssl_check
    | Some _ -> Error "invalid Slack SSL check"
    | None ->
        let+ form =
          match Fields.find_opt "command" values, Fields.find_opt "payload" values with
          | Some command, None -> slash values command
          | None, Some json when Fields.cardinal values = 1 -> interaction json
          | _ -> Error "expected a Slack command or interaction"
        in
        Submission form
