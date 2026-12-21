open Alcotest

module Discord_state = Channel_gate_discord_state
module Discord_binding = Channel_gate_discord_binding
module Guild_registry = Channel_gate_discord_guild_registry
module U = Yojson.Safe.Util
module Registry_test_connector_a = struct
  let connector_id = "registry-test-connector"
  let display_name = "Registry Test A"
  let channel = "registry-test"
  let snapshot () : Channel_gate_connector.snapshot =
    { available = false
    ; connected = false
    ; stale = false
    ; error = ""
    ; updated_at = "registry-test-observation"
    ; bot_token_present = None
    ; credential_source = None
    ; imessage = None
    ; imessage_config = None
    ; runtime = Channel_gate_connector.Polling Config_disabled
    ; details = []
    ; descriptor_details = []
    }
  let status_json () = Channel_gate_connector.snapshot_status_json ~channel (snapshot ())
  let connector_json () =
    Channel_gate_connector.snapshot_connector_json ~connector_id ~display_name
      ~channel (snapshot ())
  let connected () = false
end
module Registry_test_connector_b = struct
  include Registry_test_connector_a

  let display_name = "Registry Test B"
  let connector_json () =
    Channel_gate_connector.snapshot_connector_json ~connector_id ~display_name
      ~channel (snapshot ())
end
let with_env name value f =
  let previous = Sys.getenv_opt name in
  (match value with
   | Some v -> Unix.putenv name v
   | None -> Unix.putenv name "");
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some v -> Unix.putenv name v
      | None -> Unix.putenv name "")
    f
let temp_dir_counter = ref 0
let with_temp_dir f =
  incr temp_dir_counter;
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "discord-state-%d-%06d" (Unix.getpid ()) !temp_dir_counter)
  in
  Unix.mkdir base 0o755;
  Fun.protect
    ~finally:(fun () ->
      let rec rm_rf path =
        if Sys.file_exists path then
          if Sys.is_directory path then (
            Sys.readdir path
            |> Array.iter (fun name -> rm_rf (Filename.concat path name));
            Unix.rmdir path
          ) else Sys.remove path
      in
      rm_rf base)
    (fun () -> f base)

(* [dir] is the workspace: the bindings live in its Discord connector folder. *)
let bindings_file dir =
  Filename.concat
    (Common.connector_state_dir_of_base ~base_path:dir Common.Connector_discord)
    Common.connector_bindings_filename

let with_discord_paths dir f =
  Fs_compat.mkdir_p (Filename.dirname (bindings_file dir));
  Masc_test_deps.with_workspace dir f

let test_bot_token_accessor_unset_and_whitespace () =
  with_env "DISCORD_BOT_TOKEN" None (fun () ->
    check (option string) "unset token -> None" None
      (Env_config_discord.bot_token_opt ()));
  with_env "DISCORD_BOT_TOKEN" (Some " \t \n ") (fun () ->
    check (option string) "whitespace-only token -> None" None
      (Env_config_discord.bot_token_opt ()))

let test_bot_token_accessor_trims_and_feeds_status_consumer () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
  with_env "DISCORD_BOT_TOKEN" (Some "  token-42 \t ") (fun () ->
    check (option string) "surrounding whitespace is trimmed" (Some "token-42")
      (Env_config_discord.bot_token_opt ());
    let json = Discord_state.status_json () in
    check bool "trimmed token enables disconnected transport" true
      (json |> U.member "available" |> U.to_bool);
    check string "trimmed token has no missing-token error" ""
      (json |> U.member "error" |> U.to_string)))

let test_rotated_transport_refuses_a_pending_send () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir @@ fun () ->
  with_env "DISCORD_BOT_TOKEN" (Some "prior") @@ fun () ->
  let current () = Discord_state.current_installation ~base_path:dir ~token:"prior" in
  check bool "the original transport is current" true (current ());
  let authorize () = Unix.putenv "DISCORD_BOT_TOKEN" "replacement"; Ok () in
  (match Discord_state.send_message ~authorize ~channel_id:"123" ~content:"held" () with
   | Error (Discord_state.Rest_error Discord_rest_client.Delivery_withdrawn) -> ()
   | Error _ | Ok _ -> fail "the token changed while checking the binding");
  check bool "the old transport stays retired" false (current ())

let test_status_json_reports_in_process_gateway_status () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
  with_env "DISCORD_BOT_TOKEN" None (fun () ->
    let json = Discord_state.status_json () in
    check string "channel" "discord"
      (json |> U.member "channel" |> U.to_string);
    check bool "available false" false
      (json |> U.member "available" |> U.to_bool);
    check bool "connected false" false
      (json |> U.member "connected" |> U.to_bool);
    check string "status source" "in_process_gateway"
      (json |> U.member "status_source" |> U.to_string);
    check string "gateway state" "disconnected"
      (json |> U.member "gateway_state" |> U.to_string);
    check string "missing-token error" "DISCORD_BOT_TOKEN is unset or empty"
      (json |> U.member "error" |> U.to_string);
    check int "no configured bindings" 0
      (json |> U.member "configured_bindings" |> U.to_list |> List.length)))

let test_status_json_surfaces_binding_store_failure () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
  with_env "DISCORD_BOT_TOKEN" (Some "token") (fun () ->
    Fs_compat.save_file (bindings_file dir) "{not-json";
    let json = Discord_state.status_json () in
    check bool "routing unavailable" false
      (json |> U.member "available" |> U.to_bool);
    check bool "binding store read failed" false
      (json |> U.member "binding_store_read_ok" |> U.to_bool);
    check bool "binding store error is explicit" true
      (json |> U.member "binding_store_error" |> U.to_string |> String.length
       |> fun length -> length > 0);
    check bool "connector error includes binding failure" true
      (json |> U.member "error" |> U.to_string |> String.length
       |> fun length -> length > 0)))

(* record_ready ordering: this test runs in the same process as the
   blank-identity assertions above, so it must come after them in the
   suite — last_ready is module-global and has no reset (production
   never clears it; a fresh READY only overwrites). *)
let test_record_ready_surfaces_bot_identity () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
  with_env "DISCORD_BOT_TOKEN" None (fun () ->
    Discord_state.record_ready ~bot_user_id:"bot-42"
      ~bot_user_name:(Some "MASC Bot") ~guild_ids:[ "guild-1"; "guild-2" ];
    Discord_state.record_directory_refresh_finished ~server_count:2
      ~channel_count:12 ~person_count:34
      ~authentication_failed:[]
      ~permission_denied:[ "members" ] ~errors:[];
    let json = Discord_state.status_json () in
    check string "bot_user_id from READY" "bot-42"
      (json |> U.member "bot_user_id" |> U.to_string);
    check string "bot_user_name from READY" "MASC Bot"
      (json |> U.member "bot_user_name" |> U.to_string);
    check int "guild count from READY" 2
      (json |> U.member "guild_count" |> U.to_int);
    check string "partial directory state" "partial"
      (json |> U.member "directory_state" |> U.to_string);
    check int "directory people count" 34
      (json |> U.member "directory_person_count" |> U.to_int);
    check bool "last_ready_at non-empty" true
      (String.length (json |> U.member "last_ready_at" |> U.to_string) > 0);
    (* Identity is observation, not liveness: gateway is still down. *)
    check bool "connected stays false" false
      (json |> U.member "connected" |> U.to_bool);
    check bool "discord emits gateway enabled field" true
      (json |> U.member "enabled" = `Bool true);
    check string "discord emits credential_source" "none"
      (json |> U.member "credential_source" |> U.to_string)))

let test_discord_enabled_and_file_token_precedence () =
  let previous_state = Env_config_discord.connector_state () in
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    with_env "DISCORD_BOT_TOKEN" (Some "env-discord-token") (fun () ->
      Fun.protect
        ~finally:(fun () ->
          Env_config_discord.configure_connector previous_state;
          Env_config_discord.configure_file_token None;
          Discord_state.clear_identity ())
        (fun () ->
           Env_config_discord.configure_connector Env_config_discord.Enabled;
           Env_config_discord.configure_file_token None;
           check (option string) "env token resolved when no file token"
             (Some "env-discord-token") (Env_config_discord.bot_token_opt ());
           check string "credential_source is env" "env"
             (Discord_state.status_json () |> U.member "credential_source" |> U.to_string);
           (* Saved 0600 file token takes precedence over process env. *)
           Env_config_discord.configure_file_token (Some "  file-discord-token  ");
           check (option string) "file token overrides env token"
             (Some "file-discord-token") (Env_config_discord.bot_token_opt ());
           check string "credential_source is file" "file"
             (Discord_state.status_json () |> U.member "credential_source" |> U.to_string);
           (* Disabling suppresses bot_token_opt while keeping honest provenance. *)
           Env_config_discord.configure_connector Env_config_discord.Disabled;
           check (option string) "disabled suppresses bot_token_opt" None
             (Env_config_discord.bot_token_opt ());
           let disabled_json = Discord_state.status_json () in
           check bool "disabled status emits enabled=false" false
             (disabled_json |> U.member "enabled" |> U.to_bool);
           check bool "disabled status emits available=false" false
             (disabled_json |> U.member "available" |> U.to_bool);
           check string "disabled status preserves file provenance" "file"
             (disabled_json |> U.member "credential_source" |> U.to_string);
           check string "disabled status explains disable policy"
             "Discord connector disabled by [discord] enabled=false"
             (disabled_json |> U.member "error" |> U.to_string);
           (* Clearing file token falls back to env when re-enabled. *)
           Env_config_discord.configure_file_token None;
           Env_config_discord.configure_connector Env_config_discord.Enabled;
           check (option string) "clearing file token falls back to env"
             (Some "env-discord-token") (Env_config_discord.bot_token_opt ());
           (* Clearing cached bot identity wipes stale bot/guild/directory fields. *)
           Discord_state.record_ready ~bot_user_id:"999" ~bot_user_name:(Some "old-bot")
             ~guild_ids:[ "g1" ];
           Discord_state.record_directory_refresh_finished ~server_count:1 ~channel_count:2
             ~person_count:3 ~authentication_failed:[] ~permission_denied:[] ~errors:[];
           Discord_state.clear_identity ();
           let cleared_json = Discord_state.status_json () in
           check string "clear_identity resets bot_user_id" ""
             (cleared_json |> U.member "bot_user_id" |> U.to_string);
           check string "clear_identity resets bot_user_name" ""
             (cleared_json |> U.member "bot_user_name" |> U.to_string);
           check int "clear_identity resets guild_count" 0
             (cleared_json |> U.member "guild_count" |> U.to_int);
           check string "clear_identity resets directory_state" "not_started"
             (cleared_json |> U.member "directory_state" |> U.to_string))))

let test_bind_persists_binding_and_audit () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    match
      Discord_state.bind ~channel_id:"1234567890" ~keeper_name:"luna"
        ~actor_name:"dashboard"
    with
    | Error err -> fail err
    | Ok json ->
        let bindings = json |> U.member "configured_bindings" |> U.to_list in
        check int "one configured binding" 1 (List.length bindings);
        check string "keeper persisted" "luna"
          (List.hd bindings |> U.member "keeper_name" |> U.to_string);
        let audit = json |> U.member "recent_audit" |> U.to_list in
        check int "one audit event" 1 (List.length audit);
        check string "audit actor" "dashboard"
          (List.hd audit |> U.member "actor_name" |> U.to_string);
        (match Discord_state.configured_channel_ids_result () with
         | Ok channel_ids ->
           check (list string) "directory refresh scope"
             [ "1234567890" ] channel_ids
         | Error error ->
           fail (Discord_state.binding_lookup_error_to_string error)))

let test_unbind_removes_existing_binding () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    ignore
      (Discord_state.bind ~channel_id:"1234567890" ~keeper_name:"luna"
         ~actor_name:"dashboard");
    match
      Discord_state.unbind ~channel_id:"1234567890" ~actor_name:"dashboard"
    with
    | Error err -> fail err
    | Ok json ->
        check int "bindings cleared" 0
          (json |> U.member "configured_bindings" |> U.to_list |> List.length);
        let audit = json |> U.member "recent_audit" |> U.to_list in
        check int "two audit events" 2 (List.length audit);
        check string "latest audit action" "unbind"
          (List.hd audit |> U.member "action" |> U.to_string))

let test_conditional_unbind_preserves_reassigned_binding () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    ignore
      (Discord_state.bind ~channel_id:"1234567890" ~keeper_name:"new-owner"
         ~actor_name:"dashboard");
    (match
       Discord_state.unbind_if_keeper ~channel_id:"1234567890"
         ~expected_keeper_name:"old-owner" ~actor_name:"dashboard"
     with
     | Error "binding changed" -> ()
     | Error detail -> fail ("unexpected conditional-unbind error: " ^ detail)
     | Ok _ -> fail "conditional unbind removed a reassigned binding");
    match Discord_state.keeper_for_channel_result ~channel_id:"1234567890" with
    | Ok (Some keeper_name) ->
      check string "reassigned owner remains" "new-owner" keeper_name
    | Ok None -> fail "conditional unbind removed the binding"
    | Error detail -> fail (Discord_state.binding_lookup_error_to_string detail))

let test_connectors_json_advertises_gate_connector_descriptor () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    Connector_trigger_params.set_discord_configured Discord_gateway_state.All;
    ignore
      (Discord_state.bind ~channel_id:"1234567890" ~keeper_name:"luna"
         ~actor_name:"dashboard");
    Channel_gate_connector.register_rows (module Discord_state);
    let json = Channel_gate_connector.connectors_json () in
    let connectors = json |> U.member "connectors" |> U.to_list in
    check int "one connector" 1 (List.length connectors);
    let connector = List.hd connectors in
    check string "connector id" "discord"
      (connector |> U.member "connector_id" |> U.to_string);
    check string "display name" "Discord"
      (connector |> U.member "display_name" |> U.to_string);
    check string "leaf trigger policy" "all"
      (connector |> U.member "trigger_policy" |> U.to_string);
    (match json with
     | `Assoc fields ->
       check bool "aggregate has no Discord-specific field" false
         (List.mem_assoc "discord_trigger_policy" fields)
     | _ -> fail "expected connector aggregate object");
    check bool "bindings capability exposed" true
      (connector |> U.member "capabilities" |> U.to_list
       |> List.exists (function
            | `String "bindings" -> true
            | _ -> false));
    check string "status source surfaced" "in_process_gateway"
      (connector |> U.member "status_source" |> U.to_string);
    check bool "gateway state surfaced" true
      (connector |> U.member "gateway_state" |> U.to_string
       |> String.trim |> String.length > 0))

let test_registry_register_replaces_and_all_snapshots () =
  Channel_gate_connector.register (module Registry_test_connector_a);
  (match Channel_gate_connector.find Registry_test_connector_a.connector_id with
   | None -> fail "expected initial registry test connector"
   | Some (module C : Channel_gate_connector.STATUS) ->
     check string "initial connector" "Registry Test A" C.display_name);
  Channel_gate_connector.register (module Registry_test_connector_b);
  (match Channel_gate_connector.find Registry_test_connector_a.connector_id with
   | None -> fail "expected replacement registry test connector"
   | Some (module C : Channel_gate_connector.STATUS) ->
     check string "replacement connector" "Registry Test B" C.display_name);
  let registered =
    Channel_gate_connector.all ()
    |> List.filter (fun (module C : Channel_gate_connector.STATUS) ->
      String.equal C.connector_id Registry_test_connector_a.connector_id)
  in
  check int "single connector id after replace" 1 (List.length registered);
  match registered with
  | [ (module C : Channel_gate_connector.STATUS) ] ->
    check string "snapshot sees replacement" "Registry Test B" C.display_name
  | _ -> fail "unexpected registry snapshot"

let test_connectors_json_uses_one_typed_observation () =
  let reads = ref 0 in
  let module Observed = struct
    include Registry_test_connector_a

    let display_name = "Single-read connector"
    let channel = "single-read-channel"
    let snapshot () =
      incr reads;
      { (Registry_test_connector_a.snapshot ()) with
        available = !reads mod 2 = 1
      }
    (* The inherited connector_json closes over A's identity and snapshot.
       The registry must render this module's constants and typed observation. *)
  end in
  (* The aggregate also renders the built-in Discord connector, which reads its
     binding store. The store is placed in a temp directory as in the cases
     above; without it the read resolves against a workspace this test has not
     chosen. *)
  with_temp_dir @@ fun dir ->
  with_discord_paths dir @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Channel_gate_connector.register (module Registry_test_connector_b))
    (fun () ->
      Channel_gate_connector.register (module Observed);
      let aggregate = Channel_gate_connector.connectors_json () in
      let connectors = aggregate |> U.member "connectors" |> U.to_list in
      let observed =
        List.find
          (fun json ->
            json |> U.member "connector_id" |> U.to_string
            |> String.equal Observed.connector_id)
          connectors
      in
      check int "one observation supplies both descriptor and count" 1 !reads;
      check string "descriptor uses the registered module's identity"
        Observed.display_name (observed |> U.member "display_name" |> U.to_string);
      check string "channel uses the registered module's identity"
        Observed.channel (observed |> U.member "channel" |> U.to_string);
      check bool "the first typed observation is rendered" true
        (observed |> U.member "available" |> U.to_bool);
      let rendered_active =
        List.fold_left
          (fun count json ->
            if json |> U.member "available" |> U.to_bool then count + 1 else count)
          0 connectors
      in
      check int "active count describes the rendered observations" rendered_active
        (aggregate |> U.member "active_count" |> U.to_int))

(* A channel row's audit line keeps an empty [guild_id]: dashboards read that
   shape. A server row fills it. *)
let test_bind_audit_carries_constant_empty_guild_id () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    match
      Discord_state.bind ~channel_id:"5001" ~keeper_name:"luna"
        ~actor_name:"dashboard"
    with
    | Error err -> fail err
    | Ok json ->
        let audit = json |> U.member "recent_audit" |> U.to_list in
        check string "audit guild_id stays empty" ""
          (List.hd audit |> U.member "guild_id" |> U.to_string))

let test_resolve_keeper_for_thread_parent_binding () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    ignore
      (Discord_state.bind ~channel_id:"5002" ~keeper_name:"luna"
         ~actor_name:"dashboard");
    Discord_state.register_thread
      ~thread_id:"5003"
      ~parent_channel_id:"5002";
    match
      Discord_state.resolve_keeper_for_channel_result ~channel_id:"5003"
        ~guild_id:None
    with
    | Error _ | Ok None -> fail "expected registered parent binding to resolve"
    | Ok (Some resolution) ->
        check string "keeper" "luna" resolution.keeper_name;
        check string "incoming" "5003" resolution.incoming_channel_id;
        check string "bound" "5002" (Discord_binding.target_id resolution.bound);
        check string "matched the parent" "thread_parent"
          (Discord_binding.matched_by_to_string resolution.matched_by))

let test_resolve_keeper_exact_binding_wins_over_parent () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    Discord_state.register_thread ~thread_id:"5003" ~parent_channel_id:"5002";
    ignore
      (Discord_state.bind ~channel_id:"5002" ~keeper_name:"luna"
         ~actor_name:"dashboard");
    ignore
      (Discord_state.bind ~channel_id:"5003" ~keeper_name:"alpha"
         ~actor_name:"dashboard");
    match
      Discord_state.resolve_keeper_for_channel_result ~channel_id:"5003"
        ~guild_id:None
    with
    | Error _ | Ok None -> fail "expected exact binding to resolve"
    | Ok (Some resolution) ->
        check string "keeper" "alpha" resolution.keeper_name;
        check string "incoming" "5003" resolution.incoming_channel_id;
        check string "bound" "5003" (Discord_binding.target_id resolution.bound);
        check string "matched itself" "channel"
          (Discord_binding.matched_by_to_string resolution.matched_by))

let row ?trigger ?(unmentioned = Discord_binding.Wake) target keeper_name =
  { Discord_binding.target; keeper_name; stance = { trigger; unmentioned } }

let write_rows dir rows =
  Fs_compat.save_file
    (bindings_file dir)
    (Yojson.Safe.to_string (Discord_binding.encode rows))

let test_server_binding_answers_after_channel_and_parent () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    write_rows dir
      [ row (Discord_binding.Server "guild-1") "server-keeper"
      ; row (Discord_binding.Channel "parent-1") "parent-keeper"
      ; row (Discord_binding.Channel "channel-1") "channel-keeper"
      ];
    Discord_state.register_thread ~thread_id:"thread-1" ~parent_channel_id:"parent-1";
    Fun.protect
      ~finally:(fun () -> Discord_state.unregister_thread ~thread_id:"thread-1")
      (fun () ->
        let resolve ~channel_id ~guild_id =
          match
            Discord_state.resolve_keeper_for_channel_result ~channel_id ~guild_id
          with
          | Error error -> fail (Discord_state.binding_lookup_error_to_string error)
          | Ok resolution ->
            Option.map
              (fun (r : Discord_state.keeper_binding_resolution) ->
                 ( r.keeper_name
                 , Discord_binding.matched_by_to_string r.matched_by ))
              resolution
        in
        let found = check (option (pair string string)) in
        found "its own row" (Some ("channel-keeper", "channel"))
          (resolve ~channel_id:"channel-1" ~guild_id:(Some "guild-1"));
        found "the thread parent before the server"
          (Some ("parent-keeper", "thread_parent"))
          (resolve ~channel_id:"thread-1" ~guild_id:(Some "guild-1"));
        found "any other channel of the server" (Some ("server-keeper", "server"))
          (resolve ~channel_id:"channel-9" ~guild_id:(Some "guild-1"));
        found "another server" None
          (resolve ~channel_id:"channel-9" ~guild_id:(Some "guild-2"));
        found "no guild, as in a direct message" None
          (resolve ~channel_id:"channel-9" ~guild_id:None);
        check (result (list string) string) "a server row names no channel"
          (Ok [])
          (Discord_state.bound_channels_result ~keeper_name:"server-keeper"
           |> Result.map_error Discord_state.binding_lookup_error_to_string)))

let test_binding_file_is_decoded_strictly () =
  let decode text = Discord_binding.decode (Yojson.Safe.from_string text) in
  let refused label text =
    check bool label true (Result.is_error (decode text))
  in
  let stored =
    {|[{"target":{"kind":"server","id":"123"},"keeper_name":"k1","trigger":"mention_only","unmentioned":"ignore"},
       {"target":{"kind":"channel","id":"789"},"keeper_name":"k3","unmentioned":"passive"},
       {"target":{"kind":"channel","id":"456"},"keeper_name":"k2","unmentioned":"wake"}]|}
  in
  (match decode stored with
   | Error error ->
     fail (Channel_gate_binding_store.binding_store_error_to_string
             (Binding_store_decode_failed { path = "bindings.json"; error }))
   | Ok rows ->
     check string "rows are written channel first, then server"
       {|[{"target":{"kind":"channel","id":"456"},"keeper_name":"k2","unmentioned":"wake"},{"target":{"kind":"channel","id":"789"},"keeper_name":"k3","unmentioned":"passive"},{"target":{"kind":"server","id":"123"},"keeper_name":"k1","trigger":"mention_only","unmentioned":"ignore"}]|}
       (Yojson.Safe.to_string (Discord_binding.encode rows)));
  refused "the former channel map" {|{"456":"k2"}|};
  refused "an unknown target kind"
    {|[{"target":{"kind":"guild","id":"1"},"keeper_name":"k","unmentioned":"wake"}]|};
  refused "an unknown unmentioned value"
    {|[{"target":{"kind":"channel","id":"1"},"keeper_name":"k","unmentioned":"silent"}]|};
  refused "a missing unmentioned"
    {|[{"target":{"kind":"channel","id":"1"},"keeper_name":"k"}]|};
  refused "an unknown trigger"
    {|[{"target":{"kind":"channel","id":"1"},"keeper_name":"k","trigger":"sometimes","unmentioned":"wake"}]|};
  refused "an unknown field"
    {|[{"target":{"kind":"channel","id":"1"},"keeper_name":"k","unmentioned":"wake","note":"x"}]|};
  refused "a repeated field"
    {|[{"target":{"kind":"channel","id":"1"},"keeper_name":"k","keeper_name":"j","unmentioned":"wake"}]|};
  refused "one target bound twice"
    {|[{"target":{"kind":"channel","id":"1"},"keeper_name":"k","unmentioned":"wake"},
       {"target":{"kind":"channel","id":"1"},"keeper_name":"j","unmentioned":"wake"}]|}

let test_invalid_bind_and_removal () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    let recorded =
      {|[{"target":{"kind":"server","id":"G1"},"keeper_name":"luna","trigger":"user_only:0","unmentioned":"ignore"},
         {"target":{"kind":"channel","id":"1001"},"keeper_name":"luna","trigger":"user_only:U1","unmentioned":"passive"}]|}
    in
    Fs_compat.save_file (bindings_file dir) recorded;
    let refused target trigger =
      let result =
        Discord_state.bind_target ~target ~keeper_name:"other"
          ~stance:{ trigger; unmentioned = Ignore } ~actor_name:"operator"
      in
      check bool "new bind refused" true (Result.is_error result)
    in
    refused (Server "G1") None;
    refused (Channel "0") None;
    refused (Channel "1001") (Some (User_only "0"));
    check string "refused writes leave rows intact" recorded
      (Fs_compat.load_file (bindings_file dir));
    let targets () =
      Discord_state.status_json () |> U.member "configured_targets" |> U.to_list
      |> List.map (fun row ->
           U.member "target_id" row |> U.to_string, U.member "trigger" row |> U.to_string)
    in
    check (list (pair string string)) "stored IDs remain visible with their restrictions"
      [ "1001", "user_only:U1"; "G1", "user_only:0" ] (targets ());
    let remove target =
      match Discord_state.unbind_target ~target ~expected_keeper_name:"luna"
              ~actor_name:"operator" () with
      | Ok _ -> ()
      | Error detail -> fail detail
    in
    remove (Server "G1");
    check (list (pair string string)) "another row keeps its restriction"
      [ "1001", "user_only:U1" ] (targets ());
    remove (Channel "1001");
    check bool "all rows removed" true (targets () = []))

let test_server_bind_is_audited_with_its_guild () =
  with_temp_dir @@ fun dir ->
  let path () = Filename.concat dir "server-bindings.json" in
  let audit () = Filename.concat dir "server-audit.jsonl" in
  let store =
    Channel_gate_binding_store.create ~connector_id:"discord" ~binding_store_path:path
      ~binding_store_read_path:path ~binding_audit_path:audit
      ~binding_audit_read_path:audit
      ~guild_id_field:Channel_gate_binding_store.Include_empty
  in
  let ok = function
    | Ok () -> ()
    | Error error ->
      fail (Channel_gate_binding_store.mutation_error_to_string error)
  in
  let target = Discord_binding.Server "6001" in
  ok
    (Discord_binding.bind store ~target ~keeper_name:"luna"
       ~stance:{ trigger = None; unmentioned = Ignore } ~actor_name:"operator");
  check bool "another owner is not removed" true
    (Result.is_error
       (Discord_binding.unbind store ~expected_keeper_name:"alpha" ~target
          ~actor_name:"operator" ()));
  ok (Discord_binding.unbind store ~target ~actor_name:"operator" ());
  check (result int string) "the row is gone" (Ok 0)
    (Discord_binding.read store
     |> Result.map List.length
     |> Result.map_error Channel_gate_binding_store.binding_store_error_to_string);
  let entries = Channel_gate_binding_store.read_recent_audit store ~limit:10 in
  check (list (list string)) "newest first, keyed by guild"
    [ [ "unbind"; "6001"; ""; "ignore" ]; [ "bind"; "6001"; ""; "ignore" ] ]
    (List.map
       (fun entry ->
          List.map
            (fun key -> U.member key entry |> U.to_string)
            [ "action"; "guild_id"; "channel_id"; "unmentioned" ])
       entries)

(* [configured_bindings] stays the channel list every connector shares, so a
   client that reads only it still works; [configured_targets] is Discord's
   whole row list, a server row and every stance included. *)
let test_status_lists_every_row_with_its_stance () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    let ok = function
      | Ok (_ : Yojson.Safe.t) -> ()
      | Error error -> fail error
    in
    ok
      (Discord_state.bind ~channel_id:"5001" ~keeper_name:"luna"
         ~actor_name:"operator");
    ok
      (Discord_state.bind_target ~target:(Discord_binding.Server "6001")
         ~keeper_name:"alpha"
         ~stance:{ trigger = Some Discord_gateway_state.All; unmentioned = Ignore }
         ~actor_name:"operator");
    let status = Discord_state.status_json () in
    let rows key =
      status |> U.member key |> U.to_list
      |> List.map (fun row ->
           List.map
             (fun field ->
                match U.member field row with
                | `Null -> "null"
                | value -> U.to_string value)
             [ "target_kind"; "target_id"; "keeper_name"; "trigger"; "unmentioned" ])
    in
    check (list (list string)) "channels first, then servers, each with its stance"
      [ [ "channel"; "5001"; "luna"; "null"; "passive" ]
      ; [ "server"; "6001"; "alpha"; "all"; "ignore" ]
      ]
      (rows "configured_targets");
    check (list string) "the shared list names only channels" [ "5001" ]
      (status |> U.member "configured_bindings" |> U.to_list
       |> List.map (fun row -> U.member "channel_id" row |> U.to_string));
    ok
      (match
         Discord_state.unbind_target ~expected_keeper_name:"luna"
           ~target:(Discord_binding.Server "6001") ~actor_name:"operator" ()
       with
       | Ok _ -> Error "a server row owned by another Keeper must stay"
       | Error "binding changed" -> Ok (`Null : Yojson.Safe.t)
       | Error other -> Error other);
    ok
      (Discord_state.unbind_target ~expected_keeper_name:"alpha"
         ~target:(Discord_binding.Server "6001") ~actor_name:"operator" ());
    check int "only the channel row is left" 1
      (Discord_state.status_json () |> U.member "configured_targets" |> U.to_list
       |> List.length))

let test_binding_store_failures_are_not_empty_state () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    Fs_compat.save_file (bindings_file dir) "{not-json";
    let expect_error label = function
      | Error _ -> ()
      | Ok _ -> fail label
    in
    Discord_state.resolve_keeper_for_channel_result ~channel_id:"5001"
      ~guild_id:None
    |> expect_error "lookup reduced malformed store to unbound";
    Discord_state.bind ~channel_id:"5001" ~keeper_name:"luna"
      ~actor_name:"dashboard"
    |> expect_error "bind overwrote malformed store";
    Discord_state.unbind ~channel_id:"5001" ~actor_name:"dashboard"
    |> expect_error "unbind overwrote malformed store";
    Discord_state.bound_channels_result ~keeper_name:"luna"
    |> expect_error "presence reduced malformed store to empty")

let test_bind_on_former_object_shape_is_refused_without_rewriting () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
    let former = "{\"123\":\"keeper\"}\n" in
    Fs_compat.save_file (bindings_file dir) former;
    (match Discord_state.bind ~channel_id:"123" ~keeper_name:"luna" ~actor_name:"dashboard" with
     | Error _ -> ()
     | Ok _ -> fail "bind overwrote former object shape");
    (match Discord_state.unbind ~channel_id:"123" ~actor_name:"dashboard" with
     | Error _ -> ()
     | Ok _ -> fail "unbind overwrote former object shape");
    let after = Fs_compat.load_file (bindings_file dir)
    in
    check string "the former file is unchanged" former after)

let test_recorded_thread_without_registry () =
  with_temp_dir (fun dir -> with_discord_paths dir (fun () ->
    let thread = "5011" in
    Discord_state.unregister_thread ~thread_id:thread;
    check bool "bind recorded parent" true
      (Result.is_ok (Discord_state.bind ~channel_id:"5010" ~keeper_name:"parent-keeper"
        ~actor_name:"operator"));
    let current_keeper () =
      Discord_state.resolve_keeper_for_recorded_channel_result ~channel_id:thread
        ~parent_channel_id:(Some "5010") ~guild_id:None
      |> Result.map (Option.map (fun binding -> binding.Discord_state.keeper_name))
    in
    let recipient ~base_path keeper_name =
      Discord_state.current_recipient ~base_path ~keeper_name ~channel_id:thread
        ~parent_channel_id:(Some "5010") ~guild_id:None in
    let check_route () =
      Discord_state.check_recipient ~base_path:dir ~keeper_name:"parent-keeper"
        ~channel_id:thread ~parent_channel_id:(Some "5010") ~guild_id:None
    in
    let saved = Fs_compat.load_file (bindings_file dir) in
    Fun.protect ~finally:(fun () ->
      Out_channel.with_open_bin (bindings_file dir) (fun ch -> output_string ch saved))
      (fun () ->
        Out_channel.with_open_bin (bindings_file dir) (fun ch -> output_string ch "{private");
        check bool "a parse failure does not prove withdrawal" true
          (check_route () = Error Discord_rest_client.Unverifiable);
        check bool "a new post requires readable evidence too" true
          (Discord_state.check_post_location ~base_path:dir ~keeper_name:"parent-keeper"
             ~channel_id:thread = Error Discord_rest_client.Unverifiable));
    check bool "archived thread retains its original parent" true
      (recipient ~base_path:dir "parent-keeper");
    check bool "a different workspace cannot write through this thread" false
      (recipient ~base_path:(Filename.dirname dir) "parent-keeper");
    check (option string) "recorded parent survives an empty thread registry"
      (Some "parent-keeper") (Result.get_ok (current_keeper ()));
    check bool "bind exact thread" true
      (Result.is_ok (Discord_state.bind ~channel_id:thread ~keeper_name:"thread-keeper"
        ~actor_name:"operator"));
    check (option string) "exact channel overrides the recorded parent"
      (Some "thread-keeper") (Result.get_ok (current_keeper ()));
    check bool "a confirmed change withdraws the reply" true
      (check_route () = Error Discord_rest_client.Withdrawn);
    check bool "a new exact binding retires the previous reply" false
      (recipient ~base_path:dir "parent-keeper");
    check bool "a fresh post uses the current recipient" true
      (Discord_state.current_post_target ~base_path:dir ~channel_id:thread ~keeper_name:"thread-keeper");
    check bool "a stale post cannot use the parent" false
      (Discord_state.current_post_target ~base_path:dir ~channel_id:thread ~keeper_name:"parent-keeper");
    Discord_state.register_thread ~thread_id:thread ~parent_channel_id:"5012";
    Fun.protect ~finally:(fun () -> Discord_state.unregister_thread ~thread_id:thread)
      (fun () ->
        check bool "a moved thread refuses a prior delivery, even for the same Keeper" false
          (recipient ~base_path:dir "thread-keeper");
        check (option string) "conflicting live topology refuses the reply"
          None (Result.get_ok (current_keeper ())))))

let registry_file dir = Filename.concat dir Guild_registry.filename

(* The connector keeps its guild registry beside its bindings file. *)
let state_registry_file dir =
  Filename.concat (Filename.dirname (bindings_file dir)) Guild_registry.filename

let registry_lines path =
  Fs_compat.load_file path
  |> String.split_on_char '\n'
  |> List.filter (fun line -> not (String.equal line ""))

let registered = function
  | Ok () -> ()
  | Error error -> fail (Guild_registry.error_to_string error)

let check_readable label registry =
  match Guild_registry.fault registry with
  | None -> ()
  | Some error -> fail (label ^ ": " ^ Guild_registry.error_to_string error)

(* A server row covers a channel once Discord has named its guild, and a thread
   whose own guild is not known follows its parent. *)
let test_server_covers_follows_the_registered_guild () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
  let register channel_id guild_id =
    registered (Discord_state.register_channel_guild ~channel_id ~guild_id)
  in
  register "cover-channel-1" "cover-guild-1";
  register "cover-channel-2" "cover-guild-2";
  Discord_state.register_thread ~thread_id:"cover-thread-1" ~parent_channel_id:"cover-channel-1";
  let covers channel_id =
    Discord_state.server_covers ~servers:[ "cover-guild-1" ] ~channel_id
  in
  check bool "a channel of the bound guild" true (covers "cover-channel-1");
  check bool "a channel of another guild" false (covers "cover-channel-2");
  check bool "a channel no guild is known for" false (covers "cover-channel-unknown");
  check bool "a thread follows its parent" true (covers "cover-thread-1");
  check bool "no bound server covers nothing" false
    (Discord_state.server_covers ~servers:[] ~channel_id:"cover-channel-1");
  register "cover-channel-1" "cover-guild-2";
  check bool "the latest guild wins" false (covers "cover-channel-1");
  let lines = List.length (registry_lines (state_registry_file dir)) in
  register "  " "cover-guild-1";
  register "cover-channel-3" " ";
  check int "a blank id adds no line" lines
    (List.length (registry_lines (state_registry_file dir))))

(* What a new process sees: the same file read by a registry that has not
   touched it yet. *)
let new_process path = Guild_registry.create ~path:(fun () -> path)

let test_registry_is_read_back_by_a_new_process () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  check_readable "a missing file is not an error" (new_process path);
  let before = new_process path in
  registered (Guild_registry.register before ~channel_id:"c1" ~guild_id:"g1");
  registered (Guild_registry.register before ~channel_id:"c2" ~guild_id:"g2");
  let after = new_process path in
  check (option string) "first channel" (Some "g1") (Guild_registry.find after ~channel_id:"c1");
  check (option string) "second channel" (Some "g2") (Guild_registry.find after ~channel_id:"c2");
  check (option string) "a channel never named" None (Guild_registry.find after ~channel_id:"c3");
  check_readable "a file this registry wrote reads back" after

let test_registry_writes_a_new_or_changed_relation_once () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  let registry = new_process path in
  let register channel_id guild_id =
    registered (Guild_registry.register registry ~channel_id ~guild_id)
  in
  register "c1" "g1";
  register "c1" "g1";
  register " c1 " " g1 ";
  register "c2" "g2";
  check int "a repeated relation adds no line" 2 (List.length (registry_lines path));
  register "c1" "g9";
  check int "a changed relation adds one line" 3 (List.length (registry_lines path));
  register "" "g1";
  register "c3" "  ";
  check int "a blank id adds no line" 3 (List.length (registry_lines path));
  check (option string) "the latest line wins after a restart" (Some "g9")
    (Guild_registry.find (new_process path) ~channel_id:"c1")

let test_registry_follows_its_path () =
  with_temp_dir @@ fun dir ->
  let first = Filename.concat dir "first.jsonl" in
  let second = Filename.concat dir "second.jsonl" in
  let current = ref first in
  let registry = Guild_registry.create ~path:(fun () -> !current) in
  registered (Guild_registry.register registry ~channel_id:"c1" ~guild_id:"g1");
  current := second;
  check (option string) "another file has not heard of it" None
    (Guild_registry.find registry ~channel_id:"c1");
  current := first;
  check (option string) "the first file still has it" (Some "g1")
    (Guild_registry.find registry ~channel_id:"c1")

let good_row = {|{"channel_id":"c1","guild_id":"g1"}|}

(* A file that cannot be read is refused row by row and never written to. *)
let test_registry_refuses_a_row_it_did_not_write () =
  let invalid_at line expected_error = function
    | Some (Guild_registry.Row_invalid { line = got; error; _ }) ->
      check int "the line that was refused" line got;
      check bool "the reason" true (expected_error error)
    | Some (Read_failed _ | Append_failed _) | None -> fail "expected a refused row"
  in
  List.iter
    (fun (label, content, expected_error) ->
       with_temp_dir @@ fun dir ->
       let path = registry_file dir in
       Fs_compat.save_file path content;
       let registry = new_process path in
       invalid_at 2 expected_error (Guild_registry.fault registry);
       check (option string) (label ^ ": the rows before it do not count") None
         (Guild_registry.find registry ~channel_id:"c1");
       (match Guild_registry.register registry ~channel_id:"c9" ~guild_id:"g9" with
        | Error error -> invalid_at 2 expected_error (Some error)
        | Ok () -> fail (label ^ ": a refused file took a new line"));
       check string (label ^ ": the file is left as it was") content (Fs_compat.load_file path);
       check (option string) (label ^ ": this process still knows what it was told")
         (Some "g9") (Guild_registry.find registry ~channel_id:"c9"))
    [ ( "not json"
      , good_row ^ "\n{not-json\n"
      , (function Guild_registry.Not_json _ -> true | _ -> false) )
    ; ( "blank line"
      , good_row ^ "\n\n"
      , (function Guild_registry.Not_json _ -> true | _ -> false) )
    ; ( "not an object"
      , good_row ^ "\n[]\n"
      , (function Guild_registry.Not_object -> true | _ -> false) )
    ; ( "missing field"
      , good_row ^ "\n" ^ {|{"channel_id":"c2"}|} ^ "\n"
      , (function Guild_registry.Missing_field "guild_id" -> true | _ -> false) )
    ; ( "unknown field"
      , good_row ^ "\n" ^ {|{"channel_id":"c2","guild_id":"g2","name":"x"}|} ^ "\n"
      , (function Guild_registry.Unexpected_field "name" -> true | _ -> false) )
    ; ( "repeated field"
      , good_row ^ "\n" ^ {|{"channel_id":"c2","channel_id":"c3","guild_id":"g2"}|} ^ "\n"
      , (function Guild_registry.Unexpected_field "channel_id" -> true | _ -> false) )
    ; ( "surrounding whitespace"
      , good_row ^ "\n" ^ {|{"channel_id":" c2","guild_id":"g2"}|} ^ "\n"
      , (function Guild_registry.Non_canonical_field "channel_id" -> true | _ -> false) )
    ; ( "blank id"
      , good_row ^ "\n" ^ {|{"channel_id":"c2","guild_id":""}|} ^ "\n"
      , (function Guild_registry.Blank_field "guild_id" -> true | _ -> false) )
    ; ( "not a string"
      , good_row ^ "\n" ^ {|{"channel_id":"c2","guild_id":7}|} ^ "\n"
      , (function Guild_registry.Not_string "guild_id" -> true | _ -> false) )
    ]

(* A write a crash cut short is no row: it neither fails the read nor survives
   the next write. *)
let test_registry_ignores_a_torn_final_write () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  Fs_compat.save_file path (good_row ^ "\n" ^ {|{"channel_id":"c2","guild_i|});
  let registry = new_process path in
  check_readable "the read does not fail" registry;
  check (option string) "the whole row is read" (Some "g1")
    (Guild_registry.find registry ~channel_id:"c1");
  check (option string) "the torn row is not" None (Guild_registry.find registry ~channel_id:"c2");
  registered (Guild_registry.register registry ~channel_id:"c3" ~guild_id:"g3");
  let after = new_process path in
  check_readable "the file reads back after the next write" after;
  check (option string) "the whole row survives" (Some "g1") (Guild_registry.find after ~channel_id:"c1");
  check (option string) "the new row" (Some "g3") (Guild_registry.find after ~channel_id:"c3");
  check (option string) "the torn row is gone" None (Guild_registry.find after ~channel_id:"c2")

let append_failed = function
  | Error (Guild_registry.Append_failed _) -> ()
  | Error (Read_failed _ | Row_invalid _) | Ok () -> fail "expected a failed append"

(* A write that failed is not forgotten: the relation stays known here, the
   status says why, and each time the relation is named the write is tried
   again until the file holds it. A directory in the file's place fails the
   append and clears when the directory goes. *)
let test_registry_tries_a_failed_write_again () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  let registry = new_process path in
  check_readable "a missing file is readable" registry;
  Unix.mkdir path 0o700;
  append_failed (Guild_registry.register registry ~channel_id:"c1" ~guild_id:"g1");
  check (option string) "the relation is known here all the same" (Some "g1")
    (Guild_registry.find registry ~channel_id:"c1");
  append_failed (Guild_registry.register registry ~channel_id:"c1" ~guild_id:"g1");
  (match Guild_registry.fault registry with
   | Some (Guild_registry.Append_failed _) -> ()
   | Some (Read_failed _ | Row_invalid _) | None -> fail "the failed append is not reported");
  Unix.rmdir path;
  registered (Guild_registry.register registry ~channel_id:"c2" ~guild_id:"g2");
  (match Guild_registry.fault registry with
   | Some (Guild_registry.Append_failed _) -> ()
   | Some (Read_failed _ | Row_invalid _) | None ->
     fail "a write of another relation does not clear the failed one");
  registered (Guild_registry.register registry ~channel_id:"c1" ~guild_id:"g1");
  check_readable "the failed relation was written" registry;
  let after = new_process path in
  check (option string) "the retried relation is on file" (Some "g1")
    (Guild_registry.find after ~channel_id:"c1");
  check (option string) "the other relation is on file" (Some "g2")
    (Guild_registry.find after ~channel_id:"c2")

let test_registry_recovers_after_a_failed_read () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  Unix.mkdir path 0o700;
  let registry = new_process path in
  (match Guild_registry.fault registry with
   | Some (Guild_registry.Read_failed { path = named; _ }) ->
     check string "the error names the file" path named
   | Some (Row_invalid _ | Append_failed _) | None -> fail "expected an unreadable file");
  let register channel_id guild_id =
    Guild_registry.register registry ~channel_id ~guild_id
  in
  let expect_read_failed = function
    | Error (Guild_registry.Read_failed _) -> ()
    | Error (Row_invalid _ | Append_failed _) | Ok () -> fail "expected the read failure"
  in
  expect_read_failed (register "c2" "g-old");
  expect_read_failed (register "c2" "g-live");
  expect_read_failed (register "c3" "g3");
  check (option string) "the latest live relation is known during the failure" (Some "g-live")
    (Guild_registry.find registry ~channel_id:"c2");
  Unix.rmdir path;
  let restored =
    String.concat "\n"
      [ good_row
      ; {|{"channel_id":"c2","guild_id":"g-old"}|}
      ; {|{"channel_id":"c3","guild_id":"g3"}|}
      ; ""
      ]
  in
  Fs_compat.save_file path restored;
  check (option string) "the same registry reads restored rows" (Some "g1")
    (Guild_registry.find registry ~channel_id:"c1");
  check (option string) "a restored row does not replace the live relation" (Some "g-live")
    (Guild_registry.find registry ~channel_id:"c2");
  check_readable "the read error clears" registry;
  registered (register "c3" "g3");
  check string "a restored relation is not appended again" restored (Fs_compat.load_file path);
  registered (register "c2" "g-live");
  let after = new_process path in
  check (option string) "the retried live relation is on file" (Some "g-live")
    (Guild_registry.find after ~channel_id:"c2")

(* A guild's channel list is one call: the lines it adds are the relations the
   file lacks, each once. *)
let test_registry_writes_a_guilds_channels_together () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  let registry = new_process path in
  registered
    (Guild_registry.register_guild registry ~guild_id:"g1"
       ~channel_ids:[ "c1"; " c2 "; ""; "c1" ]);
  check int "a blank id and a repeat add no line" 2 (List.length (registry_lines path));
  registered
    (Guild_registry.register_guild registry ~guild_id:"g1" ~channel_ids:[ "c1"; "c2"; "c3" ]);
  check int "only the channel the file lacks is added" 3 (List.length (registry_lines path));
  registered (Guild_registry.register_guild registry ~guild_id:"g1" ~channel_ids:[]);
  check int "an empty list writes nothing" 3 (List.length (registry_lines path));
  let after = new_process path in
  List.iter
    (fun channel_id ->
       check (option string) channel_id (Some "g1") (Guild_registry.find after ~channel_id))
    [ "c1"; "c2"; "c3" ]

(* Fibers that name the same relation at once write it once: the check and the
   append are one step under the lock, which an append that yields to the
   scheduler would otherwise open. *)
let test_registry_serialises_fibers_naming_one_relation () =
  with_temp_dir @@ fun dir ->
  let path = registry_file dir in
  let registry = new_process path in
  (* The suite runs under Eio_main.run, so these are fibers of that loop. *)
  Eio.Fiber.all
    (List.init 8 (fun index () ->
       registered (Guild_registry.register registry ~channel_id:"shared" ~guild_id:"g1");
       registered
         (Guild_registry.register registry
            ~channel_id:(Printf.sprintf "own-%d" index)
            ~guild_id:"g1")));
  check int "the shared relation once and each other relation once" 9
    (List.length (registry_lines path));
  check_readable "the file reads back" (new_process path)

(* A cache the connector cannot read still lets the connector run, and says so
   where the operator reads its state. *)
let test_unreadable_registry_shows_in_the_connector_status () =
  with_temp_dir @@ fun dir ->
  with_discord_paths dir (fun () ->
  with_env "DISCORD_BOT_TOKEN" (Some "token") (fun () ->
    let path = state_registry_file dir in
    Fs_compat.save_file path "{not-json\n";
    let json = Discord_state.status_json () in
    let error = json |> U.member "error" |> U.to_string in
    check bool "the error names the file" true (String_util.contains_substring error path);
    check bool "the bindings are still readable" true
      (json |> U.member "available" |> U.to_bool);
    (match Discord_state.register_channel_guild ~channel_id:"c1" ~guild_id:"g1" with
     | Error (Guild_registry.Row_invalid _) -> ()
     | Error (Read_failed _ | Append_failed _) | Ok () ->
       fail "the refused file should be the error");
    check (option string) "the relation is known all the same" (Some "g1")
      (Discord_state.guild_of_channel ~channel_id:"c1");
    Unix.unlink path;
    let recovered = Discord_state.status_json () in
    check string "removing the failed cache clears the status error" ""
      (recovered |> U.member "error" |> U.to_string);
    registered (Discord_state.register_channel_guild ~channel_id:"c1" ~guild_id:"g1");
    check (option string) "the next registration rebuilds the cache" (Some "g1")
      (Guild_registry.find (new_process path) ~channel_id:"c1")))

let test_thread_registry_round_trip () =
  let suffix = Printf.sprintf "%d-%06d" (Unix.getpid ()) !temp_dir_counter in
  let thread_id = "thread-registry-" ^ suffix in
  let parent_id = "parent-registry-" ^ suffix in
  let parent_id_2 = parent_id ^ "-updated" in
  Discord_state.unregister_thread ~thread_id;
  let before = Discord_state.registered_thread_count () in
  Discord_state.register_thread
    ~thread_id:("  " ^ thread_id ^ "  ")
    ~parent_channel_id:("  " ^ parent_id ^ "  ");
  check int "count increments" (before + 1)
    (Discord_state.registered_thread_count ());
  check (option string) "parent lookup trims channel" (Some parent_id)
    (Discord_state.parent_channel_of_thread ~channel_id:(" " ^ thread_id));
  check bool "known thread" true
    (Discord_state.is_known_thread ~channel_id:thread_id);
  Discord_state.register_thread ~thread_id ~parent_channel_id:parent_id_2;
  check int "duplicate update keeps count" (before + 1)
    (Discord_state.registered_thread_count ());
  check (option string) "duplicate update replaces parent" (Some parent_id_2)
    (Discord_state.parent_channel_of_thread ~channel_id:thread_id);
  Discord_state.register_thread ~thread_id:"  " ~parent_channel_id:"ignored";
  check int "blank thread id ignored" (before + 1)
    (Discord_state.registered_thread_count ());
  Discord_state.unregister_thread ~thread_id:(" " ^ thread_id ^ " ");
  check (option string) "parent removed" None
    (Discord_state.parent_channel_of_thread ~channel_id:thread_id);
  check bool "known removed" false
    (Discord_state.is_known_thread ~channel_id:thread_id);
  check int "count restored" before (Discord_state.registered_thread_count ())

let test_multibyte_mention_post () =
  let content = String.concat "" (List.init 1994 (fun _ -> "한")) in
  let chunks = Discord_state.For_testing.message_chunks_with_mentions ~limit:2000
    ~content ~mention_user_ids:["21"] in
  match chunks with
  | [message] ->
    check string "mention uses six characters including newline"
      ("<@21>\n" ^ content) message.content;
    check (list string) "only the supplied ID" ["21"] message.allowed_user_mentions
  | _ -> fail "a Korean message fitting the character limit was split"
;;

let test_no_prefix_for_unpostable_upload ~clock () =
  let module R = Discord_rest_client in
  let ok = function Ok x -> x | Error message -> fail message in
  let pair f = f "one.bin", [f "two.bin"] in
  let half = String.make (R.max_message_request_bytes / 2) 'x' in
  let media_type = "application/octet-stream" in
  let info filename = ok (R.upload_metadata ~filename ~media_type (String.length half)) in
  let content = String.make (R.message_content_limit + 10) 't' in
  check bool "the prefix is not a receipt for a too-large last chunk" true
    (Result.is_error (Discord_state.preflight_files ~content ~mention_user_ids:[]
      ~files:(pair info) ()));
  with_temp_dir @@ fun dir ->
  with_discord_paths dir @@ fun () ->
  with_env "DISCORD_BOT_TOKEN" (Some "test") @@ fun () ->
  let attempts = ref 0 in
  let authorize () = incr attempts; Error Discord_rest_client.Withdrawn in
  let files = pair (fun filename -> ok (R.upload ~filename ~media_type half)) in
  (match Discord_state.send_files ~authorize ~clock ~channel_id:"123" ~content ~files () with
   | Error (Discord_state.Rest_error (R.Request_refused _)) -> ()
   | Error _ | Ok _ -> fail "the invalid upload reached the first text write");
  let clip = ok (R.voice_clip ~duration_secs:1. ~waveform:"\001" ("OggS" ^ half ^ half)) in
  (match Discord_state.send_voice_message ~authorize ~clock ~channel_id:"123" ~content ~clip () with
   | Error (Discord_state.Send_failed (Discord_state.Rest_error (R.Request_refused _))) -> ()
   | Error _ | Ok _ -> fail "the invalid voice message reached the caption");
  check int "neither the prefix nor the caption started" 0 !attempts
;;

let test_invalid_caption_sends_nothing ~clock () =
  let module R = Discord_rest_client in
  let ok = function Ok x -> x | Error message -> fail message in
  let file = ok (R.upload ~filename:"a.png" ~media_type:"image/png" "pixels") in
  let clip = ok (R.voice_clip ~duration_secs:1. ~waveform:"\001" "OggS") in
  let chunk = String.make R.message_content_limit 'a' in
  with_temp_dir @@ fun dir ->
  with_discord_paths dir @@ fun () ->
  with_env "DISCORD_BOT_TOKEN" (Some "test") @@ fun () ->
  let attempts = ref 0 in
  let authorize () = incr attempts; Error Discord_rest_client.Withdrawn in
  List.iter (fun content ->
    check bool "invalid caption refused before the file chunk is selected" true
      (Result.is_error (Discord_state.preflight_files ~content ~mention_user_ids:[]
        ~files:(R.metadata_of_upload file, []) ()));
    (match Discord_state.send_files ~authorize ~clock ~channel_id:"123" ~content ~files:(file, []) () with
     | Error (Discord_state.Rest_error (R.Request_refused _)) -> ()
     | Error _ | Ok _ -> fail "invalid file caption reached dispatch");
    match Discord_state.send_voice_message ~authorize ~clock ~channel_id:"123" ~content ~clip () with
    | Error (Discord_state.Send_failed (Discord_state.Rest_error (R.Request_refused _))) -> ()
    | Error _ | Ok _ -> fail "invalid voice caption reached dispatch")
    [ "\xff" ^ chunk; chunk ^ "\xe2\x82" ];
  check int "no caption prefix or attachment reached authorization" 0 !attempts
;;

let test_large_mention_allowlist_keeps_tokens_whole () =
  let user_ids =
    List.init 100 (fun index -> Printf.sprintf "12345678901234%04d" index)
  in
  let messages =
    Discord_state.For_testing.message_chunks_with_mentions
      ~limit:2000
      ~content:"body"
      ~mention_user_ids:user_ids
  in
  check bool "large allowlist uses multiple messages" true
    (List.length messages > 1);
  check (list string) "every allowed id is retained exactly once" user_ids
    (List.concat_map
       (fun (message : Discord_state.For_testing.outbound_message) ->
          message.allowed_user_mentions)
       messages);
  List.iter
    (fun (message : Discord_state.For_testing.outbound_message) ->
       check bool "message remains within Discord limit" true
         (String.length message.content <= 2000);
       List.iter
         (fun user_id ->
            check bool "allowed mention has a complete visible token" true
              (String_util.contains_substring
                 message.content
                 (Printf.sprintf "<@%s>" user_id)))
         message.allowed_user_mentions)
    messages;
  match List.rev messages with
  | last :: _ ->
    check string "content is delivered after mention groups" "body" last.content;
    check (list string) "content does not reopen mentions" []
      last.allowed_user_mentions
  | [] -> fail "mention chunker produced no messages"

(* A Keeper's channels tab draws the bot, its guilds and the directory, so
   READY and each directory refresh tell readers (RFC-0480 §3.4). *)
let test_ready_and_directory_refresh_announce () =
  let heard = ref 0 in
  Gate_connector_announce.install (fun ~connector_id ->
    if String.equal connector_id Discord_state.connector_id then incr heard);
  Fun.protect ~finally:(fun () -> Gate_connector_announce.install (fun ~connector_id:_ -> ()))
  @@ fun () ->
  Discord_state.record_ready ~bot_user_id:"bot-42" ~bot_user_name:(Some "MASC Bot")
    ~guild_ids:[ "guild-1" ];
  check int "READY announces" 1 !heard;
  Discord_state.record_directory_refresh_started ();
  check int "a directory refresh that starts announces" 2 !heard;
  Discord_state.record_directory_refresh_finished ~server_count:1 ~channel_count:2
    ~person_count:3 ~authentication_failed:[] ~permission_denied:[] ~errors:[];
  check int "a directory refresh that ends announces" 3 !heard

let () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  run "channel_gate_discord_state"
    [
      ( "status",
        [
          test_case "bot token accessor handles unset and whitespace" `Quick
            test_bot_token_accessor_unset_and_whitespace;
          test_case "bot token accessor trims for status consumer" `Quick
            test_bot_token_accessor_trims_and_feeds_status_consumer;
          test_case "rotation during a binding read" `Quick
            test_rotated_transport_refuses_a_pending_send;
          test_case "in-process gateway status" `Quick
            test_status_json_reports_in_process_gateway_status;
          test_case "surfaces binding store failure" `Quick
            test_status_json_surfaces_binding_store_failure;
          test_case "record_ready surfaces bot identity" `Quick
            test_record_ready_surfaces_bot_identity;
          test_case "enabled state and file-over-env token precedence" `Quick
            test_discord_enabled_and_file_token_precedence;
          test_case "READY and directory refresh announce" `Quick
            test_ready_and_directory_refresh_announce;
          test_case "bind persists binding and audit" `Quick
            test_bind_persists_binding_and_audit;
          test_case "unbind removes binding" `Quick
            test_unbind_removes_existing_binding;
          test_case "conditional unbind preserves reassigned binding" `Quick
            test_conditional_unbind_preserves_reassigned_binding;
          test_case "binding-store failures remain explicit" `Quick
            test_binding_store_failures_are_not_empty_state;
          test_case "bind on former object shape is refused without rewriting" `Quick
            test_bind_on_former_object_shape_is_refused_without_rewriting;
          test_case "connectors json advertises connector descriptor" `Quick
            test_connectors_json_advertises_gate_connector_descriptor;
          test_case "registry register replaces and all snapshots" `Quick
            test_registry_register_replaces_and_all_snapshots;
          test_case "connector aggregate uses one typed observation" `Quick
            test_connectors_json_uses_one_typed_observation;
        ] );
      ( "audit_wire",
        [
          test_case "bind audit carries constant-empty guild_id" `Quick
            test_bind_audit_carries_constant_empty_guild_id;
          test_case "thread resolves through parent binding" `Quick
            test_resolve_keeper_for_thread_parent_binding;
          test_case "a verified recorded thread survives a registry gap" `Quick
            test_recorded_thread_without_registry;
          test_case "exact binding wins over parent" `Quick
            test_resolve_keeper_exact_binding_wins_over_parent;
          test_case "a server row answers last" `Quick
            test_server_binding_answers_after_channel_and_parent;
          test_case "the binding file is decoded strictly" `Quick
            test_binding_file_is_decoded_strictly;
          test_case "invalid binds fail and stored rows can still be removed" `Quick
            test_invalid_bind_and_removal;
          test_case "a server bind is audited with its guild" `Quick
            test_server_bind_is_audited_with_its_guild;
          test_case "status lists every row with its stance" `Quick
            test_status_lists_every_row_with_its_stance;
        ] );
      ( "thread_registry",
        [
          test_case "register lookup update unregister" `Quick
            test_thread_registry_round_trip;
          test_case "a server covers the channels of its guild" `Quick
            test_server_covers_follows_the_registered_guild;
        ] );
      ( "guild_registry",
        [
          test_case "a new process reads the relations back" `Quick
            test_registry_is_read_back_by_a_new_process;
          test_case "a new or changed relation is written once" `Quick
            test_registry_writes_a_new_or_changed_relation_once;
          test_case "each path has its own relations" `Quick
            test_registry_follows_its_path;
          test_case "a row it did not write refuses the file" `Quick
            test_registry_refuses_a_row_it_did_not_write;
          test_case "a torn final write is not a row" `Quick
            test_registry_ignores_a_torn_final_write;
          test_case "a failed write is tried again" `Quick
            test_registry_tries_a_failed_write_again;
          test_case "reads a repaired file without restarting" `Quick
            test_registry_recovers_after_a_failed_read;
          test_case "a guild's channels are written together" `Quick
            test_registry_writes_a_guilds_channels_together;
          test_case "fibers naming one relation write it once" `Quick
            test_registry_serialises_fibers_naming_one_relation;
          test_case "an unreadable file shows in the connector status" `Quick
            test_unreadable_registry_shows_in_the_connector_status;
        ] );
      ( "message_chunks",
        [
          test_case "Korean text with a mention in a single message" `Quick
            test_multibyte_mention_post;
          test_case "unpostable upload has no prefix" `Quick
            (test_no_prefix_for_unpostable_upload ~clock);
          test_case "invalid file and voice captions send no prefix" `Quick
            (test_invalid_caption_sends_nothing ~clock);
          test_case "large mention allowlist keeps tokens whole" `Quick
            test_large_mention_allowlist_keeps_tokens_whole;
        ] );
    ]
