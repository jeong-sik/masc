(** What the Models screen of the TUI sends, read by the modules that read it on
    the server. *)

open Alcotest
module Check = Masc_tui_protocol.Wire_model_check
module Connection = Server_model_connection
module Edit = Runtime_models_edit
module Effort = Llm_provider.Reasoning_effort
module Kept_login = Masc_tui_protocol.Wire_model_kept_login
module Schema = Runtime_schema
module Screen = Masc_tui_protocol.Wire_models
module Sent = Masc_tui_protocol.Wire_models_write
module Wire = Runtime_models_wire

let revision = Runtime_config_projection.config_source_revision_of_text "[runtime]\n"
let sent_revision = Runtime_config_projection.config_source_revision_to_string revision

(* {1 Steps} *)

(* As the screen has a step and as the server reads it: one that says all a step
   can, and one that says no more than it must. *)

let http = Runtime_service.of_name "own"

let spec : Screen.spec =
  {
    service = "own";
    model = "big/model:1";
    effort = Some Effort_high;
    thinking = Some false;
    accounts = Some [ "own" ];
    request =
      [
        ("cache-retention", `String "long");
        ("provider-only", `List [ `String "one" ]);
        ("return-progress", `Bool true);
        ("temperature", `Float 0.5);
        ("top-k", `Int 40);
      ];
  }

let step : Schema.order_step =
  {
    service = http;
    model = "big/model:1";
    effort = Some High;
    thinking = Some false;
    accounts = Some [ "own" ];
    request =
      [
        ("cache-retention", Text "long");
        ("provider-only", Texts [ "one" ]);
        ("return-progress", Flag true);
        ("temperature", Fraction 0.5);
        ("top-k", Whole 40);
      ];
  }

let bare_spec : Screen.spec =
  {
    service = "own";
    model = "small";
    effort = None;
    thinking = None;
    accounts = None;
    request = [];
  }

let bare_step : Schema.order_step =
  {
    service = http;
    model = "small";
    effort = None;
    thinking = None;
    accounts = None;
    request = [];
  }

(* {1 Changes} *)

(* What the screen means and what the server reads. *)
let changes : (Sent.change * Edit.change) list =
  let model = "big/model:1" in
  let keeper =
    match Keeper_id.Keeper_name.of_string "triage" with
    | Ok keeper -> keeper
    | Error reason -> failf "no Keeper can be called that: %s" reason
  in
  let account ?enabled ?label ?max_concurrent () : Edit.change =
    Set_account { account = "own"; enabled; label; max_concurrent }
  in
  let job ?steps ?enabled ?max_output_tokens key : Edit.change =
    match Schema.exact_lane_owner_of_key key with
    | Some job -> Set_job { job; steps; enabled; max_output_tokens }
    | None -> failf "the server has no job %s" key
  in
  [
    ( Set_order { order = "main"; steps = [ spec; bare_spec ]; max_context = Some 200_000 }
    , Set_order { id = "main"; steps = [ step; bare_step ]; max_context = Some 200_000 } );
    ( Set_order { order = "main"; steps = [ bare_spec ]; max_context = None }
    , Set_order { id = "main"; steps = [ bare_step ]; max_context = None } );
    (Remove_order { order = "main" }, Remove_order "main");
    ( Assign { keepers = [ "triage" ]; order = Some "main" }
    , Assign { keepers = [ keeper ]; order = "main" } );
    ( Assign { keepers = [ "triage" ]; order = None }
    , Unassign [ "triage" ] );
    ( Replace_model
        {
          service = "own";
          model;
          with_ =
            {
              service = "own";
              model = "small";
              effort = Keep;
              thinking = Clear;
              drops_request = true;
            };
        }
    , Replace_model
        {
          service = http;
          model;
          effort = None;
          by =
            {
              service = http;
              model = "small";
              effort = None;
              thinking = Some None;
              request = Some [];
            };
        } );
    ( Replace_model
        {
          service = "own";
          model;
          with_ =
            {
              service = "own";
              model = "small";
              effort = Put Effort_low;
              thinking = Keep;
              drops_request = false;
            };
        }
    , Replace_model
        {
          service = http;
          model;
          effort = None;
          by =
            {
              service = http;
              model = "small";
              effort = Some (Some Low);
              thinking = None;
              request = None;
            };
        } );
    ( Set_service { service = "own"; accounts = [ "own" ]; start = First }
    , Set_service { service = http; accounts = Some [ "own" ]; start = Fixed } );
    ( Set_service { service = "own"; accounts = [ "own" ]; start = By_keeper }
    , Set_service { service = http; accounts = Some [ "own" ]; start = Spread_by_keeper } );
    ( Setting (Rename_order { order = "main"; name = "first" })
    , Rename_order { order = "main"; name = "first" } );
    (Setting (Set_default { order = "main" }), Set_default "main");
    (Setting (Set_spare { order = Some "main" }), Set_spare (Some "main"));
    (Setting (Set_spare { order = None }), Set_spare None);
    ( Setting (Set_takes_spare { order = "main"; takes_spare = false })
    , Set_takes_spare { order = "main"; takes_spare = false } );
    (Setting (Set_context_cap { tokens = Some 300_000 }), Set_context_cap (Some 300_000));
    (Setting (Set_context_cap { tokens = None }), Set_context_cap None);
    ( Setting
        (Describe_model
           {
             service = "own";
             model;
             max_context = 262_144;
             tools_support = Some true;
             efforts = None;
             images_support = None;
           })
    , Describe_model
        {
          service = http;
          model;
          max_context = Some 262_144;
          tools_support = Some true;
          efforts = None;
          images_support = None;
        } );
    ( Setting
        (Describe_model
           {
             service = "own";
             model;
             max_context = 262_144;
             tools_support = Some true;
             efforts = Some [ Effort_low; Effort_high ];
             images_support = Some true;
           })
    , Describe_model
        {
          service = http;
          model;
          max_context = Some 262_144;
          tools_support = Some true;
          efforts = Some (Some [ Low; High ]);
          images_support = Some (Some true);
        } );
    ( Setting (Forget_model { service = "own"; model })
    , Forget_model { service = http; model } );
    (Setting (Enable_account { account = "own"; enabled = false }), account ~enabled:false ());
    (Setting (Label_account { account = "own"; label = "Mine" }), account ~label:"Mine" ());
    ( Setting (Limit_account { account = "own"; max_concurrent = Some 4 })
    , account ~max_concurrent:(Some 4) () );
    ( Setting (Limit_account { account = "own"; max_concurrent = None })
    , account ~max_concurrent:None () );
    ( Setting
        (Disconnect_account
           {
             account = "own";
             with_steps =
               [
                 In_an_order { order = "main"; step = 1 };
                 In_a_job { job = "librarian_exact"; step = 0 };
                 In_a_seat Reads_images;
               ];
           })
    , Disconnect_account
        {
          account = "own";
          with_steps =
            [ (Order "main", 1); (Job (Builtin Librarian), 0); (Seat Reads_images, 0) ];
        } );
    ( Setting (Disconnect_account { account = "own"; with_steps = [] })
    , Disconnect_account { account = "own"; with_steps = [] } );
    ( Set_job_steps { job = "verifier_exact"; steps = Some [ spec ] }
    , job ~steps:(Some [ step ]) "verifier_exact" );
    (Set_job_steps { job = "quiz/grade"; steps = None }, job ~steps:None "quiz/grade");
    ( Setting (Enable_job { job = "verifier_exact"; enabled = false })
    , job ~enabled:false "verifier_exact" );
    ( Setting (Limit_job { job = "librarian_memory"; max_output_tokens = Some 4000 })
    , job ~max_output_tokens:(Some 4000) "librarian_memory" );
    ( Setting (Limit_job { job = "librarian_memory"; max_output_tokens = None })
    , job ~max_output_tokens:None "librarian_memory" );
    ( Set_media { seat = Reads_images; step = Some bare_spec }
    , Set_media { seat = Reads_images; step = Some bare_step } );
    ( Set_media { seat = Makes_images; step = None }
    , Set_media { seat = Makes_images; step = None } );
  ]

let test_the_efforts_have_the_same_names () =
  check (list string) "weakest first"
    (List.map Effort.to_string Effort.all)
    (List.map Screen.effort_token Screen.all_efforts)

let change =
  testable (fun ppf change -> Yojson.Safe.pp ppf (Wire.change_to_yojson change)) ( = )

let test_the_server_reads_every_change () =
  let body = Sent.body (Sent.prepare ~expected_revision:sent_revision (Edit (List.map fst changes))) in
  match Wire.changes_of_yojson (Yojson.Safe.Util.member "changes" body) with
  | Ok read -> check (list change) "each as the screen means it" (List.map snd changes) read
  | Error reason ->
      failf "the server cannot read %s: %s" (Yojson.Safe.to_string body) reason

(* {1 Accounts} *)

let accounts : (Sent.connection * Connection.account) list =
  let row name =
    match Runtime_model_services.find (Runtime_service.of_name name) with
    | Some row -> row
    | None -> failf "the server does not connect %s" name
  in
  let into service (way_in : Sent.way_in) (as_read : Connection.way_in) :
      Sent.connection * Connection.account =
    ( { target = Of_service { service; way_in }; call = None }
    , {
        target = Service { row = row service; way_in = as_read; label = None };
        call = None;
      } )
  in
  let at key : Sent.connection * Connection.account =
    let address = "http://127.0.0.1:8000" and label = "Lab" in
    ( { target = At_address { address; key; label }; call = None }
    , { target = Own_server { address; key; label }; call = None } )
  in
  [
    into "claude-code" Own_login Own_login;
    into "codex" (Kept_login "one") (Kept_login "one");
    into "claude-code" (Finished_login "two") (Finished_login "two");
    into "deepseek" (Variable "A_KEY") (Variable "A_KEY");
    into "deepseek" (Pasted_key "not-a-real-key") (Pasted_key "not-a-real-key");
    into "ollama" Nothing_asked Unasked;
    ( {
        target = Of_service { service = "codex"; way_in = Own_login };
        call = Some { order = "main"; model = "gpt-6.2-sol"; effort = Some Effort_high };
      }
    , {
        target = Service { row = row "codex"; way_in = Own_login; label = None };
        call = Some { order = "main"; model = "gpt-6.2-sol"; effort = Some High };
      } );
    at None;
    at (Some "not-a-real-key");
  ]

let test_the_server_reads_every_connection () =
  let reads (sent : Sent.changes) (wanted : Connection.wanted) =
    let submission = Sent.prepare ~expected_revision:sent_revision sent in
    let body = Sent.body submission in
    let fields = List.remove_assoc "connection_id" (Yojson.Safe.Util.to_assoc body) in
    let read fields = Connection.request_of_body (Yojson.Safe.to_string (`Assoc fields)) in
    let meant : Connection.request =
      { expected_revision = revision; connection_id = submission.connection_id; wanted }
    in
    let with_id id = read (("connection_id", id) :: fields) in
    check bool "a new connection always carries an identity" true (Option.is_some meant.connection_id);
    check bool "older clients can still connect" true
      (read fields = Ok { meant with connection_id = None });
    let id = "019ae144-abc1-7012-9012-abcdef987654" in
    let body = Yojson.Safe.to_string body in
    List.iter
      (fun bad -> check bool "refused before connecting" true (Result.is_error (with_id bad)))
      [ `Null; `String ""; `String (String.uppercase_ascii id); `String "not a UUID" ];
    match Connection.request_of_body body with
    | Ok request -> check bool body true (request = meant)
    | Error reason -> failf "the server cannot read %s: %s" body reason
  in
  let along, changes = List.split changes in
  List.iter
    (fun ((account : Sent.connection), (meant : Connection.account)) ->
      reads (Connect { account; along = [] }) (One meant);
      reads (Connect { account; along }) (Several { accounts = [ meant ]; changes }))
    accounts

let test_the_server_reads_which_login_goes () =
  let read ~service ~login =
    Connection.kept_login_of_body (Yojson.Safe.to_string (Kept_login.body ~service ~login))
  in
  let reads label ~service ~account_id client =
    let expected : Connection.kept_login =
      { client; service = Runtime_service.of_name service; account_id }
    in
    check bool label true (read ~service ~login:account_id = Ok expected)
  in
  reads "one of Claude Code" ~service:"claude-code" ~account_id:"one"
    Runtime_account_home_layout.Claude_home;
  reads "one of Codex" ~service:"codex" ~account_id:"two"
    Runtime_account_home_layout.Codex_home

let test_the_server_reads_what_to_ask () =
  let source = Runtime_config_projection.config_source_revision_of_text "shown" in
  let revision = Runtime_config_projection.config_source_revision_to_string source in
  let sent = Check.make ~revision [ spec; bare_spec ] in
  match Server_model_check.request_of_body (Yojson.Safe.to_string (Check.body sent)) with
  | Ok request ->
      check bool "each step as an order has it" true (request.steps = [ step; bare_step ]);
      (match request.guard with
       | Pinned { check_id; expected_revision } ->
           check string "the stream" sent.check_id check_id;
           check bool "the shown file" true
             (Runtime_config_projection.equal_config_source_revision source expected_revision)
       | Unpinned -> fail "the check lost its settings")
  | Error reason -> failf "the server cannot read the steps: %s" reason

let () =
  let case name test = test_case name `Quick test in
  run "Tui_model_changes"
    [
      ( "the server reads",
        [
          case "the names of the efforts" test_the_efforts_have_the_same_names;
          case "every change" test_the_server_reads_every_change;
          case "every connection" test_the_server_reads_every_connection;
          case "which login goes" test_the_server_reads_which_login_goes;
          case "which steps to ask" test_the_server_reads_what_to_ask;
        ] );
    ]
