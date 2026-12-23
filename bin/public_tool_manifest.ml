let sorted_unique values =
  List.sort_uniq String.compare values

let () =
  let public_tool_names =
    Tool_catalog_surfaces.public_mcp_surface_tools
    |> sorted_unique
  in
  `Assoc [ ("public_tool_names", Json_encode.string_list public_tool_names) ]
  |> Yojson.Safe.pretty_to_channel stdout;
  output_char stdout '\n'
