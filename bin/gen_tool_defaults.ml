(* Project the same embedded declarations that the binary publishes. The
   generated leaf has no runtime dependency on TOML, the host or a worker. *)

module Contract = Tool_input_contract

type value = Integer of int | Boolean of bool | Text of string

let type_name = function
  | Integer _ -> "int"
  | Boolean _ -> "bool"
  | Text _ -> "string"

let literal = function
  | Integer n -> string_of_int n
  | Boolean b -> string_of_bool b
  | Text s -> Printf.sprintf "%S" s

let identifier name =
  let letter = function 'A' .. 'Z' | 'a' .. 'z' -> true | _ -> false in
  if String.length name = 0 || not (letter name.[0])
     || not (String.for_all (function '_' | '0' .. '9' -> true | c -> letter c) name)
  then failwith (Printf.sprintf "tool default cannot be named in OCaml: %S" name);
  name

let default property =
  match property with
  | `Assoc fields -> List.assoc_opt "default" fields
  | _ -> None

(* Check the property's own domain. An omitted field does not participate
   in oneOf selection, and its default must not be injected into that choice. *)
let check name key property json =
  let schema =
    `Assoc [ "type", `String "object"; "properties", `Assoc [key, property] ]
  in
  match Contract.check_arguments ~contract:Declared_schema ~name ~schema ~args:(`Assoc [key, json]) with
  | Error e -> failwith (Printf.sprintf "%s.%s default: %s" name key e.message)
  | Ok _ ->
      match json with
      | `Int n -> Integer n
      | `Bool b -> Boolean b
      | `String s -> Text s
      | _ -> failwith (Printf.sprintf "%s.%s has an unsupported default" name key)

let properties (schema : Masc_domain.tool_schema) =
  let rec walk prefix object_schema =
    let required = Contract.required_names object_schema in
    Contract.schema_properties object_schema
    |> List.concat_map (fun (key, property) ->
        let path = prefix @ [key] in
        let own =
          match default property with
          | None -> None
          | Some json ->
              if List.mem key required then
                failwith (Printf.sprintf "%s.%s cannot be required and defaulted" schema.name key);
              Some (check schema.name key property json)
        in
        let items =
          match property with
          | `Assoc fields -> List.assoc_opt "items" fields
          | _ -> None
        in
        (path, own) :: (walk path property @ Option.fold ~none:[] ~some:(walk path) items))
  in
  walk [] schema.input_schema
  |> List.sort (fun (a, _) (b, _) -> List.compare String.compare a b)

let defaults fields =
  List.filter_map (fun (path, value) ->
    Option.map (fun v -> path, v) value) fields

let field_name path = String.uncapitalize_ascii (String.concat "__" (List.map identifier path))

let binding (tool : Tool_definition_toml.loaded) =
  let name = tool.schema.name in
  let declared = defaults (properties tool.schema) in
  let check_projection (projection : Masc_domain.tool_schema) =
    (* A projection can select an array while exposing only some of its
       item fields. Compare the complete path, including omitted defaults. *)
    let projected = properties projection in
    let visible = List.filter (fun (path, _) -> List.mem_assoc path projected) declared in
    if visible <> defaults projected then
      failwith (Printf.sprintf "%s defaults disagree with its projection" name)
  in
  Option.iter check_projection tool.keeper_projection;
  Option.iter check_projection tool.agent_core_projection;
  if declared = [] then None else Some (String.capitalize_ascii (identifier name), declared)

let write_interface out modules =
  let put fmt = Printf.fprintf out fmt in
  put "(** Generated from the built-in tool declarations. *)\n";
  put "type 'a field = private { key : string; default : 'a }\n";
  put "val read : (Yojson.Safe.t -> string -> 'a -> 'a) -> Yojson.Safe.t -> 'a field -> 'a\n";
  put "(** Use the existing decoder on validated arguments. Do not prefill requests. *)\n";
  List.iter (fun (name, values) ->
    put "\nmodule %s : sig\n" name;
    List.iter (fun (key, v) ->
      put "  val %s : %s field\n" (field_name key) (type_name v)) values;
    put "end\n") modules

let write_implementation out modules =
  let put fmt = Printf.fprintf out fmt in
  put "type 'a field = { key : string; default : 'a }\n";
  put "let read get args field = get args field.key field.default\n";
  List.iter (fun (name, values) ->
    put "\nmodule %s = struct\n" name;
    List.iter (fun (key, v) ->
      put "  let %s = { key = %S; default = %s }\n"
        (field_name key) (List.hd (List.rev key)) (literal v)) values;
    put "end\n") modules

let () =
  let modules =
    Tool_definition_toml.declarations Tool_definition_embedded.tree
    |> List.filter_map binding
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  (* These two surfaces feed the same decoder. *)
  if List.assoc "Execute" modules <> List.assoc "Tool_execute" modules then
    failwith "Execute defaults differ from tool_execute";
  Out_channel.with_open_bin Sys.argv.(1) (fun out -> write_interface out modules);
  Out_channel.with_open_bin Sys.argv.(2) (fun out -> write_implementation out modules)
