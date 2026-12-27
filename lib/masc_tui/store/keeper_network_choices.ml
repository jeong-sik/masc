(* Use the server's host default only to evaluate the draft. The patch
   still contains just the fields the operator changed. *)
open Masc_tui_protocol
module W = Wire_config
module Profile = Keeper_types_profile_sandbox

let profile_key = "keeper.sandbox_profile"
let backend_key = "keeper.microvm_backend"

let find (schema : W.config_schema) key =
  List.find_map (fun (section : W.schema_section) ->
    List.find_opt (fun (field : W.schema_field) -> String.equal key field.full_key)
      section.fields) schema.sections

let scalar = function
  | W.Val_string value -> Some value
  | W.Val_null | W.Val_bool _ | W.Val_int _ | W.Val_float _ | W.Val_string_list _
  | W.Val_secret _ | W.Val_structured _ -> None

let selected ~staged (field : W.schema_field) =
  match staged field.full_key with
  | Some (W.Set_scalar { value; _ }) -> Some value
  | Some (W.Remove_key _ | W.Set_int _ | W.Set_float _ | W.Set_bool _ | W.Set_string_array _) -> None
  | None -> if field.provenance = W.Prov_default then None else scalar field.value

let permitted ~staged schema policy_backends =
  let profile = Option.bind (find schema profile_key) (selected ~staged) in
  let profile = Option.bind profile Profile.sandbox_profile_of_string in
  let backend = Option.bind (find schema backend_key) (fun field ->
    match selected ~staged field with
    | Some _ as chosen -> chosen
    | None -> Option.bind field.default_value scalar)
  in
  fun raw ->
    match profile, Profile.network_mode_of_string raw with
    | _, None -> false
    | None, Some Profile.Network_policy -> false
    | None, Some (Profile.Network_none | Profile.Network_inherit) -> true
    | Some profile, Some mode ->
        Option.is_none (Profile.network_mode_rejection profile mode)
        && (match mode with
            | Profile.Network_none | Profile.Network_inherit -> true
            | Profile.Network_policy ->
                Option.fold ~none:false ~some:(fun id -> List.mem id policy_backends) backend)

(* An editor row may already have been filtered for an earlier draft.
   Both editing and saving must use the server's full list. *)
let network_field schema =
  Option.bind (find schema W.keeper_network_key) (fun field ->
    match field.kind with
    | W.Field_network_mode { options; policy_backends } -> Some (field, options, policy_backends)
    | W.Field_enum _ | W.Field_bool | W.Field_int _ | W.Field_float _ | W.Field_text
    | W.Field_string | W.Field_string_list | W.Field_secret | W.Field_structured -> None)

let editor_field ~staged schema (field : W.schema_field) =
  if not (String.equal field.full_key W.keeper_network_key) then field
  else
    match network_field schema with
    | Some (_, options, policy_backends) ->
        let options = List.filter (permitted ~staged schema policy_backends) options in
        { field with kind = W.Field_network_mode { options; policy_backends } }
    | None -> { field with kind = W.Field_enum [] }

(* A restored creation draft can be sent before the new schema arrives.
   Only an explicit policy choice needs the server's proxy transports. *)
let without_choices ~staged =
  match staged W.keeper_network_key with
  | Some (W.Set_scalar { value; _ })
    when Profile.network_mode_of_string value = Some Profile.Network_policy ->
      Error "Load the Keeper schema before sending a policy network selection"
  | Some (W.Set_scalar _ | W.Remove_key _ | W.Set_int _ | W.Set_float _
         | W.Set_bool _ | W.Set_string_array _) | None -> Ok ()

(* A switch of runtime can invalidate a mode chosen earlier. Leave unrelated
   edits alone and check the complete choice before both preview and save. *)
let check_patch ~staged schema =
  let touched key = Option.is_some (staged key) in
  if not (List.exists touched [profile_key; backend_key; W.keeper_network_key])
  then Ok ()
  else
    match network_field schema with
    | Some (network, options, policy_backends) ->
        (match selected ~staged network with
         | None -> Ok ()
         | Some mode when List.mem mode options && permitted ~staged schema policy_backends mode -> Ok ()
         | Some mode ->
             Error (Printf.sprintf "Choose a sandbox and runtime that support network_mode=%s" mode))
    | None -> without_choices ~staged
