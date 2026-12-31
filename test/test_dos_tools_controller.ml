open Alcotest
open Masc
open Test_dos_tools_fixture

(* A click is button down, run, button up, run, in one call, sharing one step
   ceiling. The guest prints D only after INT 33h reports the button down, and
   prints U and exits only after the host clears it, so the screen and the exit
   are what prove both halves reached the guest. The step total is not asked to
   prove that -- how many steps the poll loop burns belongs to ocaml-dos -- it
   only has to stay inside the one ceiling. *)
(* Polls INT 33h AX=3 until any button is down, prints the digit of BX, exits.
   org 0x100: poll: mov ax,3 / int 33h / or bx,bx / jz poll
              mov dl,bl / add dl,'0' / mov ah,2 / int 21h / int 20h *)
let mouse_mask_com =
  "\xb8\x03\x00\xcd\x33\x09\xdb\x74\xf7\x88\xda\x80\xc2\x30\xb4\x02\xcd\x21\xcd\x20"
;;

(* [buttons] is a mask, and 3 is both buttons. It was refused above 2. *)
let test_click_takes_the_whole_button_mask () =
  with_workspace (fun base_path ->
    install_program ~base_path "mask.com" mouse_mask_com;
    List.iter
      (fun buttons ->
        boot ~base_path "mask.com";
        let result =
          dispatch ~base_path "masc_dos_click"
            [ ("x", `Int 1); ("y", `Int 1); ("buttons", `Int buttons); ("steps", `Int 1_000) ]
        in
        check bool (Printf.sprintf "buttons %d clicks" buttons) true (is_completed result);
        check bool (Printf.sprintf "and the guest reads %d in BX" buttons) true
          (contains (string_of_int buttons) (string_field "screen_text" result)))
      [ 1; 2; 3; 4; 7 ];
    boot ~base_path "mask.com";
    List.iter
      (fun buttons ->
        refused_before_any_effect (Printf.sprintf "buttons %d" buttons)
          (dispatch ~base_path "masc_dos_click"
             [ ("x", `Int 1); ("y", `Int 1); ("buttons", `Int buttons) ]))
      [ 8; -1; 15 ])
;;

(* A hotseat game asks each human ruler in turn at one keyboard. Without a
   controller a second Keeper's key lands in whoever's turn is on screen, and
   on the MSX lane Keepers swapped programs and restored slots under each
   other mid-campaign. Whoever loads holds the machine; others are refused
   before anything happens and can still watch. *)
let test_only_the_holder_moves_the_machine () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    let loaded = dispatch ~base_path ~agent:"liu-bei" "masc_dos_load" [ ("program", `String "hello.com") ] in
    check (option string) "the loader holds it" (Some "liu-bei") (controller loaded);
    let refused = press_as ~base_path "cao-cao" "a" in
    check bool "another player's key is refused" false (is_completed refused);
    check bool "the refusal names the holder" true
      (contains "liu-bei" (Tool_result.message refused));
    check int "and nothing reached the ledger" 0 (List.length (Dos_lane.ledger ()));
    check bool "watching needs no controller" true
      (is_completed (dispatch ~base_path ~agent:"cao-cao" "masc_dos_screen" []));
    check bool "nor may another player eject it" false
      (is_completed (dispatch ~base_path ~agent:"cao-cao" "masc_dos_eject" []));
    check bool "or load over it" false
      (is_completed
         (dispatch ~base_path ~agent:"cao-cao" "masc_dos_load" [ ("program", `String "hello.com") ])))
;;

let test_pass_hands_the_machine_on () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let not_mine =
      dispatch ~base_path ~agent:"cao-cao" "masc_dos_pass" [ ("to", `String "cao-cao") ]
    in
    check bool "only the holder passes" false (is_completed not_mine);
    let passed =
      dispatch ~base_path ~agent:"dos-test" "masc_dos_pass" [ ("to", `String "cao-cao") ]
    in
    check (option string) "the controller moves" (Some "cao-cao") (controller passed);
    check bool "the new holder plays" true (is_completed (press_as ~base_path "cao-cao" "a"));
    check bool "the old holder no longer does" false
      (is_completed (press_as ~base_path "dos-test" "a")))
;;

(* A freed controller goes to whoever next moves the machine and succeeds; a
   call that is refused for its own arguments takes nothing. *)
let test_a_free_controller_goes_to_the_next_successful_mover () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    let freed = dispatch ~base_path ~agent:"dos-test" "masc_dos_pass" [] in
    check (option string) "freed" None (controller freed);
    let typo = press_as ~base_path "sun-quan" "no-such-key" in
    check bool "a bad key is refused" false (is_completed typo);
    let after_typo = dispatch ~base_path "masc_dos_screen" [] in
    check (option string) "and took nothing" None (controller after_typo);
    let moved = press_as ~base_path "sun-quan" "a" in
    check (option string) "the next successful mover holds it" (Some "sun-quan")
      (controller moved))
;;

let keeper_press ~base_path who key =
  let execution = keeper_call ~base_path who "masc_dos_press"
    (`Assoc ["keys", `List [`String key]]) in
  match execution.disposition with
  | Tool_result.Completed () -> true
  | Tool_result.Failed _ | Tool_result.Deferred _ -> false
;;

let current_controller () =
  match Dos_lane.screen () with
  | Ok o -> o.Dos_lane.controller
  | Error e -> fail (Dos_lane.error_to_string e)
;;

let test_a_stopped_holders_controller_is_let_go () =
  List.iter
    (fun (state, label, released) ->
      with_attached_workspace (fun base_path ->
        install_program ~base_path "hello.com" hello_com;
        with_holder ~base_path state "cao-cao" (fun () ->
          boot ~agent:"cao-cao" ~base_path "hello.com";
          check bool (label ^ ": the next Keeper moves") released
            (keeper_press ~base_path "liu-bei" "a");
          check (option string) (label ^ ": holder")
            (Some (if released then "liu-bei" else "cao-cao"))
            (current_controller ());
          check (list string) (label ^ ": only admitted Keeper input reaches the ledger")
            (if released then ["liu-bei"] else [])
            (List.map (fun entry -> entry.Dos_lane.who) (Dos_lane.ledger ())))))
    [ (Stopped_and_gone, "a stopped Keeper", true)
    ; (Running, "a running Keeper", false)
    ; (Launching, "a launching Keeper", false)
      (* The workspace has no auth file, so auth is on with a token required:
         a name that is neither a Keeper nor a credential cannot act here. *)
    ; (Not_a_keeper, "a name with no Keeper and no credential", true)
    ]
;;

(* A Keeper removed for good leaves no registry entry, no meta and no
   account, so the next move sees that it left. The shutdown that removes it
   lets the controller go as well. *)
let test_a_removed_keeper_lets_its_controller_go () =
  with_attached_workspace (fun base_path ->
    let config = Workspace.default_config base_path in
    install_program ~base_path "hello.com" hello_com;
    with_holder ~base_path Not_a_keeper "cao-cao" (fun () ->
      boot ~agent:"cao-cao" ~base_path "hello.com";
      let departure =
        match Masc.Play_participation.with_lock ~base_path (fun lock ->
          Machine_pad_laws.gone (Keeper_machine_controller_authority.eyes ~lock ~config) "cao-cao") with
        | Ok departure -> departure
        | Error error -> fail error
      in
      check bool "the next move sees that a removed Keeper left" true
        (departure = Some Machine_controller_contract.No_credential);
      check (result unit string) "removing a Keeper that holds nothing succeeds" (Ok ())
        (Keeper_dos_controller.release_retired ~config ~keeper_name:"liu-bei" ~by:"operator");
      check (option string) "leaves the holder" (Some "cao-cao") (current_controller ());
      check (result unit string) "removing the holder succeeds" (Ok ())
        (Keeper_dos_controller.release_retired ~config ~keeper_name:"cao-cao" ~by:"operator");
      check (option string) "frees the controller" None (current_controller ());
      check bool "and the next Keeper moves" true (keeper_press ~base_path "liu-bei" "a")))
;;

(* Issue an invite to [name] that expires at [expires_at_ms]. *)
let issue_invite (fx : Masc_test_rbac_fixture.t) ~name ~expires_at_ms =
  let player_name =
    match Authz_types.Player_name.of_string name with
    | Ok value -> value
    | Error error -> fail (Authz_id.error_to_string error)
  in
  match
    Authz_player_credential.issue fx.zone
      ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human fx.admin_user_id))
      ~player_name ~expires_at_ms ~draw:(fun () -> String.make 64 'a')
  with
  | Ok (_ : Authz_credential_token.Player_credential.t) -> ()
  | Error error -> fail (Authz_write.error_to_string error)
;;

(* A holder that is not a Keeper is judged by the authorization log: an
   invited player whose credential ran out has left, a name the log does not
   know has left, and an active person stays, as a running Keeper does. *)
let test_a_holder_departs_with_its_account () =
  with_workspace (fun base_path ->
    let clock_ms = ref Masc_test_rbac_fixture.default_now_ms in
    Masc_test_rbac_fixture.with_fixture_eio ~base_path ~now_ms:(fun () -> !clock_ms) (fun fx ->
      let config = Workspace.default_config base_path in
      let departure name =
        match Masc.Play_participation.with_lock ~base_path (fun lock ->
          Machine_pad_laws.gone (Keeper_machine_controller_authority.eyes ~lock ~config) name) with
        | Ok departure -> departure
        | Error error -> fail error
      in
      let reason = function
        | None -> "still here"
        | Some Machine_controller_contract.Keeper_stopped -> "keeper stopped"
        | Some Machine_controller_contract.Credential_expired -> "credential expired"
        | Some Machine_controller_contract.No_credential -> "no credential"
        | Some Machine_controller_contract.Participant_departed -> "participant departed"
      in
      issue_invite fx ~name:"minsu" ~expires_at_ms:(!clock_ms + (60 * 60 * 1000));
      let admin = Masc_test_rbac_fixture.admin_actor fx in
      let member = Masc_test_rbac_fixture.worker_actor fx in
      check string "a live invite stays" "still here" (reason (departure "minsu"));
      clock_ms := !clock_ms + (2 * 60 * 60 * 1000);
      check string "an invite past its time has left" "credential expired" (reason (departure "minsu"));
      check string "an Admin stays" "still here" (reason (departure admin));
      check string "a Member stays" "still here" (reason (departure member));
      with_holder ~base_path Running "running-operator" (fun () ->
        check string "a running Keeper retains ownership" "still here"
          (reason (departure "running-operator")));
      check string "a name the authorization log does not know has left" "no credential"
        (reason (departure "ghost"))))
;;

(* A seat listing that fails is not an empty list: nobody can say who sits at
   the machine, so a pass is refused as [Not_known] and nothing raises out
   of the gate. The listing is made to fail on one seat, a directory where
   that invite's participation record belongs. *)
let test_a_pass_is_refused_when_the_seats_do_not_list () =
  with_workspace (fun base_path ->
    Masc_test_rbac_fixture.with_fixture_eio ~base_path (fun fx ->
      issue_invite fx ~name:"minsu" ~expires_at_ms:(fx.now_ms () + (60 * 60 * 1000));
      Fs_compat.mkdir_p
        (Filename.concat (Filename.concat (Filename.concat base_path ".masc") "play")
           "participation-minsu.state");
      match Masc.Play_participation.with_lock ~base_path (fun lock ->
        Machine_pad_laws.recipient_refusal
          (Keeper_machine_controller_authority.eyes ~lock
             ~config:(Workspace.default_config base_path)) (Hand_to "minsu")) with
      | Ok (Some (Not_known _)) -> ()
      | Ok (Some (Unnamed | Caller_left | Recipient_misnamed _ | Recipient_absent _)) ->
          fail "a listing that failed is not the caller's fault"
      | Ok None -> fail "handoff admission ignored an unreadable seat"
      | Error error -> fail error))
;;

let keeper_pass ~base_path who target =
  keeper_call ~base_path who "masc_dos_pass" (`Assoc ["to", `String target])
;;

(* On a Keeper's own call, a pass goes only to someone at the machine. A name
   nobody sits under would leave the controller with no one who can move the
   machine. *)
let test_a_keeper_passes_only_to_someone_at_the_machine () =
  with_attached_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    with_holder ~base_path Running "cao-cao" (fun () ->
      with_holder ~base_path Running "liu-bei" (fun () ->
        boot ~agent:"cao-cao" ~base_path "hello.com";
        let refused = keeper_pass ~base_path "cao-cao" "nobody" in
        check bool "a pass to a name not at the machine is refused" true
          (match refused.disposition with Tool_result.Failed _ -> true | _ -> false);
        check bool "and says so" true
          (contains "not at the DOS machine" refused.raw_output);
        check (option string) "the holder keeps the controller" (Some "cao-cao")
          (current_controller ());
        let passed = keeper_pass ~base_path "cao-cao" "liu-bei" in
        check bool "a pass to a Keeper goes through" false
          (match passed.disposition with Tool_result.Failed _ -> true | _ -> false);
        check (option string) "the Keeper holds it" (Some "liu-bei") (current_controller ());
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          issue_invite fx ~name:"minsu" ~expires_at_ms:(fx.now_ms () + (60 * 60 * 1000));
          let to_invite = keeper_pass ~base_path "liu-bei" "minsu" in
          check bool "a pass to an invite goes through" false
            (match to_invite.disposition with Tool_result.Failed _ -> true | _ -> false));
        check (option string) "the invite holds it" (Some "minsu") (current_controller ()))))
;;

(* A pass to a name no caller can ever have -- "@liu-bei", "liu bei" --
   would leave the machine held by nobody who can move or eject it again. It
   is refused, and the controller stays where it was. *)
let test_a_pass_to_an_impossible_name_is_refused () =
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~base_path "hello.com";
    List.iter
      (fun bad ->
        let refused =
          dispatch ~base_path ~agent:"dos-test" "masc_dos_pass" [ ("to", `String bad) ]
        in
        check bool (bad ^ " is refused") false (is_completed refused))
      [ "@liu-bei"; "liu bei"; "\xec\x9c\xa0\xeb\xb9\x84" ];
    check (option string) "the holder still holds it" (Some "dos-test")
      (controller (dispatch ~base_path "masc_dos_screen" [])))
;;

(* Only a [to] that is left out frees the controller. An empty [to] used to
   free it too, so a caller whose template left the name unset handed the
   machine to whoever moved it next. *)
let test_only_an_absent_recipient_frees_the_controller () =
  let parse name = Ok name in
  let target arguments = Machine_controller_contract.pass_target ~parse arguments in
  check bool "no to frees" true (target (`Assoc []) = Ok None);
  check bool "a null to frees" true (target (`Assoc [ ("to", `Null) ]) = Ok None);
  check bool "no arguments at all frees" true (target `Null = Ok None);
  check bool "a name is trimmed" true
    (target (`Assoc [ ("to", `String " liu-bei ") ]) = Ok (Some "liu-bei"));
  List.iter
    (fun (name, value) ->
      check bool (name ^ " is an error") true
        (Result.is_error (target (`Assoc [ ("to", value) ]))))
    [ "an empty to", `String ""; "a blank to", `String "  \t"; "a number", `Int 7 ];
  check bool "a name the parser refuses is an error" true
    (Result.is_error
       (Machine_controller_contract.pass_target
          ~parse:(fun _ -> Error "no") (`Assoc [ ("to", `String "x") ])));
  with_workspace (fun base_path ->
    install_program ~base_path "hello.com" hello_com;
    boot ~agent:"liu-bei" ~base_path "hello.com";
    List.iter
      (fun recipient ->
        let refused =
          dispatch ~base_path ~agent:"liu-bei" "masc_dos_pass" [ ("to", `String recipient) ]
        in
        refused_before_any_effect (Printf.sprintf "to=%S" recipient) refused;
        match Dos_lane.screen () with
        | Ok { Dos_lane.controller = Some "liu-bei"; _ } -> ()
        | Ok _ | Error _ -> fail (Printf.sprintf "to=%S freed or moved the controller" recipient))
      [ ""; "   " ];
    let freed = dispatch ~base_path ~agent:"liu-bei" "masc_dos_pass" [] in
    check bool "leaving to out frees it" true (is_completed freed);
    check (option string) "and nobody holds it" None (controller freed))
;;

(* Anyone may save -- it moves nothing -- but a restore replaces the machine,
   so it asks what a load asks: the controller free or the caller's. A
   refused restore changes nothing. *)
let test_restore_needs_the_controller () =
  with_workspace (fun base_path ->
    install_program ~base_path "echo.com" echo_com;
    boot ~agent:"liu-bei" ~base_path "echo.com";
    let watched = save_as ~agent:"cao-cao" ~base_path "watched" in
    check bool "a watcher may save" true (is_completed watched);
    check (option string) "and the holder keeps the controller" (Some "liu-bei")
      (controller watched);
    let before = mark () in
    let refused = restore_as ~agent:"cao-cao" ~base_path "watched" in
    check bool "another player's restore is refused" false (is_completed refused);
    check bool "naming the holder" true (contains "liu-bei" (Tool_result.message refused));
    let after = mark () in
    check string "the machine is the same one" before.Dos_lane.incarnation
      after.Dos_lane.incarnation;
    check int "and did not change" before.Dos_lane.count after.Dos_lane.count;
    ignore (dispatch ~base_path ~agent:"liu-bei" "masc_dos_pass" []);
    let taken = restore_as ~agent:"cao-cao" ~base_path "watched" in
    check bool "with the controller free it restores" true (is_completed taken);
    check (option string) "and the restorer holds it" (Some "cao-cao") (controller taken))
;;

let test_failed_and_cancelled_announcement_relay_retries_in_order () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. @@ fun () ->
  let mode = ref `Fail_once in
  let delivered = ref [] in
  let module Tools = Dos_machine_tools.Make (struct
    let relay ~author content =
      match !mode with
      | `Fail_once ->
        mode := `Record;
        failwith "transient relay failure"
      | `Cancel_once ->
        mode := `Record;
        Eio.Fiber.await_cancel ()
      | `Record ->
        delivered := !delivered @ [ (author, content) ]

    let parse_controller value =
      Validation.Id_shape.parse value |> Result.map (fun _ -> value)
  end) in
  Tools.announce ~author:"liu-bei" "first handoff" ();
  Tools.announce ~author:"cao-cao" "second handoff" ();
  Tools.flush_announcements ();
  check (list (pair string string)) "failed relay delivers nothing yet" [] !delivered;
  Tools.flush_announcements ();
  check (list (pair string string)) "retry delivers both announcements in FIFO order"
    [ ("liu-bei", "first handoff"); ("cao-cao", "second handoff") ]
    !delivered;
  mode := `Cancel_once;
  Tools.announce ~author:"sun-quan" "after cancel" ();
  let flush_raised_cancelled = ref false in
  (match
     Eio.Cancel.sub (fun ctx ->
       Eio.Fiber.both
         (fun () ->
           try
             Tools.flush_announcements ();
             fail "flush_announcements swallowed Eio.Cancel.Cancelled"
           with
           | Eio.Cancel.Cancelled _ as exn ->
             flush_raised_cancelled := true;
             raise exn)
         (fun () -> Eio.Cancel.cancel ctx Exit))
   with
   | () -> fail "expected cancellation"
   | exception Eio.Cancel.Cancelled _ -> ());
  check bool "flush_announcements re-raised Eio.Cancel.Cancelled" true !flush_raised_cancelled;
  check (list (pair string string)) "cancelled relay leaves line queued"
    [ ("liu-bei", "first handoff"); ("cao-cao", "second handoff") ]
    !delivered;
  Tools.flush_announcements ();
  check (list (pair string string)) "posting mutex is not poisoned after cancellation"
    [ ("liu-bei", "first handoff")
    ; ("cao-cao", "second handoff")
    ; ("sun-quan", "after cancel")
    ]
    !delivered
;;

let suites =
  [ ( "controller"
    , [ test_case "holder only" `Quick test_only_the_holder_moves_the_machine
      ; test_case "pass" `Quick test_pass_hands_the_machine_on
      ; test_case "free controller" `Quick
            test_a_free_controller_goes_to_the_next_successful_mover
      ; test_case "pass to an impossible name" `Quick
            test_a_pass_to_an_impossible_name_is_refused
      ; test_case "stopped holder is let go" `Quick
            test_a_stopped_holders_controller_is_let_go
      ; test_case "a removed Keeper lets its controller go" `Quick
            test_a_removed_keeper_lets_its_controller_go
      ; test_case "a Keeper passes only to someone at the machine" `Quick
            test_a_keeper_passes_only_to_someone_at_the_machine
      ; test_case "a holder departs with its account" `Quick
            test_a_holder_departs_with_its_account
      ; test_case "a pass is refused when the seats do not list" `Quick
            test_a_pass_is_refused_when_the_seats_do_not_list
      ; test_case "click takes the whole button mask" `Quick
            test_click_takes_the_whole_button_mask
      ; test_case "only an absent recipient frees the controller" `Quick
            test_only_an_absent_recipient_frees_the_controller
      ; test_case "restore needs the controller" `Quick test_restore_needs_the_controller
      ; test_case "failed and cancelled announcement relay retries in order" `Quick
            test_failed_and_cancelled_announcement_relay_retries_in_order
      ] )
  ]
