let declared name =
  Option.map
    (fun d -> d.Tool_definition_toml.same_turn_result)
    (Tool_definition_embedded.lookup name)
;;

let pointer_names =
  Tool_definition_toml.declarations Tool_definition_embedded.tree
  |> List.filter_map (fun (d : Tool_definition_toml.loaded) ->
    match d.same_turn_result with
    | Repeat_sent_as_pointer -> Some d.schema.name
    | Repeat_sent_whole -> None)
  |> List.sort String.compare
;;

let sent_as_pointer () = pointer_names
