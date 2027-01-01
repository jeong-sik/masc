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
exact-body-timeout-s = 120.0

[runtime.services.claude-code]
accounts = ["first", "second"]

[runtime.services.claude-code.models.claude-opus-5-6]
max-context = 1000000

[runtime.services.own.models."big/model:1"]
max-context = 262144
tools-support = true
thinking-support = false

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

let with_part part by text =
  match Astring.String.cut ~sep:part text with
  | Some (before, after) -> before ^ by ^ after
  | None -> failf "the file has no %s" part
;;

(* The same with internal jobs and a media seat. *)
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
steps = [
  { service = "own", model = "small" },
]

[runtime.media]
vision_reader = { service = "own", model = "big/model:1" }
|}
;;

(* What a job or a seat needs of a model on the server of the file is the
   catalog's to say. *)
let catalog =
  {|
[[providers]]
id = "own"
kind = "openai_compat"
base_url = "https://example.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat"

[[models]]
model_id = "big/model:1"
provider_name = "own"
base = "openai_chat"
max_context_tokens = 262144
supports_image_input = true

[[models]]
model_id = "small"
provider_name = "own"
base = "openai_chat"
max_context_tokens = 32768
supports_image_input = true

[[models]]
model_id = "unranked"
provider_name = "own"
base = "openai_chat_extended"
max_context_tokens = 131072
|}
;;

let with_catalog test () =
  let previous = Llm_provider.Catalog_snapshot.current () in
  (match Llm_provider.Model_catalog.of_toml_string ~source:"models edit" catalog with
   | Error detail -> fail detail
   | Ok models ->
     (match Llm_provider.Catalog_snapshot.of_model_catalog (Some models) with
      | Error error -> fail (Llm_provider.Catalog_snapshot.error_to_string error)
      | Ok snapshot -> Llm_provider.Catalog_snapshot.publish snapshot));
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous) test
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
         order.id, (order.max_context, order.takes_spare), written order.steps)
      config.orders.declared
  in
  let jobs =
    List.map
      (fun (job : Schema.exact_output_lane_decl) ->
         ( Schema.exact_lane_key job.owner
         , (job.enabled, job.max_output_tokens)
         , ( (match job.steps with
              | Own steps -> None, written steps
              | Follows_default order -> Some order.id, written order.steps)
           , job.slot_ids ) ))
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

(* A model on the server of the file. *)
let describe ?efforts ?images_support ?(tools_support = true) model ~max_context =
  Edit.Describe_model
    { service = own
    ; model
    ; max_context = Some max_context
    ; tools_support = Some tools_support
    ; efforts
    ; images_support
    }
;;

let give ?effort ?thinking ?request service model : Edit.replacement =
  { service = Runtime_service.of_name service; model; effort; thinking; request }
;;

let assign names order =
  let keeper name =
    match Keeper_id.Keeper_name.of_string name with
    | Ok keeper -> keeper
    | Error detail -> failf "%S is no Keeper name: %s" name detail
  in
  match order with
  | Some order -> Edit.Assign { keepers = List.map keeper names; order }
  | None -> Edit.Unassign names
;;

let turned account on =
  Edit.Set_account { account; enabled = Some on; label = None; max_concurrent = None }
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
  ; "another default", [ Set_default "spare" ]
  ; "no spare", [ Set_spare None ]
  ; "an order off the spare one", [ Set_takes_spare { order = "main"; takes_spare = false } ]
  ; ( "assign Keepers that walked different orders"
    , [ assign [ "keeper-a"; "keeper-b"; "keeper-c" ] (Some "main") ] )
  ; "follow the default", [ assign [ "keeper-a" ] None ]
  ; ( "a new model in every order"
    , [ Replace_model { service = own; model = "big/model:1"; effort = None; by = give "own" "small" } ]
    )
  ; ( "accounts in another order"
    , [ Set_service
          { service = claude; accounts = Some [ "second"; "first" ]; start = Spread_by_keeper }
      ] )
  ; ( "a service the file has no table for"
    , [ Set_service { service = own; accounts = Some [ "own" ]; start = Fixed } ] )
  ; "describe a model", [ describe "new/one" ~max_context:64000 ]
  ; "describe a model again", [ describe "small" ~max_context:16000 ~tools_support:false ]
  ; ( "say which levels a model takes, and that it reads images"
    , [ describe
          "small"
          ~max_context:32768
          ~efforts:(Some [ Low; High ])
          ~images_support:(Some true)
      ] )
  ; "say that a model does not think", [ describe "small" ~max_context:32768 ~efforts:(Some []) ]
  ; ( "say that nobody knows how a model thinks"
    , [ describe "big/model:1" ~max_context:262144 ~efforts:None ] )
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
  ; "a job that follows the default, turned off", [ set_job "candle_appraiser" ~enabled:false ]
  ; ( "a limit for a job that follows the default"
    , [ set_job "librarian_exact" ~max_output_tokens:(Some 4000) ] )
  ; ( "a job of an add-on, not on yet"
    , [ set_job "operator-quiz/author" ~steps:(Some [ step "own" "small" ]) ~enabled:false ] )
  ; ( "a job of an add-on that follows the default from the start"
    , [ set_job "operator-quiz/author" ~steps:None ] )
  ; ( "a model for a media seat"
    , [ Set_media { seat = Reads_images; step = Some (step "own" "big/model:1") } ] )
  ; ( "an account without a word for it"
    , [ Set_account
          { account = "second"; enabled = None; label = Some ""; max_concurrent = None }
      ] )
  ; "no cap", [ Set_context_cap None ]
  ; ( "several at once"
    , [ Set_order { id = "night"; steps = [ step "own" "small" ]; max_context = None }
      ; Rename_order { order = "night"; name = "late" }
      ; Set_default "late"
      ; Set_spare None
      ; assign [ "keeper-a"; "keeper-b" ] None
      ; Remove_order "spare"
      ] )
  ; ( "two orders swap their names"
    , [ Rename_order { order = "main"; name = "between" }
      ; Rename_order { order = "spare"; name = "main" }
      ; Rename_order { order = "between"; name = "spare" }
      ] )
  ; ( "a name one order left and another took"
    , [ Rename_order { order = "main"; name = "daily" }
      ; Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = None }
      ] )
  ]
;;

let with_file text use =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let dir = Filename.temp_dir "models" "" in
  let path = Filename.concat dir "runtime.toml" in
  let write text = Out_channel.with_open_bin path (fun out -> output_string out text) in
  let read () = In_channel.with_open_bin path In_channel.input_all in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Array.iter (fun name -> Sys.remove (Filename.concat dir name)) (Sys.readdir dir);
      Sys.rmdir dir)
    (fun () ->
       write text;
       use ~path ~write ~read)
;;

let failure = function
  | Runtime_models_commit.Models_refused refusals -> refusals_text refusals
  | Models_edit_failed detail -> detail
  | Models_source_conflict _ -> "the revision was not the one on disk"
;;

let save ~path ~on changes =
  Runtime_models_commit.edit_models ~runtime_config_path:path
    ~expected_source_revision:(Runtime_config_projection.config_source_revision_of_text on) changes
;;

let saved ~path ~read label changes =
  match save ~path ~on:(read ()) changes with
  | Ok edit -> edit
  | Error error -> failf "%s was refused: %s" label (failure error)
;;

(* On disk, since a save judges more than the planner does. *)
let test_a_change_is_taken_back () =
  Eio_main.run
  @@ fun _ ->
  let made_and_taken_back text (label, changes) =
    with_file text (fun ~path ~write:_ ~read ->
      let made = saved ~path ~read label changes in
      check bool (label ^ " changes the settings") false (settings (read ()) = settings text);
      match made.undo with
      | None | Some [] -> failf "%s cannot be taken back" label
      | Some (_ :: _ as undo) ->
        let (_ : Runtime_models_commit.models_edit) = saved ~path ~read (label ^ ", taken back") undo in
        check bool (label ^ " is taken back") true (settings (read ()) = settings text))
  in
  List.iter (made_and_taken_back file) one_of_each;
  List.iter
    (made_and_taken_back file_with_jobs)
    [ "a job that follows the default again", [ set_job "librarian_exact" ~steps:None ]
    ; ( "one that leaves nothing to say"
      , [ set_job "verifier_exact" ~steps:None ~enabled:true ] )
    ]
;;

(* A job of an add-on is in the file by its table alone, so a change that
   leaves nothing in the table leaves the table. *)
let test_a_job_of_an_add_on_outlives_its_last_word () =
  Eio_main.run
  @@ fun _ ->
  let grade = "quiz/grade" in
  let follows text =
    match
      List.find_opt
        (fun (job : Schema.exact_output_lane_decl) ->
           String.equal (Schema.exact_lane_key job.owner) grade)
        (loaded text).exact_output_lane_decls
    with
    | Some job -> job.enabled && Schema.follows_default job
    | None -> false
  in
  List.iter
    (fun (label, said, change) ->
       let text = String.concat "\n" [ file; "[runtime.addon_exact_lanes.quiz.grade]"; said; "" ] in
       with_file text (fun ~path ~write:_ ~read ->
         let made = saved ~path ~read label [ change ] in
         check bool (label ^ ", and the job follows the default order") true (follows (read ()));
         let (_ : Runtime_models_commit.models_edit) =
           saved ~path ~read (label ^ ", taken back") (Option.get made.undo)
         in
         check bool (label ^ " is taken back") true (settings (read ()) = settings text)))
    [ ( "its models go"
      , {|steps = [{ service = "own", model = "small" }]|}
      , set_job grade ~steps:None )
    ; "it is turned on", "enabled = false", set_job grade ~enabled:true
    ; "its limit goes", "max_output_tokens = 4000", set_job grade ~max_output_tokens:None
    ];
  let empty = file ^ "\n[runtime.addon_exact_lanes.quiz.grade]\n" in
  with_file empty (fun ~path ~write:_ ~read ->
    let off = saved ~path ~read "it is turned off" [ set_job grade ~enabled:false ] in
    check bool "it is off" false (follows (read ()));
    let (_ : Runtime_models_commit.models_edit) = saved ~path ~read "and back on" (Option.get off.undo) in
    check bool "and follows the default order as before" true (follows (read ()));
    let gone =
      saved
        ~path
        ~read
        "its empty table goes"
        [ Edit.Forget_job (Option.get (Schema.exact_lane_owner_of_key grade)) ]
    in
    check bool "it has no job" false (follows (read ()));
    let (_ : Runtime_models_commit.models_edit) = saved ~path ~read "and comes back" (Option.get gone.undo) in
    check bool "and follows the default order again" true (follows (read ())))
;;

(* What cannot run with nothing said of it is not left so. *)
let test_a_job_keeps_what_it_cannot_run_without () =
  let refusals label text change =
    match Edit.plan ~content:text (loaded text) [ change ] with
    | Error refusals -> refusals
    | Ok _ -> failf "%s was accepted" label
  in
  let needs_its_limit label text change =
    match refusals label text change with
    | [ Limit_missing Librarian_memory ] -> ()
    | others -> failf "%s: refused otherwise: %s" label (refusals_text others)
  in
  let memory = "librarian_memory" in
  let with_table key said text = Printf.sprintf "%s\n[runtime.exact_output_lanes.%s]\n%s\n" text key said in
  needs_its_limit
    "the limit of a job that needs one"
    (with_table memory "max_output_tokens = 8192" file)
    (set_job memory ~max_output_tokens:None);
  needs_its_limit
    "turning it on without one"
    (with_table memory "enabled = false" file)
    (set_job memory ~enabled:true);
  needs_its_limit
    "giving it a model before a limit"
    file
    (set_job memory ~steps:(Some [ step "own" "small" ]))
;;

let test_a_job_and_a_seat_go_back_to_the_same_text () =
  Eio_main.run
  @@ fun _ ->
  List.iter
    (fun (label, change) ->
       with_file file_with_jobs (fun ~path ~write:_ ~read ->
         let made = saved ~path ~read label [ change ] in
         check bool (label ^ " changes the file") false (String.equal (read ()) file_with_jobs);
         let (_ : Runtime_models_commit.models_edit) =
           saved ~path ~read (label ^ ", taken back") (Option.get made.undo)
         in
         check string (label ^ " is taken back") file_with_jobs (read ())))
    [ "other models for a job", set_job "librarian_exact" ~steps:(Some [ step "own" "small" ])
    ; "another limit", set_job "librarian_exact" ~max_output_tokens:(Some 4000)
    ; "a job turned off", set_job "librarian_exact" ~enabled:false
    ; "a job turned on", set_job "verifier_exact" ~enabled:true
    ; ( "another model for a seat"
      , Set_media { seat = Reads_images; step = Some (step "own" "big/model:1" ~thinking:false) } )
    ; ( "a new model in every order, job and seat"
      , Replace_model { service = own; model = "big/model:1"; effort = None; by = give "own" "small" }
      )
    ]
;;

(* It is off without a word of the file, so being on is what the file has to say,
   and being off is what it can leave out. *)
let test_a_job_that_is_off_by_default () =
  let reader = "workspace_memory_reader" in
  let is_on text =
    List.exists
      (fun (job : Schema.exact_output_lane_decl) ->
         String.equal (Schema.exact_lane_key job.owner) reader && job.enabled)
      (loaded text).exact_output_lane_decls
  in
  check bool "off in a file that does not name it" false (is_on file);
  let on = planned [ set_job reader ~enabled:true ] in
  check bool "turned on" true (is_on on.text);
  let off = planned ~text:on.text [ set_job reader ~enabled:false ] in
  check bool "and off again" false (is_on off.text);
  check bool "with no table left that a server without the job would refuse" false
    (Toml_line_editor.has_table off.text ~path:("runtime.exact_output_lanes." ^ reader));
  let on_again = planned ~text:off.text (Option.get off.undo) in
  check bool "the undo turns it on" true (is_on on_again.text);
  let with_a_model =
    planned [ set_job reader ~steps:(Some [ step "own" "small" ]) ]
  in
  check bool "a model alone does not turn it on" false (is_on with_a_model.text);
  let taken_back = planned ~text:on.text (Option.get on.undo) in
  check bool "the undo turns it off" false (is_on taken_back.text);
  check (list string) "a file that is silent on it states no such job" []
    (Edit.stated_jobs (loaded taken_back.text)
     |> List.map (fun (job : Edit.job) -> Schema.exact_lane_key job.owner))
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
    (Edit.Disconnect_account
       { account = "second"
       ; with_steps =
           [ Order "main", 1; Job (Builtin Librarian), 0; Seat Reads_images, 0 ]
       }
     :: List.concat_map snd one_of_each
     @ undos)
;;

let test_a_key_nobody_knows_is_refused () =
  List.iter
    (fun (label, text) ->
       match Wire.changes_of_yojson (Yojson.Safe.from_string text) with
       | Ok _ -> failf "%s was read" label
       | Error _ -> ())
    [ "a change nobody knows", {|[{"change":"set_lane","order":"main"}]|}
    ; ( "a misspelt key"
      , {|[{"change":"set_order","order":"x","steps":[],"max_context":null,"max_contxt":1}]|} )
    ; ( "a misspelt key of a step"
      , {|[{"change":"set_order","order":"x","max_context":null,"steps":[{"service":"own","model":"small","efort":"low"}]}]|}
      )
    ; ( "an effort nobody knows"
      , {|[{"change":"set_order","order":"x","max_context":null,"steps":[{"service":"own","model":"small","effort":"huge"}]}]|}
      )
    ; ( "a level nobody knows among those of a model"
      , {|[{"change":"describe_model","service":"own","model":"small","max_context":null,"efforts":["low","huge"]}]|}
      )
    ; "a start nobody knows", {|[{"change":"set_service","service":"own","accounts":["own"],"start":"best"}]|}
    ; "a default left out", {|[{"change":"set_default"}]|}
    ; "no default", {|[{"change":"set_default","order":null}]|}
    ; "an account neither on nor off", {|[{"change":"set_account","account":"own","enabled":null}]|}
    ; "an account without a name", {|[{"change":"set_account","account":"own","label":null}]|}
    ; ( "accounts among the request values"
      , {|[{"change":"set_order","order":"x","max_context":null,"steps":[{"service":"own","model":"small","request":{"accounts":["own"]}}]}]|}
      )
    ; ( "a request value said twice"
      , {|[{"change":"set_order","order":"x","max_context":null,"steps":[{"service":"own","model":"small","request":{"top-p":0.1,"top-p":0.2}}]}]|}
      )
    ; ( "an order that does not say its window is the common one"
      , {|[{"change":"set_order","order":"x","steps":[{"service":"own","model":"small"}]}]|} )
    ; ( "a service that does not say its accounts go"
      , {|[{"change":"set_service","service":"own","start":"by_keeper"}]|} )
    ; ( "a model of no effort in particular"
      , {|[{"change":"replace_model","service":"own","model":"small","effort":null,"with":{"service":"own","model":"big/model:1"}}]|}
      )
    ; "a job nobody knows", {|[{"change":"set_job","job":"nobody","enabled":true}]|}
    ; ( "an account that goes with steps nobody named"
      , {|[{"change":"disconnect_account","account":"own","with_steps":true}]|} )
    ; ( "an order that goes, among the steps that go"
      , {|[{"change":"disconnect_account","account":"own","with_steps":[{"order":"main"}]}]|} )
    ; "a job neither on nor off", {|[{"change":"set_job","job":"librarian_exact","enabled":null}]|}
    ; ( "a media seat nobody knows"
      , {|[{"change":"set_media","seat":"hears_sounds","step":null}]|} )
    ; "a media seat that does not say its model goes", {|[{"change":"set_media","seat":"reads_images"}]|}
    ; "a Keeper with a space in its name", {|[{"change":"assign","keepers":[" keeper-a "],"order":"main"}]|}
    ; "a Keeper with no name", {|[{"change":"assign","keepers":[""],"order":"main"}]|}
    ]
;;

(* A browser has one kind of number: 1.0 comes back as 1. *)
let test_a_number_comes_back_from_a_browser () =
  let text =
    with_part "temperature = 0.2" "temperature = 1.0" file
    ^ {|
[runtime.exact_output_lanes.verifier_exact]
steps = [
  { service = "own", model = "small", temperature = 1.0 },
]

[runtime.media]
vision_reader = { service = "own", model = "small", temperature = 1.0 }
|}
  in
  List.iter
    (fun (label, sent) ->
       match Wire.changes_of_yojson (Yojson.Safe.from_string sent) with
       | Error message -> failf "%s does not read: %s" label message
       | Ok changes -> check string (label ^ " stands as it is written") text (planned ~text changes).text)
    [ ( "an order"
      , {|[{"change":"set_order","order":"main","max_context":null,"steps":[
             {"service":"claude-code","model":"claude-opus-5-6","effort":"high"},
             {"service":"own","model":"big/model:1","request":{"temperature":1}}]}]|} )
    ; ( "a job"
      , {|[{"change":"set_job","job":"verifier_exact","steps":[
             {"service":"own","model":"small","request":{"temperature":1}}]}]|} )
    ; ( "a media seat"
      , {|[{"change":"set_media","seat":"reads_images","step":
             {"service":"own","model":"small","request":{"temperature":1}}}]|} )
    ]
;;

let test_decision_routes_follow_an_order () =
  let text =
    file ^ {|
[runtime.orders.filter]
steps = [{ service = "own", model = "small" }]
[system_one]
order = "filter"
[system_one.routes]
context_review = "filter"
board_attention = "spare"
|}
  in
  let plan = planned ~text [ Rename_order { order = "filter"; name = "triage" } ] in
  let policy = (loaded plan.text).Schema.system_one in
  check bool "renaming preserves both decision uses" true
    (policy.default_route = Some (Model_order "triage")
     && List.assoc Schema.Context_review policy.routes = Model_order "triage");
  check bool "an unrelated job retains its assigned order" true
    (List.assoc Schema.Board_attention policy.routes = Model_order "spare");
  refused ~text:plan.text "a decision still needs the renamed order"
    [ Remove_order "triage" ]
    [ Order_in_use
        { order = "triage"; references = [ Decision_order None; Decision_order (Some Context_review) ] } ]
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

let test_a_lost_comment_is_told () =
  let text =
    {|[runtime]
default = "main"

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"

[runtime.services.own.models.small]
max-context = 32768
tools-support = true

[runtime.orders.main] # the plan starts over on Mondays
steps = [
  # the small one until January
  { service = "own", model = "small" }, # 40% of the week
]
|}
  in
  let made changes = planned ~text changes in
  let holds (made : Edit.plan) line = List.mem line (String.split_on_char '\n' made.text) in
  let main ?max_context steps = Edit.Set_order { id = "main"; steps; max_context } in
  let capped = made [ main ~max_context:16000 [ step "own" "small" ] ] in
  check bool "a cap leaves the steps as they are written" true
    (holds capped "  # the small one until January");
  check bool "with nothing lost" false capped.comments_lost;
  let renamed = made [ Rename_order { order = "main"; name = "daily" } ] in
  check bool "the comment stays behind the name" true
    (holds renamed "[runtime.orders.daily] # the plan starts over on Mondays");
  check bool "nothing is lost with a name" false renamed.comments_lost;
  let rewritten = made [ main [ step "own" "small" ~request:[ "temperature", Fraction 0.5 ] ] ] in
  check bool "steps written anew lose theirs" true rewritten.comments_lost;
  match rewritten.undo with
  | Some (_ :: _) -> ()
  | Some [] | None -> fail "and the steps cannot be taken back"
;;

(* Losing the word would send what the Keepers of the order read to the accounts
   of the spare one, and nothing would say so. *)
let test_an_order_stays_off_the_spare_one () =
  let off text id =
    List.find_map
      (fun (order : Schema.order) ->
         if String.equal order.id id then Some (not order.takes_spare) else None)
      (loaded text).orders.declared
  in
  let stays label expected text = check (option bool) label (Some expected) (off text "daily") in
  let set takes_spare = Edit.Set_takes_spare { order = "main"; takes_spare } in
  let made =
    planned
      [ set false
      ; Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = Some 16000 }
      ; Rename_order { order = "main"; name = "daily" }
      ]
  in
  stays "other steps and another name leave it off" true made.text;
  let removed =
    planned
      ~text:made.text
      [ Set_default "spare"; assign [ "keeper-b" ] (Some "spare"); Remove_order "daily" ]
  in
  check (option bool) "the order is gone" None (off removed.text "daily");
  (match removed.undo with
   | None -> fail "the removal cannot be taken back"
   | Some undo -> stays "taken back, it is off again" true (planned ~text:removed.text undo).text);
  let fresh =
    planned
      ~text:removed.text
      [ Set_order { id = "daily"; steps = [ step "own" "small" ]; max_context = None } ]
  in
  stays "another order of that name goes on" false fresh.text
;;

let test_what_stands_is_not_a_change () =
  let stands text (label, change) =
    let made = planned ~text [ change ] in
    check string (label ^ " leaves the file as it is") text made.text;
    check bool (label ^ " has nothing to take back") true (made.undo = Some [])
  in
  List.iter
    (stands file)
    [ "the default it has", Edit.Set_default "main"
    ; "the order a Keeper walks", assign [ "keeper-b" ] (Some "main")
    ; "an order that goes on", Set_takes_spare { order = "main"; takes_spare = true }
    ; "an account that is on", turned "first" true
    ; "a model as it is described", describe "small" ~max_context:32768
    ; ( "a model that is said not to think"
      , describe "big/model:1" ~max_context:262144 ~efforts:(Some []) )
    ; ( "the steps an order has"
      , Set_order { id = "spare"; steps = [ step "own" "big/model:1" ]; max_context = Some 200000 }
      )
    ; ( "a model for itself"
      , Replace_model { service = own; model = "big/model:1"; effort = None; by = give "own" "big/model:1" }
      )
    ; "no steps for a job without a table", set_job "librarian_exact" ~steps:None ~enabled:true
    ; "no model for a seat without one", Set_media { seat = Reads_images; step = None }
    ];
  List.iter
    (stands file_with_jobs)
    [ ( "what a job says"
      , set_job
          "librarian_exact"
          ~steps:
            (Some
               [ step "claude-code" "claude-opus-5-6" ~effort:Low ~accounts:[ "second" ]
               ; step "own" "big/model:1"
               ])
          ~enabled:true
          ~max_output_tokens:(Some 8000) )
    ; ( "the model a seat has"
      , Set_media { seat = Reads_images; step = Some (step "own" "big/model:1") } )
    ];
  match (planned [ assign [ "keeper-a"; "keeper-b" ] (Some "main") ]).undo with
  | Some [ back ] ->
    check bool "only the Keeper that moved goes back" true (back = assign [ "keeper-a" ] (Some "spare"))
  | Some _ | None -> fail "two Keepers, one of them moved, are not one change back"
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
    (steps (give "own" "big/model:1" ~effort:None));
  let at_claude ?request () =
    steps_of
      (planned
         [ Replace_model
             { service = own
             ; model = "big/model:1"
             ; effort = None
             ; by = give "claude-code" "claude-opus-5-6" ?request
             }
         ])
        .text
      "main"
  in
  let first = step "claude-code" "claude-opus-5-6" ~effort:High in
  check
    (list step_testable)
    "what a step sends along stays with its service"
    [ first; step "claude-code" "claude-opus-5-6" ]
    (at_claude ());
  let sent = [ "tail-window-messages", Schema.Whole 40 ] in
  check
    (list step_testable)
    "unless the change says what to send"
    [ first; step "claude-code" "claude-opus-5-6" ~request:sent ]
    (at_claude ~request:sent ())
;;

let test_what_cannot_stand_is_refused () =
  refused
    "an order nobody made"
    [ Set_default "gone" ]
    [ Order_absent { order = "gone"; named_by = [ Default_runtime ] } ];
  refused
    "an order that has another name by then"
    [ Rename_order { order = "main"; name = "daily" }; assign [ "keeper-c" ] (Some "main") ]
    [ Order_absent { order = "main"; named_by = [ Keeper_assignment "keeper-c" ] } ];
  refused
    "a default that is one runtime"
    [ Set_default "own.small" ]
    [ Order_absent { order = "own.small"; named_by = [ Default_runtime ] } ];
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
  let stranger = step "nowhere" "small" in
  refused
    "a service nobody has"
    [ Set_order { id = "main"; steps = [ stranger ]; max_context = None } ]
    [ Step_at_fault
        (Step_refused { place = Order "main"; index = 0; step = stranger; fault = Unknown_service })
    ];
  refused
    "an order whose accounts are all off"
    [ turned "own" false ]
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
    "an account that is all an order, a job and a seat have"
    [ turned "own" false ]
    [ Nobody_answers { place = Order "spare"; step = None }
    ; Nobody_answers { place = Job (Builtin Board_attention); step = None }
    ; Nobody_answers { place = Seat Reads_images; step = None }
    ];
  (* The librarian's first step waits by now, and only the copy is new. *)
  refused
    "a copy of a step that waits in a job"
    [ turned "second" false
    ; Set_order
        { id = "spare"
        ; steps =
            [ step "own" "big/model:1"
            ; step "claude-code" "claude-opus-5-6" ~effort:Low ~accounts:[ "second" ]
            ]
        ; max_context = Some 200000
        }
    ]
    [ Nobody_answers { place = Order "spare"; step = Some 1 } ];
  check
    int
    "a job that is off may wait for its account"
    1
    (List.length
       (Option.get
          (planned ~text:file_with_jobs [ set_job "verifier_exact" ~steps:(Some [ codex ]) ]).undo))
;;

let test_a_name_that_differs_only_in_case () =
  let differs named name known = Edit.Differs_only_in_case { named; name; known } in
  let order id steps = Edit.Set_order { id; steps; max_context = None } in
  refused
    "an order"
    [ order "Main" [ step "own" "small" ] ]
    [ differs Order "Main" "main" ];
  refused
    "a model the file describes"
    [ order "third" [ step "own" "Small" ] ]
    [ differs (Model own) "Small" "small" ];
  refused
    "a model this request names twice"
    [ order "third" [ step "own" "fresh"; step "own" "Fresh" ] ]
    [ differs (Model own) "Fresh" "fresh" ];
  let accepted ?text changes = ignore (planned ?text changes : Edit.plan) in
  accepted [ Rename_order { order = "main"; name = "Main" } ];
  let has_both =
    file ^ "\n[runtime.orders.Spare]\nsteps = [{ service = \"own\", model = \"Small\" }]\n"
  in
  accepted ~text:has_both [ order "third" [ step "own" "Small"; step "own" "small" ] ];
  check
    string
    "what a screen reads"
    {|{"code":"differs_only_in_case","kind":"model","service":"own","name":"Small","known":"small"}|}
    (Yojson.Safe.to_string (Wire.refusal_to_yojson (differs (Model own) "Small" "small")))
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
  let text = (planned [ turned "first" false; turned "second" false ]).text in
  let config = loaded text in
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
    check int "the next one does" 1 (List.length (on answering));
    refused
      "a copy of the step that waits"
      ~text
      [ Set_order { id = "copy"; steps = [ waiting.step; step "own" "small" ]; max_context = None } ]
      [ Nobody_answers { place = Order "copy"; step = Some 0 } ];
    refused
      "a copy ahead of it"
      ~text:
        (planned
           ~text
           [ Set_order
               { id = "spare"; steps = [ waiting.step; step "own" "small" ]; max_context = None }
           ; Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = None }
           ])
          .text
      [ Set_order { id = "main"; steps = [ waiting.step; step "own" "small" ]; max_context = None } ]
      [ Nobody_answers { place = Order "main"; step = Some 0 } ]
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
      [ describe "small" ~max_context:32768
      ; Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = None }
      ; Set_default "main"
      ; assign [ "keeper-a" ] (Some "main")
      ]
  in
  let config = loaded made.text in
  check (option string) "the default is the order" (Some "main") config.default_runtime_id;
  check
    (list (pair string string))
    "the Keeper walks it"
    [ "keeper-a", "main" ]
    config.keeper_assignments;
  check bool "a save needs a default, so there is no way back to none" true (made.undo = None)
;;

(* Tables a person writes otherwise than the planner does. *)
let test_a_table_written_otherwise () =
  let own_account =
    {|[runtime]
default = "main"

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"

|}
  in
  let inline =
    own_account
    ^ {|[runtime.services.own]
models = { small = { max-context = 32768, tools-support = true } }

[runtime.orders]
main.steps = [{ service = "own", model = "small" }]
|}
  in
  let no_section path what =
    Edit.Invalid
      { path
      ; message = Printf.sprintf "this has no table header of its own, so it is %s in the file" what
      }
  in
  refused
    "an order under dotted keys"
    ~text:inline
    [ Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = Some 16000 } ]
    [ no_section "runtime.orders.main" "changed" ];
  check bool "a model written into an inline table stays there" true
    ((planned ~text:inline [ describe "new" ~max_context:64000 ]).undo = None);
  let apart =
    own_account
    ^ {|[runtime.services.own.models.small]
max-context = 32768
tools-support = true

[runtime.services.own.models.big]
max-context = 64000
tools-support = true

[runtime.orders.main]
steps = [{ service = "own", model = "big" }]

[runtime.services.own.models.small.capabilities]
supports-top-k = true
|}
  in
  let forgotten = planned ~text:apart [ Forget_model { service = own; model = "small" } ] in
  check bool "what a model can do goes with it" false
    (String_util.contains_substring forgotten.text "models.small");
  check bool "and no change writes it again" true (forgotten.undo = None);
  let in_two_places =
    own_account
    ^ {|[runtime.services.own.models.small]
max-context = 32768
tools-support = true

[runtime.orders.main]
steps = [{ service = "own", model = "small" }]

[runtime.orders.night]
max-context = 16000

[runtime.exact_output_lanes.verifier_exact]
enabled = true

[runtime.assignments]
keeper-a = "main"

[[runtime.orders.night.steps]]
service = "own"
model = "small"

[[runtime.exact_output_lanes.verifier_exact.steps]]
service = "own"
model = "small"
|}
  in
  List.iter
    (fun (place, change) ->
       match Edit.plan ~content:in_two_places (loaded in_two_places) [ change ] with
       | Error [ Invalid { path; message = _ } ] -> check string "the place in two parts" place path
       | Error refusals -> failf "%s was refused otherwise: %s" place (refusals_text refusals)
       | Ok _ -> failf "%s was said to be gone" place)
    [ "runtime.orders.night", Edit.Remove_order "night"
    ; "runtime.exact_output_lanes.verifier_exact", set_job "verifier_exact" ~steps:None
    ];
  let accounts start = Edit.Set_service { service = own; accounts = None; start } in
  let text = own_account ^ {|[runtime.orders.main]
steps = [{ service = "own", model = "small" }]
|} in
  let spread = planned ~text [ accounts Spread_by_keeper ] in
  check bool "a service gets its table" true
    (Toml_line_editor.has_table spread.text ~path:"runtime.services.own");
  check bool "and loses it with the last word in it" false
    (Toml_line_editor.has_table
       (planned ~text:spread.text [ accounts Fixed ]).text
       ~path:"runtime.services.own")
;;

(* --- Accounts that come and go --- *)

let new_account ?call service entry config =
  match Runtime_model_services.find (Runtime_service.of_name service) with
  | None -> failf "masc connects no %s" service
  | Some row ->
    (match Runtime_new_account.of_service config row ~label:None entry with
     | Ok account -> Ok { Edit.account; call }
     | Error detail -> failf "no account of %s: %s" service detail)
;;

let connected ~text accounts changes =
  Edit.connect ~content:text (loaded text) accounts changes
;;

let accounts_of_service text service =
  List.find_map
    (fun (known : Schema.service) ->
       if Runtime_service.equal known.name service
       then Some (Schema.show_service_accounts known.accounts)
       else None)
    (loaded text).orders.services
;;

let answered_by accounts = Some (Schema.show_service_accounts accounts)

let test_a_new_account_answers_last () =
  let one_codex =
    file ^ {|
[providers.codex]
protocol = "codex-app-server"
command = "codex"
|}
  in
  let call : Edit.call = { order = "main"; model = "deepseek-flash"; effort = Some High } in
  List.iter
    (fun (label, text, service, (entry : Runtime_new_account.entry), call, accounts) ->
       match connected ~text [ new_account ?call service entry ] [] with
       | Error refusals -> failf "%s was refused: %s" label (refusals_text refusals)
       | Ok (plan, _) ->
         check (option string) label (answered_by accounts)
           (accounts_of_service plan.text (Runtime_service.of_name service));
         let steps = List.length (steps_of plan.text "main") in
         check int (label ^ ", and is called where it was asked to")
           (if Option.is_none call then 2 else 3)
           steps;
         let back = planned ~text:plan.text (Option.get plan.undo) in
         check bool (label ^ ", and is taken back") true (settings back.text = settings text))
    [ ( "behind the two the file puts in order"
      , file
      , "claude-code"
      , Login_home "/nowhere/third"
      , None
      , Schema.In_order [ "first"; "second"; "claude-code" ] )
    ; ( "behind the one the file did not have to name"
      , one_codex
      , "codex"
      , Login_home "/nowhere/two"
      , None
      , Schema.In_order [ "codex"; "codex-2" ] )
    ; ( "alone for a new service"
      , file
      , "deepseek"
      , Key_variable "MASC_TEST_NOBODY_SETS_THIS"
      , Some call
      , Schema.Only "deepseek" )
    ];
  match connected ~text:file [ new_account "claude-code" Unstated ] [] with
  | Error [ Already_connected "first" ] -> ()
  | Error refusals -> failf "the login of the first was refused otherwise: %s" (refusals_text refusals)
  | Ok _ -> fail "one login became two accounts"
;;

(* What the setup saves for somebody who has none of the accounts the file came
   with. *)
let test_one_save_puts_new_accounts_in_place_of_the_first () =
  let first =
    {|[runtime]
default = "main"
max-context = 400000

[providers.claude-code]
protocol = "claude-code"
command = "claude"

[providers.codex]
protocol = "codex-app-server"
command = "codex"

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
]
|}
  in
  let key name = Runtime_new_account.Key_variable name in
  let leaves account = Edit.Disconnect_account { account; with_steps = [] } in
  let deepseek = step ~effort:High "deepseek" "deepseek-flash" in
  match
    connected
      ~text:first
      [ new_account "deepseek" (key "MASC_TEST_ONE"); new_account "deepseek" (key "MASC_TEST_TWO") ]
      [ Set_order { id = "main"; steps = [ deepseek ]; max_context = None }
      ; leaves "claude-code"
      ; leaves "codex"
      ]
  with
  | Error refusals -> failf "the save was refused: %s" (refusals_text refusals)
  | Ok (plan, accounts) ->
    let ids = List.map (fun (account : Schema.provider) -> account.id) in
    check (list string) "each account has a name of its own" [ "deepseek"; "deepseek-2" ]
      (ids accounts);
    check (list string) "the first accounts are gone" [ "deepseek"; "deepseek-2" ]
      (ids (loaded plan.text).providers);
    check bool "Keepers call the new ones" true (steps_of plan.text "main" = [ deepseek ])
;;

let test_an_account_leaves () =
  let leaves account with_steps = [ Edit.Disconnect_account { account; with_steps } ] in
  let main index = Schema.Order "main", index in
  let spare index = Schema.Order "spare", index in
  let gone = planned (leaves "first" []) in
  check (option string) "the other one still answers"
    (answered_by (In_order [ "second" ]))
    (accounts_of_service gone.text claude);
  check bool "no order changes" true (steps_of gone.text "main" = steps_of file "main");
  check bool "no change brings a login back" true (gone.undo = None);
  refused "no step goes with it" (leaves "first" [ main 0 ])
    [ Invalid
        { path = "runtime.orders.main.steps.1"
        ; message = {|no step here goes with account "first"|}
        }
    ];
  refused "the only account of two orders" (leaves "own" [])
    [ Nobody_answers { place = Order "main"; step = Some 1 }
    ; Nobody_answers { place = Order "spare"; step = Some 0 }
    ; Nobody_answers { place = Order "spare"; step = None }
    ];
  refused "with its steps, it leaves an order empty" (leaves "own" [ main 1; spare 0 ])
    [ Nobody_answers { place = Order "spare"; step = None } ];
  let opus = step "claude-code" "claude-opus-5-6" in
  let shared =
    (planned
       [ Set_order
           { id = "spare"
           ; steps =
               [ step "own" "small"
               ; { opus with accounts = Some [ "second"; "first" ] }
               ; { opus with accounts = Some [ "first" ] }
               ]
           ; max_context = None
           }
       ])
      .text
  in
  let lost : Edit.refusal list =
    [ Nobody_answers { place = Order "main"; step = Some 1 }
    ; Nobody_answers { place = Order "spare"; step = Some 0 }
    ]
  in
  refused ~text:shared "one more step goes than was agreed to" (leaves "own" [ main 1 ]) lost;
  refused ~text:shared "a step that stays was agreed to"
    (leaves "own" [ main 1; spare 0; spare 1 ])
    lost;
  let left = (planned ~text:shared (leaves "own" [ spare 0; main 1 ])).text in
  check (list step_testable) "the steps it alone answered are gone"
    [ { opus with accounts = Some [ "second"; "first" ] }; { opus with accounts = Some [ "first" ] } ]
    (steps_of left "spare");
  check bool "and what the file said of its models" false
    (Toml_line_editor.has_table left ~path:"runtime.services.own.models.small");
  let left = (planned ~text:shared (leaves "first" [ spare 2 ])).text in
  check (list step_testable) "a step that names it calls the others it names"
    [ step "own" "small"; { opus with accounts = Some [ "second" ] } ]
    (steps_of left "spare");
  let off =
    (planned
       [ Set_order { id = "spare"; steps = [ opus ]; max_context = None }; turned "own" false ])
      .text
  in
  refused ~text:off "one that is off, whose service nobody else has" (leaves "own" [])
    [ Nobody_answers { place = Order "main"; step = Some 1 } ];
  let left = (planned ~text:off (leaves "own" [ main 1 ])).text in
  check int "its step goes with it" 1 (List.length (steps_of left "main"));
  let by_name =
    (planned
       [ Set_order
           { id = "spare"
           ; steps = [ opus; { (step "own" "small") with accounts = Some [ "own" ] } ]
           ; max_context = None
           }
       ; Set_service { service = own; accounts = Some []; start = Fixed }
       ])
      .text
  in
  refused ~text:by_name "one only a step calls by name, whose service goes with it"
    (leaves "own" [ spare 1 ])
    [ Nobody_answers { place = Order "main"; step = Some 1 }
    ; Nobody_answers { place = Order "spare"; step = Some 1 }
    ];
  let left = (planned ~text:by_name (leaves "own" [ main 1; spare 1 ])).text in
  check bool "and so does what a save said of the service in dotted keys" false
    (String_util.contains_substring left "services.own")
;;

(* A person may write an account and its service without a header of their own. *)
let test_an_account_written_otherwise_leaves () =
  let file ~account ~service =
    Printf.sprintf
      {|[providers]
%s

[providers.codex]
protocol = "codex-app-server"
command = "codex"

[runtime]
default = "main"

[runtime.services]
%s

[runtime.orders.main]
steps = [
  { service = "codex", model = "gpt-6.2-sol" },
  { service = "own", model = "small" },
]
|}
      account
      service
  in
  let alone = [ step "codex" "gpt-6.2-sol" ] in
  List.iter
    (fun (how, account, service) ->
       let left =
         (planned
            ~text:(file ~account ~service)
            [ Disconnect_account { account = "own"; with_steps = [ Order "main", 1 ] } ])
           .text
       in
       check (list step_testable) (how ^ ": its step goes") alone (steps_of left "main");
       check bool (how ^ ": nothing else names it") false
         (String_util.contains_substring left "own"))
    [ ( "inline"
      , {|own = { protocol = "openai-compatible-http", endpoint = "https://example.invalid/v1" }|}
      , {|own = { start = "by_keeper", models = { small = { max-context = 32768, tools-support = true } } }|}
      )
    ; ( "dotted keys"
      , {|own.protocol = "openai-compatible-http"
own.endpoint = "https://example.invalid/v1"|}
      , {|own.accounts = ["own"]
own.models.small = { max-context = 32768, tools-support = true }|}
      )
    ]
;;

let test_an_account_leaves_the_jobs_and_the_seats () =
  let opus = step "claude-code" "claude-opus-5-6" in
  let small = step "own" "small" in
  let text =
    (planned
       [ Set_order { id = "main"; steps = [ opus ]; max_context = None }
       ; Set_order { id = "spare"; steps = [ opus ]; max_context = None }
       ; set_job "librarian_exact" ~steps:(Some [ small; opus ])
       ; set_job "hitl_auto_judge" ~steps:(Some [ small ])
       ; Set_media { seat = Reads_images; step = Some small }
       ])
      .text
  in
  let leaves with_steps = [ Edit.Disconnect_account { account = "own"; with_steps } ] in
  refused ~text "the only account of two jobs and a seat" (leaves [])
    [ Nobody_answers { place = Job (Builtin Librarian); step = Some 0 }
    ; Nobody_answers { place = Job (Builtin Hitl_auto_judge); step = Some 0 }
    ; Nobody_answers { place = Seat Reads_images; step = Some 0 }
    ];
  let all : (Schema.step_place * int) list =
    [ Job (Builtin Librarian), 0; Job (Builtin Hitl_auto_judge), 0; Seat Reads_images, 0 ]
  in
  let left = loaded (planned ~text (leaves all)).text in
  let steps_of_job lane =
    List.find_map
      (fun (job : Schema.exact_output_lane_decl) ->
         if Schema.equal_exact_lane_owner job.owner (Builtin lane) then Some job.steps else None)
      left.exact_output_lane_decls
  in
  (match steps_of_job Librarian with
   | Some (Own steps) ->
     check (list step_testable) "a job goes on with the steps it has left" [ opus ]
       (List.map (fun (answered : Schema.answered_step) -> answered.step) steps)
   | Some (Follows_default _) | None -> fail "the job lost the step somebody answers");
  (match steps_of_job Hitl_auto_judge with
   | Some (Follows_default order) -> check string "one without a step follows the default" "main" order.id
   | Some (Own _) | None -> fail "the job calls an account that is gone");
  check bool "and MASC fills the seat" true
    (Option.is_none (Schema.step_of_seat left.media Reads_images))
;;

(* One request can give an order another name and write a new order where it
   stood. The faults the file had go with the name. *)
let test_a_new_name_takes_the_faults_along () =
  Eio_main.run
  @@ fun _ ->
  let small = step "own" "small" in
  let main ?accounts max_context =
    Edit.Set_order
      { id = "main"
      ; steps = [ step "claude-code" "claude-opus-5-6" ?accounts; small ]
      ; max_context
      }
  in
  let below_the_client = Some 50000 in
  let night = Edit.Rename_order { order = "main"; name = "night" } in
  let at_fault = (planned [ main below_the_client ]).text in
  with_file at_fault (fun ~path ~write:_ ~read ->
    let made =
      saved ~path ~read "a name for an order at fault, and a new order" [ night; main None ]
    in
    let (_ : Runtime_models_commit.models_edit) =
      saved ~path ~read "the two, taken back" (Option.get made.undo)
    in
    check bool "the order at fault is back" true (settings (read ()) = settings at_fault));
  let waiting = (planned [ main ~accounts:[ "second" ] None ]).text in
  let waiting = (planned ~text:waiting [ turned "second" false ]).text in
  with_file waiting (fun ~path ~write:_ ~read ->
    (match save ~path ~on:(read ()) [ night; main below_the_client ] with
     | Error (Models_refused [ Step_at_fault (Step_refused { place = Order "main"; index = 0; _ }) ]) ->
       ()
     | Error error -> failf "the new order was refused otherwise: %s" (failure error)
     | Ok _ -> fail "a new step at fault passed for the one that waited under the old name");
    match save ~path ~on:(read ()) [ night; main ~accounts:[ "second" ] None ] with
    | Error (Models_refused [ Nobody_answers { place = Order "main"; step = Some 0 } ]) -> ()
    | Error error -> failf "the copy was refused otherwise: %s" (failure error)
    | Ok _ -> fail "a copy of a step that waits was saved")
;;

(* A build can come with a catalog that refuses a step the file has. *)
let test_a_step_the_catalog_refuses () =
  Eio_main.run
  @@ fun _ ->
  let steps effort = [ step "claude-code" "claude-opus-5-6" ~effort; step "own" "small" ] in
  let main effort = Edit.Set_order { id = "main"; steps = steps effort; max_context = None } in
  let text = (planned [ main Llm_provider.Reasoning_effort.Minimal ]).text in
  with_file text (fun ~path ~write:_ ~read ->
    let capped = saved ~path ~read "a cap beside the step" [ Set_context_cap (Some 300000) ] in
    check bool "the cap can be taken back" true (capped.undo = Some [ Set_context_cap (Some 400000) ]);
    let renamed =
      saved ~path ~read "a name for its order" [ Rename_order { order = "main"; name = "daily" } ]
    in
    let (_ : Runtime_models_commit.models_edit) =
      saved ~path ~read "the name, taken back" (Option.get renamed.undo)
    in
    (match
       save ~path ~on:(read ())
         [ Set_order { id = "copy"; steps = steps Minimal; max_context = None } ]
     with
     | Error
         (Models_refused
            [ Step_at_fault
                (Step_refused { place = Order "copy"; index = 0; fault = Effort_not_taken _; _ })
            ])
       -> ()
     | Error error -> failf "a copy of the step was refused otherwise: %s" (failure error)
     | Ok _ -> fail "a copy of the step was saved");
    let alone = [ step "claude-code" "claude-opus-5-6" ~effort:Minimal ] in
    (match
       save ~path ~on:(read ()) [ Set_order { id = "main"; steps = alone; max_context = None } ]
     with
     | Error
         (Models_refused
            [ Nobody_answers { place = Order "main"; step = None }
            ; Step_at_fault (Step_refused { place = Order "main"; index = 0; fault = Effort_not_taken _; _ })
            ]) -> ()
     | Error error -> failf "the step left alone was refused otherwise: %s" (failure error)
     | Ok _ -> fail "an order was left with a step nobody can call");
    let repaired = saved ~path ~read "the repair of the step" [ main High ] in
    check bool "a save does not take the fault back" true (repaired.undo = None));
  let moved =
    planned
      ~text
      [ Set_order { id = "night"; steps = steps Minimal; max_context = None }
      ; Set_order { id = "main"; steps = [ step "own" "small" ]; max_context = None }
      ]
  in
  with_file moved.text (fun ~path ~write:_ ~read ->
    match save ~path ~on:(read ()) [ main Minimal ] with
    | Error (Models_refused [ Step_at_fault (Step_refused { place = Order "main"; index = 0; _ }) ]) -> ()
    | Error error -> failf "a copy ahead of the step was refused elsewhere: %s" (failure error)
    | Ok _ -> fail "a copy ahead of the step was saved");
  let text =
    (planned
       ~text
       [ Set_order
           { id = "spare"; steps = [ step "claude-code" "claude-opus-5-6" ]; max_context = None }
       ])
      .text
  in
  with_file text (fun ~path ~write:_ ~read ->
    match save ~path ~on:(read ()) [ turned "own" false ] with
    | Error
        (Models_refused
           [ Nobody_answers { place = Order "main"; step = None }
           ; Step_at_fault
               (Step_refused { place = Order "main"; index = 0; fault = Effort_not_taken _; _ })
           ]) -> ()
    | Error error -> failf "the account was kept for another reason: %s" (failure error)
    | Ok _ -> fail "the last account that answers was turned off")
;;

(* A step may wait in the file and may not be written so, and a model is not
   forgotten while a step calls it. *)
let test_an_undo_no_save_takes_is_not_offered () =
  Eio_main.run
  @@ fun _ ->
  let has_none text label change =
    with_file text (fun ~path ~write:_ ~read ->
      check bool (label ^ " has no way back") true ((saved ~path ~read label [ change ]).undo = None))
  in
  has_none
    (planned [ turned "first" false; turned "second" false ]).text
    "another model for one nobody answers"
    (Edit.Replace_model
       { service = claude
       ; model = "claude-opus-5-6"
       ; effort = None
       ; by = give "own" "small" ~effort:None
       });
  has_none
    (with_part
       "[runtime.services.claude-code.models.claude-opus-5-6]\nmax-context = 1000000\n"
       ""
       file)
    "a word on a model a step calls"
    (Edit.Describe_model
       { service = claude
       ; model = "claude-opus-5-6"
       ; max_context = Some 500000
       ; tools_support = None
       ; efforts = None
       ; images_support = None
       })
;;

let test_a_refusal_says_where () =
  Eio_main.run
  @@ fun _ ->
  let refusals ~path ~read label changes =
    match save ~path ~on:(read ()) changes with
    | Error (Models_refused refusals) -> refusals
    | Error ((Models_edit_failed _ | Models_source_conflict _) as error) ->
      failf "%s was refused without a place: %s" label (failure error)
    | Ok _ -> failf "%s was saved" label
  in
  let small = step "own" "small" in
  with_file file (fun ~path ~write:_ ~read ->
    let at label steps =
      match refusals ~path ~read label [ Set_order { id = "main"; steps; max_context = None } ] with
      | [ Invalid { path; message = _ } ] -> path
      | refusals -> failf "%s: %s" label (refusals_text refusals)
    in
    check string "an account nobody has" "runtime.orders.main.steps.2.accounts"
      (at "an account nobody has" [ small; step "claude-code" "claude-opus-5-6" ~accounts:[ "third" ] ]);
    check string "an order without a step" "runtime.orders.main.steps" (at "an order without a step" []))
;;

let test_a_save_is_on_the_revision_it_was_made_on () =
  Eio_main.run
  @@ fun _ ->
  with_file file (fun ~path ~write ~read ->
    let edit ~on changes = save ~path ~on changes in
    let narrow = [ Edit.Set_context_cap (Some 300000) ] in
    let saved =
      match edit ~on:file narrow with
      | Ok { receipt; undo; comments_lost; unapplied; before = _; after = _ } ->
        check bool "no comment is lost" false comments_lost;
        check (list string) "a process that runs no internal job has none to report" [] unapplied;
        check
          bool
          "the receipt names the text on disk"
          true
          (Runtime_config_projection.equal_config_source_revision
             (Runtime_config_projection.config_source_revision_of_text (read ()))
             receipt.observation.source_revision);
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
            [ Step_at_fault
                (Step_refused { place = Order "main"; index = 0; fault = Unknown_window; _ })
            ])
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
    | Ok { receipt; undo = Some []; comments_lost = _; unapplied = _; before = _; after = _ } ->
      check string "the text by hand is the one in force" by_hand receipt.observation.source_text
    | Ok { undo = Some (_ :: _) | None; _ } -> fail "no change has something to take back"
    | Error error -> failf "the file as it is was refused: %s" (failure error))
;;

(* An account can go off by hand while a job still calls it. The job waits, and
   no other save waits with it. *)
let test_a_job_may_wait_for_its_account () =
  Eio_main.run
  @@ fun _ ->
  let text =
    file
    ^ {|
[runtime.services.codex.models."gpt-6.2-sol"]
max-context = 272000

[runtime.exact_output_lanes.librarian_exact]
steps = [{ service = "codex", model = "gpt-6.2-sol" }]
|}
  in
  let steps steps = [ set_job "librarian_exact" ~steps:(Some steps) ] in
  with_file text (fun ~path ~write:_ ~read ->
    let capped = saved ~path ~read "a cap beside the job" [ Set_context_cap (Some 300000) ] in
    check bool "the cap can be taken back" true (capped.undo = Some [ Set_context_cap (Some 400000) ]);
    (match
       save
         ~path
         ~on:(read ())
         (steps [ step "codex" "gpt-6.2-sol"; step "codex" "gpt-6.2-sol" ~effort:Low ])
     with
     | Error (Models_refused [ Nobody_answers { place = Job (Builtin Librarian); step = Some 1 } ]) -> ()
     | Error error -> failf "one more step to wait was refused otherwise: %s" (failure error)
     | Ok _ -> fail "one more step to wait was saved");
    let repaired =
      saved
        ~path
        ~read
        "a step somebody answers"
        (steps [ step "claude-code" "claude-opus-5-6" ~accounts:[ "second" ] ])
    in
    check bool "a save does not take the answer away" true (repaired.undo = None))
;;

(* The refusal names the step, or the account that does not say what a job needs
   of it, so a screen can point at it. *)
let test_a_place_takes_a_model_that_does_its_work () =
  Eio_main.run
  @@ fun _ ->
  with_file (with_part "exact-body-timeout-s = 120.0\n" "" file) (fun ~path ~write:_ ~read ->
    let refusals label change =
      match save ~path ~on:(read ()) [ change ] with
      | Error (Models_refused refusals) -> refusals
      | Error error -> failf "%s was refused without a place: %s" label (failure error)
      | Ok _ -> failf "%s was saved" label
    in
    (match
       refusals
         "a painter without images"
         (Edit.Set_media
            { seat = Makes_images; step = Some (step "claude-code" "claude-opus-5-6") })
     with
     | [ Step_at_fault
           (Step_refused { place = Seat Makes_images; index = 0; fault = Unfit Makes_no_images; _ })
       ] -> ()
     | others -> failf "refused otherwise: %s" (refusals_text others));
    match
      refusals
        "a job on an account that waits for ever"
        (set_job "librarian_exact" ~steps:(Some [ step "own" "small" ]))
    with
    | [ Deadline_missing { owner = Builtin Librarian; provider_id = "own"; slot_id = _ } ] -> ()
    | others -> failf "refused otherwise: %s" (refusals_text others))
;;

(* A client process starts for each call of a job, and only the operator knows
   how many the account takes. *)
let test_a_job_needs_the_seats_of_its_clients () =
  Eio_main.run
  @@ fun _ ->
  with_file file (fun ~path ~write:_ ~read ->
    let reads ?accounts () =
      let opus = step "claude-code" "claude-opus-5-6" ?accounts in
      set_job "librarian_exact" ~steps:(Some [ opus; { opus with effort = Some High } ])
    in
    let called () =
      List.concat_map
        (fun (job : Schema.exact_output_lane_decl) ->
           match job.steps with
           | Own (_ :: _) -> job.slot_ids
           | Own [] | Follows_default _ -> [])
        (loaded (read ())).exact_output_lane_decls
    in
    (match save ~path ~on:file [ reads ~accounts:[ "first" ] () ] with
     | Error
         (Models_refused
           [ Count_missing { owner = Builtin Librarian; provider_id = "first"; slot_id = _ } ]) ->
       (* Once for both of its runtimes. *)
       ()
     | Error error -> failf "refused otherwise: %s" (failure error)
     | Ok _ -> fail "a job was given a client with no seats");
    check string "nothing is written" file (read ());
    let seats =
      Edit.Set_account { account = "first"; enabled = None; label = None; max_concurrent = Some (Some 2) }
    in
    let (_ : Runtime_models_commit.models_edit) = saved ~path ~read "the job by its models" [ reads () ] in
    check
      (list string)
      "whoever names no account gets the one with seats"
      [ "second.claude-opus-5-6"; "second.claude-opus-5-6-high" ]
      (called ());
    let (_ : Runtime_models_commit.models_edit) = saved ~path ~read "seats for the other" [ seats ] in
    check
      (list string)
      "and both once both have them"
      [ "first.claude-opus-5-6"
      ; "second.claude-opus-5-6"
      ; "first.claude-opus-5-6-high"
      ; "second.claude-opus-5-6-high"
      ]
      (called ()))
;;

let names_of : Runtime_model_thinking.levels -> string list option = function
  | Takes levels -> Some (List.map Llm_provider.Reasoning_effort.to_string levels)
  | Unsaid -> None
  | Unasked reason -> failf "no account could be asked: %s" reason
;;

let levels_of text service ~model =
  let { Runtime_model_thinking.efforts; switch = _ } =
    Runtime_model_thinking.at_service
      (Llm_provider.Catalog_snapshot.current ())
      (loaded text)
      service
      ~model
  in
  names_of efforts
;;

let levels = option (list string)

let ask_for_high service model : Edit.change =
  Set_order { id = "main"; steps = [ step service model ~effort:High ]; max_context = None }
;;

(* Nobody says what a model on a server of one's own takes. One save says it and
   asks the model for a level. *)
let test_a_model_is_given_its_levels () =
  Eio_main.run
  @@ fun _ ->
  let known = describe "new/one" ~max_context:64000 in
  with_file (planned [ known ]).text (fun ~path ~write:_ ~read ->
    let before = read () in
    check levels "nobody says which levels it takes" None (levels_of before own ~model:"new/one");
    let made =
      saved
        ~path
        ~read
        "its levels, and a step that asks for one"
        [ describe
            "new/one"
            ~max_context:64000
            ~efforts:(Some [ Low; High ])
            ~images_support:(Some true)
        ; ask_for_high "own" "new/one"
        ]
    in
    check levels "it takes the levels it was given" (Some [ "low"; "high" ])
      (levels_of (read ()) own ~model:"new/one");
    (match
       save
         ~path
         ~on:(read ())
         [ Set_order
             { id = "main"
             ; steps = [ step "own" "new/one" ~effort:Max; step "own" "small" ]
             ; max_context = None
             }
         ]
     with
     | Error
         (Models_refused
            [ Step_at_fault (Step_refused { fault = Effort_not_taken [ Low; High ]; _ }) ]) -> ()
     | Error error -> failf "another level was refused otherwise: %s" (failure error)
     | Ok _ -> fail "a level the model was not given was saved");
    let (_ : Runtime_models_commit.models_edit) = saved ~path ~read "taken back" (Option.get made.undo) in
    check bool "the table is as it was" true (settings (read ()) = settings before))
;;

let test_reload_local_allowance () =
  Eio_main.run @@ fun _ ->
  let model = "local-assumption" in
  let table levels = describe model ~max_context:64000 ~efforts:(Some levels) in
  with_file file (fun ~path ~write:_ ~read ->
    let allowance () =
      let offers =
        Runtime_model_offers.of_service (Llm_provider.Catalog_snapshot.current ())
          (loaded (read ())) own
      in
      let target =
        List.find (fun (o : Runtime_model_offers.t) -> String.equal o.model model) offers.models
      in
      Option.map (List.map Llm_provider.Reasoning_effort.to_string) target.unverified_efforts
    in
    ignore (saved ~path ~read "declare high" [table [High]; ask_for_high "own" model]);
    check levels "high was a local allowance" (Some ["high"]) (allowance ());
    let also =
      Edit.Set_order
        { id = "more"; steps = [step "own" model ~effort:Medium]; max_context = None }
    in
    ignore (saved ~path ~read "extend only as requested" [table [Medium; High]; also]);
    check levels "both steps remain available" (Some ["medium"; "high"])
      (levels_of (read ()) own ~model);
    check levels "no extra allowance" (Some ["medium"; "high"]) (allowance ()))
;;

(* Explicitly allowing the entire vocabulary is still a valid configuration. *)
let every_level_and_a_step service model : Edit.change list =
  [ Describe_model
      { service = Runtime_service.of_name service
      ; model
      ; max_context = Some 200000
      ; tools_support = Some true
      ; efforts = Some (Some Llm_provider.Reasoning_effort.all)
      ; images_support = None
      }
  ; ask_for_high service model
  ]
;;

(* The word in the body of a request that a turn on this runtime sends. *)
let said_in_a_request ~runtime field =
  match Runtime.get_runtime_by_id runtime with
  | None -> failf "there is no runtime %s" runtime
  | Some { execution = Codex_app_server _ | Claude_code _ | Acp _; _ } ->
    failf "%s is not called over an API" runtime
  | Some { execution = Agent_core sealed; model; _ } ->
    let config =
      Runtime_thinking_seed.(apply (of_model model)) (Runtime_account_access.api_declaration sealed)
    in
    (match
       Llm_provider.Complete_common.serialize_http_request_body
         ~config
         ~messages:[]
         ~tools:[]
     with
     | Error (_ : Llm_provider.Http_error.http_error) -> failf "%s has no request" runtime
     | Ok body ->
       Yojson.Safe.from_string body
       |> Yojson.Safe.Util.path field
       |> Fun.flip Option.bind Yojson.Safe.Util.to_string_option)
;;

(* The catalog has a row for the model and leaves its levels out. A level is
   refused until the table lists it. *)
let test_a_model_of_the_catalog_is_given_its_levels () =
  Eio_main.run
  @@ fun _ ->
  with_file file (fun ~path ~write:_ ~read ->
    check levels "nobody says which levels it takes" None (levels_of file own ~model:"unranked");
    let beside_another : Edit.change =
      Set_order
        { id = "main"
        ; steps = [ step "own" "unranked" ~effort:High; step "own" "small" ]
        ; max_context = None
        }
    in
    (match save ~path ~on:file [ beside_another ] with
     | Error (Models_refused [ Step_at_fault (Step_refused { fault = Request_refused _; _ }) ]) ->
       ()
     | Error error -> failf "the level was refused otherwise: %s" (failure error)
     | Ok _ -> fail "a level nobody lists was saved");
    let (_ : Runtime_models_commit.models_edit) =
      saved ~path ~read "every level" (every_level_and_a_step "own" "unranked")
    in
    check
      (option string)
      "the request asks for the level"
      (Some "high")
      (said_in_a_request ~runtime:"own.unranked-high" [ "reasoning_effort" ]))
;;

(* Claude's API takes a level in a field of its own, as soon as the table lists
   it. A table that says the model thinks, where nobody says how it is told to,
   has a step with a level refused. That line is a person's, and a save leaves it
   to them. *)
let test_a_level_goes_out_to_claude's_api () =
  Eio_main.run
  @@ fun _ ->
  let module Effort = Llm_provider.Reasoning_effort in
  let service = Runtime_service.Http "claude" in
  let model = "claude-unheard-of" in
  let but_off = List.filter (fun level -> not (Effort.equal level None_)) Effort.all in
  let takes_levels label ~read =
    check
      levels
      (label ^ " takes every level but the one that turns thinking off")
      (Some (List.map Effort.to_string but_off))
      (levels_of (read ()) service ~model);
    check
      (option string)
      (label ^ " is asked for the level")
      (Some "high")
      (said_in_a_request
         ~runtime:(Printf.sprintf "claude.%s-high" model)
         [ "output_config"; "effort" ])
  in
  let text =
    file
    ^ {|
[providers.claude]
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
|}
  in
  with_file text (fun ~path ~write:_ ~read ->
    check levels "nobody says which levels it takes" None (levels_of text service ~model);
    let (_ : Runtime_models_commit.models_edit) =
      saved ~path ~read "every level" (every_level_and_a_step "claude" model)
    in
    takes_levels "a model without a table" ~read;
    let silent =
      saved
        ~path
        ~read
        "no level"
        [ Describe_model
            { service
            ; model
            ; max_context = Some 200000
            ; tools_support = Some true
            ; efforts = Some (Some [])
            ; images_support = None
            }
        ; Set_order { id = "main"; steps = [ step "claude" model ]; max_context = None }
        ]
    in
    check levels "it takes none" (Some []) (levels_of (read ()) service ~model);
    let (_ : Runtime_models_commit.models_edit) =
      saved ~path ~read "the levels again" (Option.get silent.undo)
    in
    takes_levels "a model that was said not to think" ~read);
  let thinking =
    text
    ^ {|
[runtime.services.claude.models.claude-unheard-of]
max-context = 200000
tools-support = true
thinking-support = true
|}
  in
  with_file thinking (fun ~path ~write:_ ~read ->
    (match save ~path ~on:thinking (every_level_and_a_step "claude" model) with
     | Error (Models_refused [ Invalid { path = line; message = _ } ]) ->
       check
         string
         "the line in the way"
         "runtime.services.claude.models.claude-unheard-of.thinking-support"
         line
     | Error error -> failf "the levels were refused otherwise: %s" (failure error)
     | Ok _ -> fail "levels were saved over the word of a person");
    check string "nothing is written" thinking (read ()));
  let told_how =
    thinking
    ^ {|
[runtime.services.claude.models.claude-unheard-of.capabilities]
anthropic-thinking-control = "always_adaptive"
|}
  in
  with_file told_how (fun ~path ~write:_ ~read ->
    let (_ : Runtime_models_commit.models_edit) =
      saved ~path ~read "every level" (every_level_and_a_step "claude" model)
    in
    takes_levels "a model that the table says how to tell" ~read;
    let still_thinks (table : Schema.service) =
      Runtime_service.equal table.name service
      && List.exists
           (fun (described : Schema.service_model) ->
              Option.equal Bool.equal described.spec.thinking_support (Some true))
           table.models
    in
    check bool "the line of a person stays" true
      (List.exists still_thinks (loaded (read ())).orders.services))
;;

let test_levels_nothing_carries_are_refused () =
  let text =
    file
    ^ {|
[providers.local]
display-name = "Local"
protocol = "ollama-http"
endpoint = "http://127.0.0.1:11434"
|}
  in
  List.iter
    (fun (label, service, tools_support) ->
       let change =
         Edit.Describe_model
           { service
           ; model = "new"
           ; max_context = Some 64000
           ; tools_support
           ; efforts = Some (Some [ High ])
           ; images_support = None
           }
       in
       match Edit.plan ~content:text (loaded text) [ change ] with
       | Error [ Invalid _ ] -> ()
       | Error refusals -> failf "%s was refused otherwise: %s" label (refusals_text refusals)
       | Ok _ -> failf "%s was given levels" label)
    [ "a client", claude, None
    ; "an API with no field for every level", Http "local", Some true
    ]
;;

(* The account a connection would make. *)
let account_of (row : Runtime_model_services.t) =
  let entry : Runtime_new_account.entry =
    match row.way with
    | Key _ -> Key_variable "MASC_TEST_A_KEY_NOBODY_SET"
    | Login | Open -> Unstated
  in
  match Runtime_new_account.of_service (loaded file) row ~label:None entry with
  | Ok account -> Runtime_new_account.table account
  | Error detail -> failf "no account of %s: %s" (Runtime_service.name row.service) detail
;;

(* An explicit declaration can list every level. Facts it leaves out stay as
   they were, including the switch of a model without levels. *)
let test_a_model_is_described_as_it_is_offered () =
  let module Effort = Llm_provider.Reasoning_effort in
  let but_off names = List.filter (fun name -> name <> Effort.to_string None_) names in
  let turning_on_and_off (row : Runtime_model_services.t) =
    let service = row.service in
    let offers text =
      (Runtime_model_offers.of_service
         (Llm_provider.Catalog_snapshot.current ())
         (loaded text)
         service)
        .models
    in
    let described (offer : Runtime_model_offers.t) : Edit.change =
      Describe_model
        { service
        ; model = offer.model
        ; max_context = Some (Option.value offer.window ~default:200000)
        ; tools_support = Some offer.takes_tools
        ; efforts =
            (match offer.efforts with
             | Unsaid -> Some (Some Effort.all)
             | Takes _ | Unasked _ -> None)
        ; images_support = None
        }
    in
    let before = file ^ "\n" ^ account_of row in
    let offered = offers before in
    let after = (planned ~text:before (List.map described offered)).text in
    List.iter2
      (fun (was : Runtime_model_offers.t) (now : Runtime_model_offers.t) ->
         let label = Printf.sprintf "%s at %s" was.model (Runtime_service.name service) in
         check string (label ^ " is offered in its place") was.model now.model;
         check bool (label ^ " turns on and off as it did") was.thinking_switch now.thinking_switch;
         match names_of was.efforts with
         | Some _ as known -> check levels (label ^ " takes what it took") known (names_of now.efforts)
         | None ->
           check
             levels
             (label ^ " takes the levels it was given")
             (Some (but_off (List.map Effort.to_string Effort.all)))
             (Option.map but_off (names_of now.efforts)))
      offered
      (offers after);
    List.exists (fun (offer : Runtime_model_offers.t) -> offer.thinking_switch) offered
  in
  let over_an_api (row : Runtime_model_services.t) =
    match row.service with
    | Http _ -> true
    | Claude_code | Codex | Acp _ -> false
  in
  let rows = List.filter over_an_api (Runtime_model_services.shipped ()).services in
  check bool "one of them only turns on and off" true
    (List.mem true (List.map turning_on_and_off rows))
;;

(* A typed model takes the levels the service or an explicit declaration
   permits. Reopening the file must preserve the declared subset. *)
let test_a_typed_model_takes_what_its_service_says () =
  Eio_main.run
  @@ fun _ ->
  let module Effort = Llm_provider.Reasoning_effort in
  let model = "typed/by-hand" in
  let but_off = List.filter (fun level -> not (Effort.equal level None_)) Effort.all in
  let answer_of (row : Runtime_model_services.t) =
    let service = Runtime_service.name row.service in
    let before = file ^ "\n" ^ account_of row in
    with_file before (fun ~path ~write ~read ->
      let known efforts : Edit.change =
        Describe_model
          { service = row.service
          ; model
          ; max_context = Some 64000
          ; tools_support = Some true
          ; efforts
          ; images_support = None
          }
      in
      let asked levels : Edit.change =
        Set_order
          { id = "main"
          ; steps = List.map (fun effort -> step service model ~effort) levels
          ; max_context = None
          }
      in
      let is_saved changes =
        write before;
        match save ~path ~on:before changes with
        | Ok (_ : Runtime_models_commit.models_edit) -> true
        | Error (Models_refused (_ : Edit.refusal list)) -> false
        | Error ((Models_edit_failed _ | Models_source_conflict _) as error) ->
          failf "%s: %s" service (failure error)
      in
      let all_levels = Some (Some Effort.all) in
      match
        Runtime_model_thinking.efforts_of_unknown_model
          (Llm_provider.Catalog_snapshot.current ())
          (loaded before)
          row.service
      with
      | Unasked reason -> failf "%s could not be asked: %s" service reason
      | Unsaid ->
        check bool (service ^ " accepts high alone") true
          (is_saved [ known (Some (Some [ High ])); asked [ High ] ]);
        let reopened = read () in
        check levels (service ^ " offers just high on reload") (Some [ "high" ])
          (levels_of reopened row.service ~model);
        (match save ~path ~on:reopened [ asked [ Max ] ] with
         | Error (Models_refused _) -> ()
         | Error error -> failf "%s: %s" service (failure error)
         | Ok _ -> failf "%s admitted an undeclared effort" service);
        check bool (service ^ " takes any of them, once listed") true
          (is_saved [ known all_levels; asked but_off ]);
        `Nobody_says
      | Takes [] ->
        check bool (service ^ " has no list of levels") false (is_saved [ known all_levels ]);
        check bool (service ^ " takes no level") false (is_saved [ known None; asked [ High ] ]);
        `Takes_none
      | Takes (_ :: _ as listed) ->
        List.iter
          (fun level ->
             let is_listed = List.exists (Effort.equal level) listed in
             check
               bool
               (Printf.sprintf "%s and %s" service (Effort.to_string level))
               is_listed
               (is_saved [ known None; asked [ level ] ]))
          but_off;
        `Lists_them)
  in
  let answers =
    List.filter_map
      (fun (row : Runtime_model_services.t) ->
         match row.service with
         | Http _ -> Some (answer_of row)
         | Claude_code | Codex | Acp _ -> None)
      (Runtime_model_services.shipped ()).services
  in
  check
    (list bool)
    "there are services of each kind"
    [ true; true; true ]
    (List.map (fun answer -> List.mem answer answers) [ `Nobody_says; `Takes_none; `Lists_them ])
;;

let () =
  run
    "runtime_models_edit"
    [ ( "changes"
      , [ test_case "decision orders follow renames and block removal" `Quick
            (with_catalog test_decision_routes_follow_an_order)
        ; test_case "a change is taken back" `Quick (with_catalog test_a_change_is_taken_back)
        ; test_case
            "a job and a seat go back to the same text"
            `Quick
            (with_catalog test_a_job_and_a_seat_go_back_to_the_same_text)
        ; test_case
            "a job that is off by default runs for its table alone"
            `Quick
            (with_catalog test_a_job_that_is_off_by_default)
        ; test_case
            "a job of an add-on outlives its last word"
            `Quick
            (with_catalog test_a_job_of_an_add_on_outlives_its_last_word)
        ; test_case
            "a job keeps what it cannot run without"
            `Quick
            test_a_job_keeps_what_it_cannot_run_without
        ; test_case "a change is the same in JSON" `Quick test_a_change_is_the_same_in_json
        ; test_case "a key nobody knows is refused" `Quick test_a_key_nobody_knows_is_refused
        ; test_case
            "a number comes back from a browser"
            `Quick
            test_a_number_comes_back_from_a_browser
        ; test_case "the rest of the file stays" `Quick test_the_rest_of_the_file_stays
        ; test_case "a lost comment is told" `Quick test_a_lost_comment_is_told
        ; test_case "an order stays off the spare one" `Quick test_an_order_stays_off_the_spare_one
        ; test_case "what stands is not a change" `Quick test_what_stands_is_not_a_change
        ; test_case
            "a new model takes the place of the old"
            `Quick
            test_a_new_model_takes_the_place_of_the_old
        ; test_case "what cannot stand is refused" `Quick test_what_cannot_stand_is_refused
        ; test_case
            "a refusal names the job or the seat"
            `Quick
            test_a_refusal_names_the_job_or_the_seat
        ; test_case
            "a name that differs only in case"
            `Quick
            test_a_name_that_differs_only_in_case
        ; test_case "a place in JSON" `Quick test_a_place_in_json
        ; test_case
            "an account may leave a step empty"
            `Quick
            test_an_account_may_leave_a_step_empty
        ; test_case
            "a file without orders gets its first"
            `Quick
            test_a_file_without_orders_gets_its_first
        ; test_case "a table written otherwise" `Quick test_a_table_written_otherwise
        ; test_case "a new account answers last" `Quick test_a_new_account_answers_last
        ; test_case
            "one save puts new accounts in place of the first"
            `Quick
            test_one_save_puts_new_accounts_in_place_of_the_first
        ; test_case "an account leaves" `Quick test_an_account_leaves
        ; test_case "an account written otherwise leaves" `Quick
            test_an_account_written_otherwise_leaves
        ; test_case
            "levels nothing carries are refused"
            `Quick
            test_levels_nothing_carries_are_refused
        ; test_case
            "a model is described as it is offered"
            `Quick
            test_a_model_is_described_as_it_is_offered
        ; test_case
            "an account leaves the jobs and the seats"
            `Quick
            test_an_account_leaves_the_jobs_and_the_seats
        ] )
    ; ( "saving"
      , [ test_case
            "a save is on the revision it was made on"
            `Quick
            test_a_save_is_on_the_revision_it_was_made_on
        ; test_case "a new name takes the faults along" `Quick
            test_a_new_name_takes_the_faults_along
        ; test_case "a step the catalog refuses" `Quick test_a_step_the_catalog_refuses
        ; test_case
            "an undo no save takes is not offered"
            `Quick
            test_an_undo_no_save_takes_is_not_offered
        ; test_case "a model is given its levels" `Quick test_a_model_is_given_its_levels
        ; test_case "local allowance after reload" `Quick test_reload_local_allowance
        ; test_case
            "a model of the catalog is given its levels"
            `Quick
            (with_catalog test_a_model_of_the_catalog_is_given_its_levels)
        ; test_case
            "a level goes out to Claude's API"
            `Quick
            test_a_level_goes_out_to_claude's_api
        ; test_case
            "a typed model takes what its service says"
            `Quick
            test_a_typed_model_takes_what_its_service_says
        ; test_case "a refusal says where" `Quick test_a_refusal_says_where
        ; test_case "a job may wait for its account" `Quick test_a_job_may_wait_for_its_account
        ; test_case
            "a place takes a model that does its work"
            `Quick
            (with_catalog test_a_place_takes_a_model_that_does_its_work)
        ; test_case
            "a job needs the seats of its clients"
            `Quick
            test_a_job_needs_the_seats_of_its_clients
        ] )
    ]
;;
