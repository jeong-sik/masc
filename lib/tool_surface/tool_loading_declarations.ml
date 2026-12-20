let declared name =
  Option.map
    (fun d -> d.Tool_definition_toml.loading)
    (Tool_definition_embedded.lookup name)
;;

let required name = (Tool_definition_embedded.load name).loading
