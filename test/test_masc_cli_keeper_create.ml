(** The [masc keeper-create] flag surface and its reading of one [/up]
    response. Everything asserted here is pure, so no server runs and no
    keeper is created.

    The regression each case holds is named in its own comment. The one they
    share: a keeper was created through [masc_keeper_up] for web search and
    board posting, and it landed with [network_mode = "none"] because the tool
    could not carry the field and its default blocks the guest's network. The
    operator edited the keeper TOML by hand afterwards. *)

open Alcotest

module C = Masc_cli_keeper_create

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i =
    i + n <= h && (String.equal (String.sub haystack i n) needle || scan (i + 1))
  in
  scan 0
;;


let minimal_flags : C.flags =
  { name = "scout"
  ; instructions = "Search the web."
  ; sandbox_profile = Some Keeper_types_profile_sandbox.Docker
  ; sandbox_image = Some "base"
  ; network_mode = Some Keeper_types_profile_sandbox.Network_inherit
  ; microvm_backend = None
  ; remote_endpoint = None
  ; mention_targets = []
  ; board_interests = []
  ; skills = None
  ; max_context_override = None
  ; activation_mode = None
  }
;;

let every_flag : C.flags =
  { name = "scout"
  ; instructions = "Search the web."
  ; sandbox_profile = Some Keeper_types_profile_sandbox.Remote_ssh
  ; sandbox_image = Some "ocaml"
  ; network_mode = Some Keeper_types_profile_sandbox.Network_inherit
  ; microvm_backend = None
  ; remote_endpoint = Some "gondolin"
  ; mention_targets = [ "scout" ]
  ; board_interests = [ "web research" ]
  ; skills = Some [ "web-search" ]
  ; max_context_override = Some 120_000
  ; activation_mode = Some Masc.Keeper_activation_mode.On_demand
  }
;;

let declaration_exn label flags =
  match C.declaration_of_flags flags with
  | Ok declaration -> declaration
  | Error message -> failf "%s: expected a declaration, got %S" label message
;;

let object_keys label json =
  match json with
  | `Assoc fields -> List.map fst fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    failf "%s: expected a JSON object" label
;;

let field label key json =
  match json with
  | `Assoc fields -> List.assoc_opt key fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    failf "%s: expected a JSON object" label
;;

(* The original defect at the new surface: a declaration that leaves
   [network_mode] unsaid takes the server's default, which is [none] for both
   docker and microvm, and a keeper whose work is web search is created unable
   to do it. Refused before a socket opens, so no declaration exists to
   inspect. *)
let test_declaration_refuses_a_missing_network_mode () =
  match C.declaration_of_flags { minimal_flags with network_mode = None } with
  | Ok declaration ->
    failf
      "expected a refusal, got the declaration %s"
      (Yojson.Safe.to_string declaration)
  | Error message ->
    List.iter
      (fun spelling ->
         check
           bool
           (Printf.sprintf "the refusal names %s" spelling)
           true
           (contains spelling message))
      Keeper_types_profile_sandbox.valid_network_mode_strings;
    (* One behaviour line per mode, rendered from the typed owner. The
       behaviour lines are the indented ones; the requirement sentence above
       them and the "Nothing was created." below are not. A mode the owner
       gains with no line for it is what this pins. *)
    let behaviour_lines =
      List.filter
        (fun line -> String.length line > 2 && String.equal (String.sub line 0 2) "  ")
        (String.split_on_char '\n' message)
    in
    check
      int
      "one behaviour line per network mode"
      (List.length Keeper_types_profile_sandbox.all_network_modes)
      (List.length behaviour_lines);
    List.iter
      (fun (spelling, behaviour) ->
         check
           bool
           (Printf.sprintf "the %s line says what the mode does" spelling)
           true
           (List.exists
              (fun line -> contains spelling line && contains behaviour line)
              behaviour_lines))
      C.network_mode_behaviours
;;

(* The spellings the manpage and the refusal render are the typed owner's,
   in its order: a mode the owner gains reaches both surfaces without an
   edit here. *)
let test_behaviours_cover_every_network_mode () =
  check
    (list string)
    "network_mode_behaviours spellings"
    Keeper_types_profile_sandbox.valid_network_mode_strings
    (List.map fst C.network_mode_behaviours)
;;

(* A flag the server would reject as [turn_up_arg_unknown]. That drift is what
   put the descriptor and the parser out of step in the first place, so it is
   caught here rather than by an operator. *)
let test_declaration_carries_explicit_microvm_backend () =
  let json = declaration_exn "microvm backend"
      { minimal_flags with
        sandbox_profile = Some Keeper_types_profile_sandbox.Micro_vm;
        microvm_backend = Some Masc.Keeper_microvm_backend.Nerdctl_kata } in
  check (option string) "backend is passed explicitly" (Some "nerdctl_kata")
    (match field "backend" "microvm_backend" json with
     | Some (`String value) -> Some value | _ -> None);
  check bool "backend is a server-owned argument" true
    (List.mem "microvm_backend" Masc.Keeper_turn_up_args.known_turn_up_args)
;;

let test_declaration_keys_are_all_known_turn_up_args () =
  let keys = object_keys "every flag" (declaration_exn "every flag" every_flag) in
  List.iter
    (fun key ->
       check
         bool
         (Printf.sprintf "%s is a known keeper_up argument" key)
         true
         (List.exists
            (String.equal key)
            Masc.Keeper_turn_up_args.known_turn_up_args))
    keys
;;

let test_declaration_carries_board_interests () =
  let json = declaration_exn "Board interests" every_flag in
  check
    bool
    "semantic interests reach keeper_up"
    true
    (field "Board interests" "board_interests" json
     = Some (`List [ `String "web research" ]))
;;

(* The parity claim, made enforceable: nothing the editor form can say is out
   of reach of the flags. The form's own fields are the floor, because a field
   [parse] starts requiring lands in the stem first. *)
let test_every_creation_stem_field_is_reachable_by_flag () =
  let stem_keys =
    object_keys "the stem" (Yojson.Safe.from_string C.form_stem)
  in
  let flag_keys = object_keys "every flag" (declaration_exn "every flag" every_flag) in
  List.iter
    (fun key ->
       check
         bool
         (Printf.sprintf "%s is reachable by flag" key)
         true
         (List.exists (String.equal key) flag_keys))
    stem_keys
;;

(* An omitted mode leaves the declaration unchanged. *)
let test_declaration_omits_unset_activation_mode () =
  let keys = object_keys "minimal" (declaration_exn "minimal" minimal_flags) in
  List.iter
    (fun key ->
       check
         bool
         (Printf.sprintf "%s is absent when neither flag was passed" key)
         false
         (List.exists (String.equal key) keys))
    [ "activation_mode" ]
;;

(* The variant spellings are decoded once at the flag boundary through the
   typed owner's parser, so an unrecognised profile is refused here instead
   of reaching the declaration for the server to judge. *)
let test_flags_of_strings_refuses_an_unrecognised_sandbox_profile () =
  match
    C.flags_of_strings
      ~name:"scout"
      ~instructions:"Search the web."
      ~sandbox_profile:"vm"
      ~sandbox_image:None
      ~network_mode:None
      ~microvm_backend:None
      ~remote_endpoint:None
      ~mention_targets:[]
      ~board_interests:[]
      ~skills:None
      ~max_context_override:None
      ~activation_mode:None
  with
  | Error message ->
    check bool "unknown profile refused at the flag boundary" true
      (contains "\"vm\"" message && contains "Nothing was created." message)
  | Ok _ -> fail "an unrecognised sandbox profile must be refused"
;;

(* Built by the producer, not by hand. The create-or-reconfigure reading below
   probes two untagged keys of this envelope, and a hand-written copy would go
   on passing after [create_response_json] renamed or dropped one -- at which
   point a fresh create prints the sentence saying a keeper of that name
   already existed, exits 0, and reports nothing wrong. *)
let created_body =
  Yojson.Safe.to_string
    (`Assoc
        [ "ok", `Bool true
        ; "action", `String "up"
        ; "name", `String "scout"
        ; ( "detail"
          , Masc.Keeper_turn_up_create.create_response_json
              ~name:"scout"
              ~trace_id:"trace-fixture"
              ~instructions:"Search the web."
              ~activation_mode:Masc.Keeper_activation_mode.On_demand
              ~max_context_override:None
              ~sandbox_profile:Keeper_types_profile_sandbox.Docker
              ~network_mode:Keeper_types_profile_sandbox.Network_inherit )
        ])
;;

let test_creation_receipt_checks_envelope_and_target () =
  let receipt = Yojson.Safe.from_string created_body in
  (match C.creation_receipt ~keeper_name:"scout" receipt with
   | C.Created { name; _ } -> check string "exact target admitted" "scout" name
   | _ -> fail "producer-created receipt was refused");
  let fields = match receipt with `Assoc fields -> fields | _ -> assert false in
  let replace key value = `Assoc ((key, value) :: List.remove_assoc key fields) in
  let rejected =
    [ replace "ok" (`Bool false); replace "ok" (`String "true")
    ; replace "action" (`String "boot"); replace "name" (`String "another")
    ; replace "detail" `Null
    ; replace "detail" (`Assoc ["name", `String "another"])
    ; `Assoc (("name", `String "scout") :: fields)
    ; `Assoc (List.remove_assoc "name" fields) ]
  in
  List.iter (fun json -> match C.creation_receipt ~keeper_name:"scout" json with
    | C.Refused _ -> ()
    | _ -> fail "malformed/wrong-target receipt admitted") rejected;
  match C.creation_receipt ~keeper_name:"scout"
    (replace "detail" (`Assoc ["name", `String "scout"])) with
  | C.Reconfigured { name } -> check string "metadata receipt stays reconfigured" "scout" name
  | _ -> fail "reconfiguration receipt misclassified"
;;


(* Printing an isolation this command did not read is reporting an unmeasured
   value. Only the create branch answers with the pair: the update branch
   returns the keeper meta, which carries neither because both are TOML-owned,
   and that answer is a reconfiguration rather than a create. *)
let test_outcome_reads_the_landed_isolation () =
  (match C.outcome_of_response ~status:200 ~body:created_body with
   | C.Created { name; sandbox_profile; network_mode } ->
     check string "the created keeper's name" "scout" name;
     check string "the landed sandbox profile" "docker" sandbox_profile;
     check string "the landed network mode" "inherit" network_mode
   | C.Reconfigured _ | C.Revision_conflict | C.Unauthorized _ | C.Refused _
   | C.Unreachable _ -> failf "expected a create outcome from the create envelope");
  match
    C.outcome_of_response
      ~status:200
      ~body:{json|{"ok":true,"action":"up","name":"scout","detail":{"name":"scout"}}|json}
  with
  | C.Reconfigured { name } ->
    check string "the reconfigured keeper's name" "scout" name
  | C.Created _ | C.Revision_conflict | C.Unauthorized _ | C.Refused _
  | C.Unreachable _ ->
    failf "an answer without the isolation pair is a reconfiguration, not a create"
;;

(* Matched on the exported constant. Matching the sentence around it is how a
   string classifier starts, and this rejection is the one the tool's own
   contract says is safe to re-run. *)
let test_revision_conflict_is_matched_on_the_exported_code () =
  let body code =
    Yojson.Safe.to_string
      (`Assoc
         [ "ok", `Bool false
         ; "error", `String "keeper manifest changed under this call"
         ; "detail", `Assoc [ "code", `String code ]
         ])
  in
  (match
     C.outcome_of_response
       ~status:400
       ~body:(body Masc.Keeper_turn_up_update.config_revision_conflict_code)
   with
   | C.Revision_conflict -> ()
   | C.Created _ | C.Reconfigured _ | C.Unauthorized _ | C.Refused _
   | C.Unreachable _ -> failf "the exported conflict code must classify as a conflict");
  match C.outcome_of_response ~status:400 ~body:(body "keeper_sandbox_unreachable") with
  | C.Refused _ -> ()
  | C.Created _ | C.Reconfigured _ | C.Revision_conflict | C.Unauthorized _
  | C.Unreachable _ -> failf "another code must not classify as a conflict"
;;

(* A [--edit] that blocks in a pipe, a CI step or a subagent. The refusal
   names the flags that carry the same declaration without an editor. *)
let test_edit_without_a_terminal_is_refused () =
  (match C.form_input_refusal ~stdin_is_tty:false ~editor:(Some "vi") with
   | None -> failf "an --edit without a terminal must be refused"
   | Some _ -> ());
  (match C.form_input_refusal ~stdin_is_tty:true ~editor:None with
   | None -> failf "an --edit without $EDITOR must be refused"
   | Some _ -> ());
  check
    bool
    "a terminal and an editor together are not refused"
    true
    (Option.is_none (C.form_input_refusal ~stdin_is_tty:true ~editor:(Some "vi")))
;;

(* The exit codes are read by scripts, so they are pinned rather than left to
   whichever branch happened to run. *)
let test_render_pairs_text_with_an_exit_code () =
  let code outcome = snd (C.render outcome) in
  check
    int
    "a create exits zero"
    0
    (code (C.Created { name = "scout"; sandbox_profile = "docker"; network_mode = "inherit" }));
  check int "a reconfiguration exits zero" 0 (code (C.Reconfigured { name = "scout" }));
  check int "a revision conflict exits four" 4 (code C.Revision_conflict);
  check int "a refusal exits one" 1 (code (C.Refused "no"));
  check int "an unauthorized call exits one" 1 (code (C.Unauthorized "no"));
  check int "an unreachable server exits one" 1 (code (C.Unreachable "no"))
;;

let fill_in_stem entries =
  let fields = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string C.form_stem) in
  let replace (key, value) =
    match List.assoc_opt key entries with
    | Some text -> key, `String text
    | None -> key, value
  in
  Yojson.Safe.to_string (`Assoc (List.map replace fields))
;;

(* A form with no name has nothing to address the route with, and the route
   puts the name in the path. *)
let test_form_without_a_name_is_refused () =
  let fields = [ "network_mode", "none"; "instructions", "Read the release." ] in
  check bool "the template cannot pick an existing Keeper" true
    (Result.is_error (C.declaration_of_form (fill_in_stem fields)));
  (match C.declaration_of_form (fill_in_stem (("name", "scout") :: fields)) with
   | Ok (_, target) -> check string "the operator selects the target" "scout" target
   | Error message -> fail message);
  match
    C.declaration_of_form
      {json|{"sandbox_profile":"docker","network_mode":"inherit"}|json}
  with
  | Ok _ -> failf "a form with no name must be refused"
  | Error _ ->
    (match
       C.declaration_of_form
         {json|{"name":"scout","sandbox_profile":"docker","network_mode":"inherit"}|json}
     with
     | Ok (_, name) -> check string "a complete form's own name" "scout" name
     | Error message -> failf "a complete form must be accepted: %S" message)
;;

(* The hole [--edit] had. The manpage says --network-mode is required and does
   not qualify it, but only the flags path judged the field: the stem ships
   the key blank so that the refusal teaches the two spellings, and an
   operator who deleted that line rather than filling it in sent a declaration
   with the key absent. The server then took the profile default of "none" --
   the original incident, reached through the command written to stop it.
   Both shapes are refused before a socket opens. *)
let test_form_without_a_network_mode_is_refused () =
  List.iter
    (fun (label, form) ->
       match C.declaration_of_form form with
       | Ok (declaration, _) ->
         failf "%s must be refused, got %s" label (Yojson.Safe.to_string declaration)
       | Error message ->
         List.iter
           (fun spelling ->
              check
                bool
                (Printf.sprintf "%s: the refusal names %s" label spelling)
                true
                (contains spelling message))
           Keeper_types_profile_sandbox.valid_network_mode_strings)
    [ ( "a form whose network_mode line was deleted"
      , {json|{"name":"scout","sandbox_profile":"docker"}|json} )
    ; "a named Keeper still needs an explicit network choice", fill_in_stem [ "name", "scout" ]
    ]
;;

let test_target_origin_enforces_loopback_only () =
  List.iter
    (fun (host, expected) ->
       match C.target_origin ~host ~port:8935 with
       | Ok origin -> check string ("accepts loopback " ^ host) expected origin
       | Error message -> failf "expected loopback %S to be accepted, got %S" host message)
    [ "127.0.0.1", "http://127.0.0.1:8935"
    ; "localhost", "http://localhost:8935"
    ; "::1", "http://[::1]:8935"
      (* A server bound to 0.0.0.0 holds 127.0.0.1 at its port; a workspace
         whose [transport] host is 0.0.0.0 names it this way. *)
    ; "0.0.0.0", "http://127.0.0.1:8935"
    ];
  List.iter
    (fun host ->
       match C.target_origin ~host ~port:8935 with
       | Ok origin -> failf "expected non-loopback %S to be refused, got %S" host origin
       | Error message ->
         check
           bool
           ("non-loopback refusal for " ^ host ^ " says Nothing was created.")
           true
           (contains "Nothing was created." message))
    (* An IPv6 wildcard leaves 127.0.0.1 at its port to another process, so
       the Admin credential is not sent there. *)
    [ "example.com"; "192.168.1.10"; "::" ]
;;

let () =
  run
    "masc_cli_keeper_create"
    [ ( "target_origin"
      , [ test_case
            "accepts loopback hosts and 0.0.0.0 and refuses the others"
            `Quick
            test_target_origin_enforces_loopback_only
        ] )
    ; ( "network_mode"
      , [ test_case
            "a missing network_mode is refused before any request"
            `Quick
            test_declaration_refuses_a_missing_network_mode
        ; test_case
            "the behaviour sentences cover every network mode"
            `Quick
            test_behaviours_cover_every_network_mode
        ] )
    ; ( "declaration"
      , [ test_case
            "every key is a known keeper_up argument"
            `Quick
            test_declaration_keys_are_all_known_turn_up_args
        ; test_case "explicit backend reaches the declaration" `Quick
            test_declaration_carries_explicit_microvm_backend
        ; test_case "Board interests reach the declaration" `Quick
            test_declaration_carries_board_interests
        ; test_case
            "every creation stem field is reachable by flag"
            `Quick
            test_every_creation_stem_field_is_reachable_by_flag
        ; test_case
            "unset activation mode stays out of the declaration"
            `Quick
            test_declaration_omits_unset_activation_mode
        ; test_case
            "an unrecognised sandbox profile is refused at the flag boundary"
            `Quick
            test_flags_of_strings_refuses_an_unrecognised_sandbox_profile
        ] )
    ; ( "response"
      , [ test_case "creation receipt checks envelope and exact target" `Quick
            test_creation_receipt_checks_envelope_and_target
        ; test_case
            "the landed isolation is read, not echoed"
            `Quick
            test_outcome_reads_the_landed_isolation
        ; test_case
            "a revision conflict is matched on the exported code"
            `Quick
            test_revision_conflict_is_matched_on_the_exported_code
        ; test_case
            "each outcome pairs with its exit code"
            `Quick
            test_render_pairs_text_with_an_exit_code
        ] )
    ; ( "form"
      , [ test_case
            "an --edit without a terminal or an editor is refused"
            `Quick
            test_edit_without_a_terminal_is_refused
        ; test_case
            "a form without a name is refused"
            `Quick
            test_form_without_a_name_is_refused
        ; test_case
            "a form without a network_mode is refused"
            `Quick
            test_form_without_a_network_mode_is_refused
        ] )
    ]
;;
