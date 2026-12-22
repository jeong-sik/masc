(* Changes to the model settings of runtime.toml, and the changes that take
   them back (RFC models-are-accounts-and-orders, D8). *)

open Alcotest
module Edit = Runtime_models_edit
module Wire = Runtime_models_wire
module Schema = Runtime_schema

let errors_text errors =
  String.concat
    "\n"
    (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors)
;;

let loaded text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors -> failf "the text does not load:\n%s\n---\n%s" (errors_text errors) text
;;

(* A file somebody keeps by hand: comments, two accounts of one client, a
   server of their own, two orders and the places that name them. *)
let file =
  {|# Who answers whom.
[runtime]
default = "main" # everybody starts here
spare = "spare"
max-context = 400000

[providers.first]
display-name = "First"
protocol = "claude-code"
command = "claude"

[providers.second]
display-name = "Second"
protocol = "claude-code"
command = "claude"
max-concurrent = 2

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"

[runtime.services.claude-code]
accounts = ["first", "second"]

[runtime.services.claude-code.models.claude-opus-5-6]
max-context = 1000000

[runtime.services.own.models."big/model:1"]
max-context = 262144
tools-support = true

[runtime.services.own.models.small]
max-context = 32768
tools-support = true

# The order most Keepers walk.
[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "own", model = "big/model:1", temperature = 0.2 },
]

[runtime.orders.spare]
max-context = 200000
steps = [
  { service = "own", model = "big/model:1" },
]

[runtime.assignments]
keeper-a = "spare"
keeper-b = "main"
|}
;;

let step ?effort ?thinking ?accounts ?(request = []) service model : Schema.order_step =
  { service = Runtime_service.of_name service; model; effort; thinking; accounts; request }
;;

let set_job ?steps ?enabled ?max_output_tokens key =
  Edit.Set_job
    { job = Option.get (Schema.exact_lane_owner_of_key key); steps; enabled; max_output_tokens }
;;

let refusals_text refusals = String.concat "\n" (List.map Wire.refusal_text refusals)

let planned ?(text = file) changes =
  match Edit.plan ~content:text (loaded text) changes with
  | Ok plan -> plan
  | Error refusals -> failf "refused: %s" (refusals_text refusals)
;;

let refused ?(text = file) label changes expected =
  match Edit.plan ~content:text (loaded text) changes with
  | Ok _ -> failf "%s was accepted" label
  | Error refusals ->
    check
      (list string)
      label
      (List.map (fun refusal -> Yojson.Safe.to_string (Wire.refusal_to_yojson refusal)) expected)
      (List.map (fun refusal -> Yojson.Safe.to_string (Wire.refusal_to_yojson refusal)) refusals)
;;

(* What a Keeper and a screen can tell of a file: the accounts, the services,
   the orders, the jobs, the media seats and the routes. A list no order of the
   file stands behind is sorted. *)
let settings text =
  let config = loaded text in
  let by_name rows = List.sort compare rows in
  let written =
    List.map (fun (answered : Schema.answered_step) -> Schema.show_order_step answered.step)
  in
  let accounts =
    List.map
      (fun (account : Schema.provider) ->
         account.id, account.display_name, account.enabled, account.max_concurrent)
      config.providers
  in
  let services =
    by_name
      (List.map
         (fun (service : Schema.service) ->
            ( Runtime_service.name service.name
            , Schema.show_service_accounts service.accounts
            , service.start
            , by_name (List.map Schema.show_service_model service.models) ))
         config.orders.services)
  in
  let orders =
    List.map
      (fun (order : Schema.order) ->
         order.id, order.max_context, written order.steps)
      config.orders.declared
  in
  let jobs =
    List.map
      (fun (job : Schema.exact_output_lane_decl) ->
         ( Schema.exact_lane_key job.owner
         , (job.enabled, job.max_output_tokens)
         , (written job.steps, job.slot_ids) ))
      config.exact_output_lane_decls
  in
  ( (accounts, services)
  , (by_name jobs, config.media)
  , (by_name orders, config.orders.context_cap)
  , (config.default_runtime_id, config.spare_lane_id, by_name config.keeper_assignments) )
;;

let steps_of text id =
  match
    List.find_opt
      (fun (order : Schema.order) -> String.equal order.id id)
      (loaded text).orders.declared
  with
  | None -> failf "no order is called %s" id
  | Some order -> List.map (fun (answered : Schema.answered_step) -> answered.step) order.steps
;;

let step_testable = testable Schema.pp_order_step Schema.equal_order_step
let claude = Runtime_service.Claude_code
let own = Runtime_service.Http "own"

let give ?effort ?thinking ?request service model : Edit.replacement =
  { service = Runtime_service.of_name service; model; effort; thinking; request }
;;

(* One of every change, each on the file above. *)
let one_of_each : (string * Edit.change list) list =
  [ ( "make an order"
    , [ Edit.Set_order
          { id = "night"
          ; steps =
              [ step "own" "big/model:1" ~thinking:false ~request:[ "temperature", Fraction 0.5 ]
              ; step "claude-code" "claude-opus-5-6" ~effort:Low ~accounts:[ "second" ]
              ]
          ; max_context = Some 100000
          }
      ] )
  ; ( "replace an order"
    , [ Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = Some 30000 } ] )
  ; "rename the order everybody names", [ Rename_order { order = "main"; name = "daily work" } ]
  ; "rename the spare", [ Rename_order { order = "spare"; name = "rest" } ]
  ; "another default", [ Set_default (Some "spare") ]
  ; "no spare", [ Set_spare None ]
  ; ( "assign Keepers that walked different orders"
    , [ Assign { keepers = [ "keeper-a"; "keeper-b"; "keeper-c" ]; order = Some "main" } ] )
  ; "follow the default", [ Assign { keepers = [ "keeper-a" ]; order = None } ]
  ; ( "a new model in every order"
    , [ Replace_model { service = own; model = "big/model:1"; effort = None; by = give "own" "small" } ]
    )
  ; ( "accounts in another order"
    , [ Set_service
          { service = claude; accounts = Some [ "second"; "first" ]; start = Spread_by_keeper }
      ] )
  ; ( "a service the file has no table for"
    , [ Set_service { service = own; accounts = Some [ "own" ]; start = Fixed } ] )
  ; ( "describe a model"
    , [ Describe_model
          { service = own; model = "new/one"; max_context = Some 64000; tools_support = Some true }
      ] )
  ; ( "describe a model again"
    , [ Describe_model
          { service = own; model = "small"; max_context = Some 16000; tools_support = Some false }
      ] )
  ; "forget a model", [ Forget_model { service = own; model = "small" } ]
  ; ( "change an account"
    , [ Set_account
          { account = "second"
          ; enabled = Some false
          ; label = Some "Spare one"
          ; max_concurrent = Some None
          }
      ] )
  ; ( "a job the file has no table for"
    , [ set_job
          "librarian_exact"
          ~steps:
            (Some
               [ step "claude-code" "claude-opus-5-6" ~effort:Low ~accounts:[ "second" ]
               ; step "own" "small"
               ])
          ~max_output_tokens:(Some 8000)
      ] )
  ; ( "a job of an add-on, not on yet"
    , [ set_job "operator-quiz/author" ~steps:(Some [ step "own" "small" ]) ~enabled:false ] )
  ; ( "a model for a media seat"
    , [ Set_media { seat = Reads_images; step = Some (step "own" "big/model:1") } ] )
  ; "no cap", [ Set_context_cap None ]
  ; ( "several at once"
    , [ Set_order { id = "night"; steps = [ step "own" "small" ]; max_context = None }
      ; Rename_order { order = "night"; name = "late" }
      ; Set_default (Some "late")
      ; Set_spare None
      ; Assign { keepers = [ "keeper-a"; "keeper-b" ]; order = None }
      ; Remove_order "spare"
      ] )
  ]
;;

let test_a_change_is_taken_back () =
  List.iter
    (fun (label, changes) ->
       let made = planned changes in
       check bool (label ^ " changes the settings") false (settings made.text = settings file);
       match made.undo with
       | None -> failf "%s cannot be taken back" label
       | Some undo ->
         let back = planned ~text:made.text undo in
         check bool (label ^ " is taken back") true (settings back.text = settings file))
    one_of_each
;;

(* Both screens send the JSON, and a save answers with it. *)
let test_a_change_is_the_same_in_json () =
  let undos =
    List.concat_map (fun (_, changes) -> Option.value (planned changes).undo ~default:[]) one_of_each
  in
  List.iter
    (fun change ->
       let json = Wire.change_to_yojson change in
       match Wire.changes_of_yojson (`List [ json ]) with
       | Ok [ read ] ->
         check string "the change reads back" (Yojson.Safe.to_string json)
           (Yojson.Safe.to_string (Wire.change_to_yojson read));
         check bool "and is the same one" true (read = change)
       | Ok _ -> fail "one change came back as several"
       | Error message -> failf "%s: %s" (Yojson.Safe.to_string json) message)
    (List.concat_map snd one_of_each @ undos)
;;

let test_a_key_nobody_knows_is_refused () =
  List.iter
    (fun (label, text) ->
       match Wire.changes_of_yojson (Yojson.Safe.from_string text) with
       | Ok _ -> failf "%s was read" label
       | Error _ -> ())
    [ "a change nobody knows", {|[{"change":"set_lane","order":"main"}]|}
    ; "a misspelt key", {|[{"change":"set_order","order":"x","steps":[],"max_contxt":1}]|}
    ; ( "a misspelt key of a step"
      , {|[{"change":"set_order","order":"x","steps":[{"service":"own","model":"small","efort":"low"}]}]|}
      )
    ; ( "an effort nobody knows"
      , {|[{"change":"set_order","order":"x","steps":[{"service":"own","model":"small","effort":"huge"}]}]|}
      )
    ; "a start nobody knows", {|[{"change":"set_service","service":"own","accounts":["own"],"start":"best"}]|}
    ; "a default left out", {|[{"change":"set_default"}]|}
    ]
;;

(* The same file with internal jobs and a media seat, one job of them written
   by runtime id. *)
let file_with_jobs =
  file
  ^ {|
# Reads what was said, after every turn.
[runtime.exact_output_lanes.librarian_exact]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "low", accounts = ["second"] },
  { service = "own", model = "big/model:1" },
]
max_output_tokens = 8000 # a page

[runtime.exact_output_lanes.verifier_exact]
steps = [
  { service = "own", model = "small" },
]
enabled = false

[runtime.exact_output_lanes.board_attention_exact]
slots = ["own.before"]
thinking = false

[runtime.media]
vision_reader = { service = "own", model = "big/model:1" }
image_generator = "own.painter"
|}
;;

let test_a_job_and_a_seat_go_back_to_the_same_text () =
  List.iter
    (fun (label, change) ->
       let made = planned ~text:file_with_jobs [ change ] in
       check bool (label ^ " changes the file") false (String.equal made.text file_with_jobs);
       check
         string
         (label ^ " is taken back")
         file_with_jobs
         (planned ~text:made.text (Option.get made.undo)).text)
    [ "other models for a job", set_job "librarian_exact" ~steps:(Some [ step "own" "small" ])
    ; "another limit", set_job "librarian_exact" ~max_output_tokens:(Some 4000)
    ; "a job turned off", set_job "librarian_exact" ~enabled:false
    ; "a job turned on", set_job "verifier_exact" ~enabled:true
    ; ( "another model for a seat"
      , Set_media { seat = Reads_images; step = Some (step "own" "small" ~thinking:false) } )
    ; ( "a new model in every order, job and seat"
      , Replace_model { service = own; model = "big/model:1"; effort = None; by = give "own" "new" } )
    ]
;;

(* No change writes a runtime id, so one that takes it out of the file has
   nothing to take it back. *)
let test_steps_take_the_place_of_runtime_ids () =
  let made =
    planned
      ~text:file_with_jobs
      [ set_job "board_attention_exact" ~steps:(Some [ step "own" "small" ]) ]
  in
  let calls =
    List.concat_map
      (fun (job : Schema.exact_output_lane_decl) ->
         match job.owner with
         | Builtin Board_attention -> job.slot_ids
         | Builtin _ | Addon _ -> [])
      (loaded made.text).exact_output_lane_decls
  in
  check (list string) "the job calls its steps" [ "own.small" ] calls;
  check bool "and does not go back" true (Option.is_none made.undo);
  let made = planned ~text:file_with_jobs [ Set_media { seat = Makes_images; step = None } ] in
  check (option string) "the seat is left open" None (loaded made.text).media.image_generator;
  check bool "and does not go back either" true (Option.is_none made.undo)
;;

let test_the_rest_of_the_file_stays () =
  let made = planned [ Rename_order { order = "main"; name = "daily" }; Set_context_cap (Some 300000) ] in
  List.iter
    (fun line ->
       check bool ("the file keeps: " ^ line) true
         (List.mem line (String.split_on_char '\n' made.text)))
    [ "# Who answers whom."
    ; {|default = "daily" # everybody starts here|}
    ; "# The order most Keepers walk."
    ; {|  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },|}
    ; "[runtime.orders.daily]"
    ]
;;

let test_a_new_model_takes_the_place_of_the_old () =
  let text =
    (planned
       [ Set_order
           { id = "main"
           ; steps =
               [ step "claude-code" "claude-opus-5-6" ~effort:High ~accounts:[ "second" ]
               ; step "claude-code" "claude-opus-5-6" ~effort:Low
               ; step "own" "big/model:1"
               ]
           ; max_context = None
           }
       ])
      .text
  in
  let steps ?effort by =
    steps_of
      (planned ~text [ Replace_model { service = claude; model = "claude-opus-5-6"; effort; by } ]).text
      "main"
  in
  check
    (list step_testable)
    "a step keeps its effort and its accounts"
    [ step "claude-code" "claude-fable-5-2" ~effort:High ~accounts:[ "second" ]
    ; step "claude-code" "claude-fable-5-2" ~effort:Low
    ; step "own" "big/model:1"
    ]
    (steps (give "claude-code" "claude-fable-5-2"));
  check
    (list step_testable)
    "only the steps of one effort"
    [ step "claude-code" "claude-fable-5-2" ~effort:Medium ~accounts:[ "second" ]
    ; step "claude-code" "claude-opus-5-6" ~effort:Low
    ; step "own" "big/model:1"
    ]
    (steps ~effort:High (give "claude-code" "claude-fable-5-2" ~effort:(Some Medium)));
  check
    (list step_testable)
    "another service has other accounts, and a step is not written twice"
    [ step "own" "big/model:1" ]
    (steps (give "own" "big/model:1" ~effort:None))
;;

let test_what_cannot_stand_is_refused () =
  refused
    "an order nobody made"
    [ Set_default (Some "gone") ]
    [ Order_absent "gone" ];
  refused "a name that is taken" [ Rename_order { order = "main"; name = "spare" } ] [ Order_exists "spare" ];
  refused
    "an order in use"
    [ Remove_order "spare" ]
    [ Order_in_use { order = "spare"; references = [ Keeper_assignment "keeper-a"; Spare_lane ] } ];
  refused
    "a model in use"
    [ Forget_model { service = own; model = "big/model:1" } ]
    [ Model_in_use { service = own; model = "big/model:1"; places = [ Order "main"; Order "spare" ] } ];
  refused
    "a step no account answers"
    [ Set_order { id = "main"; steps = [ step "own" "small"; step "codex" "gpt-6.2-sol" ]; max_context = None } ]
    [ Nobody_answers { place = Order "main"; step = Some 1 } ];
  refused
    "an order whose accounts are all off"
    [ Set_account { account = "own"; enabled = Some false; label = None; max_concurrent = None } ]
    [ Nobody_answers { place = Order "spare"; step = None } ];
  refused
    "two accounts and no word on which answers"
    [ Set_service { service = claude; accounts = None; start = Fixed } ]
    [ Accounts_undecided { service = claude; accounts = [ "first"; "second" ] } ]
;;

let test_a_refusal_names_the_job_or_the_seat () =
  let refused = refused ~text:file_with_jobs in
  let librarian = Schema.Job (Builtin Librarian)
  and codex = step "codex" "gpt-6.2-sol" in
  refused
    "a model that jobs and seats call"
    [ Forget_model { service = own; model = "big/model:1" } ]
    [ Model_in_use
        { service = own
        ; model = "big/model:1"
        ; places = [ Order "main"; Order "spare"; librarian; Seat Reads_images ]
        }
    ];
  refused
    "a step of a job no account answers"
    [ set_job "librarian_exact" ~steps:(Some [ step "own" "small"; codex ]) ]
    [ Nobody_answers { place = librarian; step = Some 1 } ];
  refused
    "a media seat no account answers"
    [ Set_media { seat = Reads_images; step = Some codex } ]
    [ Nobody_answers { place = Seat Reads_images; step = None } ];
  refused
    "a job turned on with nobody to call"
    [ set_job "verifier_exact" ~steps:(Some [ codex ]) ~enabled:true ]
    [ Nobody_answers { place = Job (Builtin Verifier); step = None } ];
  refused
    "an account that is all an order and a seat have"
    [ Set_account { account = "own"; enabled = Some false; label = None; max_concurrent = None } ]
    [ Nobody_answers { place = Order "spare"; step = None }
    ; Nobody_answers { place = Seat Reads_images; step = None }
    ];
  check
    int
    "a job that is off may wait for its account"
    1
    (List.length
       (Option.get
          (planned ~text:file_with_jobs [ set_job "verifier_exact" ~steps:(Some [ codex ]) ]).undo))
;;

(* The fields both screens read a place from. *)
let test_a_place_in_json () =
  let written (refusal : Edit.refusal) = Yojson.Safe.sort (Wire.refusal_to_yojson refusal) in
  let read label expected refusal =
    check
      string
      label
      (Yojson.Safe.to_string (Yojson.Safe.sort (Yojson.Safe.from_string expected)))
      (Yojson.Safe.to_string (written refusal))
  in
  read
    "a job and its step"
    {|{"code":"nobody_answers","job":"operator-quiz/author","step":1}|}
    (Nobody_answers
       { place = Job (Option.get (Schema.exact_lane_owner_of_key "operator-quiz/author"))
       ; step = Some 1
       });
  read
    "a seat, which has one step"
    {|{"code":"effort_not_taken","seat":"makes_images","service":"own","model":"small","takes":["low"]}|}
    (Step_at_fault
       (Step_refused
          { place = Seat Makes_images
          ; index = 0
          ; step = step "own" "small" ~effort:High
          ; fault = Effort_not_taken [ Low ]
          }));
  read
    "the places that call a model"
    {|{"code":"model_in_use","service":"own","model":"small","orders":["main"],"jobs":["librarian_exact"],"seats":["reads_images"]}|}
    (Model_in_use
       { service = own
       ; model = "small"
       ; places = [ Order "main"; Job (Builtin Librarian); Seat Reads_images ]
       })
;;

(* A step may wait for its account as long as another one answers. *)
let test_an_account_may_leave_a_step_empty () =
  let off account =
    Edit.Set_account { account; enabled = Some false; label = None; max_concurrent = None }
  in
  let config = loaded (planned [ off "first"; off "second" ]).text in
  let on (step : Schema.answered_step) =
    List.filter
      (fun (call : Schema.step_call) ->
         List.exists
           (fun (account : Schema.provider) ->
              account.enabled && String.equal account.id call.account)
           config.providers)
      step.calls
  in
  match config.orders.declared with
  | { id = "main"; steps = [ waiting; answering ]; _ } :: _ ->
    check int "nobody answers the first step" 0 (List.length (on waiting));
    check int "the next one does" 1 (List.length (on answering))
  | _ -> fail "the order lost a step"
;;

(* The dashboard's first save on a file that has no order yet. *)
let test_a_file_without_orders_gets_its_first () =
  let text =
    {|[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
|}
  in
  let made =
    planned
      ~text
      [ Describe_model { service = own; model = "small"; max_context = Some 32768; tools_support = Some true }
      ; Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = None }
      ; Set_default (Some "main")
      ; Assign { keepers = [ "keeper-a" ]; order = Some "main" }
      ]
  in
  let config = loaded made.text in
  check (option string) "the default is the order" (Some "main") config.default_runtime_id;
  check
    (list (pair string string))
    "the Keeper walks it"
    [ "keeper-a", "main" ]
    config.keeper_assignments;
  let undo = Option.get made.undo in
  check
    bool
    "and all of it is taken back"
    true
    (settings (planned ~text:made.text undo).text = settings text)
;;

let with_file text use =
  let snapshot = Runtime.For_testing.snapshot () in
  let dir = Filename.temp_dir "models" "" in
  let path = Filename.concat dir "runtime.toml" in
  let write text = Out_channel.with_open_bin path (fun out -> output_string out text) in
  let read () = In_channel.with_open_bin path In_channel.input_all in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore snapshot;
      Array.iter (fun name -> Sys.remove (Filename.concat dir name)) (Sys.readdir dir);
      Sys.rmdir dir)
    (fun () ->
       write text;
       use ~path ~write ~read)
;;

let revision text =
  Runtime.(config_source_revision_to_string (config_source_revision_of_text text))
;;

let failure = function
  | Runtime.Models_refused refusals -> refusals_text refusals
  | Models_edit_failed detail -> detail
  | Models_source_conflict _ -> "the revision was not the one on disk"
;;

let test_a_save_is_on_the_revision_it_was_made_on () =
  Eio_main.run
  @@ fun _ ->
  with_file file (fun ~path ~write ~read ->
    let edit ~on changes =
      Runtime.edit_models ~runtime_config_path:path ~expected_source_revision:(revision on) changes
    in
    let narrow = [ Edit.Set_context_cap (Some 300000) ] in
    let saved =
      match edit ~on:file narrow with
      | Ok { receipt; undo; unapplied } ->
        check (list string) "nothing waits outside the file" [] unapplied;
        check
          string
          "the receipt names the text on disk"
          (revision (read ()))
          (Runtime.config_source_revision_to_string receipt.observation.source_revision);
        check (option int) "the cap is in the file" (Some 300000) (loaded (read ())).orders.context_cap;
        Option.get undo
      | Error error -> failf "the change was refused: %s" (failure error)
    in
    let text = read () in
    (match edit ~on:file narrow with
     | Error (Models_source_conflict current) ->
       check string "the conflict holds the text of now" text current.source_text
     | Ok _ | Error (Models_refused _ | Models_edit_failed _) ->
       fail "a change made on an older text was not told so");
    (match
       edit
         ~on:text
         [ Set_order { id = "main"; steps = [ step "own" "nobody-knows-it" ]; max_context = None } ]
     with
     | Error
         (Models_refused
            [ Step_at_fault (Step_refused { place = Order "main"; index = 0; fault = Unknown_window; _ }) ])
       -> ()
     | Error error -> failf "refused otherwise: %s" (failure error)
     | Ok _ -> fail "a model whose window nobody states was saved");
    check string "a refused change writes nothing" text (read ());
    (match edit ~on:text saved with
     | Ok _ -> check bool "the undo takes it back" true (settings (read ()) = settings file)
     | Error error -> failf "the undo was refused: %s" (failure error));
    (* Somebody edits the file by hand: no change at all loads it. *)
    let by_hand = String.concat "" [ read (); "\n# by hand\n" ] in
    write by_hand;
    match edit ~on:by_hand [] with
    | Ok { receipt; undo = Some []; unapplied = _ } ->
      check string "the text by hand is the one in force" by_hand receipt.observation.source_text
    | Ok { undo = Some (_ :: _) | None; _ } -> fail "no change has something to take back"
    | Error error -> failf "the file as it is was refused: %s" (failure error))
;;

(* A client process starts for each call of a job, and only the operator knows
   how many the account takes. *)
let test_a_job_needs_the_seats_of_its_clients () =
  Eio_main.run
  @@ fun _ ->
  with_file file (fun ~path ~write:_ ~read ->
    let edit changes =
      Runtime.edit_models ~runtime_config_path:path ~expected_source_revision:(revision file) changes
    in
    let opus = step "claude-code" "claude-opus-5-6" in
    let reads = set_job "librarian_exact" ~steps:(Some [ opus; { opus with effort = Some High } ]) in
    (match edit [ reads ] with
     | Error (Models_refused [ Invalid { path; message = _ } ]) ->
       check
         string
         "the account that states none, once for both of its runtimes"
         "providers.first.max-concurrent"
         path
     | Error error -> failf "refused otherwise: %s" (failure error)
     | Ok _ -> fail "a job was given a client with no seats");
    check string "nothing is written" file (read ());
    let seats =
      Edit.Set_account { account = "first"; enabled = None; label = None; max_concurrent = Some (Some 2) }
    in
    match edit [ seats; reads ] with
    | Error error -> failf "the job was refused: %s" (failure error)
    | Ok _ ->
      check
        (list (list string))
        "the job is in the file"
        [ [ "first.claude-opus-5-6"
          ; "second.claude-opus-5-6"
          ; "first.claude-opus-5-6-high"
          ; "second.claude-opus-5-6-high"
          ]
        ]
        (List.map
           (fun (job : Schema.exact_output_lane_decl) -> job.slot_ids)
           (loaded (read ())).exact_output_lane_decls))
;;

let () =
  run
    "runtime_models_edit"
    [ ( "changes"
      , [ test_case "a change is taken back" `Quick test_a_change_is_taken_back
        ; test_case "a change is the same in JSON" `Quick test_a_change_is_the_same_in_json
        ; test_case "a key nobody knows is refused" `Quick test_a_key_nobody_knows_is_refused
        ; test_case
            "a job and a seat go back to the same text"
            `Quick
            test_a_job_and_a_seat_go_back_to_the_same_text
        ; test_case
            "steps take the place of runtime ids"
            `Quick
            test_steps_take_the_place_of_runtime_ids
        ; test_case "the rest of the file stays" `Quick test_the_rest_of_the_file_stays
        ; test_case
            "a new model takes the place of the old"
            `Quick
            test_a_new_model_takes_the_place_of_the_old
        ; test_case "what cannot stand is refused" `Quick test_what_cannot_stand_is_refused
        ; test_case
            "a refusal names the job or the seat"
            `Quick
            test_a_refusal_names_the_job_or_the_seat
        ; test_case "a place in JSON" `Quick test_a_place_in_json
        ; test_case
            "an account may leave a step empty"
            `Quick
            test_an_account_may_leave_a_step_empty
        ; test_case
            "a file without orders gets its first"
            `Quick
            test_a_file_without_orders_gets_its_first
        ] )
    ; ( "saving"
      , [ test_case
            "a save is on the revision it was made on"
            `Quick
            test_a_save_is_on_the_revision_it_was_made_on
        ; test_case
            "a job needs the seats of its clients"
            `Quick
            test_a_job_needs_the_seats_of_its_clients
        ] )
    ]
;;
