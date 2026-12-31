(** An add-on's exact request sent out as the event [out.exact:grade], and what
    its host reads of the walks that took it ([Masc.Patchbay_exact_ring]). *)

open Masc
module Answers = Patch_walk_answer_store
module K = Patch_walk_key
module Laws = Patch_walk_laws
module R = Patch_walk_receipt_record
module Rc = Patch_walk_receipt
module Rings = Lane_addon_exact_rings
module Store_error = Patch_walk_store_error

let require = function Ok value -> value | Error detail -> Alcotest.fail detail

let stored = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Store_error.to_string error)

(* A workspace of a running server: its fibers take what a ring posts. *)
let with_server f =
  let base_path = Filename.temp_dir "patchbay-exact-ring-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_server_eio_ready @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 20. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
  @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  List.iter
    (Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None)
    [ "judge"; "reader" ];
  f ~base_path ~config

let asked ?(request_id = "r1") ~config ring : Rings.asked =
  { config
  ; run_id = "desk"
  ; installation_id = "quiz"
  ; request_id
  ; output_id = "grade"
  ; request_digest = String.make 64 'a'
  ; ring
  }

let patch_id = "judging"

(* Two walks, a Gate that lets everything on unless [gate] says otherwise, and
   [cables]. *)
let save_patch ?(gate = "true") ~base_path cables =
  let cable (id, from, to_) =
    Printf.sprintf
      "[[cables]]\nid = %S\nfrom = %S\nto = %S\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n\n"
      id from to_
  in
  let walk id =
    Printf.sprintf
      "[[walks]]\nid = %S\nkeeper = \"judge\"\ntools = []\ninstructions = \
       \"Grade.\"\n\n"
      id
  in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let dir = Patchbay_toml.patches_dir ~config_root in
  Fs_compat.mkdir_p dir;
  Out_channel.with_open_bin
    (Filename.concat dir (patch_id ^ ".toml"))
    (fun out ->
      output_string out
        ("[patch]\nname = \"Judging\"\ndescription = \"\"\nenabled = true\n\
          operator_authority = true\n\n\
          [[utilities]]\nid = \"door\"\nkind = \"gate\"\ngate = \"" ^ gate ^ "\"\n\n"
        ^ walk "grader" ^ walk "second"
        ^ String.concat "" (List.map cable cables)))

let from_grade = "addon:desk/quiz.out.exact:grade"

let key (asked : Rings.asked) walk_id =
  require
    (K.of_strings ~patch_id ~walk_id ~event_id:(Patchbay_exact_ring.event_id asked))

let policy =
  require (K.make_policy ~decl_hash:"declared" ~tools:[] ~memory_rev:None ~review:None)

let input : R.input = { subject_key = "desk/quiz:r1"; text = "Which candle?" }

(* The receipt a walk leaves when it takes the ring's event. *)
let take (asked : Rings.asked) walk_id =
  let masc_dir = Workspace.masc_dir asked.config in
  match stored (Rc.claim ~masc_dir ~key:(key asked walk_id) ~policy ~input ~now:1.) with
  | Rc.Admitted (_ : R.t) -> ()
  | Rc.Already_claimed _ | Rc.Settled_awaiting_emit _ | Rc.Already_emitted _ ->
      Alcotest.fail "the walk was taken before"

let settle (asked : Rings.asked) walk_id result =
  ignore
    (stored
       (Rc.settle ~masc_dir:(Workspace.masc_dir asked.config) ~key:(key asked walk_id)
          ~result ~recipients:[] ~wiring_rev:"wired" ~now:2.)
      : R.t)

let write_answer (asked : Rings.asked) walk_id body =
  stored
    (Answers.write ~masc_dir:(Workspace.masc_dir asked.config) ~key:(key asked walk_id)
       ~input_rev:(R.input_rev input) ~policy ~body ~sources:[] ~review:Answers.Unreviewed)

let ring asked =
  let result, resolve = Eio.Promise.create () in
  match Patchbay_exact_ring.port.ring asked ~on_done:(Eio.Promise.resolve resolve) with
  | Ok () -> Eio.Promise.await result
  | Error unheard -> Rings.Unheard unheard

let named = function
  | Rings.Reached (first, rest) ->
      List.map
        (fun ({ patch_id; walk_id } : Lane_addon_exact.patch_walk_ref) ->
          patch_id ^ "/" ^ walk_id)
        (first :: rest)
      |> List.sort String.compare
  | Rings.No_walk_listens -> [ "no walk listens" ]
  | Rings.Unheard Rings.No_server_fiber -> [ "no server fiber" ]
  | Rings.Unheard Rings.Server_stopping -> [ "server stopping" ]
  | Rings.Unheard Rings.Patches_unread -> [ "patches unread" ]
  | Rings.Unheard Rings.Pass_raised -> [ "pass raised" ]
  | Rings.Unheard Rings.No_walk_took -> [ "no walk took it" ]
  | Rings.Unheard (Rings.Walk_refused { walk = { patch_id; walk_id }; detail = _ }) ->
      [ patch_id ^ "/" ^ walk_id ^ " refused" ]

let check_ring label expected asked =
  Alcotest.(check (list string)) label expected (named (ring asked))

let test_a_ring_finds_the_walks_that_hold_its_event () =
  with_server @@ fun ~base_path ~config ->
  save_patch ~base_path
    [ ("direct", from_grade, "walk:grader.in.run")
    ; ("enter", from_grade, "utility:door.in.trigger")
    ; ("leave", "utility:door.out.fire", "walk:second.in.run")
    ];
  let first = asked ~config 1 in
  take first "grader";
  take first "second";
  check_ring "directly and past the Gate" [ "judging/grader"; "judging/second" ] first;
  check_ring "the same ring finds the same walks" [ "judging/grader"; "judging/second" ]
    first;
  (* Nothing keeps the request itself here, so a walk that is asked anew has
     no text to read and refuses. *)
  save_patch ~base_path [ ("direct", from_grade, "walk:grader.in.run") ];
  check_ring "the next ring is another event" [ "judging/grader refused" ] (asked ~config 2);
  check_ring "and so is another request" [ "judging/grader refused" ]
    (asked ~request_id:"r2" ~config 1);
  (* No Goal is in that phase, so the event does not come to the walk. *)
  save_patch ~gate:"goal_phase:no-such-goal=completed" ~base_path
    [ ("enter", from_grade, "utility:door.in.trigger")
    ; ("leave", "utility:door.out.fire", "walk:second.in.run")
    ];
  check_ring "a shut Gate" [ "no walk took it" ] first

let test_an_output_no_walk_listens_to () =
  with_server @@ fun ~base_path ~config ->
  let first = asked ~config 1 in
  check_ring "without a patch" [ "no walk listens" ] first;
  save_patch ~base_path
    [ ("tell", from_grade, "keeper:reader.in.inbox")
    ; ("other", "addon:desk/quiz.out.exact:author", "walk:grader.in.run")
    ];
  check_ring "a Keeper and another output's walk" [ "no walk listens" ] first;
  Alcotest.(check (list string))
    "the Keeper is told"
    [ Patchbay_exact_ring.event_id first ]
    (List.map
       (fun (event_id, _, _) -> event_id)
       (Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name:"reader"))

let test_patches_that_cannot_be_read_say_nothing () =
  with_server @@ fun ~base_path ~config ->
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let dir = Patchbay_toml.patches_dir ~config_root in
  if Sys.file_exists dir then Fs_compat.remove_tree dir;
  Fs_compat.mkdir_p (Filename.dirname dir);
  Out_channel.with_open_bin dir (fun out -> output_string out "not a folder");
  check_ring "a cable may be in them" [ "patches unread" ] (asked ~config 1)

let test_without_a_server_nothing_is_sent () =
  let config = Workspace.default_config (Filename.get_temp_dir_name ()) in
  match
    Patchbay_exact_ring.port.ring (asked ~config 1) ~on_done:(fun _ ->
        Alcotest.fail "nothing was sent")
  with
  | Error Rings.No_server_fiber -> ()
  | Error
      ( Rings.Server_stopping | Rings.Patches_unread | Rings.Pass_raised
      | Rings.No_walk_took | Rings.Walk_refused _ )
  | Ok () ->
      Alcotest.fail "there is no server to send it"

let reading = Alcotest.testable (fun ppf (_ : Rings.walk_reading) -> Format.pp_print_string ppf "a reading") ( = )

let test_a_receipt_says_how_its_walk_stands () =
  with_server @@ fun ~base_path:_ ~config ->
  let read (asked : Rings.asked) walk_id =
    Patchbay_exact_ring.port.read asked { patch_id; walk_id } in
  let first = asked ~config 1 in
  let gone = Rings.Ended (Rings.Again Rings.Receipt_gone) in
  Alcotest.check reading "no receipt" gone (read first "grader");
  take first "grader";
  Alcotest.check reading "it runs" Rings.Still_running (read first "grader");
  let answer = write_answer first "grader" {|{"passed":true}|} in
  settle first "grader" (R.Answered answer);
  Alcotest.check reading "its answer" (Rings.Ended (Rings.Answer {|{"passed":true}|}))
    (read first "grader");
  Alcotest.check reading "the answer is of its ring" gone (read (asked ~config 2) "grader");
  let answer_file =
    Filename.concat
      (Answers.key_dir ~masc_dir:(Workspace.masc_dir config)
         ~key_hex:(K.hex (key first "grader")))
      (answer.digest ^ ".json")
  in
  Out_channel.with_open_bin answer_file (fun out -> output_string out "{}");
  (match read first "grader" with
  | Rings.Ended (Rings.Again (Rings.Store_fault (Store_error.Digest_mismatch _))) -> ()
  | Rings.Still_running | Rings.Unreadable_now _ | Rings.Ended _ ->
      Alcotest.fail "changed bytes are not the answer");
  Sys.remove answer_file;
  Alcotest.check reading "an answer that was cleared away"
    (Rings.Ended (Rings.Again Rings.Answer_gone))
    (read first "grader");
  List.iteri
    (fun i (label, result, expected) ->
      let asked = asked ~request_id:(Printf.sprintf "end-%d" i) ~config 1 in
      take asked "grader";
      settle asked "grader" result;
      Alcotest.check reading label (Rings.Ended expected) (read asked "grader"))
    [ ( "blocked", R.Blocked Laws.Secret, Rings.Unusable (Rings.Blocked Laws.Secret) )
    ; ( "a refused context", R.Failed (Laws.Input_too_large Laws.Size_context_overflow)
      , Rings.Too_large Lane_addon_exact.Context_overflow )
    ; ( "a refused body", R.Failed (Laws.Input_too_large Laws.Size_body_refused)
      , Rings.Too_large Lane_addon_exact.Request_body_refused )
    ; ( "a stated time", R.Failed (Laws.Provider_held 42.), Rings.Held { until = 42. } )
    ; ( "a stopped model", R.Failed (Laws.Model_stopped Laws.Stop_repeating)
      , Rings.Unusable (Rings.Stopped Laws.Stop_repeating) )
    ; ("a walk that cannot run", R.Failed Laws.Runtime_refused, Rings.Refused)
    ; ("a reviewer that cannot run", R.Failed Laws.Review_runtime_refused, Rings.Refused)
    ; ("a walk that broke off", R.Failed Laws.Walk_error, Rings.Again Rings.Walk_error)
    ; ("a review that broke off", R.Failed Laws.Review_error, Rings.Again Rings.Review_error)
    ; ("no verdict", R.Failed Laws.Review_no_verdict, Rings.Again Rings.No_verdict)
    ; ( "two verdicts", R.Failed Laws.Review_many_verdicts
      , Rings.Unusable Rings.Many_verdicts )
    ]

let () =
  Alcotest.run "Patchbay_exact_ring"
    [ ( "ring"
      , [ Alcotest.test_case "it finds the walks that hold its event" `Quick
            test_a_ring_finds_the_walks_that_hold_its_event
        ; Alcotest.test_case "an output no walk listens to" `Quick
            test_an_output_no_walk_listens_to
        ; Alcotest.test_case "patches that cannot be read say nothing" `Quick
            test_patches_that_cannot_be_read_say_nothing
        ; Alcotest.test_case "without a server nothing is sent" `Quick
            test_without_a_server_nothing_is_sent
        ] )
    ; ( "read"
      , [ Alcotest.test_case "a receipt says how its walk stands" `Quick
            test_a_receipt_says_how_its_walk_stands
        ] )
    ]
