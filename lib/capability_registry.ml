(** Capability_registry — canonical tool/capability SSOT.

    Public MCP tools and internal agent-facing tool surfaces are projections
    over one capability inventory. Some surfaces intentionally reuse the same
    tool name with a narrower schema (for example spawned-agent projections).
*)

open Masc_domain

module StringSet = Set_util.StringSet
module StringMap = Set_util.StringMap

type audience =
  | External_mcp_client
  | Spawned_managed_agent
  | Keeper_agent

type surface =
  | Public_mcp
  | Spawned_agent_mcp
  | Keeper
[@@deriving enumerate]

type projection = {
  surface : surface;
  tool_name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  backend_tool_name : string;
}

type capability_def = {
  capability_id : string;
  audiences : audience list;
  supports_audit_evidence : bool;
  supports_direct_user_discovery : bool;
  projections : projection list;
}

type capability_seed = {
  capability_id : string;
  audiences : audience list;
  supports_audit_evidence : bool;
  supports_direct_user_discovery : bool;
  projection : projection;
}

let require_unique_schemas ~label (schemas : Masc_domain.tool_schema list) =
  let duplicates, _ =
    List.fold_left
      (fun (duplicates, seen) (schema : Masc_domain.tool_schema) ->
        if StringSet.mem schema.name seen
        then schema.name :: duplicates, seen
        else duplicates, StringSet.add schema.name seen)
      ([], StringSet.empty) schemas
  in
  match duplicates with
  | [] -> schemas
  | names ->
    invalid_arg
      (Printf.sprintf "%s: duplicate tool schema(s): %s"
         label
         (names |> List.sort_uniq String.compare |> String.concat ", "))

let surface_to_string = function
  | Public_mcp -> "public_mcp"
  | Spawned_agent_mcp -> "spawned_agent_mcp"
  | Keeper -> "keeper"

let require_unique_projections ~label projections =
  let duplicates, _ =
    List.fold_left
      (fun (duplicates, seen) (projection : projection) ->
        let key =
          Printf.sprintf "%s|%s"
            (surface_to_string projection.surface)
            projection.tool_name
        in
        if StringSet.mem key seen
        then key :: duplicates, seen
        else duplicates, StringSet.add key seen)
      ([], StringSet.empty) projections
  in
  match duplicates with
  | [] -> projections
  | keys ->
    invalid_arg
      (Printf.sprintf "%s: duplicate tool projection(s): %s"
         label
         (keys |> List.sort_uniq String.compare |> String.concat ", "))

let make_seed ?capability_id
    ?(audiences = [ External_mcp_client ]) ?(supports_audit_evidence = false)
    ?(supports_direct_user_discovery = true) ~surface ?backend_tool_name
    (schema : Masc_domain.tool_schema) : capability_seed =
  let backend_tool_name = Option.value ~default:schema.name backend_tool_name in
  {
    capability_id =
      Option.value ~default:backend_tool_name capability_id;
    audiences;
    supports_audit_evidence;
    supports_direct_user_discovery;
    projection =
      {
        surface;
        tool_name = schema.name;
        description = schema.description;
        input_schema = schema.input_schema;
        backend_tool_name;
      };
  }

let spawned_agent_public_tool_names =
  StringSet.of_list Tool_catalog_surfaces.spawned_agent_surface_tools

let public_projection_seeds_from (public_tool_source_schemas : Masc_domain.tool_schema list) :
    capability_seed list =
  let public_schemas =
    Tool_help_registry.canonicalize_schemas public_tool_source_schemas
  in
  let make_public_seed schema =
    let name = schema.Masc_domain.name in
    let spawned = StringSet.mem name spawned_agent_public_tool_names in
    let audiences =
      if spawned then [ External_mcp_client; Spawned_managed_agent ]
      else [ External_mcp_client ]
    in
    let seed ~surface ~supports_direct_user_discovery =
      make_seed ~audiences ~supports_audit_evidence:spawned
        ~supports_direct_user_discovery ~surface schema
    in
    let public = seed ~surface:Public_mcp ~supports_direct_user_discovery:true in
    if spawned then
      [ public; seed ~surface:Spawned_agent_mcp ~supports_direct_user_discovery:false ]
    else [ public ]
  in
  public_schemas |> List.concat_map make_public_seed

let keeper_projection_seeds : capability_seed list =
  Keeper_tool_descriptor.model_visible_descriptors ()
  |> List.concat_map (fun (descriptor : Keeper_tool_descriptor.t) ->
         Keeper_tool_descriptor.keeper_model_names descriptor
         |> List.map (fun model_name ->
                let schema : Masc_domain.tool_schema =
                  { name = model_name
                  ; description = descriptor.description
                  ; input_schema = descriptor.input_schema
                  }
                in
                make_seed ~capability_id:descriptor.capability_id
                  ~audiences:[ Keeper_agent ]
                  ~supports_audit_evidence:true
                  ~supports_direct_user_discovery:false
                  ~surface:Keeper
                  ~backend_tool_name:descriptor.internal_name
                  schema))

let all_projection_seeds_from (public_tool_source_schemas : Masc_domain.tool_schema list) :
    capability_seed list =
  public_projection_seeds_from public_tool_source_schemas
  @ keeper_projection_seeds

let all_capabilities_from (public_tool_source_schemas : Masc_domain.tool_schema list) :
    capability_def list =
  let seeds = all_projection_seeds_from public_tool_source_schemas in
  let tbl, ordered_ids =
    List.fold_left
      (fun (tbl, ordered_ids) (seed : capability_seed) ->
        match StringMap.find_opt seed.capability_id tbl with
        | None ->
            let def =
              {
                capability_id = seed.capability_id;
                audiences = Json_util.dedupe_keep_order seed.audiences;
                supports_audit_evidence = seed.supports_audit_evidence;
                supports_direct_user_discovery = seed.supports_direct_user_discovery;
                projections = [ seed.projection ];
              }
            in
            ( StringMap.add seed.capability_id def tbl,
              seed.capability_id :: ordered_ids )
        | Some existing ->
            let def =
              {
                capability_id = existing.capability_id;
                audiences =
                  Json_util.dedupe_keep_order (existing.audiences @ seed.audiences);
                supports_audit_evidence =
                  existing.supports_audit_evidence || seed.supports_audit_evidence;
                supports_direct_user_discovery =
                  existing.supports_direct_user_discovery
                  || seed.supports_direct_user_discovery;
                projections =
                  require_unique_projections
                    ~label:("capability " ^ seed.capability_id)
                    (existing.projections @ [ seed.projection ]);
              }
            in
            (StringMap.add seed.capability_id def tbl, ordered_ids))
      (StringMap.empty, []) seeds
  in
  List.rev ordered_ids |> List.filter_map (fun id -> StringMap.find_opt id tbl)

(* All registered tools pass through here unchanged. The public MCP surface
   is filtered at the profile level:
   [Mcp_server_eio_tool_profile.tool_schemas_for_profile] applies
   [Tool_catalog.is_public_mcp] to the Full profile. *)
let canonical_tool_schemas_from (public_tool_source_schemas : Masc_domain.tool_schema list) :
    Masc_domain.tool_schema list =
  require_unique_schemas ~label:"public tool catalog" public_tool_source_schemas
  |> Tool_help_registry.canonicalize_schemas

let visible_tool_schemas_from
    ?(include_hidden = false)
    (public_tool_source_schemas : Masc_domain.tool_schema list) : Masc_domain.tool_schema list =
  canonical_tool_schemas_from public_tool_source_schemas
  |> List.filter (fun (schema : Masc_domain.tool_schema) ->
         Tool_catalog.is_visible ~include_hidden schema.name)

type inventory_row = {
  name : string;
  backend : string;
  description : string;
  domain : Tool_domain.t;
  surfaces : surface list;
}

let inventory_from schemas =
  let row ~name ~backend ~description =
    let domain = (Tool_definition_embedded.load backend).domain in
    { name; backend; description; domain; surfaces = [] }
  in
  let rows =
    List.fold_left (fun rows (schema : Masc_domain.tool_schema) ->
      StringMap.add schema.name
        (row ~name:schema.name ~backend:schema.name ~description:schema.description)
        rows)
      StringMap.empty schemas
  in
  let projections =
    all_projection_seeds_from schemas
    |> List.map (fun seed -> seed.projection)
    |> require_unique_projections ~label:"tool inventory"
    |> List.filter (fun (p : projection) ->
         match p.surface with
         | Public_mcp -> Tool_catalog.is_public_mcp p.tool_name
         | Spawned_agent_mcp | Keeper -> true)
  in
  let add rows (p : projection) =
    let name = p.tool_name and backend = p.backend_tool_name in
    StringMap.update name (fun previous ->
      let entry =
        match previous with
        | None -> row ~name ~backend ~description:p.description
        | Some entry when String.equal entry.backend backend -> entry
        | Some entry ->
          invalid_arg (Printf.sprintf "tool %S projects both %S and %S" name entry.backend backend)
      in
      Some { entry with surfaces = p.surface :: entry.surfaces })
      rows
  in
  let rows =
    List.fold_left add rows projections |> StringMap.bindings
    |> List.map (fun (_, entry) -> { entry with surfaces = List.rev entry.surfaces })
  in
  let surface_json surface =
    let tools =
      List.filter_map
        (fun (p : projection) -> if p.surface = surface then Some (`String p.tool_name) else None)
        projections
    in
    surface_to_string surface,
    `Assoc [ "count", `Int (List.length tools); "tools", `List tools ]
  in
  rows, `Assoc (List.map surface_json all_of_surface)
