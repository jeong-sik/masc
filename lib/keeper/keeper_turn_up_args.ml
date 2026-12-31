(** Keeper_turn_up_args -- parse and bundle tool arguments for keeper_up.

    Extracts all argument parsing from handle_keeper_up into a single
    record so that create/update branches receive structured data
    instead of 60+ local bindings. *)

open Tool_args
open Keeper_meta_contract
open Keeper_types_profile

module Patch = Keeper_manifest_patch

type parsed_args = {
  name : string;
  runtime_id_opt : string option;
  patch : Patch.t;
  egress_allow_opt : string list option;
  profile_defaults : keeper_profile_defaults;
  declarative_manifest_snapshot : declarative_manifest_snapshot;
  instructions_opt : string option;
}

let parse_sandbox_image_patch args =
  match Json_util.assoc_member_opt "sandbox_image" args with
  | None -> Ok Patch.Keep
  | Some `Null -> Ok Patch.Clear
  | Some (`String image) ->
    (match Keeper_sandbox_image_catalog.name_error ~field:"sandbox_image" image with
     | None -> Ok (Patch.Store image)
     | Some detail -> Error detail)
  | Some _ -> Error "sandbox_image must be an image catalog name or null"

let parse_tools_patch args =
  match Json_util.assoc_member_opt "tools" args with
  | None -> Ok (Patch.Keep, Patch.Keep)
  | Some (`Assoc fields) ->
      let duplicates =
        fields
        |> List.map fst
        |> List.sort String.compare
        |> List.fold_left
             (fun (previous, duplicates) key ->
                match previous with
                | Some prior when String.equal prior key -> Some key, key :: duplicates
                | _ -> Some key, duplicates)
             (None, [])
        |> snd
        |> List.sort_uniq String.compare
      in
      if duplicates <> []
      then Error ("duplicate tools field(s): " ^ String.concat ", " duplicates)
      else
        let unknown =
          List.filter_map
            (fun (key, _) ->
               if String.equal key "native" || String.equal key "masc_enabled"
               then None
               else Some key)
            fields
        in
        if unknown <> []
        then Error ("unsupported tools field(s): " ^ String.concat ", " unknown)
        else
          let native =
            match List.assoc_opt "native" fields with
            | None -> Ok Patch.Keep
            | Some `Null -> Ok Patch.Clear
            | Some (`String raw) ->
              (match Runtime_native_tools.of_string (String.trim raw) with
               | Some posture -> Ok (Patch.Store posture)
               | None ->
                 Error
                   (Printf.sprintf
                      "tools.native must be one of %s"
                      (String.concat ", " Runtime_native_tools.valid_posture_strings)))
            | Some other ->
              Error
                (Printf.sprintf
                   "tools.native must be a string or null (received %s)"
                   (Json_util.kind_name other))
          in
          let masc_enabled =
            match List.assoc_opt "masc_enabled" fields with
            | None -> Ok Patch.Keep
            | Some `Null -> Ok Patch.Clear
            | Some (`Bool b) -> Ok (Patch.Store b)
            | Some other ->
              Error
                (Printf.sprintf
                   "tools.masc_enabled must be a boolean or null (received %s)"
                   (Json_util.kind_name other))
          in
          (match native, masc_enabled with
           | Error e, _ | _, Error e -> Error e
           | Ok native_pair, Ok masc_pair -> Ok (native_pair, masc_pair))
  | Some other ->
    Error
      (Printf.sprintf
         "tools must be an object (received %s)"
         (Json_util.kind_name other))
;;

let parse_skills_patch args =
  match Json_util.assoc_member_opt "skills" args with
  | None -> Ok Patch.Keep
  | Some (`Assoc []) -> Ok Patch.Clear
  | Some (`Assoc [ ("names", `List values) ]) ->
    let rec collect acc index = function
      | [] -> Ok (Patch.Store (Json_util.dedupe_keep_order (List.rev acc)))
      | `String value :: rest -> collect (value :: acc) (index + 1) rest
      | bad :: _ ->
        Error
          (Printf.sprintf
             "skills.names[%d] must be a string (received %s)"
             index
             (Json_util.kind_name bad))
    in
    collect [] 0 values
  | Some (`Assoc fields) ->
    Error
      ("unsupported skills field(s): "
       ^ String.concat ", " (List.map fst fields))
  | Some other ->
    Error
      (Printf.sprintf
         "skills must be an object (received %s)"
         (Json_util.kind_name other))
;;

let parse_present_string_list_opt args key =
  match Json_util.assoc_member_opt key args with
  | None -> Ok None
  | Some (`List items) ->
      let rec collect acc index = function
        | [] -> Ok (Some (normalize_name_list (List.rev acc)))
        | `String value :: rest -> collect (value :: acc) (index + 1) rest
        | bad :: _ ->
            Error
              (Printf.sprintf "%s[%d] must be a string (received %s)" key
                 index (Json_util.kind_name bad))
      in
      collect [] 0 items
  | Some `Null -> Error (Printf.sprintf "%s must not be null" key)
  | Some other ->
      Error
        (Printf.sprintf "%s must be an array of strings (received %s)" key
           (Json_util.kind_name other))

let parse_runtime_id_opt args =
  match Json_util.assoc_member_opt "runtime_id" args with
  | None | Some `Null -> Ok None
  | Some (`String raw) ->
      let runtime_id = String.trim raw in
      if runtime_id = ""
      then Error "runtime_id must not be empty"
      else Ok (Some runtime_id)
  | Some other ->
      Error
        (Printf.sprintf
           "runtime_id must be a string (received %s)"
           (Json_util.kind_name other))

let parse_remote_endpoint args =
  match Json_util.assoc_member_opt "remote_endpoint" args with
  | None -> Ok Patch.Keep
  | Some `Null -> Ok Patch.Clear
  | Some (`String raw) ->
      let endpoint = String.trim raw in
      if endpoint = ""
      then Error "remote_endpoint must not be blank"
      else Ok (Patch.Store endpoint)
  | Some other ->
      Error
        (Printf.sprintf
           "remote_endpoint must be a string or null (received %s)"
           (Json_util.kind_name other))

let parse_group args =
  match Json_util.assoc_member_opt "group" args with
  | None -> Ok Patch.Keep
  | Some `Null -> Ok Patch.Clear
  | Some (`String raw) ->
      let group = String.trim raw in
      if group = "" then Ok Patch.Clear else Ok (Patch.Store group)
  | Some other ->
      Error
        (Printf.sprintf
           "group must be a string or null (received %s)"
           (Json_util.kind_name other))

let normalize_max_context_override_value v =
  if v = 0 then Ok Patch.Clear
  else Keeper_config.validate_max_context_override_value v |> Result.map (fun value -> Patch.Store value)

let parse_max_context_override args =
  match Json_util.assoc_member_opt "max_context_override" args with
  | None -> Ok Patch.Keep
  | Some `Null -> Ok Patch.Clear
  | Some (`Int v) ->
      normalize_max_context_override_value v
  | Some (`Intlit raw) -> (
      match int_of_string_opt raw with
      | Some v ->
          normalize_max_context_override_value v
      | None ->
          Error
            (Printf.sprintf
               "max_context_override must be an integer or null (received %s)"
               raw))
  | Some other ->
      Error
        (Printf.sprintf
           "max_context_override must be an integer or null (received %s)"
           (Json_util.kind_name other))

(* An example name can address a real Keeper. An example role can replace
   that Keeper's work. Leave those decisions to the operator along with
   where the Keeper runs and its network access: a host may have no Docker.
   Empty instructions let an update keep the saved role.
   Show the actual image and activation defaults so either can be changed. *)
let creation_stem =
  Printf.sprintf
    {json|{
  "name": "",
  "activation_mode": "%s",
  "sandbox_profile": "",
  "sandbox_image": "%s",
  "network_mode": "",
  "board_interests": [],
  "instructions": ""
}
|json}
    (Keeper_activation_mode.to_string Keeper_activation_mode.default)
    Keeper_sandbox_image_version.(base_embedded.name)
;;

(* The unknown-key contract, derived from the [parse] body below: every
   top-level key the parser consumes, and nothing else. A consumed-but-
   unlisted key would make the gate reject valid traffic; a listed-but-dead
   key would certify exactly the silent drop this gate exists to kill
   (R09: [turn_up_arg_unknown]). Keep exactly in sync with [parse]. *)
let known_turn_up_args =
  [ "name"
  ; "runtime_id"
  ; "activation_mode"
  ; "group"
  ; "mention_targets"
  ; "board_interests"
  ; "max_context_override"
  ; "sandbox_profile"
  ; "sandbox_image"
  ; "microvm_backend"
  ; "remote_endpoint"
  ; "network_mode"
  ; "egress_allow"
  ; "tools"
  ; "skills"
  ; "instructions"
  ]

(* Typed rejection naming every unrecognised key, so a caller that sends
   [merge_existing] / [keep_warm] / [stash_untracked] hears about it instead
   of watching the field vanish. *)
let turn_up_arg_unknown keys =
  tool_result_error
    ~class_:Tool_result.Policy_rejection
    (Printf.sprintf
       "[turn_up_arg_unknown] unknown keeper_up argument(s): %s (known arguments: %s)"
       (String.concat ", " (List.sort String.compare keys))
       (String.concat ", " (List.sort String.compare known_turn_up_args)))

(* Top-level envelope gate. Non-object envelopes pass here: the required-name
   check rejects them with the field it cannot find. *)
let validate_no_unknown_keys args =
  match args with
  | `Assoc fields ->
    let unknown =
      List.filter_map
        (fun (key, _) ->
           if List.exists (fun known -> String.equal known key) known_turn_up_args
           then None
           else Some key)
        fields
    in
    if unknown = [] then Ok () else Error (turn_up_arg_unknown unknown)
  | _ -> Ok ()

(* The Docker dispatchability probe [parse] runs for a Docker profile. The
   real one shells out to [docker info] and inspects the image; the test
   suite has no daemon and passes its own. *)
let docker_preflight_default ~image ~timeout_sec () =
  Keeper_sandbox_runtime.docker_preflight ~image:(Ok image) ~timeout_sec ()

;;

let parse_microvm_backend_patch args =
  match Json_util.assoc_member_opt "microvm_backend" args with
  | None -> Ok Patch.Keep
  | Some `Null -> Ok Patch.Clear
  | Some (`String raw) ->
    (match Keeper_microvm_backend.of_string raw with
     | Some backend -> Ok (Patch.Store backend)
     | None -> Error ("microvm_backend_unknown: expected "
                     ^ String.concat ", " Keeper_microvm_backend.valid_strings))
  | Some _ -> Error "microvm_backend must be a string or null"
;;

let parse_sandbox_profile args =
  match Json_util.assoc_member_opt "sandbox_profile" args with
  | None -> Ok None
  | Some (`String raw) ->
    (match sandbox_profile_of_string raw with
     | Some profile -> Ok (Some profile)
     | None ->
       Error
         (Printf.sprintf
            "invalid sandbox_profile: %S (expected: %s)"
            raw
            (String.concat ", " Keeper_types_profile.valid_sandbox_profile_strings)))
  | Some _ -> Error "sandbox_profile must be a string"
;;

(* An unparseable value is an error naming every accepted spelling, rendered
   from [valid_network_mode_strings] rather than a hand-typed list, so a new
   mode reaches the message without an edit here. *)
let parse_network_mode args =
  match Json_util.assoc_member_opt "network_mode" args with
  | None -> Ok None
  | Some (`String raw) ->
    (match network_mode_of_string raw with
     | Some mode -> Ok (Some mode)
     | None ->
       Error
         (Printf.sprintf
            "invalid network_mode: %S (expected: %s)"
            raw
            (String.concat ", " Keeper_types_profile.valid_network_mode_strings)))
  | Some _ -> Error "network_mode must be a string"
;;

(* Free text, so only the shape is checked. The empty string reads as absent,
   so the keeper TOML's instructions stay; a whitespace-only string is
   instructions like any other text. A non-string is refused rather than read
   as absent. *)
let parse_instructions args =
  match Json_util.assoc_member_opt "instructions" args with
  | None | Some (`String "") -> Ok None
  | Some (`String text) -> Ok (Some text)
  | Some _ -> Error "instructions must be a string"
;;

(* An explicit request wins over the TOML default. Neither source stating one
   returns [None]: omission is not a choice of isolation boundary, and callers
   report the missing field instead. *)
let resolve_sandbox_profile ?requested ~fallback () =
  match requested with
  | Some stated -> Some stated
  | None -> fallback

(* Persist the selected endpoint as an ordinary declaration, so later
   changes to the installation default cannot redirect a running Keeper. *)
let creation_patch ~base_path ~create_only ~snapshot args (patch : Patch.t) =
  let explicit = List.exists
      (fun key -> Option.is_some (Json_util.assoc_member_opt key args))
      [ "sandbox_profile"; "sandbox_image"; "microvm_backend"; "remote_endpoint"
      ; "network_mode"; "egress_allow" ]
  in
  match snapshot with
  | Declarative_manifest_present _ -> Ok patch
  | Declarative_manifest_missing when not create_only || explicit -> Ok patch
  | Declarative_manifest_missing ->
    let open Result.Syntax in
    let* endpoints = Keeper_sandbox_ssh.configured_endpoints ~base_path in
    let* selected = Exec_ssh_endpoint.creation_default endpoints in
    (match selected with
     | None -> Ok patch
     | Some endpoint ->
       Ok { patch with sandbox_profile = Some Remote_ssh
          ; remote_endpoint = Patch.Store endpoint.name
          ; network_mode = Some Network_inherit })
;;

let parse
    ?(docker_preflight = docker_preflight_default)
    ?(create_only = false)
    ?judged_keeper
    (ctx : _ context)
    (args : Yojson.Safe.t) :
    (parsed_args, tool_result) result =
  let name =
    match judged_keeper with
    | Some k -> Keeper_id.Keeper_name.to_string k
    | None -> get_string args "name" ""
  in
  if not (validate_name name) then
    Error (tool_result_error ~class_:Tool_result.Policy_rejection (invalid_name_error name))
  else
    match
      match Runtime_account_access.engine_keeper_admission name with
      | Runtime_account_access.Registered_operator_keeper -> Ok false
      | Runtime_account_access.Active_person_keeper _ -> Ok true
      | Runtime_account_access.Owner_disabled _ ->
        Error
          (tool_result_error ~class_:Tool_result.Policy_rejection
             "[person_keeper_owner_disabled] keeper owner is disabled in authz.jsonl")
      | Runtime_account_access.Unregistered_keeper ->
        Error
          (tool_result_error ~class_:Tool_result.Policy_rejection
             "[person_keeper_not_registered] keeper is not registered in authz.jsonl")
      | Runtime_account_access.Authz_uncertain ->
        Error
          (tool_result_error ~class_:Tool_result.Policy_rejection
             "[person_keeper_authz_uncertain] multi-account authorization zone is uncertain")
    with
    | Error result -> Error result
    | Ok is_person_keeper ->
    match validate_no_unknown_keys args with
    | Error result -> Error result
    | Ok () ->
    let mention_targets_opt_res = parse_present_string_list_opt args "mention_targets" in
    let board_interests_opt_res = parse_present_string_list_opt args "board_interests" in
    let runtime_id_opt_res = parse_runtime_id_opt args in
    let tools_patch_res = parse_tools_patch args in
    let skills_patch_res = parse_skills_patch args in
    match
      mention_targets_opt_res, board_interests_opt_res,
      runtime_id_opt_res, tools_patch_res, skills_patch_res
    with
    | Error e, _, _, _, _
    | _, Error e, _, _, _
    | _, _, Error e, _, _
    | _, _, _, Error e, _
    | _, _, _, _, Error e -> Error (tool_result_error ~class_:Tool_result.Policy_rejection e)
    | Ok mention_targets_opt,
      Ok board_interests_opt,
      Ok runtime_id_opt,
      Ok (native_tool_posture, masc_tools_enabled),
      Ok skill_names ->
    let activation_mode_result =
      match Json_util.assoc_member_opt "activation_mode" args with
      | None -> Ok None
      | Some (`String raw) ->
        (match Keeper_activation_mode.of_string raw with
         | Some mode -> Ok (Some mode)
         | None -> Error "activation_mode must be manual, on_demand, or autonomous")
      | Some _ -> Error "activation_mode must be a string"
    in
    match activation_mode_result with
    | Error message -> Error (tool_result_error ~class_:Tool_result.Policy_rejection message)
    | Ok activation_mode_opt ->
    match parse_sandbox_image_patch args with
    | Error message -> Error (tool_result_error ~class_:Tool_result.Policy_rejection message)
    | Ok sandbox_image_patch ->
    match parse_sandbox_profile args with
    | Error message -> Error (tool_result_error ~class_:Tool_result.Policy_rejection message)
    | Ok sandbox_profile_opt ->
    match parse_network_mode args with
    | Error message -> Error (tool_result_error ~class_:Tool_result.Policy_rejection message)
    | Ok network_mode_opt ->
    match parse_instructions args with
    | Error message -> Error (tool_result_error ~class_:Tool_result.Policy_rejection message)
    | Ok instructions_arg ->
    let max_context_override_res = parse_max_context_override args in
    let remote_endpoint_res = parse_remote_endpoint args in
    let group_res = parse_group args in
    (* The group this call stores has to name a group file that exists and
       reads. It is checked here so that a call naming no group file is
       refused before the profile's preflight runs. The commit checks it
       again under the group config lock
       ([Keeper_turn_up_config_persistence.commit_configuration]), and that
       check is the one that holds when the file is written: a group delete
       can land between this one and the write. *)
    let group_res =
      match group_res with
      | Ok (Patch.Store group) -> (
          match
            Keeper_group_config.resolve_stored_group
              ~config_root:
                (Config_dir_resolver.config_root_path_for_base_path
                   ~base_path:ctx.config.base_path)
                group
          with
          | Ok _ -> Ok (Patch.Store group)
          | Error error ->
              Error (Keeper_group_config.stored_group_error_to_string error))
      | (Ok (Patch.Keep | Patch.Clear) | Error _) as other -> other
    in
    let egress_allow_opt_res = parse_present_string_list_opt args "egress_allow" in
    match parse_microvm_backend_patch args with
    | Error message -> Error (tool_result_error ~class_:Tool_result.Policy_rejection message)
    | Ok microvm_backend_patch ->
    (* A file the strict load refuses is assessed with this call's edits
       applied: a patch that repairs it proceeds on the merged defaults, so
       a configuration the current build refuses stays repairable through
       the API. Fields whose own parse failed are left out of the merge;
       their errors still surface below, exactly as on a healthy file. *)
    let patch : Patch.t =
      { instructions = instructions_arg
      ; sandbox_profile = sandbox_profile_opt
      ; network_mode = network_mode_opt
      ; mention_targets = mention_targets_opt
      ; board_interests = board_interests_opt
      ; activation_mode = activation_mode_opt
      ; group = Result.value group_res ~default:Patch.Keep
      ; sandbox_image = sandbox_image_patch
      ; microvm_backend = microvm_backend_patch
      ; remote_endpoint = Result.value remote_endpoint_res ~default:Patch.Keep
      ; max_context_override = Result.value max_context_override_res ~default:Patch.Keep
      ; skill_names
      ; native_tool_posture
      ; masc_tools_enabled
      }
    in
    let profile_error error =
      tool_result_error ~class_:Tool_result.Policy_rejection (keeper_toml_load_error_to_string error)
    in
    let requested_edits = Patch.edits patch in
    match assess_declarative_materialization ~base_path:ctx.config.base_path
            ~name ~toml_edits:requested_edits with
    | Error error -> Error (profile_error error)
    | Ok { provisional = { profile_defaults; _ }; finish_repair } ->
    let effective_masc_tools_enabled =
      Patch.apply patch.masc_tools_enabled profile_defaults.masc_tools_enabled
    in
    let effective_native_posture =
      Patch.apply patch.native_tool_posture profile_defaults.native_tool_posture
    in
    let multi_account_tools_error =
      if not is_person_keeper
      then None
      else if effective_masc_tools_enabled = Some true
      then
        Some
          "[person_keeper_masc_tools_forbidden] person keepers in Multi_account mode cannot enable tools.masc_enabled"
      else
        match effective_native_posture with
        | Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) ->
          Some
            "[person_keeper_native_tools_forbidden] person keepers in Multi_account mode must keep tools.native = \"none\""
        | None | Some Runtime_native_tools.Native_none -> None
    in
    match multi_account_tools_error with
    | Some detail ->
      Error (tool_result_error ~class_:Tool_result.Policy_rejection detail)
    | None ->
    (* Person Keepers materialize restrictive defaults only after
       validating both explicit values and inherited defaults. *)
    let patch, final_edits =
      if not is_person_keeper then patch, requested_edits
      else
        let adjusted = { patch with
          masc_tools_enabled =
            (match effective_masc_tools_enabled with
             | None -> Patch.Store false
             | Some _ -> patch.masc_tools_enabled)
        ; native_tool_posture =
            (match effective_native_posture with
             | None -> Patch.Store Runtime_native_tools.Native_none
             | Some _ -> patch.native_tool_posture)
        } in
        adjusted, Patch.edits adjusted
    in
    match finish_repair final_edits with
    | Error error -> Error (profile_error error)
    | Ok { profile_defaults; manifest_snapshot = declarative_manifest_snapshot } ->
    match creation_patch ~base_path:ctx.config.base_path ~create_only
            ~snapshot:declarative_manifest_snapshot args patch with
    | Error detail -> Error (tool_result_error ~class_:Tool_result.Policy_rejection detail)
    | Ok patch ->
    let remote_endpoint_res = Result.map (fun _ -> patch.remote_endpoint) remote_endpoint_res in
    let sandbox_profile_opt = patch.sandbox_profile in
    let network_mode_opt = patch.network_mode in
    let profile_defaults =
      { profile_defaults with
        microvm_backend = Patch.apply patch.microvm_backend profile_defaults.microvm_backend
      ; sandbox_image = Patch.apply patch.sandbox_image profile_defaults.sandbox_image
      }
    in
    let effective_profile =
      resolve_sandbox_profile
        ?requested:sandbox_profile_opt
        ~fallback:profile_defaults.sandbox_profile
        ()
    in
    match profile_defaults.microvm_backend, effective_profile with
    | Some _, (None | Some (Docker | Remote_ssh)) ->
      Error (tool_result_error ~class_:Tool_result.Policy_rejection
        "microvm_backend_requires_microvm: microvm_backend is only valid with sandbox_profile = microvm; pass null to clear it when changing profiles")
    | None, _ | Some _, Some Micro_vm ->
    (* One of the call, the keeper TOML, or the manifest has to state a
       profile. There is no fallback. *)
    let sandbox_profile_error =
      match effective_profile with
      | Some profile ->
        (* A stated profile that runs a container also has to name its
           image (#37523). [profile_defaults] already carries this call's
           [sandbox_image] patch, so the call, the TOML or the manifest can
           each supply it; none of them is filled in for the caller. *)
        missing_required_sandbox_image_error ~keeper_name:name profile
          profile_defaults
      | None ->
        Some
          (missing_required_sandbox_profile_error
             ~keeper_name:name
             profile_defaults)
    in
    let instructions_opt =
      match instructions_arg with
      | Some _ -> instructions_arg
      | None -> profile_defaults.instructions
    in
    (* Whether the stated profile can dispatch at all. Config shape first
       (an endpoint on a non-SSH profile, a missing one on SSH), then the
       profile's own preflight where one exists. *)
    let sandbox_dispatch_error =
      match sandbox_profile_error, remote_endpoint_res, group_res with
      | Some _, _, _ -> None
      | None, Error error, _ -> Some error
      (* A group that names no group file refuses the call below. Nothing is
         dispatched for it, so the profile's preflight is not consulted. *)
      | None, Ok _, Error _ -> None
      | None, Ok endpoint, Ok _ ->
        (* [sandbox_profile_error] is [None] only when a profile was stated,
           so [effective_profile] is a [Some] every time control reaches
           here. Naming the other arm rather than defaulting keeps it that
           way: a later edit that admits an unstated profile has to answer
           this match. *)
        let endpoint_name =
          Patch.apply endpoint profile_defaults.remote_endpoint
        in
        (match effective_profile, endpoint_name with
         | None, _ -> None
         | Some Remote_ssh, None ->
           Some
             "remote_ssh_endpoint_missing: sandbox_profile=remote_ssh requires remote_endpoint"
         | Some Remote_ssh, Some endpoint_name ->
           (match
              Keeper_sandbox_ssh.resolve_endpoint_name
                ~base_path:ctx.config.base_path ~name:endpoint_name
            with
            | Error error -> Some error
            | Ok endpoint ->
              if not (Env_config_sandbox.Preflight.enabled ())
              then None
              else
                (match
                   Keeper_sandbox_ssh.create ~base_path:ctx.config.base_path
                     ~keeper_name:name ~endpoint ()
                 with
                 | Error error -> Some error
                 | Ok ssh ->
                   (match Keeper_sandbox_remote.check_admission_preflight ssh with
                    | Ok () -> None
                    | Error error -> Some error)))
         | Some (Docker | Micro_vm), Some _ ->
           Some
             "remote_endpoint_requires_remote_ssh: clear remote_endpoint or select sandbox_profile=remote_ssh"
         | Some Docker, None ->
           (* Same fail-closed as the [Remote_ssh] arm: a Docker keeper whose
              daemon, image or hardening the preflight cannot see is
              undispatchable, and admitting it only moves the refusal to its
              first Execute. new-keeper, 2026-09-02: admitted from the TUI in
              33 ms with no daemon on the host, two Execute failures on
              docker_container_probe_failed, purged eleven minutes later.
              [None] from the preflight is the master switch being off, which
              keeps the operator's opt-out. *)
           (* The name is resolved before the preflight and whatever its
              switch says: a name this host cannot resolve is refused where
              the keeper boots ([Keeper_sandbox_image_admission]), and keeper
              up starts the keeper it creates. The preflight then probes the
              build the name resolved to. *)
           (match
              Keeper_sandbox_image_resolver.resolve_in_workspace
                ~base_path:ctx.config.base_path
                ~store:Keeper_sandbox_image_catalog.Docker_daemon
                profile_defaults.sandbox_image

            with
            | Error error ->
              Some (Keeper_turn_sandbox_runtime.image_unresolved_message error)
            | Ok pinned ->
              (match
                 docker_preflight
                   ~image:pinned.Keeper_sandbox_image_catalog.reference
                   ~timeout_sec:
                     (Env_config_sandbox.Shell_timeout.timeout_sec
                        ~bucket:Env_config_sandbox.Shell_timeout.Io
                        ())
                   ()
               with
               | None -> None
               | Some preflight ->
                 Keeper_sandbox_runtime.docker_preflight_rejection preflight))
         (* No microvm preflight exists yet; the guest is created on the first
            sandboxed call. Its image is still judged here, in the
            store of the runtime the guest would boot on, for the same reason
            as Docker's above. *)
         | Some Micro_vm, None ->
           let resolution =
             match
               Keeper_meta_contract.microvm_backend_of_profile_defaults
                 profile_defaults
             with
             | None ->
               Error
                 (Keeper_sandbox_image_resolver.No_image_store
                    { keeper = name
                    ; sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
                    })
             | Some backend ->
               Keeper_sandbox_image_resolver.resolve_in_workspace
                 ~base_path:ctx.config.base_path
                 ~store:(Keeper_sandbox_image_catalog.Microvm backend)
                 profile_defaults.sandbox_image
           in
           (match resolution with
            | Ok (_ : Keeper_sandbox_image_catalog.pinned) -> None
            | Error error ->
              Some (Keeper_turn_sandbox_runtime.image_unresolved_message error)))
    in
    match
      sandbox_profile_error, sandbox_dispatch_error, max_context_override_res, group_res
    with
    | Some msg, _, _, _
    | None, Some msg, _, _ ->
      Error (tool_result_error ~class_:Tool_result.Policy_rejection msg)
    | None, None, Error msg, _
    | None, None, Ok _, Error msg ->
      Error (tool_result_error ~class_:Tool_result.Policy_rejection msg)
    | None, None, Ok _, Ok _ ->
    match egress_allow_opt_res with
    | Error e -> Error (tool_result_error ~class_:Tool_result.Policy_rejection e)
    | Ok egress_allow_opt ->
    (* An allowlist on a keeper that is not in the policy lane does nothing.
       Storing it anyway is how an operator comes to believe a keeper is
       restricted when it reaches the whole internet, so the pair is refused
       rather than half-applied. The effective mode is checked, not just the
       argument: a keeper already in the lane may add hosts without repeating
       the mode. *)
    let effective_network_mode =
      match network_mode_opt with
      | Some _ -> network_mode_opt
      | None -> profile_defaults.network_mode
    in
    (match egress_allow_opt, effective_network_mode with
     | Some _, Some Network_policy
     | None, (None | Some (Network_none | Network_inherit | Network_policy)) -> Ok ()
     | Some _, ((None | Some (Network_none | Network_inherit)) as mode) ->
       Error
         (tool_result_error
            ~class_:Tool_result.Policy_rejection
            (Printf.sprintf
               "egress_allow needs network_mode = \"policy\"; this keeper's mode \
                is %s. An allowlist outside the policy lane is never consulted, \
                so it is refused rather than stored."
               (match mode with
                | None -> "unset"
                | Some mode ->
                  "\"" ^ Keeper_types_profile_sandbox.network_mode_to_string mode ^ "\"")))
     )
    |> Result.map (fun () ->
    {
      name;
      runtime_id_opt;
      patch;
      egress_allow_opt;
      profile_defaults;
      declarative_manifest_snapshot;
      instructions_opt;
    })

(** Resolve mention targets with dedup and filtering. *)
let resolve_mention_targets ~mention_targets_opt ~fallback_targets ~name =
  let raw =
    match mention_targets_opt with
    | Some targets -> targets
    | None -> if fallback_targets <> [] then fallback_targets else [ name ]
  in
  raw |> List.filter_map String_util.trim_nonempty |> dedupe_keep_order

let resolve_board_interests ~board_interests_opt ~fallback_interests =
  match board_interests_opt with
  | Some interests -> Keeper_types_profile_toml.normalize_board_interests interests
  | None -> Keeper_types_profile_toml.normalize_board_interests fallback_interests
;;

let resolve_network_mode ~sandbox_profile ~fallback =
  fallback
  |> Option.value ~default:(default_network_mode_for_profile sandbox_profile)


(* Which network mode a keeper lands on, from the caller's argument (read by
   [parse]), the keeper TOML declaration, and the profile's own default. One function
   because create and update disagreed: update read the caller's value, create
   computed one from [profile_defaults] and dropped the caller's, so the same
   declaration produced a different keeper depending on whether the name
   already existed -- and the create side said nothing about the drop. A
   keeper created for web search landed on "none" and failed inside the guest.

   A mode the profile cannot hold is an error too. Honouring the
   caller's mode without that check wrote [remote_ssh] with [network_mode =
   "none"] into a keeper TOML, which booted from the in-memory meta and
   reported success -- and was then refused by
   [Keeper_types_profile_toml_parser] on the next load of that file, leaving a
   hand edit as the only way out. The rule itself belongs to the type that
   owns both fields; this reads it. *)
let resolve_requested_network_mode ~requested ~sandbox_profile ~fallback =
  let accepted mode =
    match Keeper_types_profile.network_mode_rejection sandbox_profile mode with
    | Some message -> Error message
    | None -> Ok mode
  in
  match requested with
  | None -> accepted (resolve_network_mode ~sandbox_profile ~fallback)
  | Some mode -> accepted mode
