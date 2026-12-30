(** End-to-end server -> TUI protocol round-trip tests for `/api/v1/config/schema`. *)

open Masc

module Candle_cfg_api = Server_dashboard_http_candle_config
module Wc = Masc_tui_protocol.Wire_config

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (try
       Array.iter
         (fun entry -> rm_rf (Filename.concat path entry))
         (Sys.readdir path)
     with
     | Sys_error _ -> ());
    (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | _ -> (try Unix.unlink path with Unix.Unix_error _ -> ())
;;

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else (
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

let with_temp_workspace (f : Workspace.config -> 'a) : 'a =
  let base = Filename.temp_dir "masc_tui_v2_cfg_rt_" "" in
  mkdir_p (Filename.concat base ".masc/config/keepers");
  mkdir_p (Filename.concat base ".masc/keepers");
  let config = Workspace.default_config base in
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f config)
;;

let write_file_raw path content =
  mkdir_p (Filename.dirname path);
  match Fs_compat.save_file_atomic path content with
  | Ok () -> ()
  | Error msg -> Alcotest.fail ("write_file_raw failed: " ^ msg)
;;

let ok_or_fail label = function
  | Ok v -> v
  | Error (status, json) ->
    Alcotest.fail
      (Printf.sprintf
         "%s failed (HTTP %d): %s"
         label
         (Httpun.Status.to_code status)
         (Yojson.Safe.to_string json))
;;

let contains_substr ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 then true
  else if nlen > hlen then false
  else (
    let rec loop i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else loop (i + 1)
    in
    loop 0)
;;

let check_keeper_network_choices (schema : Wc.config_schema) =
  let module Store = Masc_tui_store.Config_store in
  let require = function Ok value -> value | Error reason -> Alcotest.fail reason in
  let fields = List.concat_map (fun (s : Wc.schema_section) -> s.fields) schema.sections in
  let find key = List.find (fun (f : Wc.schema_field) -> String.equal f.full_key key) fields in
  let backend = find "keeper.microvm_backend" and network = find Wc.keeper_network_key in
  let edit field value draft =
    Store.begin_edit_field ~step_enum:false field draft |> require
    |> Store.update_edit_buffer value |> Store.commit_edit_field
  in
  let draft = Store.empty |> Store.set_target schema.target
      |> Store.apply_schema ~observed_at:(Masc_tui_core.Clock.Mono.of_ns 0L) schema in
  let draft =
    match schema.target with
    | Wc.Target_keeper _ -> draft
    | Wc.Target_keeper_create ->
        Store.begin_edit_new_keeper_name draft |> Store.update_edit_buffer "new-worker"
        |> Store.commit_edit_field |> require
        |> edit (find "keeper.sandbox_profile") "microvm" |> require
    | Wc.Target_runtime -> Alcotest.fail "expected a Keeper schema"
  in
  let set (f : Wc.schema_field) value =
    Wc.Set_scalar { table = f.table; key = f.key; value } in
  let chosen = edit backend "firecracker" draft |> require in
  let with_proxy = edit network "policy" chosen |> require in
  let save = Store.build_patch_request ~dry_run:false with_proxy |> require in
  Alcotest.(check bool) "a Firecracker policy reaches the save request" true
    (List.mem (set network "policy") save.ops && List.mem (set backend "firecracker") save.ops);
  let cleared = Store.stage_patch ~full_key:backend.full_key
      (Wc.Remove_key { table = backend.table; key = backend.key }) with_proxy in
  let host_proxy = backend.default_value = Some (Wc.Val_string "apple_container") in
  Alcotest.(check bool) "removing a backend evaluates the server's default" host_proxy
    (Result.is_ok (Store.build_patch_request ~dry_run:false cleared));
  let switch = edit backend "nerdctl_kata" with_proxy |> require in
  let restored config =
    config |> Store.set_target Wc.Target_runtime |> Store.set_target schema.target in
  let reload draft = Store.apply_schema ~observed_at:(Masc_tui_core.Clock.Mono.of_ns 1L) schema draft in
  let valid = restored with_proxy and invalid = restored switch in
  Alcotest.(check bool) "a refreshed schema restores the valid policy draft" true
    (Store.build_patch_request ~dry_run:false (reload valid) = Ok save);
  List.iter (fun dry_run ->
      Alcotest.(check bool) "a restored policy cannot be sent while its schema is missing" true
        (Result.is_error (Store.build_patch_request ~dry_run valid)
         && Result.is_error (Store.build_patch_request ~dry_run invalid));
      Alcotest.(check bool) "a refreshed schema still rejects the conflicting draft" true
        (Result.is_error (Store.build_patch_request ~dry_run (reload invalid)));
      Alcotest.(check bool) "a runtime switch invalidates the earlier policy choice" true
        (Result.is_error (Store.build_patch_request ~dry_run switch)))
    [true; false];
  Alcotest.(check bool) "the inline editor cannot select a missing proxy" true
    (Result.is_error (edit network "policy" switch));
  let stepped, _ = Store.step_field ~delta:1 network switch |> require in
  let changed = Store.build_patch_request ~dry_run:true stepped |> require in
  Alcotest.(check bool) "stepping recovers a compatible request" true
    (List.mem (set backend "nerdctl_kata") changed.ops
     && not (List.mem (set network "policy") changed.ops))
;;

let test_config_schema_server_to_tui_roundtrip () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    let runtime_toml_path = Filename.concat base_path ".masc/config/runtime.toml" in
    let secret_val = "sk-" ^ "ant-api03-ROUNDTRIPSECRET9876543210" in
    write_file_raw
      runtime_toml_path
      (Printf.sprintf
         "[runtime]\n\
          default = \"primary\"\n\
          [runtime.media]\n\
          vision_reader = { service = \"vision\", model = \"a\" }\n\
          [runtime.assignments]\n\
          code_reviewer = \"review\"\n\
          [runtime.orders.primary]\n\
          max-context = 64000\n\
          [workspace_only]\n\
          enabled = true\n\
          [workspace_only.views.main]\n\
          columns = [\"title\"]\n\
          [graphql_hive]\n\
          target = \"org/proj/prod\"\n\
          [providers.openrouter]\n\
          endpoint = \"https://openrouter.ai/api/v1\"\n\
          api_key = \"%s\"\n\
          [exec.ssh.endpoints.box1]\n\
          host = \"127.0.0.1\"\n\
          [voice]\n\
          enabled = true\n"
         secret_val);
    let keeper_toml_path = Filename.concat base_path ".masc/config/keepers/alpha.toml" in
    write_file_raw
      keeper_toml_path
      "[keeper]\n\
       name = \"alpha\"\n\
       instructions = \"Round-trip test keeper\"\n\
       activation_mode = \"on_demand\"\n\
       sandbox_profile = \"microvm\"\n\
       microvm_backend = \"apple_container\"\n";
    let env_vars =
      [ "MASC_KEEPER_ENABLE_THINKING"
      ; "MASC_KEEPER_BODY_TIMEOUT_SEC"
      ]
    in
    let saved_env = List.map (fun k -> k, Sys.getenv_opt k) env_vars in
    List.iter Unix.unsetenv env_vars;
    Fun.protect
      ~finally:(fun () ->
        List.iter
          (fun (k, prev) ->
             match prev with
             | Some v -> Unix.putenv k v
             | None -> Unix.unsetenv k)
          saved_env)
      (fun () ->
         let raw_runtime_json =
           Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
           |> ok_or_fail "GET /api/v1/config/schema?target=runtime"
         in
         Alcotest.(check bool)
           "raw server payload never leaks secret"
           false
           (contains_substr ~needle:secret_val (Yojson.Safe.to_string raw_runtime_json));
         let offered_value =
           let open Yojson.Safe.Util in
           let fields =
             raw_runtime_json |> member "data" |> member "categories" |> to_list
             |> List.concat_map (fun category -> category |> member "fields" |> to_list)
           in
           fun key ->
             List.find_opt (fun field -> member "full_key" field = `String key) fields
             |> Option.map (member "current_value")
         in
         Alcotest.(check bool) "the server offers the order's written context limit" true
           (offered_value "runtime.orders.primary.max-context" = Some (`Int 64000));
         List.iter
           (fun key ->
              Alcotest.(check bool) (key ^ " has no global editor") true
                (Option.is_none (offered_value key)))
           [ "workspace_only.enabled"; "workspace_only.views.main.columns" ];
         let decoded =
           match Wc.decode_config_schema raw_runtime_json with
           | Ok s -> s
           | Error msg ->
             Alcotest.fail ("Wire_config.decode_config_schema failed on live runtime schema: " ^ msg)
         in
         Alcotest.(check int) "all 7 categories decoded" 7 (List.length decoded.sections);
         let all_decoded_fields =
           List.concat_map (fun (s : Wc.schema_section) -> s.fields) decoded.sections
         in
         Alcotest.(check bool)
           "decoded contains all Registry.all rows"
           true
           (List.length all_decoded_fields >= List.length Keeper_runtime_setting_registry.all);
         let find_decoded key =
           match
             List.find_opt (fun (f : Wc.schema_field) -> String.equal f.full_key key)
               all_decoded_fields
           with
           | Some f -> f
           | None -> Alcotest.fail ("missing decoded field " ^ key)
         in
         let thinking = find_decoded "turn.enable_thinking" in
         Alcotest.(check bool) "turn.enable_thinking kind=Field_bool" true
           (thinking.kind = Wc.Field_bool);
         Alcotest.(check bool) "turn.enable_thinking value=Val_null" true
           (thinking.value = Wc.Val_null);
         (* The form refuses 0 itself, because it reads this end as one the
            value must stay above. *)
         (match (find_decoded "turn.stall_retry_interval_sec").kind with
          | Wc.Field_float { lower = Some (Wc.Exclusive 0.0); upper = Some (Wc.Inclusive 3600.0) } -> ()
          | Wc.Field_float _ | Wc.Field_bool | Wc.Field_int _ | Wc.Field_string
          | Wc.Field_text | Wc.Field_enum _ | Wc.Field_network_mode _ | Wc.Field_string_list
          | Wc.Field_structured | Wc.Field_secret ->
            Alcotest.fail "turn.stall_retry_interval_sec expected above 0, up to 3600");
         let body_timeout = find_decoded "heartbeat.body_timeout_sec" in
         (match body_timeout.kind with
          | Wc.Field_float _ -> ()
          | Wc.Field_bool | Wc.Field_int _ | Wc.Field_string | Wc.Field_text
          | Wc.Field_enum _ | Wc.Field_network_mode _ | Wc.Field_string_list | Wc.Field_structured
          | Wc.Field_secret ->
            Alcotest.fail "heartbeat.body_timeout_sec expected Field_float");
         Alcotest.(check bool) "heartbeat.body_timeout_sec value=Val_null" true
           (body_timeout.value = Wc.Val_null);
         (* The Models screen changes the order and the provider. *)
         let is_read full_key =
           List.exists
             (fun (f : Wc.schema_field) -> String.equal f.full_key full_key)
             all_decoded_fields
         in
         List.iter
           (fun left_out ->
              Alcotest.(check bool) ("Settings leaves out " ^ left_out) false
                (is_read left_out))
           [ "runtime.default"
           ; "runtime.assignments.code_reviewer"
           ; "runtime.orders.primary.max-context"
           ; "providers.openrouter.endpoint"
           ];
         let obs_sec =
           match
             List.find_opt
               (fun (s : Wc.schema_section) ->
                  String.equal s.id "observability_ops"
                  && s.category = Wc.Cat_general_ui)
               decoded.sections
           with
           | Some s -> s
           | None -> Alcotest.fail "expected observability_ops (Cat_general_ui) section"
         in
         let obs_keys = List.map (fun (f : Wc.schema_field) -> f.full_key) obs_sec.fields in
         Alcotest.(check bool)
           "observability_ops contains graphql_hive.target"
           true
           (List.mem "graphql_hive.target" obs_keys);
         let secret_decoded =
           List.filter (fun (f : Wc.schema_field) -> f.secret) all_decoded_fields
         in
         Alcotest.(check bool)
           "decoded schema has secret fields"
           true
           (List.length secret_decoded > 0);
         List.iter
           (fun (f : Wc.schema_field) ->
              match f.value with
              | Wc.Val_secret _ -> ()
              | Wc.Val_bool _ | Wc.Val_int _ | Wc.Val_float _ | Wc.Val_string _
              | Wc.Val_string_list _ | Wc.Val_structured _ | Wc.Val_null ->
                Alcotest.fail ("secret field " ^ f.full_key ^ " must decode as Val_secret"))
           secret_decoded;
         let raw_keeper =
           Candle_cfg_api.config_schema_json ~base_path ~target:(Target_keeper "alpha") ()
           |> ok_or_fail "GET /api/v1/config/schema?target=keeper:alpha"
         in
         (match Wc.decode_config_schema raw_keeper with
          | Ok ks ->
            Alcotest.(check bool) "keeper target decoded" true
              (ks.target = Wc.Target_keeper "alpha");
            let keeper_fields =
              List.concat_map (fun (s : Wc.schema_section) -> s.fields) ks.sections
            in
            check_keeper_network_choices ks;
            let keeper_keys =
              List.map (fun (f : Wc.schema_field) -> f.full_key) keeper_fields
            in
            List.iter
              (fun expected_key ->
                 Alcotest.(check bool)
                   ("keeper schema exposes " ^ expected_key)
                   true
                   (List.mem expected_key keeper_keys))
              [ "keeper.tools.native"
              ; "keeper.tools.masc_enabled"
              ; "keeper.tools.allow"
              ; "keeper.tools.deny"
              ; "keeper.tools.attached_allow"
              ; "keeper.tools.attached_loading"
              ; "keeper.tools.mac_apps"
              ; "keeper.skills.names"
              ];
            Alcotest.(check bool)
              "legacy invalid keeper.masc_tools_enabled is absent"
              false
              (List.mem "keeper.masc_tools_enabled" keeper_keys);
            let patch_req : Wc.patch_request =
              { target = Wc.Target_keeper "alpha"
              ; keeper_name = Some "alpha"
              ; dry_run = true
              ; expected_sha256 = Some ks.file_sha256
              ; ops =
                  [ Wc.Set_scalar { table = "keeper.tools"; key = "native"; value = "read" }
                  ; Wc.Set_bool { table = "keeper.tools"; key = "masc_enabled"; value = false }
                  ; Wc.Set_string_array { table = "keeper.tools"; key = "deny"; values = [ "masc_board_post" ] }
                  ; Wc.Set_string_array { table = "keeper.skills"; key = "names"; values = [ "review" ] }
                  ]
              }
            in
            let patch_res =
              Candle_cfg_api.config_patch_json
                ~config
                ~actor:"tui-test"
                ~caller:None
                ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request patch_req))
                ()
              |> ok_or_fail "POST /api/v1/config/patch (keeper tools/skills dry_run)"
            in
            (match Wc.decode_patch_response patch_res with
             | Ok pr ->
               Alcotest.(check bool) "keeper tools/skills dry_run changed" true pr.changed;
               Alcotest.(check bool) "keeper tools/skills dry_run flag" true pr.dry_run
             | Error msg -> Alcotest.fail ("decode_patch_response failed: " ^ msg))
          | Error msg -> Alcotest.fail ("keeper schema decode failed: " ^ msg));
         let raw_create =
           Candle_cfg_api.config_schema_json ~base_path ~target:Target_keeper_create ()
           |> ok_or_fail "GET /api/v1/config/schema?target=keeper_create"
         in
         match Wc.decode_config_schema raw_create with
         | Ok cs ->
           Alcotest.(check bool) "keeper_create target decoded" true
             (cs.target = Wc.Target_keeper_create);
           check_keeper_network_choices cs
         | Error msg -> Alcotest.fail ("keeper_create schema decode failed: " ^ msg)))
;;

(* Each runtime field says whether the workspace file writes it, and whether
   the written value is the one this build's config/runtime.toml holds. A
   table written inline with its keys in another order is the same value as
   the shipped [[...]] blocks. A provider's optional keys come as optional
   slots, not as empty values. *)
let test_runtime_fields_report_their_value_state () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    let shipped_interval = Shipped_runtime_toml.int "heartbeat.interval_sec" in
    write_file_raw
      (Filename.concat base_path ".masc/config/runtime.toml")
      (Printf.sprintf
      "[heartbeat]\n\
       interval_sec = %d\n\
       [discord]\n\
       trigger_policy = \"mention_only\"\n\
       [skills]\n\
       sources = [\n\
       { path = \".masc/skills\", access = \"read-write\", id = \"project-masc\", anchor = \"base-path\" },\n\
       { path = \".agents/skills\", access = \"read-write\", id = \"project-agents\", anchor = \"base-path\" },\n\
       { path = \".masc/skills\", access = \"read-write\", id = \"user-masc\", anchor = \"user-home\" },\n\
       { path = \".agents/skills\", access = \"read-write\", id = \"user-agents\", anchor = \"user-home\" },\n\
       ]\n\
       [providers.workspace_only]\n\
       display-name = \"Workspace only\"\n\
       explicit-context-cache-ttl-s = 300\n\
       [providers.codex]\n\
       display-name = \"Codex at work\"\n"
      shipped_interval);
    let schema =
      Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
      |> ok_or_fail "GET /api/v1/config/schema?target=runtime"
    in
    let open Yojson.Safe.Util in
    let fields =
      schema |> member "data" |> member "categories" |> to_list
      |> List.concat_map (fun category -> category |> member "fields" |> to_list)
    in
    let string_member name field = field |> member name |> to_string in
    let state_of full_key =
      List.find_opt (fun field -> String.equal (string_member "full_key" field) full_key) fields
      |> Option.map (string_member "value_state")
    in
    Alcotest.(check (option string))
      "a value written as this build ships it"
      (Some "written_as_shipped")
      (state_of "heartbeat.interval_sec");
    Alcotest.(check (option string))
      "the shipped [[skills.sources]] written inline with keys reordered"
      (Some "written_as_shipped")
      (state_of "skills.sources");
    Alcotest.(check (option string))
      "a value written differently from this build"
      (Some "written_unlike_shipped")
      (state_of "discord.trigger_policy");
    Alcotest.(check (option string))
      "a registry key the file does not write"
      (Some "inherited")
      (state_of "turn.lane_admission_wait_budget_sec");
    (* What the file wrote over, so a summary can show it as the value before.
       A provider key has no default: removing it does not bring this back. *)
    let shipped_of full_key =
      List.find_opt (fun field -> String.equal (string_member "full_key" field) full_key) fields
      |> Option.map (fun field ->
        (* [member] reads a missing member as null too, so look for it first. *)
        if List.mem_assoc "shipped_value" (to_assoc field)
        then Yojson.Safe.to_string (field |> member "shipped_value")
        else "missing")
    in
    Alcotest.(check (option string))
      "a known client still belongs to the workspace that configured it"
      (Some "written_unshipped")
      (state_of "providers.codex.display-name");
    Alcotest.(check (option string))
      "removing the account does not restore a shipped Codex name"
      (Some "null")
      (shipped_of "providers.codex.display-name");
    Alcotest.(check (option string))
      "a connector key written differently carries the shipped value"
      (Some "\"mention_or_thread\"")
      (shipped_of "discord.trigger_policy");
    Alcotest.(check (option string))
      "a registry key written as shipped carries that value"
      (Some (string_of_int shipped_interval))
      (shipped_of "heartbeat.interval_sec");
    Alcotest.(check (option string))
      "a provider this build does not ship has none"
      (Some "null")
      (shipped_of "providers.workspace_only.display-name");
    (* Which side wins when both the environment and the file can set a field,
       so the save preview can say whether saving changes what the server uses. *)
    let precedence_of full_key =
      List.find_opt (fun field -> String.equal (string_member "full_key" field) full_key) fields
      |> Option.map (fun field -> field |> member "env_precedence" |> to_string_option)
    in
    Alcotest.(check (option (option string)))
      "a registry key that reads its variable: the variable wins over the file"
      (Some (Some "env_over_file"))
      (precedence_of "otel.enabled");
    Alcotest.(check (option (option string)))
      "a registry key that never reads a variable has none"
      (Some None)
      (precedence_of "turn.lane_admission_wait_budget_sec");
    Alcotest.(check (option (option string)))
      "an iMessage key the file writes wins over its environment variable"
      (Some (Some "file_over_env"))
      (precedence_of "imessage.reply_mode");
    (* What a number measures, so a screen can say 「5분마다」 instead of 300. *)
    let unit_of full_key =
      List.find_opt (fun field -> String.equal (string_member "full_key" field) full_key) fields
      |> Option.map (fun field -> field |> member "unit" |> to_string_option)
    in
    Alcotest.(check (option (option string)))
      "a heartbeat interval repeats every that many seconds"
      (Some (Some "seconds_between"))
      (unit_of "heartbeat.interval_sec");
    Alcotest.(check (option (option string)))
      "a lane wait lasts that many seconds"
      (Some (Some "seconds"))
      (unit_of "turn.lane_admission_wait_budget_sec");
    Alcotest.(check (option (option string)))
      "a field that is not a number has no unit"
      (Some None)
      (unit_of "discord.trigger_policy");
    Alcotest.(check (option (option string)))
      "a written cache TTL keeps the unit its unset slot has"
      (Some (Some "seconds"))
      (unit_of "providers.workspace_only.explicit-context-cache-ttl-s");
    (* A number's default travels as a number, so a screen can mark it. *)
    let default_of full_key =
      List.find_opt (fun field -> String.equal (string_member "full_key" field) full_key) fields
      |> Option.map (fun field -> member "default_value" field)
    in
    Alcotest.(check bool) "a whole-number default is a JSON integer" true
      (match default_of "heartbeat.interval_sec" with
       | Some (`Int _) -> true
       | Some _ | None -> false);
    Alcotest.(check bool) "a decimal default is a JSON number" true
      (match default_of "turn.lane_admission_wait_budget_sec" with
       | Some (`Float _ | `Int _) -> true
       | Some _ | None -> false);
    let provider_states =
      List.filter
        (fun field -> String.equal (string_member "table" field) "providers.workspace_only")
        fields
      |> List.map (fun field -> string_member "key" field, string_member "value_state" field)
    in
    Alcotest.(check (option string))
      "a provider key this build ships no value for"
      (Some "written_unshipped")
      (List.assoc_opt "display-name" provider_states);
    Alcotest.(check bool)
      "the provider's optional keys are optional slots"
      true
      (List.exists (fun (_, state) -> String.equal state "optional_unset") provider_states))
;;

(* A number of an account or a model that the file writes carries what it
   measures and the range the runtime parser holds it to, both from
   Runtime_number_key, so a screen can say 「100만 토큰」 instead of 1048576. *)
let test_account_and_model_numbers_carry_their_unit () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    write_file_raw
      (Filename.concat base_path ".masc/config/runtime.toml")
      "[providers.p]\n\
       protocol = \"ollama-http\"\n\
       endpoint = \"http://localhost:11434\"\n\
       connect-timeout-s = 30.0\n\
       exact-body-timeout-s = 30\n\
       max-concurrent = 2.0\n\
       [providers.p.usage-read]\n\
       refresh-s = 600.0\n\
       [runtime.services.s.models.m]\n\
       max-context = 1048576\n\
       price-input = 0.5\n\
       price-output = 3\n\
       [runtime.services.s.models.m.capabilities]\n\
       max-output-tokens = 8192\n";
    let schema =
      Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
      |> ok_or_fail "GET /api/v1/config/schema?target=runtime"
    in
    let open Yojson.Safe.Util in
    let field full_key =
      schema |> member "data" |> member "categories" |> to_list
      |> List.concat_map (fun category -> category |> member "fields" |> to_list)
      |> List.find_opt (fun field -> String.equal (field |> member "full_key" |> to_string) full_key)
    in
    let unit_of full_key =
      Option.map (fun field -> field |> member "unit" |> to_string_option) (field full_key)
    in
    let bound name full_key =
      Option.map
        (fun field -> field |> member "range" |> member name |> Yojson.Safe.to_string)
        (field full_key)
    in
    List.iter
      (fun (full_key, unit) ->
         Alcotest.(check (option (option string))) full_key (Some (Some unit)) (unit_of full_key))
      [ "providers.p.connect-timeout-s", "seconds"
      ; "providers.p.usage-read.refresh-s", "seconds_between"
      ; "runtime.services.s.models.m.max-context", "tokens"
      ; "runtime.services.s.models.m.capabilities.max-output-tokens", "tokens"
      ; "runtime.services.s.models.m.price-input", "plain"
      ];
    Alcotest.(check (option string))
      "a context window holds at least one token"
      (Some "1")
      (bound "min_inclusive" "runtime.services.s.models.m.max-context");
    Alcotest.(check (option string))
      "a connect timeout is above zero"
      (Some "0.0")
      (bound "min_exclusive" "providers.p.connect-timeout-s");
    (* The word match takes any key with "token" in it for a secret; a
       declared number is a count of tokens, shown as it is. *)
    let member_of name full_key =
      Option.map (fun field -> field |> member name |> Yojson.Safe.to_string) (field full_key)
    in
    Alcotest.(check (option string)) "max-output-tokens is not a secret" (Some "false")
      (member_of "secret" "runtime.services.s.models.m.capabilities.max-output-tokens");
    Alcotest.(check (option string)) "max-output-tokens shows its value" (Some "8192")
      (member_of "current_value" "runtime.services.s.models.m.capabilities.max-output-tokens");
    (* A value that does not fit its declared kind is shown as written, so
       the settings screens can load it and fix it. *)
    Alcotest.(check (option string)) "a fractional max-concurrent keeps the value's type"
      (Some "\"float\"") (member_of "type" "providers.p.max-concurrent");
    Alcotest.(check (option (option string))) "and carries no unit" (Some None)
      (unit_of "providers.p.max-concurrent");
    (* The parser reads a timeout only as a float literal and refuses 30;
       a price it reads as any number. *)
    Alcotest.(check (option string)) "a whole exact-body timeout keeps the value's type"
      (Some "\"integer\"") (member_of "type" "providers.p.exact-body-timeout-s");
    Alcotest.(check (option (option string))) "and carries no unit" (Some None)
      (unit_of "providers.p.exact-body-timeout-s");
    Alcotest.(check (option string)) "a whole price is a price" (Some "\"float\"")
      (member_of "type" "runtime.services.s.models.m.price-output");
    Alcotest.(check (option (option string))) "in plain numbers" (Some (Some "plain"))
      (unit_of "runtime.services.s.models.m.price-output"))
;;

(* The screen picks an editor from what the schema says a field holds. The
   registry names the credentials, so a count of tokens and the path of a
   program show their values; text the parser takes from a fixed list comes
   as that list; a row left unset has no default rather than words for one. *)
let test_a_setting_says_what_it_holds () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    let check ~toml expected =
      write_file_raw (Filename.concat base_path ".masc/config/runtime.toml") toml;
      let schema =
        Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
        |> ok_or_fail "GET /api/v1/config/schema?target=runtime"
      in
      let open Yojson.Safe.Util in
      let fields =
        schema |> member "data" |> member "categories" |> to_list
        |> List.concat_map (fun category -> category |> member "fields" |> to_list)
      in
      List.iter
        (fun (full_key, name, value) ->
           Alcotest.(check (option string))
             (full_key ^ " " ^ name)
             (Some value)
             (List.find_opt
                (fun field -> String.equal (field |> member "full_key" |> to_string) full_key)
                fields
              |> Option.map (fun field -> field |> member name |> Yojson.Safe.to_string)))
        expected
    in
    check
      ~toml:
        "[vision]\n\
         max_output_tokens = 8192\n\
         [one_password]\n\
         op = \"/opt/op\"\n\
         [keeper_readers]\n\
         operator_keepers = \"admins\"\n\
         [skills]\n\
         available-list = \"names\"\n"
      [ "vision.max_output_tokens", "secret", "false"
      ; "vision.max_output_tokens", "type", {|"integer"|}
      ; "vision.max_output_tokens", "current_value", "8192"
      ; "one_password.op", "secret", "false"
      ; "one_password.op", "current_value", {|"/opt/op"|}
      ; "BRAVE_SEARCH_API_KEY", "secret", "true"
      ; "keeper_readers.operator_keepers", "type", {|"enum"|}
      ; "keeper_readers.operator_keepers", "enum_values", {|["admins","everyone"]|}
      ; "skills.available-list", "type", {|"enum"|}
      ; "skills.available-list", "enum_values", {|["deferred","names","names-and-descriptions"]|}
      ; "transport.http_base_url", "default_value", "null"
      ; "sandbox.microvm_dns", "default_value", "null"
      ];
    (* A choice would show another option in place of text outside the list. *)
    check
      ~toml:"[skills]\navailable-list = \"names_and_descriptions\"\n"
      [ "skills.available-list", "type", {|"string"|}
      ; "skills.available-list", "current_value", {|"names_and_descriptions"|}
      ])
;;

(* The settings screen says when a save applies. The name of a service, an
   order or an SSH server is the operator's own word, so [server] and
   [pool] name no part of the server here, and neither does the port of an SSH
   server. *)
let test_a_save_names_when_its_table_applies () =
  List.iter
    (fun (key, expected) ->
       Alcotest.(check string)
         key
         (Candle_cfg_api.reload_scope_to_string expected)
         (Candle_cfg_api.reload_scope_to_string
            (Candle_cfg_api.classify_runtime_key_reload_scope key)))
    [ "keeper_readers.operator_keepers", Candle_cfg_api.Hot_reload
    ; "exec.ssh.endpoints.server.port", Candle_cfg_api.Hot_reload
    ; "providers.server.endpoint", Candle_cfg_api.Hot_reload
    ; "runtime.orders.pool.steps", Candle_cfg_api.Hot_reload
    ; "egress.keepers.alpha.allow", Candle_cfg_api.Hot_reload
    ; "voice.tts.default_voice", Candle_cfg_api.Hot_reload
    ; "transport.https_port", Candle_cfg_api.Restart_required
    ; "skills.available-list", Candle_cfg_api.Hot_reload
    ]
;;

(* A numeric row's default reaches the settings screen as a number, so the
   screen can mark it. A phrase in its place, such as "(failsafe 600)", would
   travel as text and leave the number unmarked; an unset one is no default. *)
let test_every_numeric_registry_default_is_a_number () =
  let module Registry = Keeper_runtime_setting_registry in
  let numeric =
    List.filter
      (fun (row : Registry.setting) ->
         match row.value_kind with
         | Registry.Integer _ | Registry.Float _ -> true
         | Registry.Boolean | Registry.String -> false)
      Registry.all
  in
  Alcotest.(check bool) "the registry has numeric rows" true (numeric <> []);
  List.iter
    (fun (row : Registry.setting) ->
       match Config_schema_projection.registry_default_value row with
       | Config_schema_projection.Val_int _ | Config_schema_projection.Val_float _
       | Config_schema_projection.Val_null -> ()
       | Config_schema_projection.Val_bool _ | Config_schema_projection.Val_string _
       | Config_schema_projection.Val_string_list _ | Config_schema_projection.Val_structured _
       | Config_schema_projection.Val_secret _ ->
         Alcotest.fail (row.env_name ^ ": its default is not a number"))
    numeric
;;

(* A connector the workspace turns off differs from this build's default, so
   the settings screen counts it as changed. The default is the value this
   build's config/runtime.toml holds, and a connector whose key the workspace
   leaves out reads that same value. *)
let test_a_connector_turned_off_differs_from_the_shipped_default () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    write_file_raw
      (Filename.concat base_path ".masc/config/runtime.toml")
      "[slack]\nenabled = false\n[telegram]\nenabled = true\n";
    let schema =
      Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
      |> ok_or_fail "GET /api/v1/config/schema?target=runtime"
    in
    let open Yojson.Safe.Util in
    let field_of full_key =
      schema |> member "data" |> member "categories" |> to_list
      |> List.concat_map (fun category -> category |> member "fields" |> to_list)
      |> List.find (fun field -> String.equal (field |> member "full_key" |> to_string) full_key)
    in
    let state_of full_key = field_of full_key |> member "value_state" |> to_string in
    Alcotest.(check string)
      "Slack turned off" "written_unlike_shipped" (state_of "slack.enabled");
    Alcotest.(check bool)
      "the default is the shipped value"
      (Shipped_runtime_toml.bool "slack.enabled")
      (field_of "slack.enabled" |> member "default_value" |> to_bool);
    Alcotest.(check string)
      "Telegram left on as shipped" "written_as_shipped" (state_of "telegram.enabled");
    Alcotest.(check string)
      "Discord the file leaves out" "inherited" (state_of "discord.enabled");
    let runtime_path = Filename.concat base_path ".masc/config/runtime.toml" in
    match Server_connector_credentials.load_discord_enabled ~path:runtime_path with
    | Error error ->
      Alcotest.fail (Server_connector_credentials.connector_config_error_to_string error)
    | Ok state ->
      Alcotest.(check bool)
        "the connector reads the default the schema shows"
        (field_of "discord.enabled" |> member "default_value" |> to_bool)
        (match state with
         | Env_config_discord.Enabled -> true
         | Env_config_discord.Disabled | Env_config_discord.Invalid_configuration _ -> false))
;;

(* A Keeper's instructions run to many lines. The server reports the field as
   text, so an editor that keeps line breaks opens it (#55490), and a value
   with line breaks written through the patch endpoint reads back unchanged. *)
let test_keeper_instructions_keep_line_breaks () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    write_file_raw
      (Filename.concat base_path ".masc/config/keepers/alpha.toml")
      "[keeper]\n\
       name = \"alpha\"\n\
       instructions = \"First rule.\\nSecond rule.\"\n";
    let read_instructions () =
      let schema =
        Candle_cfg_api.config_schema_json ~base_path ~target:(Target_keeper "alpha") ()
        |> ok_or_fail "GET /api/v1/config/schema?target=keeper:alpha"
      in
      match Wc.decode_config_schema schema with
      | Error msg -> Alcotest.fail ("keeper schema decode failed: " ^ msg)
      | Ok decoded ->
        let field =
          List.concat_map (fun (s : Wc.schema_section) -> s.fields) decoded.sections
          |> List.find_opt (fun (f : Wc.schema_field) ->
            String.equal f.full_key "keeper.instructions")
        in
        (match field with
         | Some f -> decoded.file_sha256, f
         | None -> Alcotest.fail "keeper schema has no keeper.instructions")
    in
    let sha, before = read_instructions () in
    (match before.kind with
     | Wc.Field_text -> ()
     | Wc.Field_bool | Wc.Field_int _ | Wc.Field_float _ | Wc.Field_string
     | Wc.Field_enum _ | Wc.Field_network_mode _ | Wc.Field_string_list | Wc.Field_structured
     | Wc.Field_secret ->
       Alcotest.fail "keeper.instructions must decode as Field_text");
    Alcotest.(check bool) "the stored line break is read" true
      (before.value = Wc.Val_string "First rule.\nSecond rule.");
    let edited = "First rule.\nSecond rule.\r\n\n  Indented third rule.\n" in
    let patch_req : Wc.patch_request =
      { target = Wc.Target_keeper "alpha"
      ; keeper_name = Some "alpha"
      ; dry_run = false
      ; expected_sha256 = Some sha
      ; ops = [ Wc.Set_scalar { table = "keeper"; key = "instructions"; value = edited } ]
      }
    in
    let patch request =
      let json =
        Candle_cfg_api.config_patch_json
          ~config
          ~actor:"tui-test"
          ~caller:None
          ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request request))
          ()
        |> ok_or_fail "POST /api/v1/config/patch (keeper.instructions)"
      in
      match Wc.decode_patch_response json with
      | Ok response -> response
      | Error msg -> Alcotest.fail ("decode_patch_response failed: " ^ msg)
    in
    let preview = patch { patch_req with dry_run = true } in
    let for_alpha = Wc.is_keeper_preview ~name:"alpha" ~target:patch_req.target in
    Alcotest.(check bool) "the Keeper can show its server diff" true (for_alpha preview);
    Alcotest.(check bool) "an empty change list opens no preview" false
      (for_alpha { preview with diff_hunks = [] });
    Alcotest.(check bool) "a different Keeper cannot use that file's diff" false
      (Wc.is_keeper_preview ~name:"beta" ~target:(Wc.Target_keeper "beta") preview);
    Alcotest.(check bool) "a switch away from the Keeper hides that diff" false
      (Wc.is_keeper_preview ~name:"alpha" ~target:Wc.Target_runtime preview);
    let unchanged_sha, unchanged = read_instructions () in
    Alcotest.(check bool) "the preview did not write the role" true
      (String.equal sha unchanged_sha && unchanged.value = before.value);
    let saved = patch patch_req in
    Alcotest.(check bool) "the patch changed the file" true saved.changed;
    Alcotest.(check bool) "a save is not a preview" false (for_alpha saved);
    let _, after = read_instructions () in
    Alcotest.(check bool) "the written instructions read back unchanged" true
      (after.value = Wc.Val_string edited))
;;

(* The patchbay rack draws Keepers from their declarations, so a config
   editor write to a Keeper file tells the open racks to read again, once,
   through the Keeper snapshot invalidation wired as the server wires it. A
   dry run writes nothing and says nothing. *)
let test_keeper_file_write_announces_the_patchbay () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    Workspace_dataset_event.install_store_observers ();
    write_file_raw
      (Filename.concat base_path ".masc/config/keepers/alpha.toml")
      "[keeper]\nname = \"alpha\"\ninstructions = \"First rule.\"\n";
    let sha =
      match
        Candle_cfg_api.config_schema_json ~base_path ~target:(Target_keeper "alpha") ()
        |> ok_or_fail "GET /api/v1/config/schema?target=keeper:alpha"
        |> Wc.decode_config_schema
      with
      | Ok decoded -> decoded.file_sha256
      | Error msg -> Alcotest.fail ("keeper schema decode failed: " ^ msg)
    in
    let patched ~dry_run =
      let request : Wc.patch_request =
        { target = Wc.Target_keeper "alpha"
        ; keeper_name = Some "alpha"
        ; dry_run
        ; expected_sha256 = Some sha
        ; ops =
            [ Wc.Set_scalar { table = "keeper"; key = "instructions"; value = "Second rule." } ]
        }
      in
      let heard = ref 0 in
      let id = Printf.sprintf "config-patch-patchbay-%b" dry_run in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          match event.ext_payload with
          | `Assoc fields
            when List.assoc_opt "type" fields
                 = Some (`String Workspace_dataset_event.event_type)
                 && Workspace_dataset_event.of_fields fields
                    = Ok Workspace_dataset_event.Patchbay ->
            incr heard
          | _ -> ())
        ();
      Fun.protect
        ~finally:(fun () -> Sse.unsubscribe_external id)
        (fun () ->
          ignore
            (Candle_cfg_api.config_patch_json
               ~config
               ~actor:"tui-test"
               ~caller:None
               ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request request))
               ()
             |> ok_or_fail "POST /api/v1/config/patch (keeper.instructions)"
              : Yojson.Safe.t);
          !heard)
    in
    Alcotest.(check int) "a dry run says nothing" 0 (patched ~dry_run:true);
    Alcotest.(check int) "a written Keeper file announces the patchbay once" 1
      (patched ~dry_run:false))
;;

let test_runtime_editor_after_boot () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    let env = Env_config_runtime.Otel.enabled_env in
    let saved = Sys.getenv_opt env in
    let reset () =
      Config_boot_overrides.reset_for_tests ();
      Keeper_runtime_resolved.reset_for_tests ()
    in
    Fun.protect
      ~finally:(fun () ->
        reset ();
        match saved with
        | Some value -> Unix.putenv env value
        | None -> Unix.unsetenv env)
      (fun () ->
        reset ();
        Unix.unsetenv env;
        (* A config patch is checked against the AGENT_CORE capability catalog
           and refused when it knows none of the provider/model pairs, so the
           fixture names a catalogued pair: [deepseek] with "deepseek-v4-pro".
           The endpoint is a closed local port; no request leaves the test. *)
        write_file_raw
          (Filename.concat base_path ".masc/config/runtime.toml")
          {|[runtime]
default = "main"
[providers.deepseek]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
[otel]
enabled = true
|};
        (match Keeper_runtime_config.load_and_apply ~base_path with
         | Ok _ -> ()
         | Error e -> Alcotest.fail (Keeper_runtime_config.load_failure_to_string e));
        let table = "otel" and key = "enabled" in
        let full_key = table ^ "." ^ key in
        let read label provenance value =
          let json =
            Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
            |> ok_or_fail "read runtime settings"
          in
          match Wc.decode_config_schema json with
          | Error msg -> Alcotest.fail msg
          | Ok decoded ->
            let field =
              List.concat_map (fun (s : Wc.schema_section) -> s.fields) decoded.sections
              |> List.find (fun (f : Wc.schema_field) -> String.equal f.full_key full_key)
            in
            Alcotest.(check bool) (label ^ " source") true (field.provenance = provenance);
            Alcotest.(check bool) (label ^ " value") true (field.value = Wc.Val_bool value);
            decoded.file_sha256
        in
        let apply sha op =
          let request : Wc.patch_request =
            { target = Wc.Target_runtime
            ; keeper_name = None
            ; dry_run = false
            ; expected_sha256 = Some sha
            ; ops = [ op ]
            }
          in
          Candle_cfg_api.config_patch_json ~config ~actor:"tui-test" ~caller:None
            ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request request)) ()
          |> ok_or_fail "edit runtime settings"
          |> ignore
        in
        let before = read "boot" Wc.Prov_project true in
        apply before (Wc.Set_bool { table; key; value = false });
        let after = read "saved" Wc.Prov_project false in
        Unix.putenv env "true";
        ignore (read "environment" Wc.Prov_env_override true);
        Unix.unsetenv env;
        apply after (Wc.Remove_key { table; key });
        ignore (read "removed" Wc.Prov_default (Shipped_runtime_toml.bool full_key));
        Alcotest.(check (option string)) "the running server keeps the boot value"
          (Some "true") (Config_boot_overrides.get_opt env)))
;;

(* Edits through the settings API take effect in the running policy. *)
let test_saved_readers_skills_and_decisions_are_in_force () =
  with_temp_workspace (fun config ->
    let base_path = config.Workspace.base_path in
    (* A catalogued pair, for the same reason as in the editor test. *)
    write_file_raw
      (Filename.concat base_path ".masc/config/runtime.toml")
      {|[runtime]
default = "main"
[providers.deepseek]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
[keeper_readers]
operator_keepers = "admins"
|};
    let read_settings () =
      Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
      |> ok_or_fail "read runtime settings"
      |> Wc.decode_config_schema
      |> Result.fold ~ok:Fun.id ~error:(fun detail -> Alcotest.fail detail)
    in
    let apply op =
      let schema = read_settings () in
      let request : Wc.patch_request =
        { target = Wc.Target_runtime
        ; keeper_name = None
        ; dry_run = false
        ; expected_sha256 = Some schema.file_sha256
        ; ops = [ op ]
        }
      in
      Candle_cfg_api.config_patch_json ~config ~actor:"tui-test" ~caller:None
        ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request request)) ()
      |> ok_or_fail "edit runtime settings"
      |> ignore
    in
    let readers () = Option.map Runtime_keeper_readers.spelling (Runtime.operator_keeper_readers ()) in
    let save_readers value =
      apply (Wc.Set_scalar { table = "keeper_readers"; key = "operator_keepers"; value });
      Alcotest.(check (option string)) ("readers after saving " ^ value) (Some value) (readers ())
    in
    save_readers "everyone";
    save_readers "admins";
    let select table key =
      let fields =
        (read_settings ()).sections
        |> List.concat_map (fun (section : Wc.schema_section) -> section.fields)
      in
      let field = List.find (fun (f : Wc.schema_field) ->
          String.equal f.full_key (table ^ "." ^ key)) fields in
      Alcotest.(check bool) "an unset decision order can be chosen" true
        (field.writable && field.value_state = Wc.Optional_unset);
      apply (Wc.Set_scalar { table = field.table; key = field.key; value = "main" })
    in
    let route job =
      System_one_config.configured_route (System_one_config.current ()) job
    in
    let chosen = Some (Runtime_schema.Model_order "main") in
    select "system_one.routes" "context_review";
    Alcotest.(check bool) "the job route leaves the Board unconfigured" true
      (route Context_review = chosen && route Board_attention = None);
    select "system_one" "order";
    Alcotest.(check bool) "the Board takes the new common order" true
      (route Board_attention = chosen);
    apply (Wc.Remove_key { table = "system_one"; key = "order" });
    Alcotest.(check bool) "clearing the common order keeps the private route" true
      (route Context_review = chosen && route Board_attention = None);
    let shown_skills () =
      match Server_skill_snapshot_runtime.lookup ~base_path with
      | Ok (Server_skill_snapshot_runtime.Ready { snapshot; config_path = _ }) ->
        (match Skill_catalog_snapshot.config_state snapshot with
         | Skill_catalog_snapshot.Configured { config; revision = _ } ->
           Skill_source_config.available_list_to_string config.Skill_source_config.available_list
         | Skill_catalog_snapshot.Config_rejected _ | Skill_catalog_snapshot.Config_unreadable _ ->
           Alcotest.fail "the Skill settings were not read")
      | Ok (Server_skill_snapshot_runtime.Not_registered | Server_skill_snapshot_runtime.Uninitialized) ->
        Alcotest.fail "no Skill list was published"
      | Error error -> Alcotest.fail (Server_skill_snapshot_runtime.error_to_string error)
    in
    List.iter
      (fun value ->
         apply (Wc.Set_scalar { table = "skills"; key = "available-list"; value });
         Alcotest.(check string) ("Skill list after saving " ^ value) value (shown_skills ()))
      [ "names"; "names-and-descriptions"; "deferred" ])
;;

let test_connector_runtime_schema_validation_and_hot_sync () =
  let previous_slack = Env_config_slack.connector_state () in
  let previous_discord = Env_config_discord.connector_state () in
  let previous_telegram = Env_config_telegram.connector_state () in
  let previous_imessage = Env_config_imessage.connector_state () in
  let previous_imessage_cfg = Env_config_imessage.runtime_config () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_slack.configure_connector previous_slack;
      Env_config_discord.configure_connector previous_discord;
      Env_config_telegram.configure_connector previous_telegram;
      Env_config_imessage.configure_connector previous_imessage;
      Env_config_imessage.configure_runtime_config previous_imessage_cfg)
    (fun () ->
       with_temp_workspace (fun config ->
         let base_path = config.Workspace.base_path in
         let runtime_toml_path = Filename.concat base_path ".masc/config/runtime.toml" in
         (* A catalogued pair, for the same reason as in the editor test. *)
         write_file_raw
           runtime_toml_path
           "[runtime]\n\
            default = \"main\"\n\
            \n\
            [providers.deepseek]\n\
            display-name = \"Test Provider\"\n\
            protocol = \"openai-compatible-http\"\n\
            endpoint = \"http://127.0.0.1:1\"\n\
            max-concurrent = 1\n\
            \n\
            [runtime.orders.main]\n\
            steps = [{ service = \"deepseek\", model = \"deepseek-v4-pro\" }]\n";
         let initial = Fs_compat.load_file runtime_toml_path in
         let raw_schema =
           Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
           |> ok_or_fail "GET /api/v1/config/schema?target=runtime"
         in
         let decoded =
           match Wc.decode_config_schema raw_schema with
           | Ok s -> s
           | Error msg -> Alcotest.fail ("decode_config_schema failed: " ^ msg)
         in
         let connectors_sec =
           match
             List.find_opt
               (fun (s : Wc.schema_section) -> s.category = Wc.Cat_voice_integrations)
               decoded.sections
           with
           | Some s -> s
           | None -> Alcotest.fail "expected Cat_voice_integrations section"
         in
         let find_field key =
           match
             List.find_opt
               (fun (f : Wc.schema_field) -> String.equal f.full_key key)
               connectors_sec.fields
           with
           | Some f -> f
           | None -> Alcotest.fail ("missing connector schema field " ^ key)
         in
         List.iter
           (fun key ->
             let field = find_field key in
             Alcotest.(check bool) (key ^ " is a writable file deadline") true
               (field.writable && field.env = None && field.reload_scope = Wc.Restart_required
                && field.kind = Wc.Field_float { lower = Some (Wc.Exclusive 0.0); upper = None });
             match field.default_value with
             | Some (Wc.Val_float seconds) when Float.is_finite seconds && seconds > 0. -> ()
             | Some Wc.(Val_float _ | Val_bool _ | Val_int _ | Val_string _ | Val_string_list _
                        | Val_structured _ | Val_secret _ | Val_null)
             | None -> Alcotest.fail ("missing positive default for " ^ key))
           [ "slack_files.download_deadline_sec"
           ; "slack_files.upload_timeout_sec"
           ; "discord_files.download_deadline_sec"
           ; "discord_files.upload_timeout_sec" ];
         let slack_enabled = find_field "slack.enabled" in
         Alcotest.(check bool) "slack.enabled default is true" true
           (slack_enabled.value = Wc.Val_bool true
            && slack_enabled.default_value = Some (Wc.Val_bool true)
            && slack_enabled.reload_scope = Wc.Hot_reload);
         let slack_policy = find_field "slack.trigger_policy" in
         Alcotest.(check bool) "slack.trigger_policy default & hot_reload" true
           (slack_policy.value = Wc.Val_string "mention_or_thread"
            && slack_policy.reload_scope = Wc.Hot_reload);
         let discord_enabled = find_field "discord.enabled" in
         Alcotest.(check bool) "discord.enabled default & hot_reload" true
           (discord_enabled.value = Wc.Val_bool true
            && discord_enabled.reload_scope = Wc.Hot_reload);
         let discord_policy = find_field "discord.trigger_policy" in
         Alcotest.(check bool) "discord.trigger_policy default & hot_reload" true
           (discord_policy.value = Wc.Val_string "mention_or_thread"
            && discord_policy.reload_scope = Wc.Hot_reload);
         let telegram_enabled = find_field "telegram.enabled" in
         Alcotest.(check bool) "telegram.enabled default & hot_reload" true
           (telegram_enabled.value = Wc.Val_bool true
            && telegram_enabled.reload_scope = Wc.Hot_reload);
         let imessage_enabled = find_field "imessage.enabled" in
         Alcotest.(check bool) "imessage.enabled default & hot_reload" true
           (imessage_enabled.value = Wc.Val_bool true
            && imessage_enabled.reload_scope = Wc.Hot_reload);
         let imessage_reply_mode = find_field "imessage.reply_mode" in
         Alcotest.(check bool) "imessage.reply_mode default & hot_reload" true
           (imessage_reply_mode.value = Wc.Val_string ""
            && imessage_reply_mode.reload_scope = Wc.Hot_reload);
         let imessage_poll = find_field "imessage.poll_interval_sec" in
         Alcotest.(check bool) "imessage.poll_interval_sec default 2.0 & hot_reload" true
           (imessage_poll.value = Wc.Val_float 2.0
            && imessage_poll.reload_scope = Wc.Hot_reload);
         List.iter
           (fun key ->
              let f = find_field key in
              Alcotest.(check bool) (key ^ " default & hot_reload") true
                (f.value = Wc.Val_string "" && f.reload_scope = Wc.Hot_reload))
           [ "imessage.chat_db_path"; "imessage.self_chat_guid"; "imessage.cursor_path" ];
         List.iter
           (fun key ->
              Alcotest.(check bool) ("classify " ^ key ^ " Hot_reload") true
                (Candle_cfg_api.classify_runtime_key_reload_scope key
                 = Candle_cfg_api.Hot_reload))
           [ "slack.enabled"
           ; "slack.trigger_policy"
           ; "discord.enabled"
           ; "discord.trigger_policy"
           ; "telegram.enabled"
           ; "imessage.enabled"
           ; "imessage.reply_mode"
           ; "imessage.poll_interval_sec"
           ; "imessage.chat_db_path"
           ; "imessage.self_chat_guid"
           ; "imessage.cursor_path"
           ];
         Alcotest.(check bool) "non-canonical slack.trigger-policy is Restart_required" true
           (Candle_cfg_api.classify_runtime_key_reload_scope "slack.trigger-policy"
            = Candle_cfg_api.Restart_required);
         Alcotest.(check bool) "non-canonical Slack.ENABLED is Restart_required" true
           (Candle_cfg_api.classify_runtime_key_reload_scope "Slack.ENABLED"
            = Candle_cfg_api.Restart_required);
         Alcotest.(check bool) "non-canonical Discord.trigger_policy is Restart_required" true
           (Candle_cfg_api.classify_runtime_key_reload_scope "Discord.trigger_policy"
            = Candle_cfg_api.Restart_required);
         Alcotest.(check bool) "quoted canonical connector name is hot" true
           (Candle_cfg_api.classify_runtime_key_reload_scope {|"slack".enabled|}
            = Candle_cfg_api.Hot_reload);
         Alcotest.(check bool) "quoted spaces are part of the table name" true
           (Candle_cfg_api.classify_runtime_key_reload_scope {|" slack ".enabled|}
            = Candle_cfg_api.Restart_required);
         let assert_patch_rejected ?(expected_sha256 = Some decoded.file_sha256)
             label expected_needle ops =
           let req : Wc.patch_request =
             { target = Wc.Target_runtime
             ; keeper_name = None
             ; dry_run = true
             ; expected_sha256
             ; ops
             }
           in
           match
             Candle_cfg_api.config_patch_json
               ~config ~actor:"tui-test" ~caller:None
               ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request req))
               ()
           with
           | Error (_status, err_json) ->
             let body = Yojson.Safe.to_string err_json in
             Alcotest.(check bool)
               (label ^ " error names " ^ expected_needle)
               true
               (contains_substr ~needle:expected_needle body)
           | Ok _ -> Alcotest.fail ("expected patch to fail closed: " ^ label)
         in
         assert_patch_rejected "invalid slack.trigger_policy" "slack.trigger_policy"
           [ Wc.Set_scalar { table = "slack"; key = "trigger_policy"; value = "bogus" } ];
         assert_patch_rejected "invalid discord.trigger_policy" "discord.trigger_policy"
           [ Wc.Set_scalar { table = "discord"; key = "trigger_policy"; value = "bogus" } ];
         assert_patch_rejected "wrong type slack.enabled" "slack.enabled"
           [ Wc.Set_scalar { table = "slack"; key = "enabled"; value = "yes" } ];
         assert_patch_rejected "wrong type discord.enabled" "discord.enabled"
           [ Wc.Set_scalar { table = "discord"; key = "enabled"; value = "yes" } ];
         assert_patch_rejected "wrong type telegram.enabled" "telegram.enabled"
           [ Wc.Set_scalar { table = "telegram"; key = "enabled"; value = "yes" } ];
         assert_patch_rejected "wrong type imessage.enabled" "imessage.enabled"
           [ Wc.Set_scalar { table = "imessage"; key = "enabled"; value = "yes" } ];
         assert_patch_rejected "invalid imessage.reply_mode" "imessage.reply_mode"
           [ Wc.Set_scalar { table = "imessage"; key = "reply_mode"; value = "wrong" } ];
         assert_patch_rejected "control-char imessage.reply_mode" "imessage.reply_mode"
           [ Wc.Set_scalar { table = "imessage"; key = "reply_mode"; value = "\n" } ];
         assert_patch_rejected "out-of-range imessage.poll_interval_sec" "imessage.poll_interval_sec"
           [ Wc.Set_float { table = "imessage"; key = "poll_interval_sec"; value = 0.1 } ];
         let disable_req : Wc.patch_request =
           { target = Wc.Target_runtime
           ; keeper_name = None
           ; dry_run = false
           ; expected_sha256 = Some decoded.file_sha256
           ; ops =
               [ Wc.Set_bool { table = "slack"; key = "enabled"; value = false }
               ; Wc.Set_bool { table = "discord"; key = "enabled"; value = false }
               ; Wc.Set_bool { table = "telegram"; key = "enabled"; value = false }
               ; Wc.Set_bool { table = "imessage"; key = "enabled"; value = false }
               ; Wc.Set_scalar { table = "imessage"; key = "reply_mode"; value = "source-chat" }
               ; Wc.Set_float { table = "imessage"; key = "poll_interval_sec"; value = 4.5 }
               ]
           }
         in
         let disable_res =
           Candle_cfg_api.config_patch_json
             ~config ~actor:"tui-test" ~caller:None
             ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request disable_req))
             ()
           |> ok_or_fail "POST /api/v1/config/patch (all connectors disabled + imessage config)"
         in
         let next_sha =
           match Wc.decode_patch_response disable_res with
           | Ok pr ->
             Alcotest.(check bool) "connector patch reload_scope is Hot_reload" true
               (pr.reload_scope = Wc.Hot_reload);
             pr.new_sha256
           | Error msg -> Alcotest.fail ("decode_patch_response failed: " ^ msg)
         in
         Alcotest.(check bool) "live Env_config_slack flipped to Disabled" true
           (Env_config_slack.connector_state () = Env_config_slack.Disabled);
         Alcotest.(check bool) "live Env_config_discord flipped to Disabled" true
           (Env_config_discord.connector_state () = Env_config_discord.Disabled);
         Alcotest.(check bool) "live Env_config_telegram flipped to Disabled" true
           (Env_config_telegram.connector_state () = Env_config_telegram.Disabled);
         Alcotest.(check bool) "live Env_config_imessage flipped to Disabled" true
           (Env_config_imessage.connector_state () = Env_config_imessage.Disabled);
         Alcotest.(check (option string)) "live Env_config_imessage reply_mode synced"
           (Some "source-chat") (Env_config_imessage.reply_mode_opt ());
         Alcotest.(check (result (float 0.) string)) "live Env_config_imessage poll_interval_sec synced"
           (Ok 4.5)
           (Env_config_imessage.poll_interval_sec () :> (float, string) result);
         assert_patch_rejected
           ~expected_sha256:(Some next_sha)
           "non-canonical Slack.ENABLED"
           "Slack: MASC reads no such table"
           [ Wc.Set_bool { table = "Slack"; key = "ENABLED"; value = false } ];
         Alcotest.(check bool) "non-canonical Slack.ENABLED does not re-enable live Slack" true
           (Env_config_slack.connector_state () = Env_config_slack.Disabled);
         let enable_req : Wc.patch_request =
           { target = Wc.Target_runtime
           ; keeper_name = None
           ; dry_run = false
           ; expected_sha256 = Some next_sha
           ; ops =
               [ Wc.Set_bool { table = "slack"; key = "enabled"; value = true }
               ; Wc.Set_bool { table = "discord"; key = "enabled"; value = true }
               ; Wc.Set_bool { table = "telegram"; key = "enabled"; value = true }
               ; Wc.Set_bool { table = "imessage"; key = "enabled"; value = true }
               ]
           }
         in
         ignore
           (Candle_cfg_api.config_patch_json
              ~config ~actor:"tui-test" ~caller:None
              ~body_str:(Yojson.Safe.to_string (Wc.encode_patch_request enable_req))
              ()
            |> ok_or_fail "POST /api/v1/config/patch (all connectors re-enabled)"
             : Yojson.Safe.t);
         Alcotest.(check bool) "live Env_config_slack flipped back to Enabled" true
           (Env_config_slack.connector_state () = Env_config_slack.Enabled);
         Alcotest.(check bool) "live Env_config_discord flipped back to Enabled" true
           (Env_config_discord.connector_state () = Env_config_discord.Enabled);
         Alcotest.(check bool) "live Env_config_telegram flipped back to Enabled" true
           (Env_config_telegram.connector_state () = Env_config_telegram.Enabled);
         Alcotest.(check bool) "live Env_config_imessage flipped back to Enabled" true
           (Env_config_imessage.connector_state () = Env_config_imessage.Enabled);
         (* GET /api/v1/config/schema masks self_chat_guid and surfaces active MASC_IMESSAGE_* env provenance. *)
         let raw_guid = "iMessage;-;+821099998888" in
         let prev_guid = Sys.getenv_opt "MASC_IMESSAGE_SELF_CHAT_GUID" in
         let prev_cursor = Sys.getenv_opt "MASC_IMESSAGE_CURSOR_PATH" in
         let restore_env name = function
           | Some v -> Unix.putenv name v
           | None -> Unix.putenv name ""
         in
         Fun.protect
           ~finally:(fun () ->
             restore_env "MASC_IMESSAGE_SELF_CHAT_GUID" prev_guid;
             restore_env "MASC_IMESSAGE_CURSOR_PATH" prev_cursor)
           (fun () ->
             Unix.putenv "MASC_IMESSAGE_SELF_CHAT_GUID" raw_guid;
             Unix.putenv "MASC_IMESSAGE_CURSOR_PATH" "/tmp/env-cursor.json";
             let env_schema_json =
               Candle_cfg_api.config_schema_json ~base_path ~target:Target_runtime ()
               |> ok_or_fail "GET /api/v1/config/schema (with MASC_IMESSAGE_* env)"
             in
             let env_schema_str = Yojson.Safe.to_string env_schema_json in
             Alcotest.(check bool) "config/schema never leaks raw MASC_IMESSAGE_SELF_CHAT_GUID"
               false (contains_substr ~needle:raw_guid env_schema_str);
             Alcotest.(check bool) "config/schema surfaces MASC_IMESSAGE_CURSOR_PATH env override"
               true (contains_substr ~needle:"/tmp/env-cursor.json" env_schema_str));
         write_file_raw runtime_toml_path
           (initial ^ "\n[imessage]\nenabled = false\npoll_interval_sec = 999.0\n");
         assert_patch_rejected ~expected_sha256:None
           "enable checks current iMessage settings" "imessage.poll_interval_sec"
           [ Wc.Set_bool { table = "imessage"; key = "enabled"; value = true } ];
         assert_patch_rejected ~expected_sha256:None
           "removing enabled restores the default on" "imessage.poll_interval_sec"
           [ Wc.Remove_key { table = "imessage"; key = "enabled" } ];
         (* iMessage Invalid_configuration fail-closed hot-enable & valid reload recovery. *)
         write_file_raw runtime_toml_path
           "[imessage]\nenabled = true\nreply_mode = \"source-chat\"\npoll_interval_sec = 999.0\n";
         Env_config_imessage.configure_connector
           (Env_config_imessage.Invalid_configuration "boot invalid poll_interval_sec");
         Env_config_imessage.configure_runtime_config Env_config_imessage.empty_runtime_config;
         (match Server_imessage_in_process_gateway.set_enabled ~base_path ~enabled:true () with
          | Ok () -> Alcotest.fail "expected set_enabled ~enabled:true to fail closed on invalid [imessage]"
          | Error _ -> ());
         Alcotest.(check bool) "failed hot-enable keeps iMessage Invalid_configuration" false
           (Env_config_imessage.is_enabled ());
         write_file_raw runtime_toml_path
           "[imessage]\nenabled = true\nreply_mode = \"source-chat\"\npoll_interval_sec = 2.5\n";
         (match
            Server_imessage_in_process_gateway.reload_config ~base_path
              ~runtime_config:
                { Env_config_imessage.empty_runtime_config with
                  reply_mode = Some "source-chat"
                ; poll_interval_sec =
                    Result.to_option (Env_config_imessage.Poll_interval.of_seconds 2.5)
                }
              ()
          with
          | Ok () -> ()
          | Error detail ->
            Alcotest.fail ("expected reload_config to recover from Invalid_configuration: " ^ detail));
         Alcotest.(check bool) "reload_config recovers iMessage to Enabled" true
           (Env_config_imessage.connector_state () = Env_config_imessage.Enabled);
         Alcotest.(check (option string)) "reload_config preserves source-chat reply_mode"
           (Some "source-chat") (Env_config_imessage.reply_mode_opt ());
         let save cursor =
           let text = initial ^ "\n[imessage]\ncursor_path = \"" ^ cursor ^ "\"\n" in
           match Runtime_config_commit.save_config_text ~runtime_config_path:runtime_toml_path text with
           | Ok receipt -> receipt.Runtime_config_projection.order
           | Error detail -> Alcotest.fail detail
         in
         let old = save "old-cursor" in
         let newer = save "new-cursor" in
         let check_applied = function Ok () -> () | Error detail -> Alcotest.fail detail in
         Server_imessage_in_process_gateway.set_enabled
           ~commit_order:newer ~base_path ~enabled:true ()
         |> check_applied;
         Server_imessage_in_process_gateway.reload_config ~commit_order:old ~base_path
           ~runtime_config:
             { Env_config_imessage.empty_runtime_config with cursor_path = Some "old-cursor" }
           ()
         |> check_applied;
         Alcotest.(check (option string)) "a late edit cannot undo the newer enable"
           (Some "new-cursor") (Env_config_imessage.runtime_config ()).cursor_path))
;;

let () =
  Alcotest.run
    "server_config_roundtrip"
    [ ( "config_schema_roundtrip"
      , [ Alcotest.test_case
            "live server config schema -> Wire_config.decode_config_schema"
            `Quick
            test_config_schema_server_to_tui_roundtrip
        ; Alcotest.test_case
            "runtime fields report whether the file writes them as shipped"
            `Quick
            test_runtime_fields_report_their_value_state
        ; Alcotest.test_case
            "a connector turned off differs from the shipped default"
            `Quick
            test_a_connector_turned_off_differs_from_the_shipped_default
        ; Alcotest.test_case
            "a setting says what it holds"
            `Quick
            test_a_setting_says_what_it_holds
        ; Alcotest.test_case
            "a save names when its table applies"
            `Quick
            test_a_save_names_when_its_table_applies
        ; Alcotest.test_case
            "every numeric registry default is a number or none"
            `Quick
            test_every_numeric_registry_default_is_a_number
        ; Alcotest.test_case
            "account and model numbers carry their unit"
            `Quick
            test_account_and_model_numbers_carry_their_unit
        ; Alcotest.test_case
            "keeper.instructions keeps its line breaks through save and re-read"
            `Quick
            test_keeper_instructions_keep_line_breaks
        ; Alcotest.test_case
            "a config editor Keeper write announces the patchbay once"
            `Quick
            test_keeper_file_write_announces_the_patchbay
        ; Alcotest.test_case
            "runtime edits take precedence over the boot snapshot in the editor"
            `Quick
            test_runtime_editor_after_boot
        ; Alcotest.test_case
            "saved Operator Keeper readers, skills and decisions take effect at once"
            `Quick
            test_saved_readers_skills_and_decisions_are_in_force
        ; Alcotest.test_case
            "connector runtime schema, fail-closed validation, and slack.enabled hot-sync"
            `Quick
            test_connector_runtime_schema_validation_and_hot_sync
        ] )
    ]
;;
