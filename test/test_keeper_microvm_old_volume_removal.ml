(* Deleting the old volumes the operator names, over a [container] that is only
   a list of volumes. *)

module Removal = Masc.Keeper_microvm_old_volume_removal
module Old = Masc.Keeper_microvm_old_volumes
module Answer = Masc.Keeper_microvm_old_volume_answer
module Record = Masc.Keeper_microvm_volume_record
module Choice = Masc.Keeper_microvm_volume_choice
module Claims = Masc.Keeper_sandbox_microvm_volume_claims
module Scripts = Masc.Keeper_sandbox_microvm_volume_claim_scripts
module Microvm = Masc.Keeper_sandbox_microvm

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let created_at = "2026-12-01T00:00:00Z"
let work keeper_name = ok (Microvm.work_volume_name ~keeper_name)
let build keeper_name = ok (Microvm.build_volume_name ~keeper_name)
let own ~base_path keeper_name = ok (Microvm.scoped_work_volume_name ~base_path ~keeper_name)

type machine =
  { mutable volumes : string list
  ; mutable claimed : string list
  ; mutable left : string list
  ; mutable absences : (string * Yojson.Safe.t) list
  ; mutable containers : Yojson.Safe.t list
  ; mutable keeps : string list  (** Volumes whose deletion fails. *)
  ; mutable deleted : string list
  ; mutable read_on : string list
  ; mutable keepers : string list  (** Those this workspace has. *)
  }

let strings values = `List (List.map (fun value -> `String value) values)

let run machine ~timeout_sec:_ argv =
  let answer json = Unix.WEXITED 0, Yojson.Safe.to_string json, "" in
  match argv with
  | [ "container"; "volume"; "list"; "--format"; "json" ] ->
    answer (`List (List.map (fun id -> `Assoc [ "id", `String id ]) machine.volumes))
  | [ "container"; "list"; "--all"; "--format"; "json" ] -> answer (`List machine.containers)
  | [ "container"; "volume"; "delete"; volume ] ->
    if List.mem volume machine.keeps
    then Unix.WEXITED 1, "", "volume is in use"
    else (
      machine.volumes <- List.filter (fun name -> name <> volume) machine.volumes;
      machine.deleted <- machine.deleted @ [ volume ];
      Unix.WEXITED 0, "", "")
  | "container" :: "run" :: _ ->
    let rec value_of flag = function
      | name :: value :: _ when String.equal name flag -> Some value
      | _ :: rest -> value_of flag rest
      | [] -> None
    in
    let entry prefix =
      List.find_map
        (fun value ->
           if String.starts_with ~prefix value
           then
             let start = String.length prefix in
             let json = Yojson.Safe.from_string (String.sub value start (String.length value - start)) in
             let path = Yojson.Safe.Util.(member "workspace" json |> to_string) in
             Some (path, json)
           else None)
        argv
    in
    (match entry "MASC_VOLUME_LEFT_ENTRY=", entry "MASC_VOLUME_GONE_ENTRY=" with
     | Some ((path, json) as mark), None ->
       Alcotest.(check string) "marked as absent" "workspace_gone"
         Yojson.Safe.Util.(member "reason" json |> to_string);
       machine.absences <- mark :: List.remove_assoc path machine.absences;
       Unix.WEXITED 0, "left\n", ""
     | None, Some (path, expected) ->
       if List.assoc_opt path machine.absences <> Some expected
       then Unix.WEXITED 0, "changed\n", ""
       else (
         machine.absences <- List.remove_assoc path machine.absences;
         Unix.WEXITED 0, "withdrawn\n", "")
     | Some _, Some _ -> Alcotest.fail "a claim cannot be marked and withdrawn at once"
     | None, None ->
       machine.read_on <- Option.to_list (value_of "--volume" argv) @ machine.read_on;
       let left path =
         `Assoc [ "workspace", `String path; "reason", `String "copy"; "at", `String created_at ]
       in
       answer
         (`Assoc
             [ ("claims", if machine.claimed = [] then `Null else strings machine.claimed)
             ; "left", `List (List.map left machine.left @ List.map snd machine.absences)
             ]))
  | _ -> Alcotest.failf "unexpected command: %s" (String.concat " " argv)
;;

let with_machine ~volumes check =
  let root = Filename.temp_dir "masc-old-volume-removal" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let folder name =
         let path = Filename.concat root name in
         Unix.mkdir path 0o700;
         path
       in
       let base_path = folder "here" in
       check ~base_path ~other:(folder "other") ~gone:(Filename.concat root "gone")
         { volumes = volumes ~base_path
         ; claimed = []
         ; left = []
         ; absences = []
         ; containers = []
         ; keeps = []
         ; deleted = []
         ; read_on = []
         ; keepers = []
         })
;;

let keeper_here machine keeper_name = Ok (List.mem keeper_name machine.keepers)

let read ~base_path machine =
  ok
    (Removal.read ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
       ~keeper_here:(keeper_here machine))
;;

let delete ~base_path machine volumes =
  Removal.delete ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
    ~keeper_here:(keeper_here machine) ~volumes
  |> List.map (fun (volume, outcome) ->
    ( volume
    , match outcome with
      | Removal.Deleted -> "deleted"
      | Removal.Not_listed -> "not listed"
      | Removal.Held _ -> "held"
      | Removal.Failed _ -> "failed" ))
;;

let outcomes = Alcotest.(list (pair string string))
let names = Alcotest.(list string)

let choosable listing =
  List.filter_map
    (fun { Removal.old = { Old.volume; obstacles; _ }; _ } ->
       if obstacles = [] then Some volume else None)
    listing.Removal.volumes
;;

let note ~base_path ~keeper_name volume =
  ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume)
;;

let test_only_what_is_named_is_deleted () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice"; build "alice"; work "bob"; "not-masc" ])
    (fun ~base_path ~other:_ ~gone:_ machine ->
       machine.claimed <- [ base_path ];
       machine.left <- [ base_path ];
       Alcotest.check names "all three may go" [ work "alice"; build "alice"; work "bob" ]
         (choosable (read ~base_path machine));
       Alcotest.check names "reading deletes nothing" [] machine.deleted;
       Alcotest.check outcomes "the build volume would be left alone" [ work "alice", "held" ]
         (delete ~base_path machine [ work "alice" ]);
       Alcotest.check outcomes "the named ones, the build volume first"
         [ build "alice", "deleted"; work "alice", "deleted"; "not-masc", "not listed" ]
         (delete ~base_path machine [ work "alice"; "not-masc"; build "alice" ]);
       Alcotest.check names "in that order" [ build "alice"; work "alice" ] machine.deleted;
       Alcotest.check names "the others stay" [ work "bob"; "not-masc" ] machine.volumes)
;;

let test_it_is_judged_again () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice" ])
    (fun ~base_path ~other ~gone:_ machine ->
       machine.claimed <- [ base_path; other ];
       machine.left <- [ base_path; other ];
       Alcotest.check names "it may go" [ work "alice" ] (choosable (read ~base_path machine));
       machine.left <- [ base_path ];
       Alcotest.check outcomes "another workspace came back" [ work "alice", "held" ]
         (delete ~base_path machine [ work "alice" ]);
       machine.left <- [ base_path; other ];
       machine.containers <-
         [ `Assoc [ "id", `String (Scripts.volume_claim_helper_name ~keeper_name:"alice") ] ];
       machine.read_on <- [];
       Alcotest.check outcomes "a container may use it" [ work "alice", "held" ]
         (delete ~base_path machine [ work "alice" ]);
       Alcotest.check names "and then it is not mounted beside it" [] machine.read_on;
       machine.containers <- [];
       machine.keeps <- [ work "alice" ];
       Alcotest.check outcomes "the runtime refuses" [ work "alice", "failed" ]
         (delete ~base_path machine [ work "alice" ]);
       Alcotest.check names "nothing was deleted" [] machine.deleted)
;;

(* The caller holds the inventory lock. Simulate a writer outside that
   lock returning a volume to service while a probe is outstanding. *)
let refuse_stale_deletion ~base_path machine ~volume ~during =
  Alcotest.check names "eligible before the probe" [ volume ] (choosable (read ~base_path machine));
  let run ~timeout_sec argv =
    match argv with
    | [ "container"; "volume"; "delete"; _ ] -> Alcotest.fail "stale delete was issued"
    | _ ->
      let answer = run machine ~timeout_sec argv in
      during argv;
      answer
  in
  (match
     Removal.delete ~run ~timeout_sec:5.0 ~base_path ~image:"image"
       ~keeper_here:(keeper_here machine) ~volumes:[ volume ]
   with
   | [ _, Removal.Failed _ ] -> ()
   | _ -> Alcotest.fail "the changed decision was not refused");
  Alcotest.(check bool) "the volume stays on disk" true (List.mem volume machine.volumes);
  match ok (Record.load ~base_path ~keeper_name:"alice") with
  | Some { Record.used = Some used; _ } ->
    Alcotest.(check string) "the owner keeps the volume" volume used.volume
  | _ -> Alcotest.fail "the new owner was lost"
;;

let test_an_old_volume_is_chosen_during_the_probe () =
  with_machine ~volumes:(fun ~base_path:_ -> []) (fun ~base_path ~other:_ ~gone:_ machine ->
    let keeper_name = "alice" in
    let volume = own ~base_path keeper_name in
    let source = ok (Microvm.numbered_work_volume_name ~base_path ~keeper_name ~number:1) in
    machine.volumes <- [ volume; source ];
    note ~base_path ~keeper_name volume;
    note ~base_path ~keeper_name source;
    refuse_stale_deletion ~base_path machine ~volume ~during:(function
      | [ "container"; "list"; "--all"; "--format"; "json" ] ->
        ok (Record.update ~base_path ~keeper_name (fun record ->
          Some (Record.switching ~base_path ~created_at ~source ~volume
                  ~legacy_work:(work keeper_name) ~at:created_at record)))
      | _ -> ());
    Alcotest.check names "only the previous source may now go" [ source ]
      (choosable (read ~base_path machine)))
;;

let test_a_record_appears_during_the_claim_read () =
  let volume = work "alice" in
  with_machine ~volumes:(fun ~base_path:_ -> [ volume ]) (fun ~base_path ~other:_ ~gone:_ machine ->
    machine.claimed <- [ base_path ];
    machine.left <- [ base_path ];
    refuse_stale_deletion ~base_path machine ~volume ~during:(function
      | "container" :: "run" :: _ -> note ~base_path ~keeper_name:"alice" volume
      | _ -> ());
    Alcotest.check names "the new record holds it" [] (choosable (read ~base_path machine)))
;;

let test_a_departure_needs_the_record_that_was_judged () =
  let volume = work "alice" in
  with_machine ~volumes:(fun ~base_path:_ -> [ volume ]) (fun ~base_path ~other:_ ~gone machine ->
    machine.claimed <- [ gone ];
    let changed ~timeout_sec argv =
      let answer = run machine ~timeout_sec argv in
      (match argv with
       | "container" :: "run" :: _ -> note ~base_path ~keeper_name:"alice" volume
       | _ -> ());
      answer
    in
    let say run =
      Removal.workspace_is_gone ~run ~timeout_sec:5.0 ~base_path ~image:"image"
        ~keeper_here:(keeper_here machine) ~volume ~workspace:gone ~at:created_at
    in
    Alcotest.(check bool) "cannot write from a stale decision" true (Result.is_error (say changed));
    Alcotest.check names "no marker written" [] (List.map fst machine.absences);
    ok (say (run machine));
    Alcotest.check names "a new request can mark the missing path" [ gone ]
      (List.map fst machine.absences))
;;

let test_a_deletion_cannot_clear_a_later_record () =
  with_machine ~volumes:(fun ~base_path:_ -> []) (fun ~base_path ~other:_ ~gone:_ machine ->
    let keeper_name = "alice" in
    let volume = ok (Microvm.copy_work_volume_name ~base_path ~keeper_name ~number:1) in
    let current = own ~base_path keeper_name in
    machine.volumes <- [ volume; current ];
    note ~base_path ~keeper_name volume;
    note ~base_path ~keeper_name current;
    let run ~timeout_sec argv =
      let reply = run machine ~timeout_sec argv in
      (* The confirmation says it is gone. The name is free for a later
         copy before the caller removes the old entry from the record. *)
      (match argv, machine.deleted with
       | [ "container"; "volume"; "list"; "--format"; "json" ], [ _ ] ->
         machine.volumes <- volume :: machine.volumes;
         ok (Record.update ~base_path ~keeper_name (fun record ->
           Some (Record.partial_copy_left ~base_path ~copy:volume record)))
       | _ -> ());
      reply
    in
    (match Removal.delete ~run ~timeout_sec:5.0 ~base_path ~image:"image"
             ~keeper_here:(keeper_here machine) ~volumes:[ volume ] with
     | [ _, Removal.Failed _ ] -> ()
     | _ -> Alcotest.fail "the deletion did not report the changed record");
    Alcotest.check names "one deletion only" [ volume ] machine.deleted;
    Alcotest.check names "the later copy remains recorded" [ volume ]
      (Record.partial_copies (ok (Record.load ~base_path ~keeper_name))))
;;

let test_a_leftover_leaves_the_record () =
  with_machine
    ~volumes:(fun ~base_path -> [ own ~base_path "alice" ])
    (fun ~base_path ~other:_ ~gone:_ machine ->
       let first = own ~base_path "alice" in
       let second =
         ok (Microvm.numbered_work_volume_name ~base_path ~keeper_name:"alice" ~number:1)
       in
       machine.volumes <- [ first; second ];
       note ~base_path ~keeper_name:"alice" first;
       note ~base_path ~keeper_name:"alice" second;
       Alcotest.check outcomes "the one in use is not an old one"
         (List.sort compare [ first, "deleted"; second, "not listed" ])
         (List.sort compare (delete ~base_path machine [ first; second ]));
       Alcotest.(check bool) "it is off the list" false
         (Record.left_behind (ok (Record.load ~base_path ~keeper_name:"alice")) ~volume:first);
       Alcotest.check names "the one in use stays" [ second ] machine.volumes)
;;

let left_here ~base_path machine =
  let { Removal.sizes; records_not_read } =
    ok
      (Removal.left_volumes ~run:(run machine) ~timeout_sec:5.0 ~base_path
         ~on_disk:(fun _ -> Ok 4096))
  in
  List.map fst sizes, List.map fst records_not_read
;;

let test_a_retained_source_is_not_old_while_copying () =
  with_machine ~volumes:(fun ~base_path:_ -> []) (fun ~base_path ~other:_ ~gone:_ machine ->
    let keeper_name = "alice" in
    let legacy_work = work keeper_name in
    let source = own ~base_path keeper_name in
    let copy = ok (Microvm.copy_work_volume_name ~base_path ~keeper_name ~number:1) in
    let update change = ok (Record.update ~base_path ~keeper_name change) in
    machine.volumes <- [ source ];
    note ~base_path ~keeper_name source;
    update (Record.removed ~base_path ~deleted:[] ~kept:[ source ] ~legacy_work ~legacy_present:false);
    Alcotest.check names "retained by removal" [ source ] (fst (left_here ~base_path machine));
    update (fun record ->
      Some (ok (Record.copying ~base_path ~created_at ~source ~copy ~given_up:false ~at:created_at record)));
    Alcotest.check names "the source is in use" [] (fst (left_here ~base_path machine));
    Alcotest.check outcomes "no deletion before the helper starts" [ source, "not listed" ]
      (delete ~base_path machine [ source ]);
    Alcotest.check names "the source stays" [ source ] machine.volumes;
    machine.volumes <- [ source; copy ];
    update (fun record ->
      Some (Record.copied ~base_path ~created_at ~copy ~legacy_work ~at:created_at record));
    Alcotest.check names "only the source is now old" [ source ]
      (fst (left_here ~base_path machine));
    Alcotest.check outcomes "the source can now be deleted" [ source, "deleted" ]
      (delete ~base_path machine [ source ]);
    Alcotest.check names "the checked copy stays" [ copy ] machine.volumes)
;;

let test_what_keepers_here_left () =
  with_machine
    ~volumes:(fun ~base_path ->
      [ work "alice"; build "alice"; own ~base_path "alice"; work "bob"; work "carol"; "not-masc" ])
    (fun ~base_path ~other:_ ~gone:_ machine ->
       let is label expected =
         Alcotest.(check (pair names names)) label expected (left_here ~base_path machine)
       in
       is "Keepers without a record may start on theirs" ([], []);
       note ~base_path ~keeper_name:"alice" (own ~base_path "alice");
       note ~base_path ~keeper_name:"bob" (work "bob");
       is "the one that is on another volume left its older ones"
         ([ work "alice"; build "alice" ], []);
       ok
         (Record.update ~base_path ~keeper_name:"bob"
            (Record.removed ~base_path ~deleted:[] ~kept:[] ~legacy_work:(work "bob")
               ~legacy_present:true));
       is "and so did one that was removed" ([ work "alice"; build "alice"; work "bob" ], []);
       Out_channel.with_open_text (Record.path ~base_path ~keeper_name:"bob") (fun channel ->
         Out_channel.output_string channel "broken");
       is "a record that cannot be read is named" ([ work "alice"; build "alice" ], [ "bob" ]);
       Alcotest.check names "no volume was mounted" [] machine.read_on)
;;

let test_a_preserved_record_is_listed_once () =
  with_machine ~volumes:(fun ~base_path -> [ own ~base_path "alice" ])
    (fun ~base_path ~other:_ ~gone:_ machine ->
       let keeper_name = "alice" in
       let volume = own ~base_path keeper_name in
       note ~base_path ~keeper_name volume;
       ok
         (Record.update ~base_path ~keeper_name
            (Record.removed ~base_path ~deleted:[] ~kept:[ volume ]
               ~legacy_work:(work keeper_name) ~legacy_present:false));
       let primary = Record.path ~base_path ~keeper_name in
       Alcotest.(check (pair names names)) "the two record files count once in status"
         ([ volume ], []) (left_here ~base_path machine);
       let listing = read ~base_path machine in
       Alcotest.(check int) "the operator sees one volume" 1
         (List.length listing.Removal.volumes);
       Alcotest.(check names) "both files are readable" []
         (List.map fst listing.Removal.unreadable_records);
       Unix.unlink primary;
       Alcotest.(check (pair names names)) "status reports the missing primary once"
         ([], [ keeper_name ]) (left_here ~base_path machine);
       let listing = read ~base_path machine in
       Alcotest.(check names) "the operator list reports the missing primary once"
         [ keeper_name ] (List.map fst listing.Removal.unreadable_records);
       Alcotest.(check int) "the unreadable record supplies no volume" 0
         (List.length listing.Removal.volumes))
;;

let test_an_unreadable_inventory_is_not_empty () =
  with_machine ~volumes:(fun ~base_path -> [ own ~base_path "alice" ])
    (fun ~base_path ~other:_ ~gone:_ machine ->
       let keeper_name = "alice" in
       let volume = own ~base_path keeper_name in
       let directory = Filename.dirname (Record.path ~base_path ~keeper_name) in
       Alcotest.(check (pair names names)) "new workspace without records" ([], [])
         (left_here ~base_path machine);
       note ~base_path ~keeper_name volume;
       ok
         (Record.update ~base_path ~keeper_name
            (Record.removed ~base_path ~deleted:[] ~kept:[ volume ]
               ~legacy_work:(work keeper_name) ~legacy_present:false));
       let saved = directory ^ ".saved" in
       Unix.rename directory saved;
       Unix.symlink directory directory;
       Fun.protect
         ~finally:(fun () -> Unix.unlink directory; Unix.rename saved directory)
         (fun () ->
            let status =
              Removal.left_volumes ~run:(run machine) ~timeout_sec:5.0 ~base_path
                ~on_disk:(fun _ -> Alcotest.fail "a known size was reported")
            in
            let listing =
              Removal.read ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
                ~keeper_here:(keeper_here machine)
            in
            Alcotest.(check bool) "status cannot report zero" true (Result.is_error status);
            Alcotest.(check bool) "operator cannot see an empty inventory" true (Result.is_error listing);
            Alcotest.check outcomes "deletion reports the failure" [ volume, "failed" ]
              (delete ~base_path machine [ volume ]);
            Alcotest.check names "no volume was deleted" [] machine.deleted);
       Alcotest.(check (pair names names)) "the volume is visible again" ([ volume ], [])
         (left_here ~base_path machine))
;;

let test_a_workspace_that_is_gone () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice" ])
    (fun ~base_path ~other ~gone machine ->
       machine.claimed <- [ base_path; other; gone ];
       machine.left <- [ base_path ];
       let say workspace =
         Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
           ~keeper_here:(keeper_here machine) ~volume:(work "alice") ~workspace ~at:created_at
       in
       Alcotest.(check bool) "not one whose folder is there" true (Result.is_error (say other));
       Alcotest.(check bool) "nor one the volume does not name" true
         (Result.is_error (say "/never/named"));
       Alcotest.check names "nothing was written" [] (List.map fst machine.absences);
       ok (say gone);
       Alcotest.check names "written on the volume" [ gone ] (List.map fst machine.absences);
       Alcotest.check names "the earlier decision stands" [ base_path ] machine.left;
       Alcotest.check outcomes "the other one still holds it" [ work "alice", "held" ]
         (delete ~base_path machine [ work "alice" ]))
;;

let boot_without_record ~keeper_name machine base_path =
  let legacy_claims () =
    Claims.observe_apple_volume_workspaces ~run:(run machine) ~timeout_sec:5.0 ~base_path
      ~keeper_name ~volume_name:(work keeper_name) ~image:"image"
    |> Result.map_error (function
      | Claims.Claims_unreadable detail | Claims.Withdrawal_failed detail -> detail)
  in
  Choice.decide ~base_path ~keeper_name ~created_at ~record:(Ok None)
    ~listed:(Ok machine.volumes) ~legacy_claims
;;

let with_released_claim check =
  let keeper_name = "alice" in
  let volume = work keeper_name in
  with_machine ~volumes:(fun ~base_path:_ -> [ volume ]) (fun ~base_path ~other ~gone machine ->
    machine.claimed <- [ gone; other ];
    ok (Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path
          ~image:"image" ~keeper_here:(keeper_here machine) ~volume ~workspace:gone ~at:created_at);
    (* The folder came back and a 0.92 client removed its Keeper. That client
       only edited the claims array, leaving the separate absence file. *)
    Unix.mkdir gone 0o700;
    machine.claimed <- [ other ];
    Unix.rmdir gone;
    check ~base_path ~keeper_name ~volume ~other ~gone machine)
;;

let test_boot_retires_a_confirmation_without_a_claim () =
  with_released_claim (fun ~base_path ~keeper_name ~volume ~other ~gone machine ->
    let boot = boot_without_record ~keeper_name machine in
    Alcotest.(check bool) "the remaining claimant can boot" true (boot other = Choice.Use volume);
    Alcotest.check names "boot withdrew the retired confirmation" [] (List.map fst machine.absences);
    Alcotest.(check bool) "a newcomer is still asked about the remaining claimant" true
      (boot base_path = Choice.Ask (Choice.Shared { volume; others = [ other ] }));
    machine.claimed <- [ gone ];
    Alcotest.check outcomes "the next claim needs a new confirmation" [ volume, "held" ]
      (delete ~base_path machine [ volume ]);
    Alcotest.check names "no volume was deleted" [] machine.deleted)
;;

let test_an_older_release_leaves_a_stale_absence () =
  with_released_claim (fun ~base_path ~keeper_name:_ ~volume ~other ~gone machine ->
    Alcotest.check outcomes "the current claimant holds the volume" [ volume, "held" ]
      (delete ~base_path machine [ volume ]);
    Alcotest.check names "the check retired the old absence" [] (List.map fst machine.absences);
    Alcotest.check names "the remaining claim did not change" [ other ] machine.claimed;
    (* The old client claims the same path again, then the disk goes away. *)
    machine.claimed <- [ gone ];
    Alcotest.check outcomes "the next claim needs its own confirmation" [ volume, "held" ]
      (delete ~base_path machine [ volume ]);
    Alcotest.check names "no volume was deleted" [] machine.deleted)
;;

let test_a_listing_retires_a_confirmation_without_a_claim () =
  with_released_claim (fun ~base_path ~keeper_name:_ ~volume ~other:_ ~gone machine ->
    machine.claimed <- [];
    (match (read ~base_path machine).Removal.volumes with
     | [ { Removal.old = { Old.obstacles = [ Old.Nobody_named ]; _ }; _ } ] -> ()
     | _ -> Alcotest.fail "the stale absence must not count as a departure");
    Alcotest.check names "no stale absence remains on disk" [] (List.map fst machine.absences);
    machine.claimed <- [ gone ];
    Alcotest.check outcomes "the old confirmation cannot come back with the claim" [ volume, "held" ]
      (delete ~base_path machine [ volume ]);
    Alcotest.check names "no volume was deleted" [] machine.deleted)
;;

let test_a_changed_departure_stops_withdrawal () =
  with_released_claim (fun ~base_path ~keeper_name:_ ~volume ~other:_ ~gone machine ->
    machine.claimed <- [];
    let change_before_withdrawal ~timeout_sec argv =
      if List.exists (String.starts_with ~prefix:"MASC_VOLUME_GONE_ENTRY=") argv
      then (
        machine.absences <- [];
        machine.left <- [ gone ]);
      run machine ~timeout_sec argv
    in
    (match Removal.delete ~run:change_before_withdrawal ~timeout_sec:5.0 ~base_path ~image:"image"
             ~keeper_here:(keeper_here machine) ~volumes:[ volume ] with
     | [ _, Removal.Held [ Old.Unreadable _ ] ] -> ()
     | _ -> Alcotest.fail "a changed decision needs a fresh read");
    Alcotest.check names "the explicit departure stands" [ gone ] machine.left;
    Alcotest.check names "no volume was deleted" [] machine.deleted)
;;

let boot_and_count_questions ~run ~base_path ~keeper_name =
  let module Asking = Masc.Keeper_microvm_volume_asking in
  let run ~timeout_sec = function
    | [ "container"; "volume"; "inspect"; _ ] -> Unix.WEXITED 1, "", "size unavailable"
    | argv -> run ~timeout_sec argv
  in
  let boot =
    Asking.for_boot
      { Asking.run = run
      ; run_helper = (fun _ -> Alcotest.fail "no copy was requested")
      ; available_bytes = (fun _ -> Alcotest.fail "no source image was found")
      ; in_background = (fun _ -> Alcotest.fail "no background job was requested")
      ; timeout_sec = 5.0
      ; base_path
      ; keeper_name
      ; created_at
      ; image = "image"
      }
  in
  Alcotest.(check bool) "the new workspace did not start" true (Result.is_error boot);
  Masc.Keeper_ask_store.open_ask_count ~base_path ~keeper_name
;;

let test_return_during_another_withdrawal () =
  let keeper_name = "alice" in
  let volume = work keeper_name in
  let check first =
    with_machine ~volumes:(fun ~base_path:_ -> [ volume ]) (fun ~base_path ~other ~gone machine ->
      let released = Filename.concat other "released" in
      let keeper_here = keeper_here machine in
      let confirm workspace =
        ok (Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path
              ~image:"image" ~keeper_here ~volume ~workspace ~at:created_at)
      in
      machine.claimed <- [ gone; released ];
      confirm gone;
      confirm released;
      (* A 0.92 client released one claim. The other disk comes back while
         the helper retires the released claim's confirmation. *)
      machine.claimed <- [ gone ];
      let reconnect ~timeout_sec argv =
        let pending = List.mem_assoc released machine.absences in
        let result = run machine ~timeout_sec argv in
        if pending && not (List.mem_assoc released machine.absences) then Unix.mkdir gone 0o700;
        result
      in
      (match first with
       | `Boot ->
         Alcotest.(check int) "the returning claimant must be asked about" 1
           (boot_and_count_questions ~run:reconnect ~base_path ~keeper_name)
       | `Delete ->
         (match Removal.delete ~run:reconnect ~timeout_sec:5.0 ~base_path ~image:"image"
                  ~keeper_here ~volumes:[ volume ] with
          | [ _, Removal.Held [ Old.Held_by [ path, Old.Not_answered ] ] ] ->
            Alcotest.(check string) "the returned workspace holds it" gone path
          | _ -> Alcotest.fail "the returning claimant still needs its volume"));
      Alcotest.check names "both absences were retired" [] (List.map fst machine.absences);
      Unix.rmdir gone;
      Alcotest.check outcomes "a new absence needs a new confirmation" [ volume, "held" ]
        (delete ~base_path machine [ volume ]);
      Alcotest.check names "no deletion was attempted" [] machine.deleted;
      confirm gone;
      Alcotest.check outcomes "the new confirmation permits deletion" [ volume, "deleted" ]
        (delete ~base_path machine [ volume ]))
  in
  check `Delete;
  check `Boot
;;

let test_claim_changes_during_withdrawal () =
  with_released_claim (fun ~base_path ~keeper_name:_ ~volume ~other ~gone machine ->
    machine.left <- [ base_path ];
    machine.claimed <- [];
    let claim ~timeout_sec argv =
      let result = run machine ~timeout_sec argv in
      if not (List.mem_assoc gone machine.absences) then machine.claimed <- [ other ];
      result
    in
    (match Removal.delete ~run:claim ~timeout_sec:5.0 ~base_path ~image:"image"
             ~keeper_here:(keeper_here machine) ~volumes:[ volume ] with
     | [ _, Removal.Held [ Old.Unreadable _ ] ] -> ()
     | _ -> Alcotest.fail "the earlier claims cannot authorize deletion");
    Alcotest.check names "the new claim remains" [ other ] machine.claimed;
    Alcotest.check names "no deletion was attempted" [] machine.deleted;
    Alcotest.check names "a fresh inventory sees the claimant" [] (choosable (read ~base_path machine)))
;;

let test_a_shared_volume_is_held_when_its_workspace_returns () =
  let keeper_name = "alice" in
  let volume = work keeper_name and build = build keeper_name in
  let volumes = [ volume; build ] in
  let check first =
    with_machine ~volumes:(fun ~base_path:_ -> volumes) (fun ~base_path ~other:_ ~gone machine ->
      machine.claimed <- [ gone ];
      let confirm () =
        ok (Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path
              ~image:"image" ~keeper_here:(keeper_here machine) ~volume ~workspace:gone ~at:created_at)
      in
      confirm ();
      Alcotest.check names "confirmed absence frees the pair" volumes
        (choosable (read ~base_path machine));
      Unix.mkdir gone 0o700;
      let held label =
        Alcotest.check outcomes label [ build, "held"; volume, "held" ]
          (delete ~base_path machine volumes)
      in
      (match first with
       | `Returning_keeper ->
         let boot = boot_without_record ~keeper_name machine in
         Alcotest.(check bool) "the returning Keeper can use this volume" true
           (boot gone = Choice.Use volume);
         Alcotest.check names "the returning Keeper withdrew the mark" []
           (List.map fst machine.absences);
         Alcotest.(check bool) "another workspace cannot silently share it" true
           (boot base_path = Choice.Ask (Choice.Shared { volume; others = [ gone ] }))
       | `Question ->
         (* The disk is detached again before the operator lists or deletes anything. *)
         Alcotest.(check int) "the newcomer was asked about sharing" 1
           (boot_and_count_questions ~run:(run machine) ~base_path ~keeper_name)
       | `Listing ->
         Alcotest.check names "the folder holds both" [] (choosable (read ~base_path machine));
         Alcotest.check names "the listing withdrew the mark" [] (List.map fst machine.absences);
         held "the returning workspace still holds the pair after listing"
       | `Deletion -> held "the delete also checks the returning workspace");
      Alcotest.check names "the claim stays" [ gone ] machine.claimed;
      Alcotest.check names "only the absence is withdrawn" [] (List.map fst machine.absences);
      Unix.rmdir gone;
      held "a second disconnection needs another confirmation";
      Alcotest.check names "no delete command was issued" [] machine.deleted;
      confirm ();
      Alcotest.check outcomes "a new confirmation allows deletion"
        [ build, "deleted"; volume, "deleted" ] (delete ~base_path machine volumes))
  in
  check `Listing;
  check `Deletion;
  check `Returning_keeper;
  check `Question
;;

let test_an_unconfirmed_withdrawal_holds_the_shared_volume () =
  let volume = work "alice" in
  with_machine ~volumes:(fun ~base_path:_ -> [ volume ]) (fun ~base_path ~other:_ ~gone machine ->
    machine.claimed <- [ gone ];
    let keeper_here = keeper_here machine in
    ok (Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
          ~keeper_here ~volume ~workspace:gone ~at:created_at);
    Unix.mkdir gone 0o700;
    let fail_withdrawal ~timeout_sec argv =
      if List.exists (String.starts_with ~prefix:"MASC_VOLUME_GONE_ENTRY=") argv
      then Unix.WEXITED 1, "", "cannot write the marker"
      else run machine ~timeout_sec argv
    in
    Alcotest.(check int) "failed withdrawal stops before a choice is offered" 0
      (boot_and_count_questions ~run:fail_withdrawal ~base_path ~keeper_name:"alice");
    Alcotest.check names "the failed withdrawal is still pending" [ gone ]
      (List.map fst machine.absences);
    let listing =
      ok (Removal.read ~run:fail_withdrawal ~timeout_sec:5.0 ~base_path ~image:"image" ~keeper_here)
    in
    Alcotest.check names "the operator knows which Keeper still has a mark" [ "alice" ]
      (List.map fst listing.still_marked_gone);
    Alcotest.check names "nothing is offered" [] (choosable listing);
    (match Removal.delete ~run:fail_withdrawal ~timeout_sec:5.0 ~base_path ~image:"image"
             ~keeper_here ~volumes:[ volume ] with
     | [ _, Removal.Held [ Old.Unreadable _ ] ] -> ()
     | _ -> Alcotest.fail "a failed withdrawal must hold the volume");
    Alcotest.check names "no deletion was attempted" [] machine.deleted;
    Alcotest.check names "a fresh read still sees the folder" [] (choosable (read ~base_path machine));
    Alcotest.check names "the next listing cleared the mark" [] (List.map fst machine.absences))
;;

let test_an_incomplete_departure_cannot_free_a_shared_volume () =
  let volume = work "alice" in
  with_machine ~volumes:(fun ~base_path:_ -> [ volume ]) (fun ~base_path ~other ~gone:_ machine ->
    machine.claimed <- [ other ];
    List.iter
      (fun fields ->
         machine.absences <- [ other, `Assoc (("workspace", `String other) :: fields) ];
         Alcotest.check names "no valid departure was read" [] (choosable (read ~base_path machine));
         Alcotest.check outcomes "no authority to delete" [ volume, "held" ]
           (delete ~base_path machine [ volume ]))
      [ []; [ "reason", `String "workspace_gone" ]; [ "reason", `String "unknown" ] ];
    Alcotest.check names "no removal command" [] machine.deleted)
;;

(* The folder moved here from [gone], where its disk may only be missing. *)
let test_a_leftover_made_elsewhere () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [])
    (fun ~base_path ~other ~gone machine ->
       let first = own ~base_path:other "alice" in
       note ~base_path:other ~keeper_name:"alice" first;
       Unix.rename other gone;
       Unix.rmdir base_path;
       Unix.rename gone base_path;
       Masc.Keeper_fs.clear_dir_cache ();
       note ~base_path ~keeper_name:"alice" (own ~base_path "alice");
       machine.volumes <- [ first; own ~base_path "alice" ];
       let left () = fst (left_here ~base_path machine) in
       Alcotest.check names "the status counts it" [ first ] (left ());
       Unix.mkdir other 0o700;
       Alcotest.check names "a new workspace at that path may use it" [] (left ());
       Unix.rmdir other;
       let delete () = delete ~base_path machine [ first ] in
       Alcotest.check outcomes "nothing is at the path it was made at" [ first, "held" ] (delete ());
       let say workspace =
         Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
           ~keeper_here:(keeper_here machine) ~volume:first ~workspace ~at:created_at
       in
       Alcotest.(check bool) "another path does not free it" true (Result.is_error (say gone));
       ok (say other);
       Unix.mkdir other 0o700;
       Alcotest.check outcomes "a folder is there after all" [ first, "held" ] (delete ());
       Unix.rmdir other;
       Alcotest.check outcomes "and when it is out of sight again" [ first, "held" ] (delete ());
       ok (say other);
       let run_with_origin_return ~timeout_sec argv =
         match argv with
         | [ "container"; "list"; "--all"; "--format"; "json" ] ->
           Unix.mkdir other 0o700;
           run machine ~timeout_sec argv
         | _ -> run machine ~timeout_sec argv
       in
       (match
          Removal.delete ~run:run_with_origin_return ~timeout_sec:5.0 ~base_path ~image:"image"
            ~keeper_here:(keeper_here machine) ~volumes:[ first ]
        with
        | [ _, Removal.Held [ Old.Another_workspace_at path ] ] ->
          Alcotest.(check string) "the returning origin holds deletion" other path
        | _ -> Alcotest.fail "expected deletion to be held by the returning origin");
       Alcotest.check names "no volume removal was attempted" [] machine.deleted;
       Unix.rmdir other;
       Alcotest.check outcomes "the returning origin withdrew the confirmation"
         [ first, "held" ] (delete ());
       ok (say other);
       Alcotest.check outcomes "the operator says that path is gone" [ first, "deleted" ]
         (delete ());
       Alcotest.check names "the one in use stays" [ own ~base_path "alice" ] machine.volumes)
;;

let test_a_mark_that_cannot_be_taken_back () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [])
    (fun ~base_path ~other ~gone machine ->
       let first = own ~base_path:other "alice" in
       note ~base_path:other ~keeper_name:"alice" first;
       Unix.rename other gone;
       Unix.rmdir base_path;
       Unix.rename gone base_path;
       Masc.Keeper_fs.clear_dir_cache ();
       note ~base_path ~keeper_name:"alice" (own ~base_path "alice");
       machine.volumes <- [ first; own ~base_path "alice" ];
       ok
         (Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
            ~keeper_here:(keeper_here machine) ~volume:first ~workspace:other ~at:created_at);
       let still_marked () =
         let listing = read ~base_path machine in
         Answer.listing_to_json ~on_disk:(fun _ -> Ok 4096) listing
         |> Yojson.Safe.Util.member "still_marked_gone"
         |> Yojson.Safe.Util.to_list
         |> List.map (fun row -> Yojson.Safe.Util.(member "keeper" row |> to_string))
       in
       Alcotest.check names "nothing is there to take back" [] (still_marked ());
       Unix.mkdir other 0o700;
       (* A folder where the record's second file belongs, so that it cannot be written. *)
       let second_file = Record.path ~base_path ~keeper_name:"alice" ^ ".kept" in
       Sys.remove second_file;
       Unix.mkdir second_file 0o700;
       Alcotest.check names "the operator is told" [ "alice" ] (still_marked ());
       Alcotest.check outcomes "the volume is held while the folder is there" [ first, "held" ]
         (delete ~base_path machine [ first ]);
       Unix.rmdir second_file;
       Alcotest.check names "the next listing writes it" [] (still_marked ());
       Unix.rmdir other;
       Alcotest.check outcomes "and the volume stays held" [ first, "held" ]
         (delete ~base_path machine [ first ]))
;;

let test_a_keeper_here_may_start_on_it () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice" ])
    (fun ~base_path ~other ~gone:_ machine ->
       machine.claimed <- [ other ];
       machine.left <- [ other ];
       machine.keepers <- [ "alice" ];
       Alcotest.check outcomes "this workspace has a Keeper that did not start yet"
         [ work "alice", "held" ]
         (delete ~base_path machine [ work "alice" ]);
       machine.keepers <- [];
       Alcotest.check outcomes "it has none" [ work "alice", "deleted" ]
         (delete ~base_path machine [ work "alice" ]))
;;

let test_what_another_workspace_says () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice"; work "bob" ])
    (fun ~base_path ~other ~gone machine ->
       machine.claimed <- [ other; gone ];
       note ~base_path:other ~keeper_name:"alice" (work "alice");
       let standing keeper_name =
         (read ~base_path machine).Removal.volumes
         |> List.find (fun row -> String.equal row.Removal.keeper_name keeper_name)
         |> fun row -> row.Removal.old.Old.workspaces
       in
       Alcotest.(check bool) "its record names the volume" true
         (List.assoc other (standing "alice") = Old.Uses_it);
       Alcotest.(check bool) "it has no record" true
         (List.assoc other (standing "bob") = Old.Not_answered);
       Alcotest.(check bool) "nothing is at the path" true
         (List.assoc gone (standing "bob") = Old.Folder_missing))
;;

let test_a_downgraded_workspace_still_uses_the_old_volume () =
  let keeper_name = "alice" in
  let volume = work keeper_name in
  with_machine ~volumes:(fun ~base_path:_ -> [ volume ])
    (fun ~base_path ~other ~gone:_ machine ->
       let copy = own ~base_path:other keeper_name in
       machine.volumes <- [ volume; copy ];
       machine.claimed <- [ other ];
       machine.left <- [ other ];
       note ~base_path:other ~keeper_name copy;
       Alcotest.check names "the copy let the old volume go" [ volume ]
         (choosable (read ~base_path machine));
       (* The first version updates only the primary file after using the old volume. *)
       Fs_compat.save_file (Record.path ~base_path:other ~keeper_name)
         (Printf.sprintf
            {|{"workspace":%S,"used":{"volume":%S,"keeper_created_at":%S},"removal":"settled","leftovers":[]}|}
            (Record.workspace_of ~base_path:other) volume created_at);
       let selected =
         Option.bind (ok (Record.load ~base_path:other ~keeper_name)) (fun record ->
           Option.map (fun used -> used.Record.volume) record.Record.used)
       in
       Alcotest.(check (option string)) "boot still recovers the copy" (Some copy) selected;
       let listing = read ~base_path machine in
       let row =
         List.find
           (fun row -> String.equal row.Removal.old.Old.volume volume)
           listing.Removal.volumes
       in
       Alcotest.(check bool) "the other workspace uses the old volume" true
         (List.assoc_opt other row.Removal.old.Old.workspaces = Some Old.Uses_it);
       Alcotest.check names "the old volume is no longer offered" [] (choosable listing);
       Alcotest.check outcomes "deletion holds the old volume" [ volume, "held" ]
         (delete ~base_path machine [ volume ]);
       Alcotest.check names "no removal command" [] machine.deleted)
;;

let test_an_old_path_pointing_here () =
  let keeper_name = "alice" in
  let volume = work keeper_name and build = build keeper_name in
  let volumes = [ volume; build ] in
  with_machine ~volumes:(fun ~base_path:_ -> volumes) (fun ~base_path ~other:_ ~gone machine ->
    machine.claimed <- [ gone ];
    let say () =
      Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path ~image:"image"
        ~keeper_here:(keeper_here machine) ~volume ~workspace:gone ~at:created_at
    in
    let check_standing expected =
      let listing = read ~base_path machine in
      Alcotest.check names "both volumes stay listed" volumes
        (List.map (fun { Removal.old; _ } -> old.Old.volume) listing.Removal.volumes);
      List.iter
        (fun { Removal.old; _ } ->
           Alcotest.(check bool) "the claim keeps its name and uses this folder's record" true
             (old.Old.workspaces = [ gone, expected ]))
        listing.Removal.volumes
    in
    ok (say ());
    Unix.symlink gone gone;
    (match boot_without_record ~keeper_name machine base_path with
     | Choice.Unknown _ -> ()
     | Choice.Use _ | Choice.Make _ | Choice.Ask _ ->
       Alcotest.fail "an unreadable confirmation must stop boot");
    Alcotest.check names "no decision about an unreadable path" [ gone ]
      (List.map fst machine.absences);
    Unix.unlink gone;
    Unix.symlink (Unix.realpath base_path) gone;
    check_standing Old.Not_answered;
    Alcotest.check names "the folder is back" [] (List.map fst machine.absences);
    Alcotest.(check bool) "cannot certify a link to this folder as gone" true
      (Result.is_error (say ()));
    Alcotest.check names "no new confirmation" [] (List.map fst machine.absences);
    machine.left <- [ gone ];
    check_standing Old.Left;
    note ~base_path ~keeper_name volume;
    check_standing Old.Uses_it;
    Alcotest.check outcomes "this folder uses the pair again"
      [ build, "held"; volume, "held" ] (delete ~base_path machine volumes);
    Alcotest.check names "no removal command" [] machine.deleted;
    Unix.unlink gone)
;;

let test_a_departure_does_not_override_an_unreadable_return () =
  let volume = work "alice" in
  let volumes = [ volume; build "alice" ] in
  with_machine ~volumes:(fun ~base_path:_ -> volumes)
    (fun ~base_path ~other ~gone:_ machine ->
       machine.claimed <- [ base_path; other ];
       machine.left <- [ base_path; other ];
       Alcotest.check names "both workspaces left" volumes (choosable (read ~base_path machine));
       (* The other workspace chose the old volume again. Its next start has
          not yet replaced the departure on the volume. *)
       note ~base_path:other ~keeper_name:"alice" volume;
       let blocked () =
         let listing = read ~base_path machine in
         Alcotest.check names "each volume stays visible" volumes
           (List.map (fun { Removal.old; _ } -> old.Old.volume) listing.Removal.volumes);
         Alcotest.check names "nothing is offered" [] (choosable listing);
         List.iter
           (fun { Removal.old = { Old.workspaces; obstacles; _ }; _ } ->
              match List.assoc_opt other workspaces with
              | Some (Old.Unverified why) ->
                Alcotest.(check bool) "the reason is preserved" true
                  (obstacles = [ Old.Unreadable why ])
              | None | Some (Old.Uses_it | Old.Not_answered | Old.Folder_missing | Old.Left) ->
                Alcotest.fail "the unreadable workspace must hold both volumes")
           listing.Removal.volumes;
         Alcotest.(check bool) "an unreadable path cannot be declared gone" true
           (Result.is_error
              (Removal.workspace_is_gone ~run:(run machine) ~timeout_sec:5.0 ~base_path
                 ~image:"image" ~keeper_here:(keeper_here machine) ~volume ~workspace:other
                 ~at:created_at));
         Alcotest.check outcomes "deletion checks the records again"
           [ build "alice", "held"; volume, "held" ] (delete ~base_path machine volumes);
         Alcotest.check names "no removal command" [] machine.deleted
       in
       let path = Record.path ~base_path:other ~keeper_name:"alice" in
       let saved = In_channel.with_open_bin path In_channel.input_all in
       Out_channel.with_open_bin path (fun out -> output_string out "{");
       blocked ();
       Out_channel.with_open_bin path (fun out -> output_string out saved);
       let moved = other ^ "-moved" in
       Unix.rename other moved;
       Unix.symlink other other;
       Fun.protect ~finally:(fun () -> Unix.unlink other; Unix.rename moved other) blocked;
       let listing = read ~base_path machine in
       List.iter
         (fun { Removal.old; _ } ->
            Alcotest.(check bool) "the restored record shows a return" true
              (List.assoc_opt other old.Old.workspaces = Some Old.Uses_it))
         listing.Removal.volumes;
       Alcotest.check outcomes "the returning workspace holds the old volumes"
         [ build "alice", "held"; volume, "held" ] (delete ~base_path machine volumes);
       Alcotest.check names "both remain" volumes machine.volumes)
;;

let test_a_record_that_cannot_be_read () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice" ])
    (fun ~base_path ~other:_ ~gone:_ machine ->
       machine.claimed <- [ base_path ];
       machine.left <- [ base_path ];
       note ~base_path ~keeper_name:"alice" (own ~base_path "alice");
       Out_channel.with_open_bin (Record.path ~base_path ~keeper_name:"alice") (fun out ->
         output_string out "{");
       let listing = read ~base_path machine in
       Alcotest.check names "the Keeper is named" [ "alice" ]
         (List.map fst listing.Removal.unreadable_records);
       Alcotest.check names "its volume is held" [] (choosable listing);
       Alcotest.check outcomes "and is not deleted" [ work "alice", "held" ]
         (delete ~base_path machine [ work "alice" ]))
;;

let test_what_the_tool_is_asked () =
  let asked fields =
    match Answer.request_of_args (`Assoc fields) with
    | Ok Answer.Report -> "report"
    | Ok (Answer.Delete volumes) -> "delete " ^ String.concat " " volumes
    | Ok (Answer.Workspace_gone { volume; workspace }) -> workspace ^ " left " ^ volume
    | Error _ -> "refused"
  in
  let volume = "volume", `String "v" in
  let gone = "gone_workspace", `String "/gone" in
  let delete names = "delete", strings names in
  List.iter
    (fun (expected, fields) ->
       Alcotest.(check string) (Yojson.Safe.to_string (`Assoc fields)) expected (asked fields))
    [ "report", []
    ; "report", [ "image", `String "base" ]
    ; "delete a b", [ delete [ "a"; "b"; "a" ] ]
    ; "/gone left v", [ volume; gone ]
    ; "refused", [ delete [] ]
    ; "refused", [ "delete", `String "a" ]
    ; "refused", [ volume ]
    ; "refused", [ gone ]
    ; "refused", [ "volume", `String " "; gone ]
    ; "refused", [ delete [ "a" ]; volume; gone ]
    ; "refused", [ delete [ "a" ]; volume ]
    ]
;;

let test_what_the_tool_answers () =
  with_machine
    ~volumes:(fun ~base_path:_ -> [ work "alice"; work "bob" ])
    (fun ~base_path ~other:_ ~gone machine ->
       machine.claimed <- [ base_path; gone ];
       machine.left <- [ base_path ];
       let member = Yojson.Safe.Util.member in
       let on_disk volume = if volume = work "alice" then Ok 4096 else Error "no answer" in
       let rows =
         Answer.listing_to_json ~on_disk (read ~base_path machine)
         |> member "volumes"
         |> Yojson.Safe.Util.to_list
       in
       let row keeper_name =
         List.find (fun row -> member "keeper" row = `String keeper_name) rows
       in
       let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal in
       let is label expected field row = Alcotest.check json label expected (member field row) in
       is "its size" (`Int 4096) "size_bytes" (row "alice");
       is "a size that is not known" `Null "size_bytes" (row "bob");
       is "it may not go" (`Bool false) "can_delete" (row "alice");
       is "who is named on it"
         (`List
             (List.sort compare [ base_path, "left"; gone, "folder_missing" ]
              |> List.map (fun (path, standing) ->
                `Assoc [ "path", `String path; "standing", `String standing ])))
         "workspaces" (row "alice");
       (match member "obstacles" (row "alice") with
        | `List [ held ] -> is "what holds it" (`String "held_by") "kind" held
        | _ -> Alcotest.fail "one obstacle was expected");
       machine.left <- [ base_path; gone ];
       (match
          Answer.listing_to_json ~on_disk (read ~base_path machine) |> member "volumes"
        with
        | `List (first :: _) -> is "nothing holds it" (`Bool true) "can_delete" first
        | _ -> Alcotest.fail "volumes were expected"))
;;

let () =
  Alcotest.run "keeper_microvm_old_volume_removal"
    [ ( "removal"
      , [ Alcotest.test_case "only what is named is deleted" `Quick
            test_only_what_is_named_is_deleted
        ; Alcotest.test_case "it is judged again" `Quick test_it_is_judged_again
        ; Alcotest.test_case "an old volume is chosen during the probe" `Quick
            test_an_old_volume_is_chosen_during_the_probe
        ; Alcotest.test_case "a record appears during the claim read" `Quick
            test_a_record_appears_during_the_claim_read
        ; Alcotest.test_case "a departure needs the record that was judged" `Quick
            test_a_departure_needs_the_record_that_was_judged
        ; Alcotest.test_case "a deletion cannot clear a later record" `Quick
            test_a_deletion_cannot_clear_a_later_record
        ; Alcotest.test_case "a leftover leaves the record" `Quick
            test_a_leftover_leaves_the_record
        ; Alcotest.test_case "a retained source is not old while copying" `Quick
            test_a_retained_source_is_not_old_while_copying
        ; Alcotest.test_case "what Keepers here left" `Quick test_what_keepers_here_left
        ; Alcotest.test_case "a preserved record is listed once" `Quick
            test_a_preserved_record_is_listed_once
        ; Alcotest.test_case "an unreadable record directory prevents a clean report and deletion" `Quick
            test_an_unreadable_inventory_is_not_empty
        ; Alcotest.test_case "a workspace that is gone" `Quick test_a_workspace_that_is_gone
        ; Alcotest.test_case "an old client released a claim but left its absence entry" `Quick
            test_an_older_release_leaves_a_stale_absence
        ; Alcotest.test_case "boot retires a confirmation of an ended claim" `Quick
            test_boot_retires_a_confirmation_without_a_claim
        ; Alcotest.test_case "a new claim cannot inherit the last claim's confirmation" `Quick
            test_a_listing_retires_a_confirmation_without_a_claim
        ; Alcotest.test_case "a different departure took the stale confirmation's place" `Quick
            test_a_changed_departure_stops_withdrawal
        ; Alcotest.test_case "a disk returns during another withdrawal" `Quick
            test_return_during_another_withdrawal
        ; Alcotest.test_case "a claim appears during withdrawal" `Quick
            test_claim_changes_during_withdrawal
        ; Alcotest.test_case "a returning workspace holds both shared volumes" `Quick
            test_a_shared_volume_is_held_when_its_workspace_returns
        ; Alcotest.test_case "an unconfirmed withdrawal holds the shared volume" `Quick
            test_an_unconfirmed_withdrawal_holds_the_shared_volume
        ; Alcotest.test_case "an incomplete departure cannot free a shared volume" `Quick
            test_an_incomplete_departure_cannot_free_a_shared_volume
        ; Alcotest.test_case "a leftover made elsewhere" `Quick test_a_leftover_made_elsewhere
        ; Alcotest.test_case "a mark that cannot be taken back" `Quick
            test_a_mark_that_cannot_be_taken_back
        ; Alcotest.test_case "a Keeper here may start on it" `Quick
            test_a_keeper_here_may_start_on_it
        ; Alcotest.test_case "what another workspace says" `Quick
            test_what_another_workspace_says
        ; Alcotest.test_case "a downgraded workspace still uses the old volume" `Quick
            test_a_downgraded_workspace_still_uses_the_old_volume
        ; Alcotest.test_case "an old path pointing at this workspace" `Quick
            test_an_old_path_pointing_here
        ; Alcotest.test_case "a departure cannot override an unreadable return" `Quick
            test_a_departure_does_not_override_an_unreadable_return
        ; Alcotest.test_case "a record that cannot be read" `Quick
            test_a_record_that_cannot_be_read
        ] )
    ; ( "tool"
      , [ Alcotest.test_case "what it is asked" `Quick test_what_the_tool_is_asked
        ; Alcotest.test_case "what it answers" `Quick test_what_the_tool_answers
        ] )
    ]
;;
