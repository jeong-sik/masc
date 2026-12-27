type profile =
  { reference : Skill_reference.t
  ; body_bytes : int
  ; discovery_bytes : int
  }

let tool_component_bytes (tool : Agent_core.Tool.t) =
  let schema = tool.schema in
  let input_schema =
    match schema.input_schema with
    | Some value -> value
    | None -> Agent_core.Types.params_to_input_schema schema.parameters
  in
  String.length schema.name
  + String.length schema.description
  + String.length (Yojson.Safe.to_string input_schema)
;;

let instruction_discovery_bytes reference description =
  String.length
    (Skill_reference.identity_to_yojson reference.Skill_reference.identity
     |> Yojson.Safe.to_string)
  + 2
  + String.length description
;;

let of_skill_with_reference reference (skill : Keeper_skill_catalog.skill) =
  { reference
  ; body_bytes = String.length skill.body
  ; discovery_bytes = instruction_discovery_bytes reference skill.description
  }
;;

let of_skill (skill : Keeper_skill_catalog.skill) =
  Option.map (fun reference -> of_skill_with_reference reference skill) skill.reference
;;

let of_catalog catalog =
  Keeper_skill_catalog.skills catalog |> List.filter_map of_skill
;;
