(* Which volume a Keeper's Apple guest starts on. A wrong answer here hands a
   Keeper another Keeper's files, or an empty folder without a word. *)

module Choice = Masc.Keeper_microvm_volume_choice
module Record = Masc.Keeper_microvm_volume_record
module Microvm = Masc.Keeper_sandbox_microvm

let keeper_name = "alice"
let created_at = "2026-12-01T00:00:00Z"
let earlier = "2026-11-01T00:00:00Z"

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let legacy = ok (Microvm.work_volume_name ~keeper_name)
let own ~base_path = ok (Microvm.scoped_work_volume_name ~base_path ~keeper_name)

let numbered ~base_path number =
  ok (Microvm.numbered_work_volume_name ~base_path ~keeper_name ~number)
;;

let copy ~base_path number =
  ok (Microvm.copy_work_volume_name ~base_path ~keeper_name ~number)
;;

(* Two folders that exist, and one that does not. *)
let with_folders run =
  let root = Filename.temp_dir "masc-volume-choice" "" in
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

let used ?(state = Record.In_use) ?(keeper_created_at = created_at) volume =
  Some { Record.volume; keeper_created_at; state }
;;

let record ?used ?copying_to ?(shared_with = []) ?(removal = Record.Settled) ?(leftovers = [])
      workspace
  =
  { Record.workspace = Record.workspace_of ~base_path:workspace
  ; earlier_paths = []
  ; used
  ; copying_to
  ; copy_while_working = false
  ; chosen = None
  ; shared_with
  ; leaving = None
  ; removal
  ; leftovers
  }
;;

let decision_to_string = function
  | Choice.Use volume -> "use " ^ volume
  | Choice.Make volume -> "make " ^ volume
  | Choice.Ask (Choice.Missing { volume }) -> "missing " ^ volume
  | Choice.Unknown _ -> "unknown"
  | Choice.Ask (Choice.Shared { volume; others }) ->
    Printf.sprintf "shared %s with %s" volume (String.concat "," others)
  | Choice.Ask (Choice.Moved { volume; from }) -> Printf.sprintf "moved %s from %s" volume from
  | Choice.Ask (Choice.Removed_keeper { volume; must_copy }) ->
    Printf.sprintf "removed keeper's %s, must copy %b" volume must_copy
  | Choice.Ask (Choice.Copy_unfinished { source; copy; source_present; can_keep }) ->
    Printf.sprintf "copy of %s to %s unfinished, present %b, can keep %b" source copy
      source_present can_keep
;;

let no_claims () = Alcotest.fail "the marker was read when nothing depends on it"
let claims ?(departed = []) paths () = Ok { Choice.paths; departed }

let check ?(legacy_claims = no_claims) ?record ~here ~listed label expected =
  Alcotest.(check string)
    label
    (decision_to_string expected)
    (decision_to_string
       (Choice.decide ~base_path:here ~keeper_name ~created_at ~record:(Ok record)
          ~listed:(Ok listed) ~legacy_claims))
;;

let test_without_a_record () =
  with_folders (fun ~here ~other ~gone:_ ->
    let own = own ~base_path:here in
    check ~here ~listed:[] "a new Keeper" (Choice.Make own);
    check ~here ~listed:[ own; legacy ] "its own volume comes before the older one"
      (Choice.Use own);
    check ~here ~listed:[ legacy ] ~legacy_claims:(claims []) "nobody is on the marker"
      (Choice.Use legacy);
    check ~here ~listed:[ legacy ] ~legacy_claims:(claims [ here ]) "only this workspace is"
      (Choice.Use legacy);
    check ~here ~listed:[ legacy ] ~legacy_claims:(claims [ here; other ])
      "another workspace is"
      (Choice.Ask (Choice.Shared { volume = legacy; others = [ other ] }));
    check ~here ~listed:[ legacy ] ~legacy_claims:(claims ~departed:[ other ] [ here; other ])
      "the other one left" (Choice.Use legacy);
    check ~here ~listed:[ legacy ] ~legacy_claims:(fun () -> Error "unreadable")
      "the marker cannot be read" (Choice.Unknown "");
    check ~here ~listed:[ own; copy ~base_path:here 1 ] "a copy no record names"
      (Choice.Unknown "");
    check ~here ~listed:[ own; numbered ~base_path:here 1 ] "a numbered volume no record names"
      (Choice.Unknown ""))
;;

let test_what_cannot_be_read_is_not_an_answer () =
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let decide ~record ~listed =
      decision_to_string
        (Choice.decide ~base_path:here ~keeper_name ~created_at ~record ~listed
           ~legacy_claims:no_claims)
    in
    Alcotest.(check string) "no listing" "unknown" (decide ~record:(Ok None) ~listed:(Error ""));
    Alcotest.(check string) "no record" "unknown" (decide ~record:(Error "") ~listed:(Ok [])))
;;

let test_the_recorded_volume_is_the_one () =
  with_folders (fun ~here ~other ~gone:_ ->
    let own = own ~base_path:here and copy = copy ~base_path:here 1 in
    let on ?shared_with volume = record ?used:(used volume) ?shared_with here in
    check ~here ~record:(on copy) ~listed:[ copy; own; legacy ] "a finished copy"
      (Choice.Use copy);
    check ~here ~record:(on copy) ~listed:[ own; legacy ] "it does not fall back to another"
      (Choice.Ask (Choice.Missing { volume = copy }));
    check ~here ~record:(on legacy) ~listed:[ own; legacy ] ~legacy_claims:(claims [ here; other ])
      "the marker is read again on every boot"
      (Choice.Ask (Choice.Shared { volume = legacy; others = [ other ] }));
    let agreed = on ~shared_with:[ other ] legacy in
    check ~here ~record:agreed ~listed:[ legacy ] ~legacy_claims:(claims [ here; other ])
      "a workspace the operator was warned about" (Choice.Use legacy);
    check ~here ~record:agreed ~listed:[ legacy ]
      ~legacy_claims:(claims [ here; other; "/later" ])
      "one that came later"
      (Choice.Ask (Choice.Shared { volume = legacy; others = [ "/later" ] })))
;;

let test_a_moved_or_copied_folder () =
  with_folders (fun ~here ~other ~gone ->
    let was ~at ?state ?copying_to volume = record ?used:(used ?state volume) ?copying_to at in
    let old = own ~base_path:gone in
    let from = Record.workspace_of ~base_path:gone in
    let moved volume = Choice.Ask (Choice.Moved { volume; from }) in
    check ~here ~record:(was ~at:gone old) ~listed:[ old; legacy ] "a moved folder asks"
      (moved old);
    check ~here ~record:(was ~at:gone old) ~listed:[ legacy ] "its volume is gone"
      (Choice.Ask (Choice.Missing { volume = old }));
    check ~here ~record:(was ~at:gone ~copying_to:(copy ~base_path:gone 1) old)
      ~listed:[ old; copy ~base_path:gone 1 ]
      "it was copying: the original, not half a copy" (moved old);
    check ~here ~record:(was ~at:gone ~state:Record.Making old) ~listed:[]
      "it was making an empty volume: nothing to ask about"
      (Choice.Make (own ~base_path:here));
    check ~here ~record:(was ~at:gone ~state:Record.Making old) ~listed:[ old ]
      "an older version may have worked there" (moved old);
    check ~here ~record:(was ~at:gone legacy) ~listed:[ legacy ]
      ~legacy_claims:(claims [ gone; here ]) "the older name has no path in it"
      (Choice.Ask (Choice.Shared { volume = legacy; others = [ gone ] }));
    let original = own ~base_path:other in
    check ~here ~record:(was ~at:other original) ~listed:[ original; legacy ]
      "a copied folder uses none of the original's volumes"
      (Choice.Make (own ~base_path:here)))
;;

let test_an_unfinished_copy_or_a_new_volume () =
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let own = own ~base_path:here and copy = copy ~base_path:here 1 in
    let copying = record ?used:(used legacy) ~copying_to:copy here in
    let unfinished ~source_present =
      Choice.Ask (Choice.Copy_unfinished { source = legacy; copy; source_present; can_keep = true })
    in
    check ~here ~record:copying ~listed:[ legacy; copy ] "a copy is not started on by being there"
      (unfinished ~source_present:true);
    check ~here ~record:copying ~listed:[ copy ] "the original is gone"
      (unfinished ~source_present:false);
    let making = record ?used:(used ~state:Record.Making own) here in
    check ~here ~record:making ~listed:[] "making an empty volume goes on" (Choice.Make own);
    check ~here ~record:making ~listed:[ own ] "it was made" (Choice.Use own);
    let left kind left_volume = { Record.left_volume; kind; origin_gone = false } in
    check ~here
      ~record:(record ?used:(used own) ~leftovers:[ left Record.Partial_copy copy ] here)
      ~listed:[ own; copy ] "half a copy left behind stops nothing" (Choice.Use own))
;;

let test_after_a_keeper_was_removed () =
  with_folders (fun ~here ~other:_ ~gone ->
    let own_here = own ~base_path:here in
    let left left_volume = { Record.left_volume; kind = Record.Superseded; origin_gone = false } in
    check ~here ~record:(record ~leftovers:[ left own_here ] here) ~listed:[ own_here; legacy ]
      "its volume is left" (Choice.Make (numbered ~base_path:here 1));
    let first = numbered ~base_path:here 1 in
    check ~here ~record:(record ~leftovers:[ left own_here ] here)
      ~listed:[ own_here; first ] "an unexplained numbered volume blocks a new one"
      (Choice.Unknown "");
    check ~here ~record:(record ~leftovers:[ left own_here; left first ] here)
      ~listed:[ own_here; first ] "a numbered leftover is passed over"
      (Choice.Make (numbered ~base_path:here 2));
    let moved keeper_created_at =
      record ?used:(used ~keeper_created_at (own ~base_path:gone)) ~removal:Record.Unfinished gone
    in
    check ~here ~record:(moved earlier) ~listed:[ own ~base_path:gone ]
      "the folder moved too: nothing is asked" (Choice.Make own_here);
    check ~here ~record:(moved created_at) ~listed:[ own ~base_path:gone ]
      "its removal stopped, and then the folder moved"
      (Choice.Ask
         (Choice.Moved
            { volume = own ~base_path:gone; from = Record.workspace_of ~base_path:gone }));
    check ~here ~record:(record ?used:(used own_here) ~removal:Record.Unfinished here)
      ~listed:[ own_here ] "its removal stopped, and it is still here" (Choice.Use own_here);
    check ~here ~record:(record ?used:(used own_here) ~removal:Record.Unfinished here)
      ~listed:[ legacy ] "its removal stopped after its volume was deleted" (Choice.Ask (Choice.Missing { volume = own_here }));
    check ~here
      ~record:
        (record ?used:(used ~keeper_created_at:earlier own_here) ~removal:Record.Unfinished here)
      ~listed:[ own_here ] "the removed Keeper's volume is passed over"
      (Choice.Make (numbered ~base_path:here 1));
    let removed ~at volume = record ?used:(used ~keeper_created_at:earlier volume) at in
    let asks volume must_copy = Choice.Ask (Choice.Removed_keeper { volume; must_copy }) in
    let copy_here = copy ~base_path:here 1 in
    check ~here ~record:(removed ~at:here copy_here) ~listed:[ copy_here; own_here ]
      "an older version removed it" (asks copy_here false);
    check ~here ~record:(removed ~at:gone (own ~base_path:gone))
      ~listed:[ own ~base_path:gone ] "and the folder moved" (asks (own ~base_path:gone) true);
    check ~here ~record:(removed ~at:here own_here) ~listed:[ legacy ] "nothing is left of it"
      (Choice.Make own_here))
;;

let test_the_answers_that_are_offered () =
  let check label expected question =
    Alcotest.(check bool) label true (Choice.answers question = expected)
  in
  check "a shared volume" [ Record.Copy; Record.Start_empty; Record.Keep ]
    (Choice.Shared { volume = legacy; others = [] });
  check "a moved folder does not stay on a volume named by its old path"
    [ Record.Copy; Record.Start_empty ]
    (Choice.Moved { volume = legacy; from = "/old" });
  check "a volume that is gone" [ Record.Start_empty ] (Choice.Missing { volume = legacy });
  check "nor on a removed Keeper's" [ Record.Copy; Record.Start_empty ]
    (Choice.Removed_keeper { volume = legacy; must_copy = true });
  check "a removed Keeper's volume here" [ Record.Keep; Record.Start_empty ]
    (Choice.Removed_keeper { volume = legacy; must_copy = false });
  check "without the original only an empty volume is left" [ Record.Start_empty ]
    (Choice.Copy_unfinished
       { source = legacy; copy = copy ~base_path:"/here" 1; source_present = false; can_keep = true })
;;

(* A server of the version before writes and reads this file too. *)
let test_work_volume_before_and_after_use () =
  with_folders (fun ~here ~other ~gone:_ ->
    let volume = own ~base_path:here in
    let read () = ok (Record.load ~base_path:here ~keeper_name) in
    let stored () =
      match read () with
      | Some record -> record
      | None -> Alcotest.fail "the work-volume record disappeared"
    in
    let last = Record.last_in_use ~base_path:here in
    Alcotest.(check (option string)) "fresh workspace" None (last (read ()));
    ok (Record.note_making ~base_path:here ~keeper_name ~created_at ~volume);
    let making = stored () in
    Alcotest.(check (option string)) "creation is pending" None (last (Some making));
    check ~here ~record:making ~listed:[] "creation can continue" (Choice.Make volume);
    ok (Record.note_in_use ~base_path:here ~keeper_name ~created_at ~volume);
    let used = stored () in
    Alcotest.(check (option string)) "recorded use" (Some volume) (last (Some used));
    check ~here ~record:used ~listed:[] "loss needs an answer"
      (Choice.Ask (Choice.Missing { volume }));
    Alcotest.(check (option string)) "a copy of another workspace does not own this history"
      None (Record.last_in_use ~base_path:other (Some used)))
;;

let test_the_record_file () =
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let path = Record.path ~base_path:here ~keeper_name in
    let write text =
      Fs_compat.mkdir_p (Filename.dirname path);
      Fs_compat.save_file path text
    in
    let load () = Record.load ~base_path:here ~keeper_name in
    write
      (Printf.sprintf
         {|{"workspace":%S,"used":{"volume":"v","keeper_created_at":%S},"removal":"settled","leftovers":[]}|}
         here created_at);
    Alcotest.(check bool) "the first version's record is read" true
      (load () = Ok (Some { (record ?used:(used "v") here) with Record.workspace = here }));
    let full =
      { (record ?used:(used ~state:Record.Making "v") ~copying_to:"c" ~shared_with:[ "/other" ]
           ~leftovers:[ { Record.left_volume = "p"; kind = Record.Partial_copy; origin_gone = false } ] here)
        with
        Record.chosen = Some { Record.answer = Record.Keep; at = created_at }
      ; copy_while_working = true
      }
    in
    ok (Record.update ~base_path:here ~keeper_name (fun _ -> Some full));
    Alcotest.(check bool) "every field comes back" true (load () = Ok (Some full));
    ok (Record.note_in_use ~base_path:here ~keeper_name ~created_at ~volume:"v");
    (match load () with
     | Ok (Some kept) ->
       Alcotest.(check (list string)) "a boot on the same volume keeps what was agreed"
         [ "/other" ] kept.Record.shared_with
     | Ok None | Error _ -> Alcotest.fail "the record is gone");
    ok (Record.note_in_use ~base_path:here ~keeper_name ~created_at ~volume:"w");
    (match load () with
     | Ok (Some changed) ->
       Alcotest.(check (list string)) "another volume starts with nothing agreed" []
         changed.Record.shared_with;
       Alcotest.(check (option string)) "and with no copy" None changed.Record.copying_to;
       Alcotest.(check bool) "the partial copy is on the list" true
         (Record.left_behind (Some changed) ~volume:"c")
     | Ok None | Error _ -> Alcotest.fail "the record is gone");
    write {|{"workspace":"/ws","used":null,"copying_to":3,"removal":"settled","leftovers":[]}|};
    Alcotest.(check bool) "a field of another type is refused" true (Result.is_error (load ())))
;;

(* The first version of the record reads the file, starts the Keeper elsewhere
   than on a copy, and writes only the fields it knows. *)
let test_a_version_without_copies_ran_in_between () =
  let first_version_wrote ~here ?(keeper_created_at = created_at) ?(leftovers = []) volume =
    let leftover volume = `Assoc [ "volume", `String volume; "kind", `String "superseded" ] in
    Fs_compat.save_file
      (Record.path ~base_path:here ~keeper_name)
      (Yojson.Safe.to_string
         (`Assoc
             [ "workspace", `String (Record.workspace_of ~base_path:here)
             ; ( "used"
               , `Assoc
                   [ "volume", `String volume; "keeper_created_at", `String keeper_created_at ] )
             ; "removal", `String "settled"
             ; "leftovers", `List (List.map leftover leftovers)
             ]))
  in
  let load ~here = ok (Record.load ~base_path:here ~keeper_name) in
  let kept ~here record = ok (Record.update ~base_path:here ~keeper_name (fun _ -> Some record)) in
  with_folders (fun ~here ~other:_ ~gone:_ ->
    let own = own ~base_path:here and copy = copy ~base_path:here 1 in
    kept ~here (record ?used:(used copy) here);
    first_version_wrote ~here ~leftovers:[ copy ] legacy;
    check ~here ?record:(load ~here) ~listed:[ legacy; copy ]
      "a copy of the older volume: back on the copy" (Choice.Use copy);
    Alcotest.(check bool) "the older volume is no leftover, so that version still finds it" false
      (Record.left_behind (load ~here) ~volume:legacy);
    first_version_wrote ~here ~leftovers:[ copy ] own;
    check ~here ?record:(load ~here) ~listed:[ own; copy ] "a copy in a moved folder: the same"
      (Choice.Use copy);
    Alcotest.(check bool) "what was used meanwhile is a leftover" true
      (Record.left_behind (load ~here) ~volume:own);
    first_version_wrote ~here ~keeper_created_at:"2026-12-20T00:00:00Z" ~leftovers:[ copy ] own;
    Alcotest.(check string) "another Keeper made meanwhile keeps its volume" ("use " ^ own)
      (decision_to_string
         (Choice.decide ~base_path:here ~keeper_name ~created_at:"2026-12-20T00:00:00Z"
            ~record:(Ok (load ~here)) ~listed:(Ok [ own; copy ]) ~legacy_claims:no_claims)));
  with_folders (fun ~here ~other ~gone:_ ->
    let original = own ~base_path:other in
    kept ~here (record ?used:(used original) other);
    first_version_wrote ~here legacy;
    check ~here ?record:(load ~here) ~listed:[ original; legacy ]
      ~legacy_claims:(claims [ here ])
      "a copied folder: it stays on the volume used meanwhile" (Choice.Use legacy));
  with_folders (fun ~here ~other:_ ~gone ->
    let own_here = own ~base_path:here and old = own ~base_path:gone in
    let copy = copy ~base_path:here 1 in
    kept ~here (record ?used:(used old) ~copying_to:copy gone);
    first_version_wrote ~here ~leftovers:[ old ] own_here;
    check ~here ?record:(load ~here) ~listed:[ old; own_here; copy ]
      "a copy that stopped in a moved folder is asked about again"
      (Choice.Ask (Choice.Moved { volume = old; from = Record.workspace_of ~base_path:gone }));
    first_version_wrote ~here ~keeper_created_at:earlier ~leftovers:[ old ] own_here;
    Alcotest.(check bool) "and is still a partial one after another Keeper was made" true
      (match load ~here with
       | Some { Record.leftovers; _ } ->
         List.mem
           { Record.left_volume = copy; kind = Record.Partial_copy; origin_gone = false }
           leftovers
       | None -> false);
    ok (Record.update ~base_path:here ~keeper_name (fun _ -> None));
    Alcotest.(check bool) "nothing stays of a record that is deleted" true
      (load ~here = None
       && Array.length (Sys.readdir (Filename.dirname (Record.path ~base_path:here ~keeper_name)))
          = 0))
;;

let () =
  Alcotest.run "keeper_microvm_volume_choice"
    [ ( "choice"
      , [ Alcotest.test_case "without a record" `Quick test_without_a_record
        ; Alcotest.test_case "what cannot be read is not an answer" `Quick
            test_what_cannot_be_read_is_not_an_answer
        ; Alcotest.test_case "the recorded volume is the one" `Quick
            test_the_recorded_volume_is_the_one
        ; Alcotest.test_case "a moved or copied folder" `Quick test_a_moved_or_copied_folder
        ; Alcotest.test_case "an unfinished copy or a new volume" `Quick
            test_an_unfinished_copy_or_a_new_volume
        ; Alcotest.test_case "after a Keeper was removed" `Quick test_after_a_keeper_was_removed
        ; Alcotest.test_case "the answers that are offered" `Quick
            test_the_answers_that_are_offered
        ] )
    ; ( "record"
      , [ Alcotest.test_case "before and after first use" `Quick test_work_volume_before_and_after_use
        ; Alcotest.test_case "the file" `Quick test_the_record_file
        ; Alcotest.test_case "a version without copies ran in between" `Quick
            test_a_version_without_copies_ran_in_between
        ] )
    ]
;;
