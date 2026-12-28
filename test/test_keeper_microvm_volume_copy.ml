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

let test_only_volume_metadata_stays_behind () =
  with_volumes (fun ~source ~target ~tools:_ ~run ->
    let file root = Filename.concat root ".masc-volume-claims.json.backup" in
    let notes root = Filename.concat root ".masc-volume-notes" in
    let nested root = Filename.concat (notes root) ".masc-volume-claims.json" in
    Unix.mkdir (notes source) 0o700;
    write (file source) "work";
    write (nested source) "nested";
    let marker path = Filename.concat path ".masc-volume-claims.json.tmp" in
    let departures path = Filename.concat path ".masc-volume-left" in
    write (marker source) "pending";
    Unix.mkdir (departures source) 0o700;
    write (Filename.concat (departures source) "old.json") "left";
    let result = run () in
    Alcotest.(check int) "copied" 0 result.code;
    Alcotest.(check string) "a similarly named file" "work" (read (file target));
    Alcotest.(check string) "a nested file with a reserved basename" "nested" (read (nested target));
    Alcotest.(check bool) "no pending claim on the copy" false (Sys.file_exists (marker target));
    Alcotest.(check bool) "no departures on the copy" false (Sys.file_exists (departures target));
    Alcotest.(check string) "the source keeps its pending claim" "pending" (read (marker source));
    Alcotest.(check string) "and its departure" "left"
      (read (Filename.concat (departures source) "old.json")))
;;

let test_a_missing_file_like_a_marker_prevents_completion () =
  with_volumes (fun ~source ~target ~tools ~run ->
    let notes root = Filename.concat root ".masc-volume-notes" in
    write (notes source) "keep me";
    cp_followed_by ~tools ("rm -f " ^ Filename.quote (notes target));
    refused "missing file" ~target ~says:"the copy differs from the original\n" (run ());
    Alcotest.(check string) "the source is unchanged" "keep me" (read (notes source)))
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

let test_a_copy_with_changed_permissions_is_refused () =
  with_volumes (fun ~source ~target ~tools ~run ->
    let file root = Filename.concat root "private" in
    write (file source) "same";
    Unix.chmod (file source) 0o640;
    cp_followed_by ~tools
      (Printf.sprintf "chmod 644 %s" (Filename.quote (file target)));
    refused "changed permissions" ~target ~says:"the copy differs from the original\n" (run ());
    Alcotest.(check int) "original permissions remain" 0o640 (Unix.stat (file source)).st_perm)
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
  { mutable base_path : string
  ; mutable volumes : string list
  ; mutable containers : Yojson.Safe.t list
  ; mutable deleted : string list
  ; mutable stop : stop
  ; mutable at_helper : Record.t option
  ; mutable free : int
  ; mutable helper_answers : string
  ; mutable told : string list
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
  | "container" :: "run" :: rest ->
    let mounted =
      List.find_map
        (fun arg ->
           match String.split_on_char ':' arg with
           | [ volume; "/masc-claims" ] -> Some volume
           | _ -> None)
        rest
    in
    machine.told <- Option.to_list mounted @ machine.told;
    Unix.WEXITED 0, machine.helper_answers, ""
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

let copying_with ?(source = legacy) ?(run = run) ~run_helper machine =
  Copying.copy ~run:(run machine) ~run_helper
    ~available_bytes:(fun folder ->
      Alcotest.(check string) "the disk of the volumes" ("/volumes/" ^ source) folder;
      Ok machine.free)
    ~timeout_sec:5.0 ~base_path:machine.base_path ~keeper_name ~created_at
    ~now:(fun () -> copied_at)
    ~source ~image:"image" ~expected:(record machine) ~while_working:false
;;

let copying ?source machine = copying_with ?source ~run_helper:(run_helper machine) machine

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
         ; helper_answers = "left\n"
         ; told = []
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
    Alcotest.(check bool) "the older volume is still to be told" true
      (after.Record.leaving
       = Some
           { Record.old_volume = legacy
           ; because = { Record.answer = Record.Copy; at = copied_at }
           });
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
                   { source = legacy
                   ; copy = copy_name ~base_path:machine.base_path 1
                   ; source_present = true
                   ; can_keep = true
                   }));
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

let test_a_copy_cannot_target_its_source () =
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let source = copy_name ~base_path 1 in
    machine.volumes <- [ source ];
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:source);
    let current = Option.get (record machine) in
    let primary = Record.path ~base_path ~keeper_name in
    let kept = primary ^ ".kept" in
    let saved = read primary and preserved = read kept in
    let contradictory = { current with Record.copying_to = Some source } in
    Alcotest.(check bool) "a new copy needs a different destination" true
      (Result.is_error
         (Record.copying ~base_path ~created_at ~source ~copy:source ~given_up:false
            ~at:copied_at (Some current)));
    let refuse_update candidate =
      Alcotest.(check bool) "invalid copy cannot replace either record" true
        (Result.is_error (Record.update ~base_path ~keeper_name (fun _ -> Some candidate)));
      Alcotest.(check string) "primary untouched" saved (read primary);
      Alcotest.(check string) "preservation file untouched" preserved (read kept)
    in
    refuse_update contradictory;
    refuse_update { contradictory with Record.used = None };
    (* The disk still holds the valid source. This refusal must happen before
       a listing or even a stale-record check could mask the bad retry. *)
    let no_run ~timeout_sec:_ _ = Alcotest.fail "retry called the container runtime" in
    Alcotest.(check bool) "retry cannot reuse its source" true
      (Result.is_error
         (Copying.copy ~run:no_run
            ~run_helper:(fun _ -> Alcotest.fail "retry started the copy helper")
            ~available_bytes:(fun _ -> Alcotest.fail "retry checked available space")
            ~timeout_sec:5.0 ~base_path ~keeper_name ~created_at ~now:(fun () -> copied_at)
            ~source ~image:"image" ~expected:(Some contradictory) ~while_working:false));
    (* Simulate an inconsistent file from outside the current writer. *)
    let fields = Yojson.Safe.from_string saved |> Yojson.Safe.Util.to_assoc in
    write primary
      (Yojson.Safe.to_string
         (`Assoc (("copying_to", `String source) :: List.remove_assoc "copying_to" fields)));
    Alcotest.(check bool) "the contradictory file cannot authorize a boot" true
      (Result.is_error (Record.load ~base_path ~keeper_name));
    Alcotest.(check bool) "a removal cannot replace it with a new mark" true
      (Result.is_error (Record.note_keeper_removed ~base_path ~keeper_name));
    Alcotest.(check string) "the recovery file remains" preserved (read kept);
    write primary saved;
    Alcotest.(check bool) "restoring the original record permits the original volume" true
      (decide machine = Choice.Use source))
;;

let test_a_copy_can_become_current_during_an_external_command () =
  let adopt machine copy =
    let base_path = machine.base_path in
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:copy)
  in
  let retained machine copy =
    Alcotest.(check (option string)) "the Keeper uses that copy" (Some copy)
      (volume_used (record machine));
    Alcotest.(check bool) "it is still on disk" true (List.mem copy machine.volumes);
    Alcotest.(check (list string)) "no volume delete was issued" [] machine.deleted
  in
  with_machine (fun machine ->
    let copy = copy_name ~base_path:machine.base_path 1 in
    machine.stop <- Before_the_helper;
    (match copying machine with
     | exception Server_stopped -> ()
     | Ok _ | Error _ -> Alcotest.fail "the server did not stop");
    machine.stop <- Never;
    let during_inventory machine ~timeout_sec argv =
      let response = run machine ~timeout_sec argv in
      (match argv with
       | [ "container"; "list"; "--all"; "--format"; "json" ] -> adopt machine copy
       | _ -> ());
      response
    in
    Alcotest.(check bool) "a stale retry is refused" true
      (Result.is_error
         (copying_with ~run:during_inventory ~run_helper:(run_helper machine) machine));
    retained machine copy);
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let copy = copy_name ~base_path 1 in
    ok (Record.update ~base_path ~keeper_name (fun before ->
      Some (Record.partial_copy_left ~base_path ~copy before)));
    machine.volumes <- copy :: machine.volumes;
    let during_stop ~timeout_sec argv =
      let response = run machine ~timeout_sec argv in
      (match argv with
       | [ "container"; "delete"; "--force"; _ ] -> adopt machine copy
       | _ -> ());
      response
    in
    Alcotest.(check bool) "stale cleanup is refused" true
      (Result.is_error
         (Copying.delete_unfinished ~run:during_stop ~timeout_sec:5.0 ~base_path ~keeper_name ~copy));
    retained machine copy)
;;

let test_a_copy_preserves_other_volume_decisions () =
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let former = Filename.concat base_path "no-longer-here" in
    let old = copy_name ~base_path:former 1 in
    let deleted = copy_name ~base_path 1 in
    let update change = ok (Record.update ~base_path ~keeper_name change) in
    update (fun record ->
      Some (Record.partial_copy_left ~base_path:former ~copy:old record));
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:legacy);
    update (fun record -> Some (Record.partial_copy_left ~base_path ~copy:deleted record));
    machine.volumes <- [ legacy; old; deleted ];
    let during_create machine ~timeout_sec argv =
      let reply = run machine ~timeout_sec argv in
      (match argv with
       | "container" :: "volume" :: "create" :: _ -> update (Record.origin_gone ~volume:old)
       | _ -> ());
      reply
    in
    let during_copy argv =
      let reply = run_helper machine argv in
      machine.volumes <- List.filter (fun name -> not (String.equal name deleted)) machine.volumes;
      update (Record.deleted ~volume:deleted);
      reply
    in
    let copy = ok (copying_with ~run:during_create ~run_helper:during_copy machine) in
    Alcotest.(check string) "used a free name" (copy_name ~base_path 2) copy;
    Alcotest.(check (option string)) "the checked copy is current" (Some copy)
      (volume_used (record machine));
    match record machine with
    | Some { Record.leftovers = [ { left_volume; origin_gone = true; _ } ]; _ } ->
      Alcotest.(check string) "the old path stays marked, the deletion stands" old left_volume
    | _ -> Alcotest.fail "publication overwrote the operator's other changes")
;;

let test_a_finished_copy_needs_the_same_record () =
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let copy = copy_name ~base_path 1 in
    let other = "2026-12-23T00:00:00Z" in
    let complete argv =
      let answer = run_helper machine argv in
      (* A new owner now has a copy pending under the very same name. *)
      let used = Some { Record.volume = legacy; keeper_created_at = other; state = Record.In_use } in
      ok
        (Record.update ~base_path ~keeper_name
           (Option.map (fun (entry : Record.t) -> { entry with used })));
      answer
    in
    Alcotest.(check bool) "the old helper cannot commit the new owner's copy" true
      (Result.is_error (copying_with ~run_helper:complete machine));
    match record machine with
    | Some { Record.used = Some used; copying_to; _ } ->
      Alcotest.(check string) "the new owner remains" other used.keeper_created_at;
      Alcotest.(check string) "the original is still current" legacy used.volume;
      Alcotest.(check (option string)) "the new copy remains pending" (Some copy) copying_to;
      Alcotest.(check (list string)) "nothing was deleted" [] machine.deleted
    | Some { Record.used = None; _ } | None -> Alcotest.fail "lost the updated record")
;;

let mark_removed machine =
  ok (Record.note_keeper_removed ~base_path:machine.base_path ~keeper_name)
;;

(* The removal of this same Keeper stopped before it was gone, so its files are
   still its own. *)
let test_a_keeper_whose_removal_stopped_can_copy () =
  with_machine (fun machine ->
    ok
      (Record.note_in_use ~base_path:machine.base_path ~keeper_name ~created_at ~volume:legacy);
    mark_removed machine;
    let copy = ok (copying machine) in
    Alcotest.(check bool) "it starts on the copy" true (decide machine = Choice.Use copy))
;;

let test_forgetting_one_copy_keeps_an_earlier_one () =
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let first = copy_name ~base_path 1 in
    let second = copy_name ~base_path 2 in
    let retained = Some (Record.partial_copy_left ~base_path ~copy:first None) in
    ok (Record.update ~base_path ~keeper_name (fun _ -> retained));
    machine.volumes <- first :: machine.volumes;
    let stop_before_publication argv =
      let result = run_helper machine argv in
      (* Removal did not see the new volume. Only the earlier leftover remains
         on the record when the helper reports back. *)
      ok (Record.update ~base_path ~keeper_name (fun _ -> retained));
      result
    in
    Alcotest.(check bool) "the second copy cannot be published" true
      (Result.is_error (copying_with ~run_helper:stop_before_publication machine));
    Alcotest.(check (list string)) "only the unrecorded copy was removed" [ second ] machine.deleted;
    Alcotest.(check (list string)) "the first remains on disk" [ first; legacy ] machine.volumes;
    Alcotest.(check (list string)) "the first remains on the record" [ first ]
      (Record.partial_copies (record machine)))
;;

let test_losing_the_original_during_a_copy () =
  with_machine (fun machine ->
    let copy = copy_name ~base_path:machine.base_path 1 in
    let lose_source machine ~timeout_sec argv =
      let result = run machine ~timeout_sec argv in
      (match argv with
       | "container" :: "volume" :: "create" :: _ ->
         machine.volumes <- List.filter (fun volume -> not (String.equal legacy volume)) machine.volumes
       | _ -> ());
      result
    in
    let no_mount _ = Alcotest.fail "the helper tried to mount a missing source" in
    Alcotest.(check bool) "the source disappeared while creating the destination" true
      (Result.is_error (copying_with ~run:lose_source ~run_helper:no_mount machine));
    Alcotest.(check (list string)) "no automatic deletion" [] machine.deleted;
    Alcotest.(check (list string)) "the destination remains" [ copy ] machine.volumes;
    (match decide machine with
     | Choice.Ask (Choice.Copy_unfinished { source; copy = pending; source_present = false; _ } as question) ->
       Alcotest.(check string) "the recorded source" legacy source;
       Alcotest.(check string) "the unfinished destination" copy pending;
       Alcotest.(check bool) "neither retry nor keep is offered without the source" true
         (Choice.answers question = [ Record.Start_empty ])
     | _ -> Alcotest.fail "the next boot must ask about the missing source");
    machine.volumes <- legacy :: machine.volumes;
    let retried = ok (copying machine) in
    Alcotest.(check bool) "a new attempt can finish once the source returns" true
      (decide machine = Choice.Use retried));
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let copy = copy_name ~base_path 1 in
    let lose_source argv =
      let answer = run_helper machine argv in
      machine.volumes <- [ copy ];
      ok (Record.update ~base_path ~keeper_name (fun _ -> None));
      answer
    in
    Alcotest.(check bool) "the unowned result cannot be published" true
      (Result.is_error (copying_with ~run_helper:lose_source machine));
    Alcotest.(check (list string)) "the only volume stays" [ copy ] machine.volumes;
    Alcotest.(check (list string)) "it is tracked" [ copy ] (Record.partial_copies (record machine));
    Alcotest.(check (list string)) "no automatic delete" [] machine.deleted);
  with_machine (fun machine ->
    let copy = copy_name ~base_path:machine.base_path 1 in
    machine.stop <- Before_the_helper;
    (match copying machine with
     | exception Server_stopped -> ()
     | Ok _ | Error _ -> Alcotest.fail "the server did not stop");
    machine.stop <- Never;
    let lose_source machine ~timeout_sec argv =
      let result = run machine ~timeout_sec argv in
      (match argv with
       | [ "container"; "list"; "--all"; "--format"; "json" ] -> machine.volumes <- [ copy ]
       | _ -> ());
      result
    in
    Alcotest.(check bool) "a retry cannot reuse the destination without its source" true
      (Result.is_error (copying_with ~run:lose_source ~run_helper:(run_helper machine) machine));
    Alcotest.(check (list string)) "the retry did not erase the copy" [] machine.deleted;
    Alcotest.(check (list string)) "the existing copy remains" [ copy ] machine.volumes;
    Alcotest.(check (option string)) "the next decision still concerns this copy" (Some copy)
      (Option.bind (record machine) (fun record -> record.Record.copying_to)))
;;

let test_a_copy_for_a_removed_keeper_is_not_used () =
  with_machine (fun machine ->
    let run_helper argv =
      mark_removed machine;
      run_helper machine argv
    in
    Alcotest.(check bool) "the copy is refused" true
      (Result.is_error (copying_with ~run_helper machine));
    Alcotest.(check (option string)) "the record still names the original" (Some legacy)
      (volume_used (record machine)))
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
    Alcotest.(check bool) "with no marker to write" true
      (Option.bind after (fun record -> record.Record.leaving) = None))
;;

let test_the_original_is_told_once () =
  with_machine (fun machine ->
    let tell () =
      Copying.tell_the_original ~run:(run machine) ~timeout_sec:5.0 ~base_path:machine.base_path
        ~keeper_name ~image:"image"
    in
    let copy = ok (copying machine) in
    machine.helper_answers <- "";
    Alcotest.(check bool) "a helper that says nothing is a failure" true (Result.is_error (tell ()));
    Alcotest.(check bool) "and the Keeper still starts on the copy" true
      (decide machine = Choice.Use copy);
    machine.helper_answers <- "left\n";
    machine.told <- [];
    ok (tell ());
    Alcotest.(check (list string)) "it is told again" [ legacy ] machine.told;
    ok (tell ());
    Alcotest.(check (list string)) "and not a third time" [ legacy ] machine.told)
;;

module Claims = Masc.Keeper_sandbox_microvm_volume_claims
module Scripts = Masc.Keeper_sandbox_microvm_volume_claim_scripts

let test_a_workspace_that_left_is_known_until_it_returns () =
  let root = Filename.temp_dir "masc-volume-left" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let marker = Filename.concat root ".masc-volume-claims.json" in
       (* The helper's own environment and payload, over a folder. *)
       let run argv ~script =
         let rec environment = function
           | "--env" :: value :: rest -> value :: environment rest
           | _ :: rest -> environment rest
           | [] -> []
         in
         let payload = Filename.concat root "payload" and out = Filename.concat root "out" in
         write payload script;
         shell
           (Printf.sprintf "env %s /bin/sh %s > %s"
              (String.concat " " (List.map Filename.quote (environment argv)))
              (Filename.quote payload) (Filename.quote out));
         read out
       in
       let volume_name = legacy and image = "image" in
       let claim claimant =
         ignore
           (run (Scripts.apple_volume_claim_add_argv ~keeper_name ~volume_name ~image ~claimant)
              ~script:(Scripts.volume_claim_add_script_with ~marker))
       in
       let leave ?(reason = "copy") claimant =
         Alcotest.(check string) "it says so" "left\n"
           (run
              (Scripts.apple_volume_leave_argv ~keeper_name ~volume_name ~image ~claimant
                 ~reason ~at:copied_at)
              ~script:(Scripts.volume_leave_script_with ~marker))
       in
       let withdraw_gone claimant at =
         run (Scripts.apple_volume_withdraw_gone_argv ~keeper_name ~volume_name ~image ~claimant ~at)
           ~script:(Scripts.volume_withdraw_gone_script_with ~marker)
       in
       let workspaces label ~claimed ~left =
         let found =
           ok
             (Claims.volume_workspaces_of_output
                (run [] ~script:(Scripts.volume_workspaces_read_script_with ~marker)))
         in
         Alcotest.(check (list string)) (label ^ ": claimed") claimed found.Claims.claimed;
         Alcotest.(check (list string)) (label ^ ": left") left
           (List.sort compare found.Claims.left)
       in
       let here = "/work/it's here" and other = "/work/$other" in
       workspaces "a new volume" ~claimed:[] ~left:[];
       claim here;
       claim other;
       let before = read marker in
       leave here;
       leave here;
       workspaces "one left" ~claimed:[ here; other ] ~left:[ here ];
       Alcotest.(check string) "the marker an older version reads is the same" before (read marker);
       leave other;
       workspaces "both left" ~claimed:[ here; other ] ~left:(List.sort compare [ here; other ]);
       claim here;
       workspaces "one returned" ~claimed:[ here; other ] ~left:[ other ];
       leave ~reason:"workspace_gone" here;
       Alcotest.(check string) "a later confirmation stands" "changed\n"
         (withdraw_gone here created_at);
       Alcotest.(check string) "the missing folder returned" "withdrawn\n"
         (withdraw_gone here copied_at);
       Alcotest.(check string) "an explicit departure stands" "changed\n"
         (withdraw_gone other copied_at);
       workspaces "only the matching absence was withdrawn" ~claimed:[ here; other ] ~left:[ other ];
       Alcotest.(check string) "neither claim was rewritten" before (read marker);
       write
         (Filename.concat root
            (Filename.concat ".masc-volume-left" (Scripts.volume_left_name ~claimant:here)))
         "{";
       Alcotest.(check bool) "an entry cut short is not an answer" true
         (Result.is_error
            (Claims.volume_workspaces_of_output
               (run [] ~script:(Scripts.volume_workspaces_read_script_with ~marker)))))
;;

let try_remove ?sandbox_image ~run machine =
  Masc.Keeper_turn_sandbox_runtime.remove_apple_keeper_volumes_for_workspace_with
    ~run ~timeout_sec:5.0 ~base_path:machine.base_path ~keeper_name ?sandbox_image ()
;;

let remove machine = ok (try_remove ~run:(run machine) machine)

let boot machine =
  let module Asking = Masc.Keeper_microvm_volume_asking in
  Asking.for_boot
    { Asking.run = run machine
    ; run_helper = run_helper machine
    ; available_bytes = (fun _ -> Ok machine.free)
    ; in_background = (fun _ -> Alcotest.fail "boot started copying without a decision")
    ; timeout_sec = 5.0
    ; base_path = machine.base_path
    ; keeper_name
    ; created_at
    ; image = "image"
    }
;;

let test_removal_needs_the_marked_record () =
  with_machine ~volumes:[] (fun machine ->
    let base_path = machine.base_path in
    let original = own ~base_path in
    let current = ok (Microvm.numbered_work_volume_name ~base_path ~keeper_name ~number:1) in
    machine.volumes <- [ original; current ];
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:original);
    ok
      (Record.update ~base_path ~keeper_name (fun record ->
         Some
           (Record.starting_empty ~base_path ~created_at ~source:(Some original) ~volume:current
              ~legacy_work:legacy ~at:copied_at record)));
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:current);
    let path = Record.path ~base_path ~keeper_name in
    let saved = read path in
    let refused label result =
      Alcotest.(check bool) label true (Result.is_error result);
      Alcotest.(check (list string)) "neither volume was removed" [] machine.deleted;
      Alcotest.(check (list string)) "both are still there" [ original; current ] machine.volumes
    in
    write path "{";
    refused "teardown cannot continue past a failed mark"
      (Masc.Keeper_shutdown_finalize.For_testing.remove_volumes_after_teardown
         ~base_path ~keeper_name ~teardown:(Ok ())
         ~remove:(fun () -> Alcotest.fail "the unmarked cleanup was called"));
    refused "the direct removal reports the unreadable record" (try_remove ~run:(run machine) machine);
    write path saved;
    let lose_mark ~timeout_sec argv =
      let answer = run machine ~timeout_sec argv in
      (match argv with
       | [ "container"; "volume"; "list"; "--format"; "json" ] -> Sys.remove path
       | _ -> ());
      answer
    in
    refused "the mark disappeared during the listing" (try_remove ~run:lose_mark machine);
    let kept = path ^ ".kept" in
    let preserved = read kept in
    refused "a lone preservation file is not an empty record" (Record.load ~base_path ~keeper_name);
    refused "a reboot cannot fall back to the original" (boot machine);
    refused "a second teardown cannot mark an empty record" (try_remove ~run:(run machine) machine);
    Alcotest.(check bool) "the missing primary was not reconstructed" false (Sys.file_exists path);
    Alcotest.(check string) "the preservation file was not overwritten" preserved (read kept);
    (* Even without either file, only a record can explain the numbered volume. *)
    Sys.remove kept;
    refused "boot notices the unaccounted volume" (boot machine);
    refused "a fresh removal mark still cannot identify the owner" (try_remove ~run:(run machine) machine);
    refused "the empty mark is no authority to boot" (boot machine);
    write path saved;
    let replace_mark ~timeout_sec argv =
      let answer = run machine ~timeout_sec argv in
      (match argv with
       | [ "container"; "list"; "--all"; "--format"; "json" ] -> write path saved
       | _ -> ());
      answer
    in
    refused "the mark changed during the owner check" (try_remove ~run:replace_mark machine);
    Alcotest.(check string) "the replacement survives" saved (read path);
    remove machine;
    Alcotest.(check (list string)) "the restored record selects the new volume" [ current ]
      machine.deleted;
    Alcotest.(check (list string)) "the set-aside original remains" [ original ] machine.volumes;
    (* No Keeper or container remains. General GC must still leave the
       superseded original to the individual volume-removal workflow. *)
    let module Gc = Masc.Keeper_volume_gc in
    let after_removal request =
      let report =
        ok
          (Gc.apple_keeper_volume_gc_for_workspace
             ~workspace_hash:(Microvm.base_path_volume_hash ~base_path)
             ~run:(run machine) ~timeout_sec:5.0 ~registered_keeper:(fun _ -> false)
             ~claims_image:None ~request ())
      in
      (match report.Gc.keepers with
       | [ { Gc.outcome = Gc.Kept _; work_volume = Some volume; _ } ] ->
         Alcotest.(check string) "the report identifies the protected original" original volume
       | _ -> Alcotest.fail "general GC did not preserve the retired work volume");
      Alcotest.(check (list string)) "no further deletion was requested" [ current ] machine.deleted;
      Alcotest.(check (list string)) "the original is still on disk" [ original ] machine.volumes;
      Alcotest.(check bool) "and in the record" true
        (Record.left_behind (record machine) ~volume:original)
    in
    after_removal Gc.Report_only;
    after_removal (Gc.Reclaim_named [ keeper_name ]));
  with_machine (fun machine ->
    let base_path = machine.base_path in
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:legacy);
    let second = Record.path ~base_path ~keeper_name ^ ".kept" in
    Sys.remove second;
    Unix.mkdir second 0o700;
    let no_release ~timeout_sec = function
      | "container" :: "run" :: _ -> Alcotest.fail "the claim helper was started"
      | argv -> run machine ~timeout_sec argv
    in
    Alcotest.(check bool) "a mark that cannot be saved stops removal" true
      (Result.is_error (try_remove ~sandbox_image:"image" ~run:no_release machine));
    Alcotest.(check (list string)) "the claim was not released" [] machine.told)
;;

let test_removal_deletes_the_copies_and_not_the_original () =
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

(* The name of a copy says at which path it was made, and another workspace may
   stand there now. *)
let test_removal_leaves_the_copy_of_a_workspace_at_the_old_path () =
  let old = own ~base_path:"/where/the/folder/was" in
  with_machine ~volumes:[ old ] (fun machine ->
    let first = machine.base_path in
    let moved = first ^ "-moved" in
    let shared = copy_name ~base_path:first 1 in
    machine.stop <- Before_the_volume;
    (match copying ~source:old machine with
     | exception Server_stopped -> ()
     | Ok _ | Error _ -> Alcotest.fail "the server did not stop");
    machine.stop <- Never;
    Unix.rename first moved;
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree moved)
      (fun () ->
         machine.base_path <- moved;
         let copy = ok (copying ~source:old machine) in
         Unix.mkdir first 0o700;
         (* Another server would start there, which has made no folder yet. *)
         Masc.Keeper_fs.clear_dir_cache ();
         machine.base_path <- first;
         Alcotest.(check string) "a new workspace at the old path takes the same name" shared
           (ok (copying ~source:old machine));
         machine.base_path <- moved;
         remove machine;
         Alcotest.(check (list string)) "only the copy of the workspace that moved is deleted"
           [ copy ] machine.deleted;
         Alcotest.(check bool) "the other name stays on its list" true
           (Record.left_behind (record machine) ~volume:shared);
         machine.base_path <- first;
         Alcotest.(check bool) "and the new workspace's Keeper starts on its copy" true
           (decide machine = Choice.Use shared)))
;;

let test_a_removal_during_a_copy () =
  let old = own ~base_path:"/where/the/folder/was" in
  with_machine (fun machine ->
    let removed_before_the_record machine ~timeout_sec argv =
      (match argv with
       | "du" :: _ -> mark_removed machine
       | _ -> ());
      run machine ~timeout_sec argv
    in
    Alcotest.(check bool) "a copy that has not begun is refused" true
      (Result.is_error
         (copying_with ~run:removed_before_the_record ~run_helper:(run_helper machine) machine));
    Alcotest.(check (list string)) "no volume is made" [ legacy ] machine.volumes;
    Alcotest.(check bool) "and the removal is still marked" true
      (match record machine with
       | Some { Record.removal = Record.Unfinished; _ } -> true
       | Some { Record.removal = Record.Settled; _ } | None -> false));
  with_machine ~volumes:[ old ] (fun machine ->
    let removed_before_the_volume machine ~timeout_sec argv =
      (match argv with
       | "container" :: "volume" :: "create" :: _ -> remove machine
       | _ -> ());
      run machine ~timeout_sec argv
    in
    Alcotest.(check bool) "the copy is refused" true
      (Result.is_error
         (copying_with ~source:old ~run:removed_before_the_volume
            ~run_helper:(fun _ -> Alcotest.fail "a removed Keeper started a copy helper") machine));
    Alcotest.(check (list string)) "its volume does not stay" [ old ] machine.volumes;
    Alcotest.(check bool) "and a Keeper of the same name starts anew" true
      (decide machine = Choice.Make (own ~base_path:machine.base_path)));
  with_machine ~volumes:[ old ] (fun machine ->
    let copy = copy_name ~base_path:machine.base_path 1 in
    let helper = Copy.helper_name ~base_path:machine.base_path ~keeper_name in
    let run_helper argv =
      machine.containers <- [ `Assoc [ "id", `String helper ] ];
      remove machine;
      Alcotest.(check (list string)) "a volume that is written to is not deleted" []
        machine.deleted;
      machine.containers <- [];
      run_helper machine argv
    in
    Alcotest.(check bool) "that copy is refused too" true
      (Result.is_error (copying_with ~source:old ~run_helper machine));
    remove machine;
    Alcotest.(check (list string)) "and the next removal deletes it" [ copy ] machine.deleted)
;;

let () =
  Alcotest.run "keeper_microvm_volume_copy"
    [ ( "script"
      , [ Alcotest.test_case "everything is copied" `Quick test_everything_is_copied
        ; Alcotest.test_case "only metadata at the root stays behind" `Quick
            test_only_volume_metadata_stays_behind
        ; Alcotest.test_case "a missing file like a marker prevents completion" `Quick
            test_a_missing_file_like_a_marker_prevents_completion
        ; Alcotest.test_case "an empty volume is copied" `Quick test_an_empty_volume_is_copied
        ; Alcotest.test_case "an original that changes is refused" `Quick
            test_an_original_that_changes_is_refused
        ; Alcotest.test_case "a copy that differs is refused" `Quick
            test_a_copy_that_differs_is_refused
        ; Alcotest.test_case "changed permissions alone prevent completion" `Quick
            test_a_copy_with_changed_permissions_is_refused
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
        ; Alcotest.test_case "a copy cannot target its source" `Quick
            test_a_copy_cannot_target_its_source
        ; Alcotest.test_case "a copy becomes current while a command runs" `Quick
            test_a_copy_can_become_current_during_an_external_command
        ; Alcotest.test_case "a copy preserves decisions about other volumes" `Quick
            test_a_copy_preserves_other_volume_decisions
        ; Alcotest.test_case "a finished copy needs the same owner" `Quick
            test_a_finished_copy_needs_the_same_record
        ; Alcotest.test_case "forgetting one copy keeps an earlier one" `Quick
            test_forgetting_one_copy_keeps_an_earlier_one
        ; Alcotest.test_case "losing the original during creation, publication or retry preserves the copy" `Quick
            test_losing_the_original_during_a_copy
        ; Alcotest.test_case "a Keeper whose removal stopped can copy" `Quick
            test_a_keeper_whose_removal_stopped_can_copy
        ; Alcotest.test_case "a copy for a removed Keeper is not used" `Quick
            test_a_copy_for_a_removed_keeper_is_not_used
        ; Alcotest.test_case "nothing is written when it cannot start" `Quick
            test_nothing_is_written_when_it_cannot_start
        ; Alcotest.test_case "a guest elsewhere does not hold a volume with a workspace" `Quick
            test_a_guest_elsewhere_does_not_hold_a_volume_with_a_workspace
        ; Alcotest.test_case "removal needs a readable and durable mark" `Quick
            test_removal_needs_the_marked_record
        ; Alcotest.test_case "removal deletes the copies and not the original" `Quick
            test_removal_deletes_the_copies_and_not_the_original
        ; Alcotest.test_case "removal leaves the copy of a workspace at the old path" `Quick
            test_removal_leaves_the_copy_of_a_workspace_at_the_old_path
        ; Alcotest.test_case "a removal during a copy" `Quick test_a_removal_during_a_copy
        ; Alcotest.test_case "the original is told once" `Quick test_the_original_is_told_once
        ; Alcotest.test_case "a workspace that left is known until it returns" `Quick
            test_a_workspace_that_left_is_known_until_it_returns
        ] )
    ]
;;
