include Keeper_config
include Keeper_types_profile_sandbox
include Keeper_types_profile_defaults
include Keeper_types_profile_toml_normalizers

(* The one table whose keys an operator chooses: each is a server name. A
   misspelled table name does not start with this and is still unknown. *)
let mcp_server_key_prefix = "keeper.tools.mcp_servers."

let declared_mcp_server_name key =
  if String.starts_with key ~prefix:mcp_server_key_prefix
  then (
    let start = String.length mcp_server_key_prefix in
    Some (String.sub key start (String.length key - start)))
  else None
;;

let detect_unknown_keeper_toml_keys (doc : Keeper_toml_loader.toml_doc) =
  doc
  |> List.map fst
  |> List.filter (fun key ->
    Option.is_none (Keeper_toml_key.of_full_name key)
    && Option.is_none (declared_mcp_server_name key))
  |> dedupe_keep_order

let toml_value_kind = function
  | Keeper_toml_loader.Toml_string _ -> "string"
  | Keeper_toml_loader.Toml_int _ -> "integer"
  | Keeper_toml_loader.Toml_float _ -> "float"
  | Keeper_toml_loader.Toml_bool _ -> "boolean"
  | Keeper_toml_loader.Toml_string_array _ -> "string array"
  | Keeper_toml_loader.Toml_array _ -> "array"
  | Keeper_toml_loader.Toml_table _ -> "table"
  | Keeper_toml_loader.Toml_inline_table _ -> "inline table"
  | Keeper_toml_loader.Toml_table_array _ -> "table array"
  | Keeper_toml_loader.Toml_offset_datetime _ -> "offset datetime"
  | Keeper_toml_loader.Toml_local_datetime _ -> "local datetime"
  | Keeper_toml_loader.Toml_local_date _ -> "local date"
  | Keeper_toml_loader.Toml_local_time _ -> "local time"
;;

let key_kind_of_value : Keeper_toml_loader.toml_value -> Keeper_toml_key.kind option = function
  | Toml_string _ -> Some String
  | Toml_bool _ -> Some Bool
  | Toml_int _ -> Some Int
  | Toml_string_array _ -> Some String_array
  | Toml_float _ | Toml_array _ | Toml_table _ | Toml_inline_table _ | Toml_table_array _
  | Toml_offset_datetime _ | Toml_local_datetime _ | Toml_local_date _ | Toml_local_time _ ->
    None
;;

let key_kind_word : Keeper_toml_key.kind -> string = function
  | String -> "string"
  | Bool -> "boolean"
  | Int -> "integer"
  | String_array -> "string array"
;;

(* [Keeper_toml_loader] answers for a wrong-typed value exactly as it does for
   an absent key, so a wrong type is refused here, before any read (#26622). *)
let validate_known_keeper_field_types doc =
  let mismatch (name, value) =
    Option.bind (Keeper_toml_key.of_full_name name) (fun key ->
      let expected = Keeper_toml_key.kind key in
      if key_kind_of_value value = Some expected
      then None
      else
        Some
          (Some key, Printf.sprintf
             "%s must be a TOML %s, got %s"
             name
             (key_kind_word expected)
             (toml_value_kind value)))
  in
  match List.find_map mismatch doc with
  | None -> Ok ()
  | Some error -> Error error
;;

let parse_profile_fields (doc : Keeper_toml_loader.toml_doc)
    : (keeper_profile_defaults, Keeper_toml_key.t option * string) result =
  let k = Keeper_toml_key.full_name in
  let reject key detail = Error (Some key, detail) in
  let str key = Keeper_toml_loader.toml_string_opt doc (k key) in
  let bool_ key = Keeper_toml_loader.toml_bool_opt doc (k key) in
  let int_ key = Keeper_toml_loader.toml_int_opt doc (k key) in
  let strs key = Keeper_toml_loader.toml_string_list doc (k key) in
  let has key = List.mem_assoc (k key) doc in
  let open Result.Syntax in
  (* A key whose value comes from a closed vocabulary is read once. The parsed
     value is what the cross-field checks below compare and what the record
     holds, so a spelling is not accepted in one place and read again in
     another. *)
  let closed key of_string ~invalid =
    match str key with
    | None -> Ok None
    | Some raw ->
      (match of_string raw with
       | Some value -> Ok (Some value)
       | None -> reject key (invalid raw))
  in
  let* () =
    match detect_unknown_keeper_toml_keys doc with
    | [] -> Ok ()
    | fields ->
        Error
          (None, Printf.sprintf
             "unknown keeper TOML keys: %s; accepted keys: %s"
             (String.concat ", " fields)
             (String.concat ", " (List.map k Keeper_toml_key.all)))
  in
  (* Do not use [strs] alone here: it maps an absent array and an explicit []
     to the same value. The profile contract gives those opposite meanings. *)
  let skill_names =
    if has Skills_names
    then Some (strs Skills_names |> dedupe_keep_order)
    else None
  in
  (* Same absent-versus-empty rule as [skills.names]: an absent array is
     every attached tool, an explicit [] is none of them. *)
  let attached_tool_allow =
    if has Tools_attached_allow
    then Some (strs Tools_attached_allow |> dedupe_keep_order)
    else None
  in
  (* Same absent-versus-empty rule as [skills.names] and [tools.attached_allow]:
     an absent array admits every model-visible built-in descriptor, while an
     explicit [] admits none of them. *)
  let tool_allow =
    if has Tools_allow
    then Some (strs Tools_allow |> dedupe_keep_order)
    else None
  in
  (* Unlike [tools.attached_allow] and [tools.allow], absent and explicit []
     mean the same thing here -- deny nothing -- so a plain list carries no
     lost distinction. *)
  let tool_deny = strs Tools_deny |> dedupe_keep_order in
  let* mcp_servers =
    List.fold_left
      (fun declared (key, value) ->
         let* declared = declared in
         match declared_mcp_server_name key with
         | None -> Ok declared
         | Some name ->
           (match Keeper_toml_loader.toml_string_opt doc key with
            | None ->
              Error
                (Printf.sprintf
                   "%s must be a TOML string, got %s"
                   key
                   (toml_value_kind value))
            | Some url ->
              (match Runtime_external_mcp_server.declare ~name ~url with
               | Ok server -> Ok (server :: declared)
               | Error detail ->
                 Error (Printf.sprintf "invalid %s: %s" key detail))))
      (Ok [])
      doc
    |> Result.map List.rev
    |> Result.map_error (fun detail -> None, detail)
  in
  let* () = validate_known_keeper_field_types doc in
  let* sandbox_profile =
    closed Sandbox_profile sandbox_profile_of_string ~invalid:(fun raw ->
      Printf.sprintf
        "invalid sandbox_profile '%s' (allowed: %s)"
        raw
        (String.concat ", " valid_sandbox_profile_strings))
  in
  let* network_mode =
    closed Network_mode network_mode_of_string ~invalid:(fun raw ->
      Printf.sprintf
        "invalid network_mode '%s' (allowed: %s)"
        raw
        (String.concat ", " valid_network_mode_strings))
  in
  (* The profile/mode compatibility rule, read from the type that owns both
     ({!Keeper_types_profile_sandbox.network_mode_rejection}) rather than
     restated here. It was restated here, and this was the only layer that
     ran it: the keeper_up write path never compared the two, so a create
     could produce a keeper TOML that this very function refused on the next
     load. *)
  let* () =
    match sandbox_profile, network_mode with
    | Some profile, Some mode -> (
        match network_mode_rejection profile mode with
        | Some message -> reject Keeper_toml_key.Network_mode message
        | None -> Ok ())
    | Some _, None | None, _ -> Ok ()
  in
  (* Phase 1 SSH lane (Task 1 review follow-up): [remote_endpoint] is only
     meaningful for the remote_ssh profile — it names an
     [exec.ssh.endpoints.<name>] registry entry that only the SSH dispatch
     branch consults. Setting it under any other profile (or none) is a
     typo, not an override, so the load rejects it with a named error
     instead of silently carrying a value nothing will read. No legacy TOML
     exists to break: the key itself was introduced by the SSH lane. *)
  let remote_endpoint = str Remote_endpoint in
  let* () =
    match sandbox_profile, remote_endpoint with
    | Some Remote_ssh, _ -> Ok ()
    | (None | Some (Docker | Micro_vm)), Some _ ->
        reject Keeper_toml_key.Remote_endpoint
          "remote_endpoint_requires_remote_ssh: keeper.remote_endpoint is \
           only valid with sandbox_profile = \"remote_ssh\""
    | (None | Some (Docker | Micro_vm)), None -> Ok ()
  in
  (* [microvm_backend] names which runtime supplies the guest, so it is only
     meaningful under sandbox_profile = "microvm". Set anywhere else it is a
     typo rather than an override, and carrying it silently would leave the
     operator believing a choice was made that nothing reads. An unknown
     spelling is refused by name rather than falling back to a runtime the
     keeper did not ask for -- the point of the key is that the isolation is
     the declared one. *)
  let* microvm_backend =
    match sandbox_profile, str Microvm_backend with
    | (None | Some (Docker | Micro_vm | Remote_ssh)), None -> Ok None
    | Some Micro_vm, Some raw ->
        (match Keeper_microvm_backend.of_string raw with
        | Some backend -> Ok (Some backend)
        | None ->
            reject Keeper_toml_key.Microvm_backend
              (Printf.sprintf
                 "microvm_backend_unknown: keeper.microvm_backend = %S is not \
                  one of: %s"
                 raw
                 (String.concat ", " Keeper_microvm_backend.valid_strings)))
    | (None | Some (Docker | Remote_ssh)), Some _ ->
        reject Keeper_toml_key.Microvm_backend
          "microvm_backend_requires_microvm: keeper.microvm_backend is only \
           valid with sandbox_profile = \"microvm\""
  in
  (* [observation_run] chooses the box a tool_execute runs in
     before the judge is asked. The spelling is checked whether or not a
     profile is declared; the profile pairing
     ({!Keeper_types_profile_sandbox.observation_run_rejection}) only when
     one is: a file without a profile is refused when its keeper boots
     (sandbox_profile is required). *)
  let* observation_run =
    closed Observation_run observation_run_of_string ~invalid:(fun raw ->
      Printf.sprintf
        "observation_run_unknown: keeper.observation_run = %S is not \
         one of: %s"
        raw
        (String.concat ", " valid_observation_run_strings))
  in
  let* () =
    match sandbox_profile, observation_run with
    | Some profile, Some run -> (
        match observation_run_rejection profile run with
        | Some message -> reject Keeper_toml_key.Observation_run message
        | None -> Ok ())
    | Some _, None | None, _ -> Ok ()
  in
  let* native_tool_posture =
    closed Tools_native Runtime_native_tools.of_string ~invalid:(fun raw ->
      Printf.sprintf
        "invalid keeper.tools.native '%s' (allowed: %s)"
        raw
        (String.concat ", " Runtime_native_tools.valid_posture_strings))
  in
  let* attached_tool_loading =
    closed Tools_attached_loading attached_tool_loading_of_string ~invalid:(fun raw ->
      Printf.sprintf
        "invalid keeper.tools.attached_loading '%s' (allowed: %s)"
        raw
        (String.concat ", " valid_attached_tool_loading_strings))
  in
  let* activation_mode =
    closed Activation_mode Keeper_activation_mode.of_string ~invalid:(fun _ ->
      "keeper.activation_mode must be manual, on_demand, or autonomous")
  in
  let* sandbox_image =
    match str Sandbox_image with
    | None -> Ok None
    | Some name ->
      (match Keeper_sandbox_image_catalog.name_error ~field:"keeper.sandbox_image" name with
       | None -> Ok (Some name)
       | Some detail -> reject Keeper_toml_key.Sandbox_image ("sandbox_image_invalid: " ^ detail))
  in
  let* max_context_override =
    match int_ Max_context_override with
    | None -> Ok None
    | Some value ->
      Keeper_config.validate_max_context_override_value value
      |> Result.map Option.some
      |> Result.map_error (fun detail -> Some Keeper_toml_key.Max_context_override, detail)
  in
  (* The guest's size, each dimension on its own: an unset one takes the
     workspace default (runtime.toml [sandbox]). A value that does not parse
     fails the load, as an unknown [microvm_backend] does, instead of booting
     the keeper on a size it did not ask for. *)
  let guest_dimension key parse raw =
    match raw with
    | None -> Ok None
    | Some raw ->
      parse raw
      |> Result.map Option.some
      |> Result.map_error (fun detail ->
        Some key,
        Printf.sprintf
          "%s_invalid: %s: %s"
          (snd (Keeper_toml_key.table_and_key key))
          (k key)
          detail)
  in
  let* microvm_memory =
    guest_dimension
      Microvm_memory
      Keeper_microvm_guest_size.memory_of_string
      (str Microvm_memory)
  in
  let* microvm_cpus =
    guest_dimension Microvm_cpus Keeper_microvm_guest_size.cpus_of_int (int_ Microvm_cpus)
  in
  let* docker_limits =
    let module Limits = Keeper_docker_limits in
    let* memory = guest_dimension Docker_memory Limits.memory_of_string (str Docker_memory) in
    let* pids_limit =
      guest_dimension Docker_pids_limit Limits.pids_limit_of_int (int_ Docker_pids_limit)
    in
    let* nofile_limit =
      guest_dimension Docker_nofile_limit Limits.nofile_limit_of_int (int_ Docker_nofile_limit)
    in
    let* tmpfs_size =
      guest_dimension Docker_tmpfs_size Limits.tmpfs_size_of_string (str Docker_tmpfs_size)
    in
    Ok { Limits.memory; pids_limit; nofile_limit; tmpfs_size }
  in
  let group = normalize_keeper_group (str Group) in
  Ok
    {
      id = None;
      manifest_path = None;
      group;
      instructions = str Instructions;
      activation_mode;
      mention_targets = strs Mention_targets;
      board_interests = normalize_board_interests (strs Board_interests);
      sandbox_profile;
      sandbox_image;
      network_mode;
      remote_endpoint;
      microvm_backend;
      microvm_memory;
      microvm_cpus;
      docker_limits;
      observation_run;
      max_context_override;
      telemetry_feedback_enabled = bool_ Telemetry_feedback_enabled;
      telemetry_feedback_window_hours = int_ Telemetry_feedback_window_hours;
      always_allow = bool_ Always_allow;
      voice_always_allow = bool_ Voice_always_allow;
      masc_tools_enabled = bool_ Tools_masc_enabled;
      native_tool_posture;
      skill_names;
      attached_tool_allow;
      attached_tool_loading;
      tool_allow;
      mac_apps = bool_ Tools_mac_apps;
      tool_deny;
      mcp_servers;
      meter = bool_ Meter;
    }
;;

let profile_defaults_of_toml doc =
  Result.map_error snd (parse_profile_fields doc)
;;
