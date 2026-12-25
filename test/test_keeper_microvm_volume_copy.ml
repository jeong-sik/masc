(* The copy script, run by the host's shell over two folders. A copy that is not
   the same as the original, and is taken for one, loses a Keeper's work. *)

module Copy = Masc.Keeper_sandbox_microvm_volume_copy

let name = "masc-keeper-ws-0a1b2c3d-copy-1-alice"

let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let read path = In_channel.with_open_bin path In_channel.input_all
let shell command = Alcotest.(check int) command 0 (Sys.command command)

(* The script is for the guest, whose find and stat are GNU's. *)
let has_guest_tools =
  lazy (Sys.command "find --version >/dev/null 2>&1 && stat --version >/dev/null 2>&1" = 0)
;;

type run =
  { code : int
  ; stdout : string
  ; stderr : string
  }

let with_volumes check =
  if not (Lazy.force has_guest_tools) then Alcotest.skip ();
  let root = Filename.temp_dir "masc-volume-copy" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let at = Filename.concat root in
       let source = at "source" and target = at "target" and tools = at "tools" in
       List.iter (fun path -> Unix.mkdir path 0o755) [ source; target; tools ];
       let run () =
         write (at "script") (Copy.copy_script_with ~source ~target ~copy_name:name);
         let code =
           Sys.command
             (Printf.sprintf "PATH=%s:\"$PATH\" /bin/sh %s > %s 2> %s" (Filename.quote tools)
                (Filename.quote (at "script")) (Filename.quote (at "out"))
                (Filename.quote (at "err")))
         in
         { code; stdout = read (at "out"); stderr = read (at "err") }
       in
       check ~source ~target ~tools ~run)
;;

let refused label ~target ~says run =
  Alcotest.(check bool) (label ^ ": the helper fails") true (run.code <> 0);
  Alcotest.(check bool) (label ^ ": it does not say it copied") false
    (Copy.copy_finished ~copy:name ~stdout:run.stdout);
  Alcotest.(check string) (label ^ ": why") says run.stderr;
  Alcotest.(check string) (label ^ ": the copy says it is not finished")
    ("copying " ^ name ^ "\n")
    (read (Filename.concat target ".masc-volume-copy"))
;;

(* Runs the real [cp], then something else. *)
let cp_followed_by ~tools command =
  let path = Filename.concat tools "cp" in
  write path
    (Printf.sprintf "#!/bin/sh\nPATH=${PATH#*:} cp \"$@\" || exit\n%s\n" command);
  Unix.chmod path 0o755
;;

let test_everything_is_copied () =
  with_volumes (fun ~source ~target ~tools:_ ~run ->
    shell
      (Printf.sprintf
         {sh|cd %s && mkdir -p alice/repo/.git alice/empty lost+found && printf hi > alice/a &&
ln alice/a alice/repo/hard && ln alice/a top && ln -s ../nowhere alice/link &&
mkfifo alice/pipe && printf x > "alice/new
line" && printf y > alice/-dash && printf '#!/bin/sh\n' > alice/exec && chmod 750 alice/exec &&
touch -d '2020-01-01 00:00:00.123456789' alice/a && printf '[\n' > .masc-volume-claims.json &&
printf 'copied another\n' > .masc-volume-copy && printf z > lost+found/found|sh}
         (Filename.quote source));
    let result = run () in
    Alcotest.(check string) "nothing went wrong" "" result.stderr;
    Alcotest.(check int) "the helper succeeds" 0 result.code;
    Alcotest.(check bool) "and says so" true
      (Copy.copy_finished ~copy:name ~stdout:result.stdout);
    let copied path = Unix.LargeFile.lstat (Filename.concat target path) in
    Alcotest.(check string) "a file" "y" (read (Filename.concat target "alice/-dash"));
    Alcotest.(check int) "files linked across folders are one file" 3
      (copied "alice/a").Unix.LargeFile.st_nlink;
    Alcotest.(check string) "a link that leads nowhere" "../nowhere"
      (Unix.readlink (Filename.concat target "alice/link"));
    Alcotest.(check int) "a mode" 0o750 (copied "alice/exec").Unix.LargeFile.st_perm;
    Alcotest.(check (float 0.001)) "a time"
      (Unix.LargeFile.lstat (Filename.concat source "alice/a")).Unix.LargeFile.st_mtime
      (copied "alice/a").Unix.LargeFile.st_mtime;
    Alcotest.(check bool) "an empty folder" true
      ((copied "alice/empty").Unix.LargeFile.st_kind = Unix.S_DIR);
    Alcotest.(check (list string)) "masc's own files stay on the original"
      [ ".masc-volume-copy"; "alice"; "top" ]
      (List.sort String.compare (Array.to_list (Sys.readdir target)));
    Alcotest.(check string) "the copy knows its name" ("copied " ^ name ^ "\n")
      (read (Filename.concat target ".masc-volume-copy"));
    let again = run () in
    Alcotest.(check bool) "a volume with files in it is not written over" true (again.code <> 0);
    Alcotest.(check string) "why" "the volume to copy into is not empty\n" again.stderr;
    Alcotest.(check string) "its files are left" "y" (read (Filename.concat target "alice/-dash")))
;;

let test_an_empty_volume_is_copied () =
  with_volumes (fun ~source:_ ~target:_ ~tools:_ ~run ->
    let result = run () in
    Alcotest.(check bool) "nothing to copy is a copy" true
      (result.code = 0 && Copy.copy_finished ~copy:name ~stdout:result.stdout))
;;

let test_an_original_that_changes_is_refused () =
  with_volumes (fun ~source ~target ~tools ~run ->
    write (Filename.concat source "a") "before";
    cp_followed_by ~tools
      (Printf.sprintf "printf more >> %s" (Filename.quote (Filename.concat source "a")));
    refused "changed" ~target ~says:"the original changed while it was copied\n" (run ()))
;;

let test_a_copy_that_differs_is_refused () =
  with_volumes (fun ~source ~target ~tools ~run ->
    let original = Filename.quote (Filename.concat source "a")
    and copy = Filename.quote (Filename.concat target "a") in
    write (Filename.concat source "a") "same";
    (* The same size, mode and time: only the content tells. *)
    cp_followed_by ~tools
      (Printf.sprintf "printf SAME > %s && touch -r %s %s" copy original copy);
    refused "differs" ~target ~says:"the copy differs from the original\n" (run ()))
;;

let test_the_helper_cannot_write_the_original () =
  let argv =
    Copy.apple_volume_copy_argv ~base_path:"/tmp/ws" ~keeper_name:"alice" ~source:"from"
      ~copy:"into" ~image:"image"
  in
  let rec volumes = function
    | "--volume" :: value :: rest -> value :: volumes rest
    | _ :: rest -> volumes rest
    | [] -> []
  in
  Alcotest.(check (list string)) "what is mounted, and how"
    [ "from:/masc-copy-source:ro"; "into:/masc-copy-target" ]
    (volumes argv);
  Alcotest.(check bool) "two workspaces have two helpers" false
    (String.equal
       (Copy.helper_name ~base_path:"/tmp/ws" ~keeper_name:"alice")
       (Copy.helper_name ~base_path:"/tmp/other" ~keeper_name:"alice"))
;;

(* ── From the record to the copy and back ──────────────────────── *)

module Copying = Masc.Keeper_microvm_volume_copying
module Choice = Masc.Keeper_microvm_volume_choice
module Record = Masc.Keeper_microvm_volume_record
module Microvm = Masc.Keeper_sandbox_microvm

let keeper_name = "alice"
let created_at = "2026-12-01T00:00:00Z"
let copied_at = "2026-12-26T00:00:00Z"

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let legacy = ok (Microvm.work_volume_name ~keeper_name)
let own ~base_path = ok (Microvm.scoped_work_volume_name ~base_path ~keeper_name)

let copy_name ~base_path number =
  ok (Microvm.copy_work_volume_name ~base_path ~keeper_name ~number)
;;

exception Server_stopped

(* Where the server stops, if it does. *)
type stop =
  | Never
  | Before_the_volume
  | Before_the_helper
  | After_the_helper

type machine =
  { base_path : string
  ; mutable volumes : string list
  ; mutable containers : Yojson.Safe.t list
  ; mutable deleted : string list
  ; mutable stop : stop
  ; mutable at_helper : Record.t option
  ; mutable free : int
  }

let kibibytes_on_disk = 100
let exited code = Unix.WEXITED code, "", ""

let run machine ~timeout_sec:_ argv =
  let named names = `List (List.map (fun id -> `Assoc [ "id", `String id ]) names) in
  let json value = Unix.WEXITED 0, Yojson.Safe.to_string value, "" in
  match argv with
  | [ "container"; "volume"; "list"; "--format"; "json" ] -> json (named machine.volumes)
  | [ "container"; "list"; "--all"; "--format"; "json" ] -> json (`List machine.containers)
  | [ "container"; "volume"; "inspect"; name ] ->
    json
      (`List
         [ `Assoc
             [ ( "configuration"
               , `Assoc
                   [ "name", `String name
                   ; "format", `String "ext4"
                   ; "sizeInBytes", `Int 4096
                   ; "source", `String ("/volumes/" ^ name ^ "/volume.img")
                   ] )
             ]
         ])
  | [ "du"; "-k"; path ] ->
    Unix.WEXITED 0, Printf.sprintf "%d\t%s\n" kibibytes_on_disk path, ""
  | [ "container"; "volume"; "create"; "-s"; "4096"; name ] ->
    if machine.stop = Before_the_volume then raise Server_stopped;
    machine.volumes <- name :: machine.volumes;
    exited 0
  | [ "container"; "volume"; "delete"; name ] ->
    machine.volumes <- List.filter (fun volume -> volume <> name) machine.volumes;
    machine.deleted <- name :: machine.deleted;
    exited 0
  | [ "container"; "delete"; "--force"; _ ] -> exited 1
  | argv -> Alcotest.failf "unexpected command: %s" (String.concat " " argv)
;;

let record machine = ok (Record.load ~base_path:machine.base_path ~keeper_name)

let run_helper machine argv =
  if machine.stop = Before_the_helper then raise Server_stopped;
  machine.at_helper <- record machine;
  let target =
    List.find_map
      (fun arg ->
         match String.split_on_char ':' arg with
         | [ volume; "/masc-copy-target" ] -> Some volume
         | _ -> None)
      argv
    |> Option.get
  in
  Alcotest.(check bool) "the volume copied into exists" true (List.mem target machine.volumes);
  if machine.stop = After_the_helper then raise Server_stopped;
  Unix.WEXITED 0, Printf.sprintf "copied %s\n" target, ""
;;

let copying ?(source = legacy) machine =
  Copying.copy ~run:(run machine) ~run_helper:(run_helper machine)
    ~available_bytes:(fun folder ->
      Alcotest.(check string) "the disk of the volumes" ("/volumes/" ^ source) folder;
      Ok machine.free)
    ~timeout_sec:5.0 ~base_path:machine.base_path ~keeper_name ~created_at
    ~now:(fun () -> copied_at)
    ~source ~image:"image"
;;

let decide machine =
  Choice.decide ~base_path:machine.base_path ~keeper_name ~created_at ~record:(Ok (record machine))
    ~listed:(Ok machine.volumes)
    ~legacy_claims:(fun () -> Alcotest.fail "the marker of the older volume was read")
;;

let with_machine ?(volumes = [ legacy ]) check =
  let base_path = Filename.temp_dir "masc-volume-copying" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       check
         { base_path
         ; volumes
         ; containers = []
         ; deleted = []
         ; stop = Never
         ; at_helper = None
         ; free = kibibytes_on_disk * 1024
         })
;;

let volume_used = function
  | Some { Record.used = Some { Record.volume; _ }; _ } -> Some volume
  | Some { Record.used = None; _ } | None -> None
;;

let test_the_record_says_first_that_a_copy_is_made () =
  with_machine (fun machine ->
    let copy = copy_name ~base_path:machine.base_path 1 in
    Alcotest.(check string) "the copy" copy (ok (copying machine));
    Alcotest.(check (option string)) "while it is copied the original is the last one used"
      (Some legacy) (volume_used machine.at_helper);
    Alcotest.(check (option string)) "and the copy is named" (Some copy)
      (Option.bind machine.at_helper (fun record -> record.Record.copying_to));
    let after = Option.get (record machine) in
    Alcotest.(check bool) "then the Keeper starts on the copy" true
      (decide machine = Choice.Use copy);
    Alcotest.(check bool) "the answer is kept" true
      (after.Record.chosen = Some { Record.answer = Record.Copy; at = copied_at });
    Alcotest.(check (option string)) "the older volume is still to be told" (Some legacy)
      after.Record.leaving;
    Alcotest.(check (list string)) "and nothing is deleted" [] machine.deleted)
;;

let test_a_copy_that_stopped_starts_over () =
  List.iter
    (fun (label, stop) ->
       with_machine (fun machine ->
         machine.stop <- stop;
         (match copying machine with
          | exception Server_stopped -> ()
          | Ok _ | Error _ -> Alcotest.failf "%s: the server did not stop" label);
         Alcotest.(check bool) (label ^ ": the Keeper does not start") true
           (decide machine
            = Choice.Ask
                (Choice.Copy_unfinished
                   { source = legacy; source_present = true; can_keep = true }));
         let left = List.filter (fun volume -> volume <> legacy) machine.volumes in
         machine.stop <- Never;
         let copy = ok (copying machine) in
         Alcotest.(check (list string)) (label ^ ": what the first try left is deleted") left
           machine.deleted;
         Alcotest.(check (list string)) (label ^ ": the original and one copy stay")
           (List.sort compare [ legacy; copy ])
           (List.sort compare machine.volumes);
         Alcotest.(check bool) (label ^ ": the Keeper starts on the copy") true
           (decide machine = Choice.Use copy)))
    [ "before the volume", Before_the_volume
    ; "before the helper", Before_the_helper
    ; "after the helper", After_the_helper
    ]
;;

let guest ~base_path =
  `Assoc
    [ "id", `String "their-guest"
    ; ( "configuration"
      , `Assoc
          [ ( "labels"
            , `Assoc
                [ "masc.mcp.component", `String "keeper-sandbox"
                ; ( "masc.mcp.base_path_hash"
                  , `String (Microvm.base_path_volume_hash ~base_path ^ "00000000") )
                ; "masc.mcp.kind", `String "persistent"
                ; "masc.mcp.keeper", `String keeper_name
                ] )
          ] )
    ]
;;

let test_nothing_is_written_when_it_cannot_start () =
  let refused label ~says machine =
    (match copying machine with
     | Ok _ -> Alcotest.failf "%s: it copied" label
     | Error detail ->
       Alcotest.(check string) (label ^ ": why") ("microvm_volume_copy_failed: " ^ says) detail);
    Alcotest.(check bool) (label ^ ": no record") true (record machine = None);
    Alcotest.(check (list string)) (label ^ ": no volume is made") [ legacy ] machine.volumes
  in
  with_machine (fun machine ->
    machine.containers <- [ guest ~base_path:"/another/workspace" ];
    refused "a guest of another workspace" machine
      ~says:(Printf.sprintf "volume %s may be in use by: their-guest" legacy));
  with_machine (fun machine ->
    let helper = Copy.helper_name ~base_path:machine.base_path ~keeper_name in
    machine.containers <- [ `Assoc [ "id", `String helper ] ];
    refused "a helper that does not go away" machine
      ~says:(Printf.sprintf "volume %s may be in use by: %s" legacy helper));
  with_machine (fun machine ->
    machine.free <- (kibibytes_on_disk * 1024) - 1;
    refused "a full disk" machine
      ~says:
        (Printf.sprintf "copying volume %s takes %d bytes, and the disk has %d left" legacy
           (kibibytes_on_disk * 1024) machine.free))
;;

let test_a_guest_elsewhere_does_not_hold_a_volume_with_a_workspace () =
  let old = own ~base_path:"/where/the/folder/was" in
  with_machine ~volumes:[ old ] (fun machine ->
    machine.containers <- [ guest ~base_path:"/another/workspace" ];
    let copy = ok (copying ~source:old machine) in
    Alcotest.(check bool) "it is copied" true (List.mem copy machine.volumes);
    let after = record machine in
    Alcotest.(check bool) "the original is a leftover" true (Record.left_behind after ~volume:old);
    Alcotest.(check (option string)) "with no marker to write" None
      (Option.bind after (fun record -> record.Record.leaving)))
;;

let test_removal_deletes_the_copies_and_not_the_original () =
  let remove machine =
    ok
      (Masc.Keeper_turn_sandbox_runtime.remove_apple_keeper_volumes_for_workspace_with
         ~run:(run machine) ~timeout_sec:5.0 ~base_path:machine.base_path ~keeper_name ())
  in
  let old = own ~base_path:"/where/the/folder/was" in
  with_machine ~volumes:[ old ] (fun machine ->
    let copy = ok (copying ~source:old machine) in
    remove machine;
    Alcotest.(check (list string)) "the copy in use" [ copy ] machine.deleted;
    Alcotest.(check (list string)) "the original stays" [ old ] machine.volumes);
  with_machine ~volumes:[ old ] (fun machine ->
    machine.stop <- After_the_helper;
    (match copying ~source:old machine with
     | exception Server_stopped -> ()
     | Ok _ | Error _ -> Alcotest.fail "the server did not stop");
    let unfinished = List.filter (fun volume -> volume <> old) machine.volumes in
    remove machine;
    Alcotest.(check (list string)) "a copy that did not finish" unfinished machine.deleted;
    Alcotest.(check (list string)) "the original stays then too" [ old ] machine.volumes;
    Alcotest.(check bool) "and no new Keeper starts on it" true
      (Record.left_behind (record machine) ~volume:old))
;;

let () =
  Alcotest.run "keeper_microvm_volume_copy"
    [ ( "script"
      , [ Alcotest.test_case "everything is copied" `Quick test_everything_is_copied
        ; Alcotest.test_case "an empty volume is copied" `Quick test_an_empty_volume_is_copied
        ; Alcotest.test_case "an original that changes is refused" `Quick
            test_an_original_that_changes_is_refused
        ; Alcotest.test_case "a copy that differs is refused" `Quick
            test_a_copy_that_differs_is_refused
        ] )
    ; ( "helper"
      , [ Alcotest.test_case "it cannot write the original" `Quick
            test_the_helper_cannot_write_the_original
        ] )
    ; ( "steps"
      , [ Alcotest.test_case "the record says first that a copy is made" `Quick
            test_the_record_says_first_that_a_copy_is_made
        ; Alcotest.test_case "a copy that stopped starts over" `Quick
            test_a_copy_that_stopped_starts_over
        ; Alcotest.test_case "nothing is written when it cannot start" `Quick
            test_nothing_is_written_when_it_cannot_start
        ; Alcotest.test_case "a guest elsewhere does not hold a volume with a workspace" `Quick
            test_a_guest_elsewhere_does_not_hold_a_volume_with_a_workspace
        ; Alcotest.test_case "removal deletes the copies and not the original" `Quick
            test_removal_deletes_the_copies_and_not_the_original
        ] )
    ]
;;
