(** [Workspace.init] writes [state.json] for a fresh workspace.

    [Workspace_bootstrap.default_workspace_state] declares that record.
    [init] carried its own copy of the same nine fields, so changing a
    default did not reach a workspace [init] created. Nothing in the type
    system connected the two.

    This pins what [init] writes against the declared default. A re-inlined
    copy that drifts in any field fails here. A message is filed before
    [init], so a copy that starts the counter at 0 instead of resuming it
    past that message fails too.

    The disposable scope gives implicit workspace readers the same directory
    as the explicit config and restores their previous selection on exit. *)

open Alcotest

module Q = Masc.Workspace

(* [started_at] is a wall-clock stamp taken at each call; every other field is
   a declared default and must agree. *)
let without_started_at = function
  | `Assoc fields -> `Assoc (List.filter (fun (k, _) -> k <> "started_at") fields)
  | other -> other
;;

let with_workspace f =
  Eio_main.run (fun env -> Masc_test_deps.with_scratch_workspace ~fs:env#fs f)
;;

let test_scope_restores_process_inputs () =
  let module Resolver = Config_dir_resolver in
  let exception Stop in
  Eio_main.run @@ fun env ->
  let fs = env#fs in
  Q.with_scratch_config ~fs @@ fun outer ->
  Masc_test_deps.with_workspace outer.base_path @@ fun () ->
  let path base_path = Resolver.config_root_path_for_base_path ~base_path in
  let previous_root = path outer.base_path in
  Unix.mkdir previous_root 0o700;
  List.iter (fun name -> Unix.mkdir (Filename.concat previous_root name) 0o700)
    [ "prompts"; "keepers" ];
  Eio.Switch.run @@ fun sw ->
  let previous_fs = Eio.Path.open_dir ~sw Eio.Path.(fs / outer.base_path) in
  let restore =
    match Fs_compat.get_fs_opt () with
    | None -> Fs_compat.clear_fs
    | Some saved -> fun () -> Fs_compat.set_fs saved
  in
  Fun.protect ~finally:restore @@ fun () ->
  Fs_compat.set_fs previous_fs;
  let check_scope config filesystem status =
    let root = config.Q.base_path in
    check (option string) "implicit workspace" (Some root) (Adopted_workspace.root ());
    check bool "filesystem capability" true
      (Option.get (Fs_compat.get_fs_opt ()) == filesystem);
    let selection = Resolver.resolve () in
    check string "selected configuration" (path root) selection.config_root.path;
    check bool "configuration availability" true (selection.status = status)
  in
  check_scope outer previous_fs Resolver.Ready;
  let child = ref None in
  (try
     Masc_test_deps.with_scratch_workspace ~fs (fun inner ->
       child := Some inner.base_path;
       check_scope inner fs Resolver.Missing_status;
       raise Stop)
   with Stop -> ());
  check bool "directory released" false (Sys.file_exists (Option.get !child));
  check_scope outer previous_fs Resolver.Ready
;;

let filed_message_seq = 42

let test_init_writes_the_declared_default_state () =
  with_workspace (fun config ->
    let messages = Q.messages_dir config in
    Fs_compat.mkdir_p messages;
    (* The counter resumes from a committed message, which the reader
       recognises by the production suffix. A name the reader does not accept
       would leave the counter at 0 and make this parity check pass or fail for
       a reason the fixture invented. *)
    Out_channel.with_open_text
      (Filename.concat messages
         (Printf.sprintf "%09d_filed_fixture%s" filed_message_seq
            Q.committed_message_suffix))
      (fun oc -> output_string oc "{}");
    let (_ : string) = Q.init config ~agent_name:None in
    let written =
      without_started_at (Workspace_utils.read_json config (Q.state_path config))
    in
    let declared =
      without_started_at
        (Masc_domain.workspace_state_to_yojson (Q.default_workspace_state config))
    in
    check
      int
      "the counter resumes past the filed message"
      filed_message_seq
      Yojson.Safe.Util.(written |> member "message_seq" |> to_int);
    check
      string
      "init writes default_workspace_state"
      (Yojson.Safe.to_string declared)
      (Yojson.Safe.to_string written))
;;

let () =
  run
    "workspace_init_state_parity"
    [ ( "state"
      , [ test_case
            "init writes the declared default state"
            `Quick
            test_init_writes_the_declared_default_state
        ; test_case "restore ambient state after failure" `Quick test_scope_restores_process_inputs
        ] )
    ]
;;
