(* Which old volumes the operator may delete. A wrong answer here deletes files
   that another workspace still uses. *)

module Old = Masc.Keeper_microvm_old_volumes
module Choice = Masc.Keeper_microvm_volume_choice
module Record = Masc.Keeper_microvm_volume_record
module Microvm = Masc.Keeper_sandbox_microvm

let keeper_name = "alice"
let created_at = "2026-12-01T00:00:00Z"

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let older_work = ok (Microvm.work_volume_name ~keeper_name)
let older_build = ok (Microvm.build_volume_name ~keeper_name)
let own ~base_path = ok (Microvm.scoped_work_volume_name ~base_path ~keeper_name)
let copy ~base_path = ok (Microvm.copy_work_volume_name ~base_path ~keeper_name ~number:1)

(* Two folders that exist, and one that does not. *)
let with_folders run =
  let root = Filename.temp_dir "masc-old-volumes" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let folder name =
         let path = Filename.concat root name in
         Unix.mkdir path 0o700;
         path
       in
       run ~here:(folder "here") ~other:(folder "other") ~gone:(Filename.concat root "gone"))
;;

let standing = function
  | Old.Uses_it -> "uses it"
  | Old.Not_answered -> "not answered"
  | Old.Folder_missing -> "folder missing"
  | Old.Unverified detail -> "unreadable " ^ detail
  | Old.Left -> "left"
;;

let obstacle = function
  | Old.In_use_here -> "in use here"
  | Old.Keeper_may_start_on_it -> "its Keeper may start on it"
  | Old.Build_volume_beside _ -> "build volume beside"
  | Old.Containers names -> "containers " ^ String.concat "," names
  | Old.Held_by workspaces ->
    "held by "
    ^ String.concat ","
        (List.map (fun (path, how) -> Filename.basename path ^ " " ^ standing how) workspaces)
  | Old.Nobody_named -> "nobody named"
  | Old.Leaving_not_written -> "leaving not written"
  | Old.Another_workspace_at path -> "another workspace at " ^ Filename.basename path
  | Old.Origin_unknown -> "origin unknown"
  | Old.Unreadable detail -> "unreadable " ^ detail
;;

let kind = function
  | Old.Older_work -> "older work"
  | Old.Older_build -> "older build"
  | Old.Superseded -> "superseded"
  | Old.Partial_copy -> "partial copy"
;;

let row { Old.volume; kind = k; obstacles; _ } =
  Printf.sprintf "%s %s: %s" (kind k) volume (String.concat "; " (List.map obstacle obstacles))
;;

let marker ?(departed = []) paths = Ok { Choice.paths; departed }
let not_asked () = Ok false
let not_read _ = Alcotest.fail "the marker was read when it must not be"

let check ?(record = Ok None) ?(keeper_here = not_asked) ?(users = fun _ -> Ok []) ?(claims = not_read)
      ?(other = fun _ -> Old.Not_answered) ~here ~listed label expected =
  Alcotest.(check (list string))
    label expected
    (List.map row
       (ok
          (Old.list ~base_path:here ~keeper_name ~record ~listed ~keeper_here ~users ~claims
             ~standing_of_other:other)))
;;

let update ~here change = ok (Record.update ~base_path:here ~keeper_name change)
let load ~here = Record.load ~base_path:here ~keeper_name

let note ~here volume = ok (Record.note_in_use ~base_path:here ~keeper_name ~created_at ~volume)

let test_the_older_name () =
  with_folders (fun ~here ~other ~gone ->
    let listed = [ older_work; older_build ] in
    let both text = [ "older work " ^ older_work ^ ": " ^ text; "older build " ^ older_build ^ ": " ^ text ] in
    check ~here ~listed:[ older_build; "not-masc" ] "a build volume alone is not listed here" [];
    check ~here ~listed ~claims:(fun _ -> marker []) "without a marker" (both "nobody named");
    check ~here ~listed ~claims:(fun _ -> Error "no answer") "a marker that cannot be read"
      (both "unreadable no answer");
    check ~here ~listed ~claims:(fun _ -> marker ~departed:[ here; other ] [ here; other ])
      "every workspace left" (both "");
    check ~here ~listed ~claims:(fun _ -> marker ~departed:[ here ] [])
      "one that only says it left counts as named" (both "");
    check ~here ~listed ~claims:(fun _ -> marker [ here ]) "this workspace did not say"
      (both "held by here not answered");
    check ~here ~listed
      ~claims:(fun _ -> marker ~departed:[ here ] [ here; other; gone ])
      ~other:(fun path -> if String.equal path gone then Old.Folder_missing else Old.Uses_it)
      "others hold it, also when their folder is missing"
      (both "held by gone folder missing,other uses it");
    check ~here ~listed ~users:(fun _ -> Ok [ "guest" ])
      "nothing is mounted beside a container that may write" (both "containers guest");
    check ~here ~listed ~users:(fun _ -> Error "no listing") "containers that cannot be read"
      (both "unreadable no listing");
    let everyone_left _ = marker ~departed:[ here; other ] [ here; other ] in
    check ~here ~listed ~claims:everyone_left ~other:(fun _ -> Old.Uses_it)
      "one that said it left uses it again" (both "held by other uses it");
    check ~here ~listed ~claims:everyone_left ~other:(fun _ -> Old.Folder_missing)
      "one that left and is not there" (both ""))
;;

(* It starts on the volume without a word, so nothing else would hold it. *)
let test_a_keeper_that_did_not_start_yet () =
  with_folders (fun ~here ~other ~gone:_ ->
    let listed = [ older_work ] in
    let row text = [ "older work " ^ older_work ^ ": " ^ text ] in
    let claims _ = marker ~departed:[ other ] [ other ] in
    check ~here ~listed ~claims ~keeper_here:(fun () -> Ok true) "this workspace has the Keeper"
      (row "its Keeper may start on it");
    check ~here ~listed ~claims ~keeper_here:(fun () -> Error "no roster")
      "whether it has the Keeper is not known" (row "unreadable no roster");
    check ~here ~listed ~claims ~keeper_here:(fun () -> Ok false) "it has none" (row "");
    note ~here (own ~base_path:here);
    check ~here ~listed ~claims ~record:(load ~here)
      ~keeper_here:(fun () -> Alcotest.fail "the record says which volume it starts on")
      "the Keeper started on another one" (row ""))
;;

let test_the_older_name_and_the_record () =
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let listed = [ older_work ] in
    let row text = [ "older work " ^ older_work ^ ": " ^ text ] in
    check ~here ~listed ~record:(Error "broken") ~claims:(fun _ -> marker ~departed:[ here ] [ here ])
      "a record that cannot be read"
      (row "unreadable broken; held by here not answered");
    note ~here older_work;
    check ~here ~listed ~record:(load ~here) ~claims:(fun _ -> marker ~departed:[ here ] [ here ])
      "the Keeper is on it, whatever the volume says"
      (row "in use here; held by here uses it");
    update ~here (fun record ->
      Some
        (Record.copied ~base_path:here ~created_at ~copy:(copy ~base_path:here)
           ~legacy_work:older_work ~at:"2026-12-02T00:00:00Z" record));
    check ~here ~listed ~record:(load ~here) ~claims:(fun _ -> marker [ here ])
      "it left, and the volume does not say so yet" (row "leaving not written");
    update ~here (Record.left ~volume:older_work);
    check ~here ~listed ~record:(load ~here) ~claims:(fun _ -> marker ~departed:[ here ] [ here ])
      "and then it does" (row ""));
  with_folders (fun ~here ~other ~gone:_ ->
    note ~here older_work;
    update ~here
      (Record.removed ~base_path:here ~deleted:[] ~kept:[] ~legacy_work:older_work
         ~legacy_present:true);
    check ~here ~listed:[ older_work ] ~record:(load ~here)
      ~claims:(fun _ -> marker ~departed:[ other ] [ here; other ])
      "its Keeper was removed" [ "older work " ^ older_work ^ ": " ])
;;

let test_leftovers () =
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let first = own ~base_path:here and copied = copy ~base_path:here in
    note ~here first;
    note ~here copied;
    let record = load ~here in
    check ~here ~listed:[ first; copied ] ~record "one used before, and not the one in use"
      [ "superseded " ^ first ^ ": " ];
    check ~here ~listed:[ copied ] ~record "one that is not there" [];
    check ~here ~listed:[ first; copied ] ~record ~users:(fun _ -> Ok [ "guest" ])
      "a container may use it" [ "superseded " ^ first ^ ": containers guest" ]);
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let half = copy ~base_path:here in
    update ~here (fun record -> Some (Record.partial_copy_left ~base_path:here ~copy:half record));
    check ~here ~listed:[ half ] ~record:(load ~here) "a copy that did not finish"
      [ "partial copy " ^ half ^ ": " ])
;;

let test_a_moved_folder () =
  with_folders (fun ~here:root_here ~other:_ ~gone:_ ->
    let root = Filename.dirname root_here in
    let there = Filename.concat root "there" in
    let old = own ~base_path:root_here in
    note ~here:root_here old;
    Unix.rename root_here there;
    Masc.Keeper_fs.clear_dir_cache ();
    note ~here:there (own ~base_path:there);
    let listed = [ old; own ~base_path:there ] in
    let row text = [ "superseded " ^ old ^ ": " ^ text ] in
    check ~here:there ~listed ~record:(load ~here:there)
      "nothing is at the old path, as when its disk is not attached"
      (row "held by here folder missing");
    update ~here:there (Record.origin_gone ~volume:old);
    check ~here:there ~listed ~record:(load ~here:there) "the operator says it is gone" (row "");
    Unix.mkdir root_here 0o700;
    check ~here:there ~listed ~record:(load ~here:there) "a new folder is at the old path"
      (row "another workspace at here");
    let forgotten =
      Result.map
        (Option.map (fun record -> { record with Record.earlier_paths = [] }))
        (load ~here:there)
    in
    check ~here:there ~listed ~record:forgotten "the record does not know the old path"
      (row "origin unknown");
    Unix.rmdir root_here;
    (* Two links in a circle: looking there fails, which is not "nothing there". *)
    let circle = root_here ^ "-circle" in
    Unix.symlink circle root_here;
    Unix.symlink root_here circle;
    Alcotest.(check bool) "an old path that cannot be looked at holds the volume" true
      (match
         Old.list ~base_path:there ~keeper_name ~record:(load ~here:there) ~listed
           ~keeper_here:not_asked ~users:(fun _ -> Ok []) ~claims:not_read
           ~standing_of_other:(fun _ -> Old.Not_answered)
       with
       | Ok [ { Old.obstacles = [ Old.Unreadable _ ]; _ } ] -> true
       | Ok _ | Error _ -> false);
    Unix.unlink root_here;
    update ~here:there
      (Record.removed ~base_path:there ~deleted:[ own ~base_path:there ] ~kept:[]
         ~legacy_work:older_work ~legacy_present:false);
    check ~here:there ~listed:[ old ] ~record:(load ~here:there)
      "the old path stays known after the Keeper was removed" (row ""));
  with_folders (fun ~here:root_here ~other:_ ~gone:_ ->
    let there = Filename.concat (Filename.dirname root_here) "there" in
    let half = copy ~base_path:root_here in
    update ~here:root_here (fun record ->
      Some (Record.partial_copy_left ~base_path:root_here ~copy:half record));
    Unix.rename root_here there;
    Masc.Keeper_fs.clear_dir_cache ();
    note ~here:there (own ~base_path:there);
    let check label text =
      check ~here:there ~listed:[ half ] ~record:(load ~here:there) label
        [ "partial copy " ^ half ^ ": " ^ text ]
    in
    check "half a copy, and nothing at the old path" "held by here folder missing";
    Unix.mkdir root_here 0o700;
    check "a workspace there may have made a copy of that name" "another workspace at here");
  with_folders (fun ~here ~other ~gone:_ ->
    let old = copy ~base_path:other in
    note ~here:other old;
    note ~here:other (own ~base_path:other);
    check ~here ~listed:[ old; own ~base_path:other ] ~record:(load ~here:other)
      "a record that came with a copied folder names the original's volumes" [])
;;

let () =
  Alcotest.run "keeper_microvm_old_volumes"
    [ ( "old volumes"
      , [ Alcotest.test_case "the older name" `Quick test_the_older_name
        ; Alcotest.test_case "the older name and the record" `Quick
            test_the_older_name_and_the_record
        ; Alcotest.test_case "a Keeper that did not start yet" `Quick
            test_a_keeper_that_did_not_start_yet
        ; Alcotest.test_case "leftovers" `Quick test_leftovers
        ; Alcotest.test_case "a moved folder" `Quick test_a_moved_folder
        ] )
    ]
;;
