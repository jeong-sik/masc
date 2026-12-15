(* Gate_surface unit tests.

   - [label] projects the current typed presence variants.
   - [connected_surfaces_for_keeper] presence derivation against a
     temp Discord binding store: dashboard always present, bound
     channel listed, liveness false while no gateway runs.

   Minimal-deps executable (masc.gate only), mirroring
   test_channel_gate_discord_state_in_process. *)

open Alcotest

module Surface = Gate_surface

let surface_pp fmt (s : Surface.t) =
  match s with
  | Surface.Dashboard -> Format.fprintf fmt "Dashboard"
  | Surface.Discord { workspace_id; channel_id } ->
      Format.fprintf fmt "Discord{ws=%s;ch=%s}"
        (Option.value workspace_id ~default:"-")
        (Option.value channel_id ~default:"-")
  | Surface.Slack { workspace_id; channel_id } ->
      Format.fprintf fmt "Slack{ws=%s;ch=%s}"
        (Option.value workspace_id ~default:"-")
        (Option.value channel_id ~default:"-")
  | Surface.Slack_app { workspace_id } ->
      Format.fprintf fmt "Slack_app{ws=%s}" workspace_id
  | Surface.Gate { channel; channel_id } ->
      Format.fprintf fmt "Gate{%s;ch=%s}" channel
        (Option.value channel_id ~default:"-")

let presence_pp fmt (p : Surface.surface_presence) =
  Format.fprintf fmt "{%a alive=%b}" surface_pp p.surface p.alive

let presence : Surface.surface_presence testable = testable presence_pp ( = )

(* ---------------------------------------------------------------- *)
(* label projection                                                 *)
(* ---------------------------------------------------------------- *)

let test_current_variant_labels () =
  let cases =
    [ Surface.Dashboard, "dashboard"
    ; Surface.Discord { workspace_id = None; channel_id = Some "d1" }, "discord"
    ; Surface.Slack { workspace_id = None; channel_id = Some "s1" }, "slack"
    ; Surface.Slack_app { workspace_id = "T1" }, "slack"
    ; Surface.Gate { channel = "openclaw"; channel_id = Some "g1" }, "openclaw"
    ]
  in
  List.iter
    (fun (surface, expected) ->
      check string expected expected (Surface.label surface))
    cases

(* ---------------------------------------------------------------- *)
(* connected_surfaces_for_keeper                                    *)
(* ---------------------------------------------------------------- *)

let with_binding_rows rows f =
  let path = Filename.temp_file "gate-surface-bindings" ".json" in
  let json = Channel_gate_discord_binding.encode rows in
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc (Yojson.Safe.to_string json));
  Unix.putenv "MASC_DISCORD_BINDING_STORE_PATH" path;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_DISCORD_BINDING_STORE_PATH" "";
      try Sys.remove path with Sys_error _ -> ())
    f

let with_binding_store entries f =
  with_binding_rows
    (List.map
       (fun (channel_id, keeper_name) ->
          { Channel_gate_discord_binding.target = Channel channel_id
          ; keeper_name
          ; stance = Channel_gate_discord_binding.default_stance
          })
       entries)
    f

let register_discord () =
  Channel_gate_connector.register (module Channel_gate_discord_state)

let test_dashboard_always_present () =
  register_discord ();
  with_binding_store [] (fun () ->
      let surfaces =
        Surface.connected_surfaces_for_keeper ~keeper_name:"unbound-keeper"
      in
      check int "no presence failures" 0 (List.length surfaces.failures);
      check (list presence) "dashboard only"
        [ { Surface.surface = Surface.Dashboard; alive = true } ]
        surfaces.surfaces)

let test_bound_discord_channel_listed_offline_without_gateway () =
  register_discord ();
  with_binding_store
    [ ("98791450001", "surface-keeper"); ("12300000000", "other-keeper") ]
    (fun () ->
      let surfaces =
        Surface.connected_surfaces_for_keeper ~keeper_name:"surface-keeper"
      in
      check int "no presence failures" 0 (List.length surfaces.failures);
      check (list presence) "dashboard + own discord channel, not alive"
        [ { Surface.surface = Surface.Dashboard; alive = true }
        ; { Surface.surface =
              Surface.Discord
                { workspace_id = None; channel_id = Some "98791450001" }
          ; alive = false
          }
        ]
        surfaces.surfaces)

(* A server row names no channel: the Keeper is connected to the server. *)
let test_server_binding_listed_as_a_server_surface () =
  register_discord ();
  let row target keeper_name =
    { Channel_gate_discord_binding.target
    ; keeper_name
    ; stance = Channel_gate_discord_binding.default_stance
    }
  in
  with_binding_rows
    [ row (Channel "98791450001") "surface-keeper"
    ; row (Server "55500001") "surface-keeper"
    ; row (Server "55500002") "other-keeper"
    ]
    (fun () ->
      let surfaces =
        Surface.connected_surfaces_for_keeper ~keeper_name:"surface-keeper"
      in
      check int "no presence failures" 0 (List.length surfaces.failures);
      check (list presence) "dashboard, the channel, then the server"
        [ { Surface.surface = Surface.Dashboard; alive = true }
        ; { Surface.surface =
              Surface.Discord
                { workspace_id = None; channel_id = Some "98791450001" }
          ; alive = false
          }
        ; { Surface.surface =
              Surface.Discord { workspace_id = Some "55500001"; channel_id = None }
          ; alive = false
          }
        ]
        surfaces.surfaces;
      let targets =
        Channel_gate_discord_state.bound_targets ~keeper_name:"surface-keeper"
        |> Result.get_ok
      in
      check (list string) "bound channels" [ "98791450001" ] targets.channels;
      check (list string) "bound servers" [ "55500001" ] targets.servers;
      check (list string) "a blank name binds nothing" []
        (Channel_gate_discord_state.bound_targets ~keeper_name:" "
         |> Result.get_ok).servers)

let test_binding_failure_is_not_empty_presence () =
  register_discord ();
  let path = Filename.temp_file "gate-surface-bindings" ".json" in
  Yojson.Safe.to_file path (`Assoc [ ("bad", `Int 1) ]);
  Unix.putenv "MASC_DISCORD_BINDING_STORE_PATH" path;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_DISCORD_BINDING_STORE_PATH" "";
      try Sys.remove path with Sys_error _ -> ())
    (fun () ->
      let snapshot =
        Surface.connected_surfaces_for_keeper ~keeper_name:"surface-keeper"
      in
      check int "dashboard remains present" 1 (List.length snapshot.surfaces);
      match snapshot.failures with
      | [ failure ] ->
        check string "connector identity retained" "discord" failure.connector_id
      | failures ->
        failf "expected one typed presence failure, got %d" (List.length failures))

let test_bound_channels_blank_keeper_is_empty () =
  with_binding_store
    [ ("98791450001", "surface-keeper") ]
    (fun () ->
      check (list string) "blank name" []
        (Channel_gate_discord_state.bound_channels_result ~keeper_name:"  "
         |> Result.get_ok);
      check (list string) "bound name" [ "98791450001" ]
        (Channel_gate_discord_state.bound_channels_result
           ~keeper_name:"surface-keeper"
         |> Result.get_ok))

(* RFC a-slack-app-is-one-keepers-agent §3.1: a Slack direct-messages row
   names the workspace and no channel, the way a Discord server row names the
   server. The row lives beside the Slack bindings under the base path.
   Registering Slack is global for this process, so this case runs last. *)
let rec remove_tree path =
  if Sys.is_directory path then begin
    Array.iter
      (fun name -> remove_tree (Filename.concat path name))
      (Sys.readdir path);
    Sys.rmdir path
  end
  else Sys.remove path

let test_direct_messages_row_listed_as_a_workspace_surface () =
  Channel_gate_connector.register (module Channel_gate_slack_state);
  let previous = Sys.getenv_opt "MASC_BASE_PATH" in
  let dir = Filename.temp_dir "gate-surface-base" "" in
  Unix.putenv "MASC_BASE_PATH" dir;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_BASE_PATH" (Option.value previous ~default:"");
      remove_tree dir)
    (fun () ->
      (match
         Channel_gate_slack_state.bind_direct_messages ~team_id:"T123"
           ~keeper_name:"surface-keeper" ~actor_name:"test"
       with
       | Ok _ -> ()
       | Error detail -> fail detail);
      let snapshot =
        Surface.connected_surfaces_for_keeper ~keeper_name:"surface-keeper"
      in
      check int "no presence failures" 0 (List.length snapshot.failures);
      check bool "the workspace's DM row is a surface" true
        (List.mem
           { Surface.surface =
               Surface.Slack { workspace_id = Some "T123"; channel_id = None }
           ; alive = false
           }
           snapshot.surfaces);
      check bool "another Keeper does not get it" false
        (List.exists
           (fun (p : Surface.surface_presence) ->
              match p.surface with
              | Surface.Slack _ | Surface.Slack_app _ -> true
              | Surface.Dashboard | Surface.Discord _ | Surface.Gate _ -> false)
           (Surface.connected_surfaces_for_keeper ~keeper_name:"other-keeper")
             .surfaces))

(* RFC a-keeper-has-its-own-slack-app §3.6: an Own_app Keeper surfaces its
   own Slack app with liveness from its own app's socket, not the shared one. *)
let test_own_slack_app_listed_with_own_liveness () =
  Channel_gate_connector.register (module Channel_gate_slack_state);
  (* Earlier presence cases leave the Discord connector registered, so
     connected_surfaces_for_keeper also reads the Discord binding store under
     MASC_BASE_PATH. This case needs a base path like the other Slack presence
     cases; without one the presence snapshot raises. *)
  let previous = Sys.getenv_opt "MASC_BASE_PATH" in
  let dir = Filename.temp_dir "gate-surface-own-app" "" in
  Unix.putenv "MASC_BASE_PATH" dir;
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ "own-keeper", Slack_apps.Starting { bot_token = "xoxb-own" } ];
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Unix.putenv "MASC_BASE_PATH" (Option.value previous ~default:"");
      remove_tree dir)
    (fun () ->
      (* While verifying, no Slack surface is exposed yet. *)
      let verifying = Surface.connected_surfaces_for_keeper ~keeper_name:"own-keeper" in
      check bool "verifying own app is not listed" false
        (List.exists
           (fun (p : Surface.surface_presence) ->
              match p.surface with
              | Surface.Slack_app _ -> true
              | Surface.Dashboard | Surface.Discord _ | Surface.Slack _ | Surface.Gate _ -> false)
           verifying.surfaces);
      let bot : Slack_app.bot_identity =
        { bot_user_id = "UOWN"; team_id = "T999"; bot_app_id = "A999"; bot_name = None; team_name = None }
      in
      (match Slack_apps.claim_keeper_hello ~keeper_name:"own-keeper" ~bot ~app_id:(Some "A999") with
       | Ok () -> ()
       | Error _ -> fail "expected hello claim to succeed");
      let opened = Surface.connected_surfaces_for_keeper ~keeper_name:"own-keeper" in
      check bool "open own app surface is alive" true
        (List.mem
           { Surface.surface = Surface.Slack_app { workspace_id = "T999" }
           ; alive = true
           }
           opened.surfaces);
      Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name = "own-keeper" })
        Slack_gateway_state.Disconnected;
      let dropped = Surface.connected_surfaces_for_keeper ~keeper_name:"own-keeper" in
      check bool "disconnected own app surface is offline" true
        (List.mem
           { Surface.surface = Surface.Slack_app { workspace_id = "T999" }
           ; alive = false
           }
           dropped.surfaces))

let test_corrupt_dm_file_preserves_slack_channel_surfaces () =
  Channel_gate_connector.register (module Channel_gate_slack_state);
  let previous = Sys.getenv_opt "MASC_BASE_PATH" in
  let dir = Filename.temp_dir "gate-surface-dm-corrupt" "" in
  Unix.putenv "MASC_BASE_PATH" dir;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_BASE_PATH" (Option.value previous ~default:"");
      remove_tree dir)
    (fun () ->
      (match
         Channel_gate_slack_state.bind ~channel_id:"C123"
           ~keeper_name:"surface-keeper" ~actor_name:"test"
       with
       | Ok _ -> ()
       | Error detail -> fail detail);
      let dm_path =
        Filename.concat
          (Filename.dirname (Slack_apps.apps_dir ~base_path:dir))
          Channel_gate_slack_dm_binding.filename
      in
      Yojson.Safe.to_file dm_path (`Assoc [ ("bad", `Int 1) ]);
      let snapshot =
        Surface.connected_surfaces_for_keeper ~keeper_name:"surface-keeper"
      in
      check bool "healthy Slack channel surface is preserved" true
        (List.mem
           { Surface.surface =
               Surface.Slack { workspace_id = None; channel_id = Some "C123" }
           ; alive = false
           }
           snapshot.surfaces);
      match snapshot.failures with
      | [ failure ] ->
        check string "DM read failure is reported for slack" "slack"
          failure.connector_id
      | failures ->
        failf "expected one slack failure, got %d" (List.length failures))

let test_discord_not_connected_without_run_loop () =
  check bool "no gateway => not connected" false
    (Channel_gate_discord_state.connected ())

let () =
  run "gate_surface"
    [
      ( "label",
        [ test_case "current variant labels" `Quick test_current_variant_labels ] );
      ( "presence",
        [
          test_case "dashboard always present" `Quick
            test_dashboard_always_present;
          test_case "bound discord channel listed, offline without gateway"
            `Quick test_bound_discord_channel_listed_offline_without_gateway;
          test_case "a server binding is a server surface" `Quick
            test_server_binding_listed_as_a_server_surface;
          test_case "bound_channels blank keeper" `Quick
            test_bound_channels_blank_keeper_is_empty;
          test_case "binding failure is not empty presence" `Quick
            test_binding_failure_is_not_empty_presence;
          test_case "discord not connected without run loop" `Quick
            test_discord_not_connected_without_run_loop;
          test_case "a Slack DM row is a workspace surface" `Quick
            test_direct_messages_row_listed_as_a_workspace_surface;
          test_case "an Own_app Keeper lists its Slack app with own liveness" `Quick
            test_own_slack_app_listed_with_own_liveness;
          test_case "corrupt Slack DM file preserves healthy channel surfaces"
            `Quick test_corrupt_dm_file_preserves_slack_channel_surfaces;
        ] );
    ]
