(** What the Models screen of the TUI sends to save, read by
    [Runtime_models_wire], which reads it on the server. *)

open Alcotest
module Edit = Runtime_models_edit
module Effort = Llm_provider.Reasoning_effort
module Schema = Runtime_schema
module Screen = Masc_tui_protocol.Wire_models
module Sent = Masc_tui_protocol.Wire_models_write
module Wire = Runtime_models_wire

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
    , Assign { keepers = [ keeper ]; order = Some "main" } );
    ( Assign { keepers = [ "triage" ]; order = None }
    , Assign { keepers = [ keeper ]; order = None } );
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
    (Setting (Set_context_cap { tokens = Some 300_000 }), Set_context_cap (Some 300_000));
    (Setting (Set_context_cap { tokens = None }), Set_context_cap None);
    ( Setting
        (Describe_model
           { service = "own"; model; max_context = 262_144; tools_support = Some true })
    , Describe_model
        {
          service = http;
          model;
          max_context = Some 262_144;
          tools_support = Some true;
          efforts = None;
          images_support = None;
        } );
    ( Setting (Forget_model { service = "own"; model })
    , Forget_model { service = http; model } );
    (Setting (Enable_account { account = "own"; enabled = false }), account ~enabled:false ());
    (Setting (Label_account { account = "own"; label = "Mine" }), account ~label:"Mine" ());
    ( Setting (Limit_account { account = "own"; max_concurrent = Some 4 })
    , account ~max_concurrent:(Some 4) () );
    ( Setting (Limit_account { account = "own"; max_concurrent = None })
    , account ~max_concurrent:None () );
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
  let body = Sent.body ~expected_revision:"r1" (Edit (List.map fst changes)) in
  match Wire.changes_of_yojson (Yojson.Safe.Util.member "changes" body) with
  | Ok read -> check (list change) "each as the screen means it" (List.map snd changes) read
  | Error reason ->
      failf "the server cannot read %s: %s" (Yojson.Safe.to_string body) reason

let () =
  let case name test = test_case name `Quick test in
  run "Tui_model_changes"
    [
      ( "the server reads",
        [
          case "the names of the efforts" test_the_efforts_have_the_same_names;
          case "every change" test_the_server_reads_every_change;
        ] );
    ]
