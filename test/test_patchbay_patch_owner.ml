(* A patch has an owner when a person saves it
   ([RFC-a-persons-patch-reaches-their-own-keepers] §2.1, §2.2). The parser
   reads [owner] beside [operator_authority]; the save writes the owner the
   server settles and refuses another person's patch; the engine hands an
   owned patch's rows to its owner's Keepers when the owner is active. A patch
   wires the guest path of the Keepers it vouches for and no others
   ([RFC-connector-requests-and-human-approval] §3.2). *)

module T = Patchbay_toml
module R = Patchbay_loop_laws.Recipients

let owner = T.Owner.of_string
let alice = owner "alice"
let bob = owner "bob"
let root = owner "root"

let authority_text = function
  | T.Operator_authority -> "operator"
  | T.Owned person -> "owned by " ^ T.Owner.to_string person
  | T.Shared -> "shared"

let printed text ppf value = Format.pp_print_string ppf (text value)

let authority = Alcotest.testable (printed authority_text) ( = )

let head ?(operator_authority = false) ?owner () =
  Printf.sprintf "[patch]\nname = \"p\"\noperator_authority = %b\n%s"
    operator_authority
    (match owner with
     | None -> ""
     | Some person -> Printf.sprintf "owner = %S\n" person)

let parse ?(id = "p") toml = T.parse_toml ~id toml

let must_parse ?id toml =
  match parse ?id toml with
  | Ok doc -> doc
  | Error err -> Alcotest.failf "expected a patch: %s" (T.parse_error_to_string err)

let refused label toml =
  match parse toml with
  | Error (T.Invalid_schema (_ : string)) -> ()
  | Error ((T.Invalid_toml _ | T.Unknown_jack _ | T.Invalid_graph _) as err) ->
      Alcotest.failf "%s: refused as %s" label (T.parse_error_to_string err)
  | Ok (_ : T.patch_doc) -> Alcotest.failf "%s: read" label

let test_the_parser_reads_one_authority () =
  let read label expected toml =
    Alcotest.check authority label expected (must_parse toml).authority
  in
  read "the operator flag alone is an operator's patch" T.Operator_authority
    (head ~operator_authority:true ());
  read "neither key is a shared patch" T.Shared (head ());
  read "an owner is that person's patch" (T.Owned alice) (head ~owner:"alice" ());
  refused "an owner on an operator's patch"
    (head ~operator_authority:true ~owner:"alice" ());
  refused "an empty owner" (head ~owner:"" ());
  List.iter
    (fun (label, doc) ->
      let rendered = T.to_toml_string doc in
      Alcotest.check authority label doc.T.authority (must_parse rendered).authority)
    [
      ("an owner survives the round trip", must_parse (head ~owner:"alice" ()));
      ("a shared patch stays shared", must_parse (head ()));
      ("an operator's patch stays one", must_parse (head ~operator_authority:true ()));
    ]

(* Whose Keeper each name below is. *)
let receiver = function
  | "alices" -> R.Person "alice"
  | "bobs" -> R.Person "bob"
  | "ops" -> R.Open
  | "held" -> R.Disabled
  | "unread" -> R.Unread
  | name -> Alcotest.failf "asked whose Keeper %s is" name

(* The rows and columns of §2.2. [None] is a new patch. *)
let write ?(cables = "") caller ~existing ~sent =
  let candidate = must_parse (head () ^ cables) in
  T.authorize_write ~receiver ~caller
    ~existing:(Option.map (fun a -> { candidate with authority = a }) existing)
    ~candidate:{ candidate with authority = sent }

type expected = Writes of T.authority | Refused_as of string

let expected =
  Alcotest.testable
    (printed (function
      | Writes a -> "writes " ^ authority_text a
      | Refused_as reason -> "refused as " ^ reason))
    ( = )

let reason = function
  | T.Operator_authority_required (_ : string) -> "operator_authority_required"
  | T.Protected_patch_immutable_by_keeper (_ : string) -> "protected"
  | T.Owned_by_another (_ : string) -> "owned_by_another"
  | T.Owner_set_by_server (_ : string) -> "owner_set_by_server"
  | T.Connector_path_unvouched keeper -> "guest path of " ^ keeper
  | T.Keeper_owner_unread keeper -> "owner unread of " ^ keeper

let outcome = function
  | Ok (doc : T.patch_doc) -> Writes doc.authority
  | Error err -> Refused_as (reason err)

let test_a_save_settles_the_owner () =
  let row caller cases =
    List.iter
      (fun (label, existing, sent, want) ->
        Alcotest.check expected label want (outcome (write caller ~existing ~sent)))
      cases
  in
  let operator = T.Operator_authority and shared = T.Shared in
  row (T.Person alice)
    [
      ("a person's new patch is theirs", None, shared, Writes (T.Owned alice));
      ("naming themselves is the same", None, T.Owned alice, Writes (T.Owned alice));
      ("naming another is refused", None, T.Owned bob, Refused_as "owner_set_by_server");
      ("an operator's patch is refused", None, operator, Refused_as "operator_authority_required");
      ("their own patch keeps its owner", Some (T.Owned alice), shared, Writes (T.Owned alice));
      ( "their own patch does not become an operator's", Some (T.Owned alice), operator,
        Refused_as "operator_authority_required" );
      ("another person's patch is refused", Some (T.Owned bob), shared, Refused_as "owned_by_another");
      ("a shared patch stays shared", Some shared, shared, Writes shared);
      ("a shared patch is not claimed", Some shared, T.Owned alice, Refused_as "owner_set_by_server");
      ("an operator's patch stays the operator's", Some operator, shared, Refused_as "protected");
    ];
  row T.Service
    [
      ("a service's new patch is shared", None, shared, Writes shared);
      ("a service names no owner", None, T.Owned alice, Refused_as "owner_set_by_server");
      ("a person's patch is refused", Some (T.Owned alice), shared, Refused_as "owned_by_another");
      ("a shared patch stays shared", Some shared, shared, Writes shared);
      ("an operator's patch is refused", Some operator, shared, Refused_as "protected");
    ];
  row (T.Operator root)
    [
      ("the operator's new patch is as sent", None, operator, Writes operator);
      ("or shared", None, shared, Writes shared);
      ("the operator names no owner", None, T.Owned alice, Refused_as "owner_set_by_server");
      ("another person's patch is refused", Some (T.Owned alice), shared, Refused_as "owned_by_another");
      ("a shared patch may become the operator's", Some shared, operator, Writes operator);
      ("an operator's patch may become shared", Some operator, shared, Writes shared);
    ];
  row (T.Operator alice)
    [ ("an operator edits their own patch", Some (T.Owned alice), shared, Writes (T.Owned alice)) ];
  let settled = write (T.Person alice) ~existing:None ~sent:shared in
  match settled with
  | Error err -> Alcotest.failf "settle: %s" (T.auth_error_to_string err)
  | Ok doc ->
      Alcotest.check expected "settling a settled patch again gives the same patch"
        (Writes doc.authority)
        (outcome
           (T.authorize_write ~receiver ~caller:(T.Person alice) ~existing:None ~candidate:doc))

let cable id from_jack to_jack =
  Printf.sprintf "\n[[cables]]\nid = %S\nfrom = %S\nto = %S\n" id from_jack to_jack

let connector_path keeper =
  let jack port = Printf.sprintf "keeper:%s.%s" keeper port in
  cable "asks" (jack "out.connector_message") (jack "in.connector_turn")
  ^ cable "answers" (jack "out.connector_answer") (jack "in.connector_reply") ^ "review = \"\"\n"

(* Who may wire whose guest path. *)
let test_a_guest_path_is_wired_by_a_patch_that_vouches () =
  let case label caller ?existing ~sent cables want =
    Alcotest.check expected label want (outcome (write ~cables caller ~existing ~sent))
  in
  let mine = Writes (T.Owned alice) in
  case "a person's Keeper, by its owner" (T.Person alice) ~sent:T.Shared
    (connector_path "alices") mine;
  case "and again on their stored patch" (T.Person alice) ~existing:(T.Owned alice)
    ~sent:T.Shared (connector_path "alices") mine;
  List.iter
    (fun (label, caller, existing, keeper, want) ->
      case label caller ?existing ~sent:T.Shared (connector_path keeper) (Refused_as want))
    [
      ("another person's Keeper", T.Person alice, None, "bobs", "guest path of bobs");
      ("an operator's Keeper", T.Person alice, None, "ops", "guest path of ops");
      ("a Keeper whose owner is held", T.Person alice, None, "held", "guest path of held");
      ("a Keeper nobody can place", T.Person alice, None, "unread", "owner unread of unread");
      ( "their own Keeper, on a shared patch", T.Person alice, Some T.Shared, "alices",
        "guest path of alices" );
      ("a service has no Keeper", T.Service, None, "alices", "guest path of alices");
      ("the operator without the flag", T.Operator root, None, "ops", "guest path of ops");
    ];
  case "two Keepers, one of them theirs" (T.Person alice) ~sent:T.Shared
    (connector_path "alices" ^ cable "takes" "keeper:bobs.out.connector_message" "keeper:alices.in.inbox")
    (Refused_as "guest path of bobs");
  case "a cable into another's guest reply" (T.Person alice) ~sent:T.Shared
    (cable "speaks" "keeper:alices.out.turn_closed" "keeper:bobs.in.connector_reply")
    (Refused_as "guest path of bobs");
  (* An operator's patch vouches for every Keeper, and nobody is asked. *)
  case "the operator, for any Keeper" (T.Operator root) ~sent:T.Operator_authority
    (connector_path "anyone") (Writes T.Operator_authority)

(* A file that names neither an owner nor the operator opens no Keeper. *)
let test_a_stored_guest_path_names_who_vouches () =
  let stored label head want =
    let text = head ^ connector_path "alices" in
    Alcotest.(check bool) (label ^ ", as a draft") true (Result.is_ok (parse text));
    Alcotest.(check bool) label want (Result.is_ok (T.parse_stored ~id:"p" text))
  in
  stored "an operator's" (head ~operator_authority:true ()) true;
  stored "a person's" (head ~owner:"alice" ()) true;
  stored "nobody's" (head ()) false;
  Alcotest.(check bool) "nobody's patch with no guest path" true
    (Result.is_ok (T.parse_stored ~id:"p" (head ())))

let test_a_delete_follows_the_owner () =
  let base = must_parse (head ()) in
  let delete caller a =
    match T.authorize_delete ~caller ~existing:{ base with authority = a } with
    | Ok () -> "deleted"
    | Error err -> reason err
  in
  List.iter
    (fun (label, caller, a, want) ->
      Alcotest.(check string) label want (delete caller a))
    [
      ("a person deletes their own patch", T.Person alice, T.Owned alice, "deleted");
      ("not another person's", T.Person alice, T.Owned bob, "owned_by_another");
      ("a person deletes a shared patch", T.Person alice, T.Shared, "deleted");
      ("not an operator's", T.Person alice, T.Operator_authority, "protected");
      ("a service deletes no person's patch", T.Service, T.Owned alice, "owned_by_another");
      ("a service deletes a shared patch", T.Service, T.Shared, "deleted");
      ("the operator deletes another person's patch", T.Operator root, T.Owned alice, "deleted");
      ("the operator deletes an operator's patch", T.Operator root, T.Operator_authority, "deleted");
    ]

let rec rm_rf path =
  match Sys.is_directory path with
  | true ->
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path
  | false -> Sys.remove path
  | exception Sys_error (_ : string) -> ()

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patch_owner_test_" "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> fn dir)

let read_file path = In_channel.with_open_bin path In_channel.input_all

let lines_of text = String.split_on_char '\n' text

(* The file a person's save leaves names them; another person cannot write
   over it, and a service's save names nobody. *)
let test_the_file_names_its_owner () =
  with_temp_dir (fun config_root ->
      let save caller ~existing doc =
        T.save_atomic ~config_root ~caller ~existing
          ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
          ~is_operator_keeper:(fun (_ : string) -> false)
          ~receiver doc
      in
      let file id = read_file (T.patch_file_path ~config_root ~id) in
      let mine = must_parse ~id:"mine" (head ()) in
      (match save (T.Person alice) ~existing:None mine with
       | Ok () -> ()
       | Error (_ : T.save_error) -> Alcotest.fail "alice's save was refused");
      Alcotest.(check bool) "the file names alice" true
        (List.mem "owner = \"alice\"" (lines_of (file "mine")));
      let stored = must_parse ~id:"mine" (file "mine") in
      (match save (T.Person bob) ~existing:(Some stored) mine with
       | Error (T.Save_rejected reason) ->
           Alcotest.(check string) "bob is refused as another person"
             (T.auth_error_to_string (T.Owned_by_another "mine"))
             reason
       | Ok () -> Alcotest.fail "bob wrote over alice's patch"
       | Error (T.Save_unproduced_cables _ | T.Save_walk_refused _ | T.Save_storage_failed _) ->
           Alcotest.fail "bob's save failed for another reason");
      Alcotest.check authority "and the file still names alice" (T.Owned alice)
        (must_parse ~id:"mine" (file "mine")).authority;
      let theirs = must_parse ~id:"theirs" (head ()) in
      (match save T.Service ~existing:None theirs with
       | Ok () -> ()
       | Error (_ : T.save_error) -> Alcotest.fail "the service's save was refused");
      Alcotest.(check bool) "a service's file names no owner" false
        (List.exists
           (fun line -> String.starts_with ~prefix:"owner" line)
           (lines_of (file "theirs"))))

(* An owned patch reaches its owner's Keeper and vouches for the turn there;
   it reaches an operator's Keeper without vouching and no other person's
   Keeper. A patch whose owner is not active reaches no one. *)
let test_the_engine_routes_an_owned_patch () =
  let patch =
    must_parse ~id:"owned"
      {|
[patch]
name = "alice's patch"
owner = "alice"

[[cables]]
id = "to-group"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.broadcast"
wake = "now"
exclude_actor = false
|}
  in
  let slug raw =
    match Patchbay_first_class.validate_slug raw with
    | Ok id -> id
    | Error msg -> Alcotest.failf "slug %s: %s" raw msg
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-1";
      source = Patchbay_first_class.Mod_group (slug "builders");
      subject_key = "t-1";
      fact = Patchbay_signal.Task_submitted;
      refs =
        [ { Patchbay_first_class.kind = Task_ref; id = "t-1"; revision_digest = "d1" } ];
      actor = Some "carol";
    }
  in
  let receiver = function
    | "alices" -> R.Person "alice"
    | "bobs" -> R.Person "bob"
    | _ -> R.Open
  in
  let route standing =
    Patchbay_engine.step_trigger
      ~eval_gate:(fun ~assuming:_ _ -> Patchbay_engine.Gate_opens)
      ~patches:[ patch ]
      ~rosters:
        [
          {
            Patchbay_engine.group_id = slug "reviewers";
            members =
              List.map
                (fun name -> (name, Patchbay_engine.Member_idle))
                [ "alices"; "bobs"; "ops" ];
          };
        ]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~receiver ~owner_standing:(fun (_ : string) -> standing)
      env
  in
  let woke effects =
    List.filter_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; operator_authority; _ } ->
            Some (keeper_name, operator_authority)
        | _ -> None)
      effects
    |> List.sort compare
  in
  let held effects =
    List.filter_map
      (function
        | Patchbay_engine.Withheld_from_keeper { keeper_name; held; _ } ->
            Some
              ( keeper_name,
                match held with
                | Patchbay_engine.Awaits_reading -> "awaits a reading"
                | Patchbay_engine.Withheld R.Operator_patch_required ->
                    "operator patch required"
                | Patchbay_engine.Withheld R.Owner_mismatch -> "owner mismatch"
                | Patchbay_engine.Withheld R.Patch_owner_inactive -> "owner inactive" )
        | _ -> None)
      effects
    |> List.sort compare
  in
  Alcotest.(check (list (pair string bool)))
    "an active owner's patch wakes their Keeper vouched and an operator's unvouched"
    [ ("alices", true); ("ops", false) ]
    (woke (route R.Active));
  Alcotest.(check (list (pair string string)))
    "and is held from another person's Keeper as theirs"
    [ ("bobs", "owner mismatch") ]
    (held (route R.Active));
  Alcotest.(check (list (pair string bool)))
    "an inactive owner's patch wakes no one" [] (woke (route R.Inactive));
  Alcotest.(check (list (pair string string)))
    "and says the owner is inactive at each Keeper"
    [ ("alices", "owner inactive"); ("bobs", "owner inactive"); ("ops", "owner inactive") ]
    (held (route R.Inactive))

let () =
  Alcotest.run "patchbay_patch_owner"
    [
      ( "owner",
        [
          Alcotest.test_case "the parser reads one authority" `Quick
            test_the_parser_reads_one_authority;
          Alcotest.test_case "a save settles the owner" `Quick
            test_a_save_settles_the_owner;
          Alcotest.test_case "a delete follows the owner" `Quick
            test_a_delete_follows_the_owner;
          Alcotest.test_case "a guest path is wired by a patch that vouches" `Quick
            test_a_guest_path_is_wired_by_a_patch_that_vouches;
          Alcotest.test_case "a stored guest path names who vouches" `Quick
            test_a_stored_guest_path_names_who_vouches;
          Alcotest.test_case "the file names its owner" `Quick
            test_the_file_names_its_owner;
          Alcotest.test_case "the engine routes an owned patch" `Quick
            test_the_engine_routes_an_owned_patch;
        ] );
    ]
