(** [Workspace.heartbeat] says whether it wrote the agent's record. A missing
    record is not an update: the Keeper's work-as-heartbeat refresher reads the
    outcome as evidence that its workspace can be written. *)

open Alcotest

module Q = Masc.Workspace

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "heartbeat-outcome-%d" (Unix.getpid ()))
  in
  let rec rm path =
    if Sys.file_exists path
    then
      if Sys.is_directory path
      then (
        Array.iter (fun e -> rm (Filename.concat path e)) (Sys.readdir path);
        Sys.rmdir path)
      else Sys.remove path
  in
  rm dir;
  Unix.mkdir dir 0o755;
  Masc_test_deps.adopt_workspace dir;
  let config = Q.default_config dir in
  let (_ : string) = Q.init config ~agent_name:(Some "claude") in
  Fun.protect
    ~finally:(fun () ->
      let (_ : string) = Q.reset config in
      rm dir)
    (fun () -> f config)
;;

let outcome_name = function
  | Q.Heartbeat_updated _ -> "Heartbeat_updated"
  | Q.Agent_file_invalid _ -> "Agent_file_invalid"
  | Q.Agent_not_found _ -> "Agent_not_found"
;;

let test_unknown_agent_is_not_an_update () =
  with_workspace (fun config ->
    let outcome = Q.heartbeat config ~agent_name:"no-such-agent" in
    check string "outcome" "Agent_not_found" (outcome_name outcome))
;;

let test_registered_agent_updates () =
  with_workspace (fun config ->
    let (_ : string) = Q.bind_session config ~agent_name:"alpha" ~capabilities:[] () in
    let outcome = Q.heartbeat config ~agent_name:"alpha" in
    check string "outcome" "Heartbeat_updated" (outcome_name outcome))
;;

let () =
  Alcotest.run
    "Workspace heartbeat outcome"
    [ ( "outcome"
      , [ test_case "an unknown agent is not an update" `Quick
            test_unknown_agent_is_not_an_update
        ; test_case "a registered agent updates" `Quick test_registered_agent_updates
        ] )
    ]
;;
