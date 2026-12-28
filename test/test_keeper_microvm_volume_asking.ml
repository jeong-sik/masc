(* From a boot that cannot choose a volume to the operator's answer. A Keeper
   that starts on the wrong files, or that nobody can start again, is what this
   guards against. The container command line is a fake. *)

module Ask = Masc.Keeper_ask
module Asking = Masc.Keeper_microvm_volume_asking
module Microvm = Masc.Keeper_sandbox_microvm
module Record = Masc.Keeper_microvm_volume_record
module Store = Masc.Keeper_ask_store

let test_only_apple_guests_use_the_record () =
  let module Backend = Masc.Keeper_microvm_backend in
  let choices = None :: List.map Option.some Backend.all in
  let runtime = Alcotest.testable
      (fun fmt value -> Format.pp_print_string fmt (Backend.to_string value)) ( = ) in
  let check name profile expected =
    let accepted = List.filter (fun backend -> Asking.applies_to ~profile ~backend) choices in
    Alcotest.(check (list (option runtime))) name expected accepted
  in
  check "Apple guests only" Micro_vm [ Some Backend.Apple_container ];
  check "Docker ignores a leftover backend" Docker [];
  check "SSH ignores a leftover backend" Remote_ssh []
;;

let keeper_name = "alice"
let created_at = "2026-12-01T00:00:00Z"
let earlier = "2026-11-01T00:00:00Z"

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let legacy = ok (Microvm.work_volume_name ~keeper_name)
let own ~base_path = ok (Microvm.scoped_work_volume_name ~base_path ~keeper_name)
let copy ~base_path number = ok (Microvm.copy_work_volume_name ~base_path ~keeper_name ~number)

(* The container service, which every command needs. *)
type service =
  | Up
  | Refuses_the_copy
  | Loses_the_original
  | Stops_during_the_copy
  | Stopped

type listing =
  | Unavailable
  | On_disk of string list

type machine =
  { base_path : string
  ; mutable volumes : string list
  ; mutable listings : listing list
  ; mutable deletions : string list
  ; mutable claimed : string list
  ; mutable left : string list
  ; mutable free : int
  ; mutable jobs : (unit -> unit) list  (** Copies that were started. *)
  ; mutable marker_unreadable : bool
  ; mutable stops : bool  (** The server stops while the helper copies. *)
  ; mutable service : service
  }

let strings values = `List (List.map (fun value -> `String value) values)
let kibibytes_on_disk = 100

let run machine ~timeout_sec:_ argv =
  let json value = Unix.WEXITED 0, Yojson.Safe.to_string value, "" in
  match argv with
  | "container" :: _ when machine.service = Stopped -> Unix.WEXITED 1, "", "not running"
  | [ "container"; "volume"; "list"; "--format"; "json" ] ->
    let listed () = json (`List (List.map (fun id -> `Assoc [ "id", `String id ]) machine.volumes)) in
    (match machine.listings with
     | [] -> listed ()
     | next :: rest ->
       machine.listings <- rest;
       (match next with
        | Unavailable -> Unix.WEXITED 1, "", "listing unavailable"
        | On_disk volumes ->
          machine.volumes <- volumes;
          listed ()))
  | [ "container"; "list"; "--all"; "--format"; "json" ] -> json (`List [])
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
    machine.volumes <- name :: machine.volumes;
    Unix.WEXITED 0, "", ""
  | [ "container"; "volume"; "delete"; name ] ->
    machine.deletions <- name :: machine.deletions;
    machine.volumes <- List.filter (fun volume -> volume <> name) machine.volumes;
    Unix.WEXITED 0, "", ""
  | [ "container"; "delete"; "--force"; _ ] -> Unix.WEXITED 1, "", ""
  | "container" :: "run" :: _ when machine.marker_unreadable -> Unix.WEXITED 1, "", "busy"
  | "container" :: "run" :: _ ->
    json
      (`Assoc
         [ "claims", (if machine.claimed = [] then `Null else strings machine.claimed)
         ; ( "left"
           , `List
               (List.map
                  (fun workspace ->
                     `Assoc
                       [ "workspace", `String workspace
                       ; "reason", `String "copy"
                       ; "at", `String created_at
                       ])
                  machine.left) )
         ])
  | argv -> Alcotest.failf "unexpected command: %s" (String.concat " " argv)
;;

let run_helper machine argv =
  if machine.stops then raise (Eio.Cancel.Cancelled Exit);
  let target =
    List.find_map
      (fun arg ->
         match String.split_on_char ':' arg with
         | [ volume; "/masc-copy-target" ] -> Some volume
         | _ -> None)
      argv
    |> Option.get
  in
  match machine.service with
  | Up -> Unix.WEXITED 0, Printf.sprintf "copied %s\n" target, ""
  | Refuses_the_copy -> Unix.WEXITED 1, "", "no space"
  | Loses_the_original ->
    machine.volumes <- [ target ];
    Unix.WEXITED 1, "", "source disappeared"
  | Stops_during_the_copy | Stopped ->
    machine.service <- Stopped;
    Unix.WEXITED 1, "", "not running"
;;

let boot_with ~available_bytes machine =
  Asking.for_boot
    { Asking.run = run machine
    ; run_helper = run_helper machine
    ; available_bytes
    ; in_background =
        (fun job ->
          machine.jobs <- machine.jobs @ [ job ];
          Ok ())
    ; timeout_sec = 5.0
    ; base_path = machine.base_path
    ; keeper_name
    ; created_at
    ; image = "image"
    }
;;

let boot machine = boot_with ~available_bytes:(fun _ -> Ok machine.free) machine

let with_machine ?(volumes = [ legacy ]) ?(claimed = [ "/ws/other" ]) check =
  let base_path = Filename.temp_dir "masc-volume-asking" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       check
         { base_path
         ; volumes
         ; listings = []
         ; deletions = []
         ; claimed
         ; left = []
         ; free = kibibytes_on_disk * 1024
         ; jobs = []
         ; marker_unreadable = false
         ; stops = false
         ; service = Up
         })
;;

let refused label ~prefix = function
  | Ok volume -> Alcotest.failf "%s: the Keeper starts on %s" label volume
  | Error detail ->
    Alcotest.(check bool) (label ^ ": " ^ detail) true (String.starts_with ~prefix detail)
;;

let waits label machine = refused label ~prefix:"microvm_volume_choice_waiting" (boot machine)
let starts_on label volume machine = Alcotest.(check string) label volume (ok (boot machine))

let open_ask machine =
  match Store.open_asks ~base_path:machine.base_path ~keeper_name with
  | [ ask ] -> ask
  | asks -> Alcotest.failf "%d questions are open, not one" (List.length asks)
;;

let choices machine =
  match (open_ask machine).Ask.questions with
  | [] -> Alcotest.fail "the ask has no question"
  | question :: _ -> List.map (fun (choice : Ask.choice) -> choice.choice_id) question.choices
;;

let respond machine submissions =
  match
    Store.answer ~admit:(fun _ -> Ok ()) ~base_path:machine.base_path ~keeper_name
      ~ask_id:(open_ask machine).Ask.ask_id ~submissions
      ~responder:
        { Ask.surface = Masc.Surface_ref.Dashboard { session_id = None }
        ; actor_id = None
        ; display_name = None
        }
      ~now:1000.0
  with
  | Ok (_ : Ask.answer list) -> ()
  | Error failure -> Alcotest.fail (Store.answer_failure_to_string failure)
;;

let answer ?(also = []) machine choice =
  respond machine (("volume", Ask.Chose { choice_ids = [ choice ] }) :: also)
;;

let record machine =
  match ok (Record.load ~base_path:machine.base_path ~keeper_name) with
  | Some record -> record
  | None -> Alcotest.fail "there is no record"
;;

let context machine = Option.value (open_ask machine).Ask.context ~default:""

let replaces machine previous =
  Alcotest.(check bool) "a different question is open" false
    (String.equal previous (open_ask machine).Ask.ask_id);
  Alcotest.(check bool) "the notice identifies the actual failed request" true
    (Astring.String.is_infix ~affix:previous (context machine));
  Alcotest.(check int) "the old answer did not queue a second copy" 0
    (List.length machine.jobs)
;;

(* What it says of taking a copy. *)
let copying_says machine affix =
  let copying =
    List.concat_map (fun (question : Ask.question) -> question.choices)
      (open_ask machine).Ask.questions
    |> List.find (fun (choice : Ask.choice) -> String.equal choice.choice_id "copy")
  in
  Alcotest.(check bool) ("the copy says: " ^ affix) true
    (Astring.String.is_infix ~affix (Option.value copying.description ~default:""))
;;

let test_nothing_is_asked_when_it_is_clear () =
  with_machine ~volumes:[] (fun machine ->
    starts_on "a new Keeper" (own ~base_path:machine.base_path) machine;
    Alcotest.(check bool) "the volume is recorded before it is made" true
      ((record machine).Record.used
       = Some
           { Record.volume = own ~base_path:machine.base_path
           ; keeper_created_at = created_at
           ; state = Record.Making
           });
    Alcotest.(check int) "no question" 0
      (Store.open_ask_count ~base_path:machine.base_path ~keeper_name))
;;

let test_starting_empty () =
  with_machine (fun machine ->
    waits "another workspace is on the marker" machine;
    Alcotest.(check (list string)) "three answers" [ "copy"; "start_empty"; "keep" ]
      (choices machine);
    waits "until it is answered" machine;
    ignore (open_ask machine : Ask.ask);
    Alcotest.(check bool) "the status says why" true
      (Option.is_some (Asking.waiting ~base_path:machine.base_path ~keeper_name));
    answer machine "start_empty";
    starts_on "its own empty volume" (own ~base_path:machine.base_path) machine;
    Alcotest.(check (option string)) "the older one is told" (Some legacy)
      (Option.map
         (fun leaving -> leaving.Record.old_volume)
         (record machine).Record.leaving);
    Alcotest.(check (option string)) "nothing waits any more" None
      (Asking.waiting ~base_path:machine.base_path ~keeper_name))
;;

let test_staying_holds_until_another_workspace_comes () =
  with_machine (fun machine ->
    waits "shared" machine;
    answer machine "keep";
    starts_on "the volume it had" legacy machine;
    starts_on "without another question" legacy machine;
    machine.claimed <- [ "/ws/other"; "/ws/third" ];
    waits "a workspace the operator was not warned of" machine;
    machine.left <- [ "/ws/third" ];
    starts_on "it left again" legacy machine;
    Alcotest.(check int) "its question is withdrawn" 0
      (Store.open_ask_count ~base_path:machine.base_path ~keeper_name))
;;

let run_jobs machine =
  let jobs = machine.jobs in
  machine.jobs <- [];
  List.iter (fun job -> job ()) jobs
;;

let test_a_copy_runs_once_beside_the_turns () =
  with_machine (fun machine ->
    waits "shared" machine;
    answer machine "copy";
    let copying label = refused label ~prefix:"microvm_volume_copying" (boot machine) in
    copying "the copy starts";
    copying "and is not started twice";
    Alcotest.(check int) "one copy" 1 (List.length machine.jobs);
    run_jobs machine;
    starts_on "the copy" (copy ~base_path:machine.base_path 1) machine;
    Alcotest.(check bool) "the original is there" true (List.mem legacy machine.volumes))
;;

let test_a_failed_copy_asks_again () =
  with_machine (fun machine ->
    machine.free <- 0;
    waits "shared" machine;
    let first = (open_ask machine).Ask.ask_id in
    answer machine "copy";
    refused "the copy starts" ~prefix:"microvm_volume_copying" (boot machine);
    run_jobs machine;
    replaces machine first;
    Alcotest.(check bool) "it says what went wrong" true
      (Astring.String.is_infix ~affix:"microvm_volume_copy_failed" (context machine));
    waits "until it is answered" machine;
    answer machine "keep";
    starts_on "the Keeper starts without the room for a copy" legacy machine)
;;

let test_what_is_not_a_choice_is_asked_again () =
  with_machine (fun machine ->
    waits "shared" machine;
    respond machine [ "volume", Ask.Wrote "the second one" ];
    waits "a written answer" machine;
    let asked = (open_ask machine).Ask.ask_id in
    (match
       Store.withdraw ~base_path:machine.base_path ~keeper_name ~ask_id:asked ~reason:"no need"
         ~now:1000.0
     with
     | Ok () -> ()
     | Error failure -> Alcotest.fail (Store.withdraw_failure_to_string failure));
    waits "a question the Keeper withdrew" machine;
    Alcotest.(check bool) "is asked anew" false (asked = (open_ask machine).Ask.ask_id))
;;

let unfinished ?(number = 1) ?(given_up = false) machine =
  let base_path = machine.base_path in
  let copy = copy ~base_path number in
  let recorded =
    ok
      (Record.copying ~base_path ~created_at ~source:legacy ~copy ~given_up
         ~at:created_at
         (ok (Record.load ~base_path ~keeper_name)))
  in
  ok (Record.update ~base_path ~keeper_name (fun _ -> Some recorded));
  machine.volumes <- copy :: machine.volumes;
  copy
;;

let test_a_failure_is_told_when_the_marker_cannot_be_read () =
  with_machine (fun machine ->
    machine.free <- 0;
    waits "shared" machine;
    answer machine "copy";
    refused "the copy starts" ~prefix:"microvm_volume_copying" (boot machine);
    machine.marker_unreadable <- true;
    run_jobs machine;
    Alcotest.(check bool) "the question says what went wrong" true
      (Astring.String.is_infix ~affix:"microvm_volume_copy_failed" (context machine));
    let asked = (open_ask machine).Ask.ask_id in
    machine.marker_unreadable <- false;
    waits "until it is answered" machine;
    Alcotest.(check string) "and it is the same question" asked (open_ask machine).Ask.ask_id)
;;

let test_a_failure_during_the_copy_is_asked_about_once () =
  with_machine (fun machine ->
    waits "shared" machine;
    let shared = (open_ask machine).Ask.ask_id in
    answer machine "copy";
    refused "the copy starts" ~prefix:"microvm_volume_copying" (boot machine);
    machine.service <- Stops_during_the_copy;
    run_jobs machine;
    replaces machine shared;
    Alcotest.(check bool) "the question says what went wrong" true
      (Astring.String.is_infix ~affix:"microvm_volume_copy_failed" (context machine));
    let asked = (open_ask machine).Ask.ask_id in
    machine.service <- Up;
    waits "until it is answered" machine;
    Alcotest.(check string) "the next command asks the same" asked (open_ask machine).Ask.ask_id;
    answer machine "start_empty"
      ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "leave" ] } ];
    starts_on "only the new decision is applied" (own ~base_path:machine.base_path) machine;
    Alcotest.(check int) "the failed copy was not retried" 0 (List.length machine.jobs);
    Alcotest.(check bool) "the operator kept the unfinished copy" true
      (List.mem (copy ~base_path:machine.base_path 1) machine.volumes))
;;

let test_a_copy_that_stops_again_waits_for_the_operator () =
  with_machine ~claimed:[] (fun machine ->
    ignore (unfinished machine : string);
    waits "the copy did not finish" machine;
    let asked = (open_ask machine).Ask.ask_id in
    answer machine "copy" ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "leave" ] } ];
    refused "it starts over" ~prefix:"microvm_volume_copying" (boot machine);
    machine.stops <- true;
    (match run_jobs machine with
     | exception Eio.Cancel.Cancelled _ -> ()
     | () -> Alcotest.fail "the server did not stop");
    waits "after the restart" machine;
    Alcotest.(check int) "no copy starts by itself" 0 (List.length machine.jobs);
    Alcotest.(check bool) "a new question" false (asked = (open_ask machine).Ask.ask_id))
;;

let test_a_removed_keeper_is_not_asked_for () =
  with_machine (fun machine ->
    waits "shared" machine;
    answer machine "copy";
    refused "the copy starts" ~prefix:"microvm_volume_copying" (boot machine);
    ok (Record.note_keeper_removed ~base_path:machine.base_path ~keeper_name);
    run_jobs machine;
    Alcotest.(check int) "nothing is asked" 0
      (Store.open_ask_count ~base_path:machine.base_path ~keeper_name);
    Alcotest.(check (list string)) "and nothing is copied" [ legacy ] machine.volumes)
;;

let test_an_unfinished_copy_goes_when_the_operator_says_so () =
  let after label deletion ~still_there =
    with_machine ~claimed:[] (fun machine ->
      let copy = unfinished machine in
      (* Just under 0.05 GiB, and over it with what the unfinished copy takes. *)
      machine.free <- 53_687_000;
      waits (label ^ ": the copy did not finish") machine;
      copying_says machine "지금 0.1 GiB 남아 있습니다";
      answer machine "start_empty"
        ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ deletion ] } ];
      starts_on (label ^ ": an empty volume") (own ~base_path:machine.base_path) machine;
      Alcotest.(check bool) (label ^ ": on disk") still_there (List.mem copy machine.volumes);
      Alcotest.(check bool) (label ^ ": on the list") still_there
        (Record.left_behind (Some (record machine)) ~volume:copy);
      Alcotest.(check bool) (label ^ ": the original stays") true
        (List.mem legacy machine.volumes))
  in
  after "delete" "delete" ~still_there:false;
  after "leave" "leave" ~still_there:true
;;

let test_the_operator_deletes_only_the_named_copy () =
  with_machine ~claimed:[] (fun machine ->
    let first = unfinished machine in
    waits "first copy" machine;
    answer machine "keep" ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "leave" ] } ];
    starts_on "the operator kept the original" legacy machine;
    let second = unfinished ~number:2 machine in
    waits "another copy of the same original" machine;
    answer machine "start_empty"
      ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "delete" ] } ];
    starts_on "an empty volume" (own ~base_path:machine.base_path) machine;
    let retained = Some (record machine) in
    Alcotest.(check bool) "first copy on disk" true (List.mem first machine.volumes);
    Alcotest.(check bool) "second copy gone" false (List.mem second machine.volumes);
    Alcotest.(check (list string)) "only the first copy is still recorded" [ first ]
      (Record.partial_copies retained))
;;

let test_a_deletion_answer_cannot_follow_a_changed_destination () =
  with_machine ~claimed:[] (fun machine ->
    let first = unfinished machine in
    waits "the first copy" machine;
    let previous = (open_ask machine).Ask.ask_id in
    answer machine "start_empty"
      ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "delete" ] } ];
    (* Keep the source, creation time and choice time identical. *)
    let second = unfinished ~number:2 ~given_up:true machine in
    waits "a different destination needs a new answer" machine;
    Alcotest.(check bool) "a different question" false
      (String.equal previous (open_ask machine).Ask.ask_id);
    Alcotest.(check (option string)) "the second copy is still pending" (Some second)
      (record machine).Record.copying_to;
    Alcotest.(check bool) "neither copy was deleted" true
      (List.mem first machine.volumes && List.mem second machine.volumes))
;;

let test_a_queued_retry_cannot_clear_a_new_destination () =
  with_machine ~claimed:[] (fun machine ->
    let first = unfinished machine in
    waits "a retry is offered" machine;
    answer machine "copy" ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "leave" ] } ];
    refused "the retry is queued" ~prefix:"microvm_volume_copying" (boot machine);
    let second = unfinished ~number:2 ~given_up:true machine in
    run_jobs machine;
    Alcotest.(check (option string)) "the second copy still needs an answer" (Some second)
      (record machine).Record.copying_to;
    Alcotest.(check (list string)) "no copy was cleared" [ second; first; legacy ] machine.volumes;
    ignore (open_ask machine : Ask.ask))
;;

let test_a_removed_keepers_files_are_not_taken_over () =
  let with_unmarked check =
    with_machine ~volumes:[] (fun machine ->
      let base_path = machine.base_path in
      let volume = own ~base_path in
      machine.volumes <- [ volume ];
      ok (Record.note_in_use ~base_path ~keeper_name ~created_at:earlier ~volume);
      waits "a Keeper of this name was here" machine;
      Alcotest.(check (list string)) "two answers" [ "keep"; "start_empty" ] (choices machine);
      check machine ~volume)
  in
  with_unmarked (fun machine ~volume ->
    answer machine "keep";
    starts_on "on its files" volume machine);
  with_unmarked (fun machine ~volume ->
    answer machine "start_empty";
    starts_on "on another volume"
      (ok
         (Microvm.numbered_work_volume_name ~base_path:machine.base_path ~keeper_name ~number:1))
      machine;
    Alcotest.(check bool) "the files stay" true (List.mem volume machine.volumes))
;;

let test_a_volume_that_is_gone () =
  let with_gone check =
    with_machine ~volumes:[] (fun machine ->
      let base_path = machine.base_path in
      let volume = own ~base_path in
      ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume);
      waits "its volume is gone" machine;
      Alcotest.(check (list string)) "one answer" [ "start_empty" ] (choices machine);
      check machine ~volume)
  in
  with_gone (fun machine ~volume ->
    machine.volumes <- [ volume ];
    starts_on "it was put back" volume machine;
    Alcotest.(check int) "no answer is needed" 0
      (Store.open_ask_count ~base_path:machine.base_path ~keeper_name));
  with_gone (fun machine ~volume ->
    answer machine "start_empty";
    starts_on "a new one of its name" volume machine)
;;

let choose_again machine =
  Asking.choose_again ~run:(run machine)
    ~available_bytes:(fun _ -> Ok machine.free)
    ~timeout_sec:5.0 ~base_path:machine.base_path ~keeper_name ~created_at
;;

let choose_other machine choice =
  respond machine [ "other_volume", Ask.Chose { choice_ids = [ choice ] } ]
;;

let test_an_answer_can_be_changed_to_another_volume () =
  with_machine (fun machine ->
    let base_path = machine.base_path in
    let own = own ~base_path in
    waits "shared" machine;
    refused "the first question comes first" ~prefix:"microvm_volume_choice_waiting"
      (choose_again machine);
    answer machine "start_empty";
    starts_on "an empty volume" own machine;
    machine.volumes <- own :: machine.volumes;
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:own);
    let asked = ok (choose_again machine) in
    Alcotest.(check (list string)) "the older volume is still there"
      [ "stay"; "use:" ^ legacy; "start_empty" ]
      (choices machine);
    Alcotest.(check string) "it is asked once" asked (ok (choose_again machine));
    starts_on "the Keeper does not wait for the answer" own machine;
    Alcotest.(check (option string)) "and its status does not say so" None
      (Asking.waiting ~base_path ~keeper_name);
    choose_other machine ("use:" ^ legacy);
    waits "the other workspace is warned of again" machine;
    answer machine "keep";
    starts_on "the older volume" legacy machine;
    Alcotest.(check bool) "the other one stays on disk" true (List.mem own machine.volumes);
    Alcotest.(check bool) "and is on the list" true
      (Record.left_behind (Some (record machine)) ~volume:own))
;;

let test_a_shared_volume_can_be_copied_later () =
  with_machine (fun machine ->
    waits "shared" machine;
    answer machine "keep";
    starts_on "the volume it had" legacy machine;
    let first = ok (choose_again machine) in
    Alcotest.(check (list string)) "it can be copied" [ "stay"; "copy"; "start_empty" ]
      (choices machine);
    let room = machine.free in
    machine.free <- 0;
    let copy_it label =
      choose_other machine "copy";
      refused label ~prefix:"microvm_volume_copying" (boot machine);
      run_jobs machine
    in
    copy_it "a copy without room";
    starts_on "the Keeper goes on" legacy machine;
    replaces machine first;
    Alcotest.(check bool) "with what went wrong" true
      (Astring.String.is_infix ~affix:"microvm_volume_copy_failed" (context machine));
    machine.free <- room;
    copy_it "a copy with room";
    starts_on "the copy" (copy ~base_path:machine.base_path 1) machine;
    Alcotest.(check int) "nothing is asked any more" 0
      (Store.open_ask_count ~base_path:machine.base_path ~keeper_name))
;;

(* The Keeper works on a volume it shares, and the operator chooses a copy of it. *)
let with_copy_chosen_later check =
  with_machine (fun machine ->
    waits "shared" machine;
    answer machine "keep";
    starts_on "the volume it had" legacy machine;
    ignore (ok (choose_again machine) : string);
    choose_other machine "copy";
    refused "the copy starts" ~prefix:"microvm_volume_copying" (boot machine);
    check machine ~copy:(copy ~base_path:machine.base_path 1))
;;

let goes_on machine =
  starts_on "the Keeper goes on" legacy machine;
  Alcotest.(check int) "no copy starts by itself" 0 (List.length machine.jobs);
  Alcotest.(check (option string)) "nothing waits" None
    (Asking.waiting ~base_path:machine.base_path ~keeper_name)
;;

let says machine affix =
  Alcotest.(check bool) ("the question says: " ^ affix) true
    (Astring.String.is_infix ~affix (context machine))
;;

let test_a_copy_chosen_later_that_fails () =
  with_copy_chosen_later (fun machine ~copy ->
    machine.service <- Refuses_the_copy;
    run_jobs machine;
    says machine "microvm_volume_copy_failed";
    Alcotest.(check bool) "the half copy is gone" false (List.mem copy machine.volumes);
    Alcotest.(check bool) "also from the list" false
      (Record.names (Some (record machine)) ~volume:copy);
    machine.service <- Up;
    goes_on machine;
    choose_other machine "copy";
    refused "it is tried again" ~prefix:"microvm_volume_copying" (boot machine);
    run_jobs machine;
    starts_on "the copy" copy machine);
  with_copy_chosen_later (fun machine ~copy ->
    machine.service <- Stops_during_the_copy;
    run_jobs machine;
    says machine "microvm_volume_copy_failed";
    let asked = (open_ask machine).Ask.ask_id in
    Alcotest.(check (option string)) "the failed copy remains pending without an inventory"
      (Some copy) (record machine).Record.copying_to;
    machine.service <- Up;
    goes_on machine;
    Alcotest.(check string) "it is asked once" asked (open_ask machine).Ask.ask_id;
    Alcotest.(check (list string)) "only after the original is confirmed" [ copy ] machine.deletions)
;;

let test_a_copy_chosen_later_when_the_server_stops () =
  let stopped check =
    with_copy_chosen_later (fun machine ~copy ->
      machine.stops <- true;
      (* Just under 0.05 GiB, and over it with what the half copy takes. *)
      machine.free <- 53_687_000;
      (match run_jobs machine with
       | exception Eio.Cancel.Cancelled _ -> ()
       | () -> Alcotest.fail "the server did not stop");
      check machine;
      says machine "서버가 꺼졌습니다";
      copying_says machine "지금 0.1 GiB 남아 있습니다";
      Alcotest.(check bool) "the half copy is gone" false (List.mem copy machine.volumes))
  in
  stopped goes_on;
  stopped (fun machine -> ignore (ok (choose_again machine) : string))
;;

let test_a_failed_copy_has_one_question_when_its_source_disappears () =
  with_copy_chosen_later (fun machine ~copy ->
    let base_path = machine.base_path in
    machine.service <- Loses_the_original;
    run_jobs machine;
    (* Check before the next boot, which withdraws stale questions. *)
    Alcotest.(check int) "only the blocking decision was sent" 1
      (Store.open_ask_count ~base_path ~keeper_name);
    let pending = (open_ask machine).Ask.ask_id in
    Alcotest.(check (list string)) "the missing original cannot be kept or copied"
      [ "start_empty" ] (choices machine);
    Alcotest.(check (option string)) "this decision still names the surviving copy"
      (Some copy) (record machine).Record.copying_to;
    machine.service <- Stopped;
    refused "another listing failure" ~prefix:"microvm_volume_unknown" (boot machine);
    Alcotest.(check int) "the outage did not add another question" 1
      (Store.open_ask_count ~base_path ~keeper_name);
    machine.service <- Up;
    waits "the original is still absent" machine;
    Alcotest.(check string) "the first question still owns the choice" pending
      (open_ask machine).Ask.ask_id;
    answer machine "start_empty" ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "leave" ] } ];
    starts_on "the choice starts a new work volume" (own ~base_path) machine;
    Alcotest.(check int) "the decision is settled" 0 (Store.open_ask_count ~base_path ~keeper_name);
    Alcotest.(check (list string)) "the only copy remains" [ copy ] machine.volumes;
    Alcotest.(check (list string)) "no automatic deletion" [] machine.deletions)
;;

(* After a restart of the host, the container service can be up later than the
   server. *)
let test_a_copy_chosen_later_when_the_host_stops () =
  let stopped first_try =
    with_copy_chosen_later (fun machine ~copy ->
      machine.stops <- true;
      (match run_jobs machine with
       | exception Eio.Cancel.Cancelled _ -> ()
       | () -> Alcotest.fail "the server did not stop");
      machine.stops <- false;
      machine.service <- Stopped;
      first_try machine;
      says machine "서버가 꺼졌습니다";
      let asked = (open_ask machine).Ask.ask_id in
      Alcotest.(check (option string)) "the outage preserves the copy marker"
        (Some copy) (record machine).Record.copying_to;
      Alcotest.(check bool) "and the copy" true (List.mem copy machine.volumes);
      machine.service <- Up;
      goes_on machine;
      Alcotest.(check string) "it is asked once" asked (open_ask machine).Ask.ask_id;
      Alcotest.(check (list string)) "the confirmed original remains" [ legacy ] machine.volumes;
      Alcotest.(check (list string)) "only the copy was deleted" [ copy ] machine.deletions)
  in
  stopped (fun machine ->
    refused "the service is not up" ~prefix:"microvm_volume_unknown" (boot machine));
  stopped (fun machine ->
    Alcotest.(check bool) "the service is not up" true (Result.is_error (choose_again machine)))
;;

let interrupt_copy machine =
  machine.stops <- true;
  (match run_jobs machine with
   | exception Eio.Cancel.Cancelled _ -> ()
   | () -> Alcotest.fail "the server did not stop");
  machine.stops <- false
;;

let test_unknown_or_missing_original_keeps_the_interrupted_copy () =
  let check first_try =
    with_copy_chosen_later (fun machine ~copy ->
      interrupt_copy machine;
      machine.listings <- [ Unavailable; On_disk [ copy ] ];
      Alcotest.(check bool) "the failed listing cannot authorize a choice" true
        (Result.is_error (first_try machine));
      let notice = (open_ask machine).Ask.ask_id in
      Alcotest.(check (option string)) "the notice and marker coexist"
        (Some copy) (record machine).Record.copying_to;
      Alcotest.(check (list string)) "nothing was deleted without an inventory" [] machine.deletions;
      waits "the next listing contains only the copy" machine;
      Alcotest.(check bool) "the source is no longer offered" false
        (String.equal notice (open_ask machine).Ask.ask_id);
      Alcotest.(check (list string)) "no keep or retry of a missing original" [ "start_empty" ]
        (choices machine);
      Alcotest.(check (option string)) "the choice still owns this copy"
        (Some copy) (record machine).Record.copying_to;
      answer machine "start_empty" ~also:[ "unfinished_copy", Ask.Chose { choice_ids = [ "leave" ] } ];
      starts_on "the chosen empty volume" (own ~base_path:machine.base_path) machine;
      Alcotest.(check (list string)) "the only surviving copy stays" [ copy ] machine.volumes;
      Alcotest.(check bool) "it remains discoverable" true
        (Record.left_behind (Some (record machine)) ~volume:copy);
      Alcotest.(check (list string)) "no delete request" [] machine.deletions)
  in
  check boot;
  check choose_again;
  with_copy_chosen_later (fun machine ~copy ->
    interrupt_copy machine;
    machine.listings <- [ On_disk machine.volumes; On_disk [ copy ] ];
    waits "the original disappeared while saving the notice and stopping the helper" machine;
    Alcotest.(check (list string)) "only a new volume can be chosen" [ "start_empty" ] (choices machine);
    Alcotest.(check (option string)) "the last listing controls retirement of the marker"
      (Some copy) (record machine).Record.copying_to;
    Alcotest.(check (list string)) "the copy is still on disk" [ copy ] machine.volumes;
    Alcotest.(check (list string)) "no stale delete" [] machine.deletions)
;;

let test_an_interrupted_copy_waits_for_its_question_to_be_saved () =
  with_copy_chosen_later (fun machine ~copy ->
    let base_path = machine.base_path in
    interrupt_copy machine;
    let log = Store.log_path ~base_path ~keeper_name in
    let saved = log ^ ".saved" in
    (* The list of questions has been read. Break the append while the room
       for the copy is measured, before the question goes on the log. *)
    let block_append _ =
      Unix.rename log saved;
      Unix.mkdir log 0o700;
      Ok machine.free
    in
    let still_working result =
      Alcotest.(check string) "the original is usable" legacy (ok result);
      ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:legacy);
      Alcotest.(check (option string)) "the interrupted destination is still recorded"
        (Some copy) (record machine).Record.copying_to;
      Alcotest.(check bool) "the copy is not cleaned up yet" true (List.mem copy machine.volumes);
      Alcotest.(check int) "the old answer has not started another copy" 0 (List.length machine.jobs)
    in
    still_working (boot_with ~available_bytes:block_append machine);
    still_working (boot machine);
    Unix.rmdir log;
    Unix.rename saved log;
    goes_on machine;
    says machine "서버가 꺼졌습니다";
    let asked = (open_ask machine).Ask.ask_id in
    Alcotest.(check (option string)) "the notice now owns the interruption" None
      (record machine).Record.copying_to;
    Alcotest.(check bool) "the copy is cleaned up" false (List.mem copy machine.volumes);
    goes_on machine;
    Alcotest.(check string) "only one question was written" asked (open_ask machine).Ask.ask_id)
;;

let test_an_answer_while_the_copy_marker_cannot_be_cleared () =
  with_copy_chosen_later (fun machine ~copy ->
    let base_path = machine.base_path in
    interrupt_copy machine;
    (* The notice can be saved but the volume record cannot. The last
       committed record remains readable throughout. *)
    let kept = Record.path ~base_path ~keeper_name ^ ".kept" in
    Sys.remove kept;
    Unix.mkdir kept 0o700;
    refused "cannot clear the marker" ~prefix:"microvm_volume_unknown" (boot machine);
    let answered = (open_ask machine).Ask.ask_id in
    choose_other machine "copy";
    Alcotest.(check (option string)) "the marker remains" (Some copy)
      (record machine).Record.copying_to;
    Alcotest.(check bool) "the unfinished volume remains" true (List.mem copy machine.volumes);
    Unix.rmdir kept;
    goes_on machine;
    let replacement = (open_ask machine).Ask.ask_id in
    Alcotest.(check bool) "a fresh decision is needed" false (String.equal answered replacement);
    Alcotest.(check bool) "identifies the superseded answer" true
      (Astring.String.is_infix ~affix:answered (context machine));
    Alcotest.(check (option string)) "the marker was cleared" None
      (record machine).Record.copying_to;
    Alcotest.(check bool) "only the unfinished volume is gone" false (List.mem copy machine.volumes);
    goes_on machine;
    Alcotest.(check string) "the same decision stays open" replacement (open_ask machine).Ask.ask_id;
    choose_other machine "start_empty";
    starts_on "only the new choice takes effect" (own ~base_path) machine;
    Alcotest.(check bool) "the original stays" true (List.mem legacy machine.volumes))
;;

let test_an_answer_that_does_not_apply () =
  with_machine (fun machine ->
    let own = own ~base_path:machine.base_path in
    waits "shared" machine;
    answer machine "start_empty";
    starts_on "an empty volume" own machine;
    machine.volumes <- own :: machine.volumes;
    ok (Record.note_in_use ~base_path:machine.base_path ~keeper_name ~created_at ~volume:own);
    let answered = ok (choose_again machine) in
    choose_other machine "start_empty";
    ignore (ok (choose_again machine) : string);
    Alcotest.(check bool) "identifies the superseded answer" true
      (Astring.String.is_infix ~affix:answered (context machine));
    starts_on "the answer before it is not used" own machine;
    choose_other machine ("use:" ^ legacy);
    machine.volumes <- [ own ];
    starts_on "the chosen volume is gone" own machine;
    says machine "이제 없습니다";
    Alcotest.(check (list string)) "and not offered" [ "stay"; "start_empty" ] (choices machine))
;;

let test_staying_and_having_nothing_to_choose () =
  with_machine ~volumes:[] (fun machine ->
    let base_path = machine.base_path in
    let own = own ~base_path in
    refused "it never started" ~prefix:"microvm_volume_nothing_to_choose" (choose_again machine);
    machine.volumes <- [ own ];
    ok (Record.note_in_use ~base_path ~keeper_name ~created_at ~volume:own);
    ignore (ok (choose_again machine) : string);
    choose_other machine "stay";
    starts_on "the same volume" own machine;
    starts_on "and once more" own machine;
    Alcotest.(check int) "no question is left" 0
      (Store.open_ask_count ~base_path ~keeper_name))
;;

let () =
  Alcotest.run "keeper_microvm_volume_asking"
    [ ( "boot"
      , [ Alcotest.test_case "only Apple guests use the record" `Quick
            test_only_apple_guests_use_the_record
        ; Alcotest.test_case "nothing is asked when it is clear" `Quick
            test_nothing_is_asked_when_it_is_clear
        ; Alcotest.test_case "starting empty" `Quick test_starting_empty
        ; Alcotest.test_case "staying holds until another workspace comes" `Quick
            test_staying_holds_until_another_workspace_comes
        ; Alcotest.test_case "a copy runs once, beside the turns" `Quick
            test_a_copy_runs_once_beside_the_turns
        ; Alcotest.test_case "a failed copy asks again" `Quick test_a_failed_copy_asks_again
        ; Alcotest.test_case "a failure is told when the marker cannot be read" `Quick
            test_a_failure_is_told_when_the_marker_cannot_be_read
        ; Alcotest.test_case "a failure during the copy is asked about once" `Quick
            test_a_failure_during_the_copy_is_asked_about_once
        ; Alcotest.test_case "a copy that stops again waits for the operator" `Quick
            test_a_copy_that_stops_again_waits_for_the_operator
        ; Alcotest.test_case "a removed Keeper is not asked for" `Quick
            test_a_removed_keeper_is_not_asked_for
        ; Alcotest.test_case "what is not a choice is asked again" `Quick
            test_what_is_not_a_choice_is_asked_again
        ; Alcotest.test_case "an unfinished copy goes when the operator says so" `Quick
            test_an_unfinished_copy_goes_when_the_operator_says_so
        ; Alcotest.test_case "delete only the named copy" `Quick
            test_the_operator_deletes_only_the_named_copy
        ; Alcotest.test_case "a deletion answer cannot follow a changed destination" `Quick
            test_a_deletion_answer_cannot_follow_a_changed_destination
        ; Alcotest.test_case "a queued retry cannot clear a new destination" `Quick
            test_a_queued_retry_cannot_clear_a_new_destination
        ; Alcotest.test_case "a removed Keeper's files are not taken over" `Quick
            test_a_removed_keepers_files_are_not_taken_over
        ; Alcotest.test_case "a volume that is gone" `Quick test_a_volume_that_is_gone
        ] )
    ; ( "choosing again"
      , [ Alcotest.test_case "another volume" `Quick
            test_an_answer_can_be_changed_to_another_volume
        ; Alcotest.test_case "a copy of a shared volume" `Quick
            test_a_shared_volume_can_be_copied_later
        ; Alcotest.test_case "a copy that fails" `Quick test_a_copy_chosen_later_that_fails
        ; Alcotest.test_case "a copy when the server stops" `Quick
            test_a_copy_chosen_later_when_the_server_stops
        ; Alcotest.test_case "a failed copy with a missing source has only the blocking question" `Quick
            test_a_failed_copy_has_one_question_when_its_source_disappears
        ; Alcotest.test_case "a copy when the host stops" `Quick
            test_a_copy_chosen_later_when_the_host_stops
        ; Alcotest.test_case "an unavailable listing or a missing original keeps the copy" `Quick
            test_unknown_or_missing_original_keeps_the_interrupted_copy
        ; Alcotest.test_case "an interrupted copy waits for its question to be saved" `Quick
            test_an_interrupted_copy_waits_for_its_question_to_be_saved
        ; Alcotest.test_case "an answer while the copy marker cannot be cleared" `Quick
            test_an_answer_while_the_copy_marker_cannot_be_cleared
        ; Alcotest.test_case "an answer that does not apply" `Quick
            test_an_answer_that_does_not_apply
        ; Alcotest.test_case "staying, and nothing to choose" `Quick
            test_staying_and_having_nothing_to_choose
        ] )
    ]
;;
