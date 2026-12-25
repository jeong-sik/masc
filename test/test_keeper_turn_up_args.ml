open Masc
open Test_keeper_turn_up_args_fixture

let config_revision_with_manifest manifest :
    Keeper_turn_up_config_persistence.config_revision =
  { manifest; runtime_assignment = Runtime_config_projection.Runtime_config_missing }

let run_cas_child base name expected_hex instructions ready_path start_path =
  let ready = Unix.openfile ready_path [ Unix.O_WRONLY ] 0 in
  let start = Unix.openfile start_path [ Unix.O_RDONLY ] 0 in
  ignore (Unix.write_substring ready "r" 0 1);
  let token = Bytes.create 1 in
  ignore (Unix.read start token 0 1);
  Unix.close ready;
  Unix.close start;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let ctx : _ Keeper_types_profile.context =
    { config = Workspace.default_config base
    ; agent_name = "cas-child"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc
           [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok parsed -> parsed
    | Error _ -> exit 3
  in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok meta -> meta
    | Error _ -> exit 3
  in
  match
    Keeper_turn_up_config_persistence.persist
      ~expected_revision:
        (config_revision_with_manifest
           (Keeper_turn_up_config_persistence.Sha256 expected_hex))
      ~config:ctx.config
      ~parsed
      ~meta
      ()
  with
  | Ok _ -> exit 0
  | Error (Keeper_turn_up_config_persistence.Revision_conflict _) -> exit 2
  | Error _ -> exit 3
;;

let () =
  match Array.to_list Sys.argv with
  | [ _
    ; "--keeper-manifest-cas-child"
    ; base
    ; name
    ; expected
    ; instructions
    ; ready_path
    ; start_path
    ] ->
    run_cas_child base name expected instructions ready_path start_path
  | _ ->
  Alcotest.run
    "keeper_turn_up_args"
    (List.concat
       [ Test_keeper_turn_up_args_fields.suites
       ; Test_keeper_turn_up_args_sandbox.suites
       ; Test_keeper_turn_up_args_revision.suites
       ])
