(* The Play seat lock serializes a workspace's seat state: participation
   records, controller handoff and the holder checks that decide it. A second
   holder waits for the first, an alias of the base directory shares the same
   lock, and a lock that cannot be prepared runs nothing. *)

open Alcotest

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "play-seat-lock-" "" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base_path;
      Fs_compat.clear_fs ())
    (fun () -> f ~clock:(Eio.Stdenv.clock env) base_path)

let hold ~clock ~events ~label base_path =
  match
    Masc.Play_participation.with_lock ~base_path (fun (_ : Masc.Play_participation.lock) ->
      events := (label ^ " start") :: !events;
      Eio.Time.sleep clock 0.05;
      events := (label ^ " end") :: !events)
  with
  | Ok () -> ()
  | Error detail -> fail detail

let test_a_second_holder_waits_for_the_first () =
  with_workspace @@ fun ~clock base_path ->
  let events = ref [] in
  Eio.Fiber.both
    (fun () -> hold ~clock ~events ~label:"first" base_path)
    (fun () ->
      Eio.Time.sleep clock 0.01;
      hold ~clock ~events ~label:"second" base_path);
  check (list string) "the second body starts after the first ends"
    [ "first start"; "first end"; "second start"; "second end" ]
    (List.rev !events)

let test_an_alias_of_the_workspace_shares_the_lock () =
  with_workspace @@ fun ~clock base_path ->
  let alias = base_path ^ "-alias" in
  Unix.symlink base_path alias;
  Fun.protect ~finally:(fun () -> Unix.unlink alias) (fun () ->
    let events = ref [] in
    Eio.Fiber.both
      (fun () -> hold ~clock ~events ~label:"direct" base_path)
      (fun () ->
        Eio.Time.sleep clock 0.01;
        hold ~clock ~events ~label:"alias" alias);
    check (list string) "the alias waits for the direct holder"
      [ "direct start"; "direct end"; "alias start"; "alias end" ]
      (List.rev !events))

let test_an_unpreparable_lock_runs_nothing () =
  with_workspace @@ fun ~clock:_ base_path ->
  let masc_dir = Filename.concat base_path ".masc" in
  Unix.mkdir masc_dir 0o700;
  Out_channel.with_open_bin (Filename.concat masc_dir "play") (fun channel ->
    output_string channel "not a directory");
  let ran = ref false in
  match Masc.Play_participation.with_lock ~base_path (fun (_ : Masc.Play_participation.lock) -> ran := true) with
  | Ok () -> fail "a lock under a file was taken"
  | Error (_ : string) -> check bool "the body did not run" false !ran

let () =
  run "play-seat-lock"
    [ ( "lock"
      , [ test_case "a second holder waits for the first" `Quick
            test_a_second_holder_waits_for_the_first
        ; test_case "an alias of the workspace shares the lock" `Quick
            test_an_alias_of_the_workspace_shares_the_lock
        ; test_case "an unpreparable lock runs nothing" `Quick
            test_an_unpreparable_lock_runs_nothing
        ] )
    ]
