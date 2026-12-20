type 'a edit = 'a Group_membership_laws.edit = Keep | Store of 'a | Clear

let apply = Group_membership_laws.result

type t =
  { instructions : string option
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; network_mode : Keeper_types_profile_sandbox.network_mode option
  ; mention_targets : string list option
  ; board_interests : string list option
  ; activation_mode : Keeper_activation_mode.t option
  ; group : string edit
  ; sandbox_image : string edit
  ; microvm_backend : Keeper_microvm_backend.t edit
  ; remote_endpoint : string edit
  ; max_context_override : int edit
  ; skill_names : string list edit
  ; native_tool_posture : Runtime_native_tools.posture edit
  ; masc_tools_enabled : bool edit
  }

let empty =
  { instructions = None
  ; sandbox_profile = None
  ; network_mode = None
  ; mention_targets = None
  ; board_interests = None
  ; activation_mode = None
  ; group = Keep
  ; sandbox_image = Keep
  ; microvm_backend = Keep
  ; remote_endpoint = Keep
  ; max_context_override = Keep
  ; skill_names = Keep
  ; native_tool_posture = Keep
  ; masc_tools_enabled = Keep
  }
;;

let group_to_check patch = Group_membership_laws.group_to_check patch.group

let for_manifest ~created ~profile_group patch =
  let named = match patch.group with Keep -> false | Store _ | Clear -> true in
  let group =
    Group_membership_laws.keeper_up_edit named created (group_to_check patch) profile_group
  in
  { patch with group }
;;

let field key encode change fields =
  match change with
  | Keep -> fields
  | Clear -> (key, Keeper_toml_loader.Remove) :: fields
  | Store value -> (key, Keeper_toml_loader.Set (encode value)) :: fields
;;

let optional key encode value =
  field key encode (match value with None -> Keep | Some value -> Store value)
;;

let edits patch =
  let open Keeper_toml_loader in
  let text value = Toml_string value in
  let names values = Toml_string_array values in
  []
  |> optional "instructions" text patch.instructions
  |> optional "sandbox_profile"
       (fun value -> text (Keeper_types_profile_sandbox.sandbox_profile_to_string value))
       patch.sandbox_profile
  |> optional "network_mode"
       (fun value -> text (Keeper_types_profile_sandbox.network_mode_to_string value))
       patch.network_mode
  |> optional "mention_targets" names patch.mention_targets
  |> optional "board_interests" names patch.board_interests
  |> optional "activation_mode"
       (fun mode -> text (Keeper_activation_mode.to_string mode)) patch.activation_mode
  |> field "sandbox_image" text patch.sandbox_image
  |> field "microvm_backend"
       (fun backend -> text (Keeper_microvm_backend.to_string backend)) patch.microvm_backend
  |> field "remote_endpoint" text patch.remote_endpoint
  |> field "group" text patch.group
  |> field "max_context_override" (fun value -> Toml_int value) patch.max_context_override
  |> field "skills.names" names patch.skill_names
  |> field "tools.native"
       (fun posture -> text (Runtime_native_tools.to_string posture)) patch.native_tool_posture
  |> field "tools.masc_enabled" (fun enabled -> Toml_bool enabled) patch.masc_tools_enabled
;;
