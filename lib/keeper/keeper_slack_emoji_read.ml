module Rest = Slack_rest_client

let result_fields ?query emojis : (string * Yojson.Safe.t) list =
  let found =
    match query with
    | None | Some "" -> emojis
    | Some query ->
      let matches name = String_util.contains_substring_ci name query in
      List.filter
        (fun { Rest.emoji_name; alias_of } ->
           matches emoji_name || Option.fold ~none:false ~some:matches alias_of)
        emojis
  in
  let names, aliases =
    List.partition_map
      (fun { Rest.emoji_name; alias_of } ->
         match alias_of with
         | None -> Either.Left (`String emoji_name)
         | Some name -> Either.Right (emoji_name, `String name))
      found
  in
  [ "surface", `String "slack"
  ; "mode", `String "emojis"
  ; "workspace_count", `Int (List.length emojis)
  ; "count", `Int (List.length found)
  ; "names", `List names
  ; "aliases", `Assoc aliases
  ]
;;
