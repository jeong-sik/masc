let descriptor_for_tool_name tool_name =
  let stripped = Tool_transport_prefix.strip tool_name in
  match Keeper_tool_descriptor.find_public stripped with
  | Some descriptor -> Some descriptor
  | None ->
    (match Keeper_tool_descriptor.descriptors_for_internal stripped with
     | descriptor :: _ -> Some descriptor
     | [] -> None)
;;

let internal_name tool_name = function
  | Some descriptor -> Some descriptor.Keeper_tool_descriptor.internal_name
  | None ->
    let stripped = Tool_transport_prefix.strip tool_name in
    Option.map
      Tool_schemas_misc.mcp_runtime_tool_name
      (Tool_schemas_misc.mcp_runtime_operation_of_tool_name stripped)
;;

let public_names_for_internal internal_name =
  Keeper_tool_descriptor.public_descriptors_for_internal internal_name
  |> List.concat_map Keeper_tool_descriptor.public_names_of_descriptor
  |> Keeper_types_profile_toml_normalizers.dedupe_keep_order
;;

let public_name_for_internal internal_name =
  match public_names_for_internal internal_name with
  | first :: _ -> Some first
  | [] -> None
;;

module String_set = Set.Make (String)

let public_names_for_allowed_internal_names internal_names =
  let allowed = String_set.of_list internal_names in
  Keeper_tool_descriptor.public_descriptors
  |> List.filter (fun (descriptor : Keeper_tool_descriptor.t) ->
    String_set.mem descriptor.internal_name allowed)
  |> List.concat_map Keeper_tool_descriptor.public_names_of_descriptor
  |> Keeper_types_profile_toml_normalizers.dedupe_keep_order
;;

module Inventory = Tool_dispatch.Snapshot

let capability_at inventory kind tool_name descriptor =
  let has name = Tool_capability.allows (Tool_catalog.metadata_at inventory name) kind in
  has tool_name ||
  match internal_name tool_name descriptor with
  | Some name -> not (String.equal name tool_name) && has name
  | None -> false
;;

let capability_has kind tool_name =
  let descriptor = descriptor_for_tool_name tool_name in
  match kind, Option.bind descriptor Keeper_tool_descriptor.readonly_static_hint with
  | Tool_capability.Read_only, Some readonly -> readonly
  | (Tool_capability.Read_only, None)
  | ((Tool_capability.Mcp_context_required | Tool_capability.Idempotent), _) ->
    capability_at (Inventory.current ()) kind tool_name descriptor
;;

let requires_mcp_session ~selected tool_name =
  let descriptor = descriptor_for_tool_name tool_name in
  let requires inventory =
    capability_at inventory Tool_capability.Mcp_context_required tool_name descriptor in
  requires selected ||
  let current = Inventory.current () in
  not (Inventory.same selected current) && requires current
;;

let descriptor_and_input_for_tool_call ~tool_name ~input =
  let stripped = Tool_transport_prefix.strip tool_name in
  match Keeper_tool_descriptor.find_public stripped with
  | Some descriptor ->
    Some
      ( descriptor
      , Keeper_tool_descriptor.translate_input_for_descriptor descriptor input )
  | None ->
    (match Keeper_tool_descriptor.descriptors_for_internal stripped with
     | descriptor :: _ -> Some (descriptor, input)
     | [] -> None)
;;

let validate_descriptor_input ~tool_name
      (descriptor : Keeper_tool_descriptor.t) input
  =
  Tool_input_validation.validate_args
    ~internal_name:descriptor.internal_name
    ~schema:descriptor.input_schema
    ~name:tool_name
    ~args:input
    ()
;;

let prepared_input ~validate (descriptor : Keeper_tool_descriptor.t) ~input =
  let translate =
    Keeper_tool_descriptor.translate_input_for_descriptor descriptor
  in
  match descriptor.input_translation with
  | Keeper_tool_descriptor.Identity
      Keeper_tool_descriptor.Validate_once_before_translation ->
    validate input
  | Keeper_tool_descriptor.Identity
      Keeper_tool_descriptor.Validate_once_after_translation ->
    validate (translate input)
  | Keeper_tool_descriptor.Shape_changing _ ->
    Result.map translate (validate input)
;;

let prepare_model_input_for_descriptor ~tool_name descriptor ~input =
  prepared_input ~validate:(validate_descriptor_input ~tool_name descriptor) descriptor ~input
;;

(* The descriptor the model is offered under [tool_name], matched after
   [Tool_transport_prefix.strip]. A name only registered for a descriptor is
   not one. *)
let model_name_descriptor ~tool_name =
  let stripped = Tool_transport_prefix.strip tool_name in
  List.find_opt
    (fun descriptor ->
       Keeper_tool_descriptor.keeper_model_names descriptor
       |> List.exists (String.equal stripped))
    (Keeper_tool_descriptor.all_descriptors ())
;;

let validated_descriptor_and_input_for_tool_call ~tool_name ~input =
  Option.map
    (fun (descriptor : Keeper_tool_descriptor.t) ->
       let validate args =
         Tool_input_validation.check_args
           ~internal_name:descriptor.internal_name
           ~schema:descriptor.input_schema
           ~name:(Tool_transport_prefix.strip tool_name)
           ~args
       in
       prepared_input ~validate descriptor ~input
       |> Result.map (fun prepared -> descriptor, prepared))
    (model_name_descriptor ~tool_name)
;;

let readonly_for_tool_call ~tool_name ~input =
  match descriptor_and_input_for_tool_call ~tool_name ~input with
  | Some (descriptor, input) ->
    (match Keeper_tool_descriptor.readonly_for_input descriptor ~input with
     | Some _ as decision -> decision
     | None -> Keeper_tool_descriptor.readonly_static_hint descriptor)
  | None -> None
;;

type runtime_decision_outcome =
  | Route_hit of { internal : string }
  | Already_internal of { canonical : string }
  | Miss

let runtime_decision name =
  let stripped = Tool_transport_prefix.strip name in
  match Keeper_tool_descriptor.find_public stripped with
  | Some descriptor -> Route_hit { internal = descriptor.internal_name }
  | None ->
    (match descriptor_for_tool_name stripped with
     | Some descriptor ->
       Already_internal { canonical = descriptor.internal_name }
     | None ->
       (match
          Tool_schemas_misc.mcp_runtime_operation_of_tool_name stripped
        with
        | Some operation ->
          Already_internal
            { canonical = Tool_schemas_misc.mcp_runtime_tool_name operation }
        | None -> Miss))
;;

let canonical_tool_name name =
  match runtime_decision name with
  | Route_hit { internal } -> internal
  | Already_internal { canonical } -> canonical
  | Miss -> name
;;

