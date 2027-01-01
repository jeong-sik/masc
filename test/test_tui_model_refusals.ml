(** What the Models screen of the TUI reads when the server does not do as it
    was asked: a save that is refused, and a step that nobody is asked for. Also
    what the server of an account says of its models. *)

open Alcotest
module Answer = Masc_tui_protocol.Wire_models_answer
module Check = Masc_tui_protocol.Wire_model_check
module Connection = Server_model_connection
module Edit = Runtime_models_edit
module Effort = Llm_provider.Reasoning_effort
module Listing = Masc_tui_protocol.Wire_model_listing
module Schema = Runtime_schema
module Screen = Masc_tui_protocol.Wire_models
module Sent = Masc_tui_protocol.Wire_models_write
module Text = Runtime_config_text
module Wire = Runtime_models_wire

(* {1 Saves} *)

let owner : Schema.step_place -> Sent.owner = function
  | Order order -> In_order order
  | Job job -> In_job (Schema.exact_lane_key job)
  | Seat Reads_images -> In_seat Reads_images
  | Seat Makes_images -> In_seat Makes_images

let places called : Answer.places =
  let orders, jobs, seats =
    List.fold_right
      (fun place (orders, jobs, seats) ->
        match owner place with
        | In_order order -> (order :: orders, jobs, seats)
        | In_job job -> (orders, job :: jobs, seats)
        | In_seat seat -> (orders, jobs, seat :: seats))
      called ([], [], [])
  in
  { orders; jobs; seats }

(* A refusal that is new on the server does not compile until the screen reads
   it. *)
let as_the_screen_reads_it : Edit.refusal -> Answer.refusal =
  let name = Runtime_service.name in
  let at ?step called : Answer.place =
    let owner = owner called in
    (* A seat has the one model. *)
    let step = match owner with In_seat _ -> None | In_order _ | In_job _ -> step in
    { owner = Some owner; step }
  in
  function
  | Already_connected account -> Already_connected { account }
  | Order_absent { order; named_by = _ } -> Order_absent { order }
  | Order_exists order -> Order_exists { order }
  | Order_in_use { order; references } ->
      let keeper : Text.route_reference -> string option = function
        | Keeper_assignment keeper -> Some keeper
        | Default_runtime | Spare_lane | Decision_order _ -> None
      in
      Order_in_use
        {
          order;
          keepers = List.filter_map keeper references;
          decisions = List.filter_map (function
            | Text.Decision_order _ as r -> Some (Text.route_reference_to_string r)
            | Keeper_assignment _ | Default_runtime | Spare_lane -> None) references;
          default = List.mem Text.Default_runtime references;
          spare = List.mem Text.Spare_lane references;
        }
  | Model_in_use { service; model; places = called } ->
      Model_in_use { service = name service; model; places = places called }
  | Accounts_undecided { service; accounts } ->
      Accounts_undecided { service = name service; accounts }
  | Nobody_answers { place; step } -> Nobody_answers { place = at ?step place }
  | Count_missing { provider_id; _ } -> Count_missing { account = provider_id }
  | Deadline_missing { provider_id; _ } -> Deadline_missing { account = provider_id }
  | Limit_missing job -> Limit_missing { job = Standalone_lane.to_id job }
  | Differs_only_in_case { named; name = written; known } ->
      let named : Answer.named =
        match named with
        | Order -> Order_name
        | Account -> Account_name
        | Model service -> Model_name { service = name service }
      in
      Differs_only_in_case { named; name = written; known }
  | Step_at_fault (Service_table_unknown service) ->
      Unknown_service { place = { owner = None; step = None }; service = name service }
  | Step_at_fault (Job_unanswered { owner = job; _ }) ->
      Nobody_answers { place = at (Job job) }
  | Step_at_fault (Step_refused { place; index; step; fault }) -> (
      let place = at ~step:index place in
      let service = name step.service and model = step.model in
      match fault with
      | Unknown_service -> Unknown_service { place; service }
      | Unknown_window -> Unknown_window { place; service; model }
      | Effort_not_taken takes ->
          let effort level = Option.get (Screen.effort_of_token (Effort.to_string level)) in
          Effort_not_taken { place; takes = List.map effort takes }
      | Window_below_client_floor { window; floor } ->
          Window_too_small { place; window; floor }
      | Request_refused detail -> Request_refused { place; detail }
      | Account_unbuildable { account; reason } ->
          Request_refused { place; detail = Runtime_config_error.cannot_be_called ~account reason }
      | Unfit (Answer_form_unstated _) -> Answer_form_unstated { place; service; model }
      | Unfit Service_does_no_jobs -> Service_does_no_jobs { place; service; model }
      | Unfit (Cannot_judge _) -> Cannot_judge { place; service; model }
      | Unfit Reads_no_images -> Reads_no_images { place; model }
      | Unfit Makes_no_images -> Makes_no_images { place; model })
  | Step_at_fault (Account_of_step_refused { place; index; account; reason; _ }) ->
      let place = at ~step:index place in
      Request_refused { place; detail = Runtime_config_error.cannot_be_called ~account reason }
  | Invalid { message; _ } -> Invalid { message }

let refusals : Edit.refusal list =
  let http = Runtime_service.of_name "own" in
  let review : Schema.exact_lane_owner = Builtin Verifier in
  let main : Schema.step_place = Order "main" in
  let step : Schema.order_step =
    {
      service = http;
      model = "small";
      effort = Some High;
      thinking = None;
      accounts = None;
      request = [];
    }
  in
  let at place fault : Edit.refusal =
    Step_at_fault (Step_refused { place; index = 1; step; fault })
  in
  [
    Already_connected "own";
    Order_absent { order = "main"; named_by = [] };
    Order_exists "main";
    Order_in_use
      {
        order = "main";
        references = [ Keeper_assignment "triage"; Default_runtime; Spare_lane; Decision_order (Some Context_review) ];
      };
    Order_in_use { order = "main"; references = [] };
    Model_in_use
      { service = http; model = "small"; places = [ main; Job review; Seat Reads_images ] };
    Accounts_undecided { service = http; accounts = [ "own"; "other" ] };
    Nobody_answers { place = main; step = None };
    Nobody_answers { place = Job review; step = Some 0 };
    Nobody_answers { place = Seat Makes_images; step = Some 0 };
    Count_missing { owner = review; slot_id = "own.small"; provider_id = "own" };
    Deadline_missing { owner = review; slot_id = "own.small"; provider_id = "own" };
    Limit_missing Librarian_memory;
    Differs_only_in_case { named = Order; name = "Main"; known = "main" };
    Differs_only_in_case { named = Account; name = "Own"; known = "own" };
    Differs_only_in_case { named = Model http; name = "Small"; known = "small" };
    Step_at_fault (Service_table_unknown http);
    Step_at_fault (Job_unanswered { owner = review; waiting = [ http ] });
    at main Unknown_service;
    at main Unknown_window;
    at main (Effort_not_taken [ Low; High ]);
    at main (Window_below_client_floor { window = 32_768; floor = 200_000 });
    at main (Request_refused "no request can carry it");
    at main (Account_unbuildable { account = "own"; reason = "it states a kind" });
    Step_at_fault
      (Account_of_step_refused
         { place = main; index = 1; step; account = "own"; reason = "it states a kind" });
    at (Job review) (Unfit (Answer_form_unstated [ "a-key" ]));
    at (Job review) (Unfit Service_does_no_jobs);
    at (Job review) (Unfit (Cannot_judge "it runs tools of its own"));
    at (Seat Reads_images) (Unfit Reads_no_images);
    at (Seat Makes_images) (Unfit Makes_no_images);
    Invalid { path = "runtime.max-context"; message = "it is not a number" };
  ]

(* What the screen reads of a refusal as the server sends it: its own status with
   its own body. *)
let read_declined refusal =
  let status, body = Server_refusal.to_status_and_json refusal in
  Answer.decode_declined ~status:(Httpun.Status.to_code status) body

let declined (refusal : Server_refusal.t) =
  match read_declined refusal with
  | Ok answer -> answer
  | Error reason -> failf "the screen cannot read %S: %s" refusal.message reason

let test_every_refusal_of_a_save () =
  List.iter
    (fun refusal ->
      let answer = declined (Server_model_answer.not_saved (Models_refused [ refusal ])) in
      check bool (Wire.refusal_text refusal) true
        (answer = Refused [ as_the_screen_reads_it refusal ]))
    refusals;
  check bool "the file is another one" true
    (declined Server_model_answer.revision_conflict = Revision_conflict)

(* {1 Connections} *)

(* [None] is what the screen says in the server's own words. *)
let why_not_connected : Connection.refusal -> Answer.refusal option = function
  | Login_not_finished -> Some Login_not_finished
  | Not_on_this_computer missing | Variable_unset missing ->
      Some (Not_on_this_computer { missing })
  | Not_a_key -> Some Not_a_key
  | Key_refused -> Some Key_refused
  | Not_a_model_server detail -> Some (Not_a_model_server { detail })
  | Unfit _ | Unavailable _ -> None

let test_every_refusal_of_a_connection () =
  List.iter
    (fun (refusal : Connection.refusal) ->
      let sent = Server_model_answer.not_connected (Refused refusal) in
      let read = read_declined sent in
      match why_not_connected refusal with
      | Some why -> check bool sent.message true (read = Ok (Refused [ why ]))
      | None -> check bool sent.message true (Result.is_error read))
    [
      Login_not_finished;
      Not_on_this_computer "a login folder";
      Variable_unset "A_KEY";
      Not_a_key;
      Key_refused;
      Not_a_model_server "it answered with a web page";
      Unfit "it takes no key";
      Unavailable "the network is not up yet";
    ]

(* {1 Checks} *)

let file =
  {|[runtime]
default = "main"

[providers.first]
display-name = "First"
protocol = "claude-code"
command = "claude"

[providers.lost]
display-name = "Lost its key"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
credentials = { type = "file", path = "/nowhere/masc-test-key" }

[runtime.services.lost.models.small]
max-context = 32768
tools-support = true

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]
|}

(* None of these steps gets as far as a question to anybody. *)
let test_the_steps_nobody_is_asked_for () =
  let config =
    match Runtime_toml.parse_string file with
    | Ok config -> config
    | Error _ -> fail "the file does not load"
  in
  let step ?effort service model : Screen.spec =
    { service; model; effort; thinking = None; accounts = None; request = [] }
  in
  let module Server = Server_model_check in
  let settings : Server.settings = { content = file; config } in
  let steps =
    [
      step "codex" "gpt-6.2-sol";
      step "claude-code" "claude-opus-5-6" ~effort:Screen.Effort_minimal;
      step "lost" "small";
    ]
  in
  let revision =
    Runtime_config_projection.(config_source_revision_of_text file |> config_source_revision_to_string)
  in
  let sent = Check.make ~revision steps in
  let check_id = sent.check_id in
  let parse fields =
    `Assoc (("steps", Sent.steps_json steps) :: fields)
    |> Yojson.Safe.to_string |> Server.request_of_body
  in
  let request fields =
    match parse fields with
    | Ok request -> request
    | Error reason -> failf "could not prepare check: %s" reason
  in
  let id = "check_id", `String check_id in
  let rev = "expected_revision", `String revision in
  List.iter
    (fun fields -> check bool "incomplete or invalid guard refused" true (Result.is_error (parse fields)))
    [ [ id ]; [ rev ]; [ id; id; rev ]; [ ("check_id", `Null); rev ];
      [ ("check_id", `String "019AE144-ABC1-7012-9012-ABCDEF987654"); rev ];
      [ id; ("expected_revision", `String "not a revision") ] ];
  let pinned = request [ id; rev ] in
  let changed = { settings with content = file ^ "\n" } in
  check bool "no runnable check after another save" true (Option.is_none (Server.prepare changed pinned));
  let run wanted =
    let prepared =
      match Server.prepare settings wanted with
      | Some prepared -> prepared
      | None -> fail "unchanged file refused"
    in
    let said = ref [] in
    Eio_main.run (fun env ->
        Server.run ~env ~say:(fun answer -> said := answer :: !said) prepared);
    List.rev !said
  in
  let said = run pinned in
  let field key json = Yojson.Safe.Util.member key json |> Yojson.Safe.Util.to_string in
  List.iter
    (fun event ->
      check string "same attempt" check_id (field "check_id" event);
      check string "same file" revision (field "source_revision" event))
    said;
  let legacy = run (request []) in
  List.iter
    (fun event ->
      let keys = Yojson.Safe.Util.keys event in
      check bool "no invented legacy identity" false
        (List.mem "check_id" keys || List.mem "source_revision" keys))
    legacy;
  let heard answer =
    match Check.decode sent ~event:"step" answer with
    | Ok event -> event
    | Error reason ->
        failf "the screen cannot read %s: %s" (Yojson.Safe.to_string answer) reason
  in
  let without_identity answer =
    `Assoc
      (Yojson.Safe.Util.to_assoc answer
       |> List.filter (fun (key, _) -> key <> "check_id" && key <> "source_revision"))
  in
  check bool "same outcomes for the original client" true (legacy = List.map without_identity said);
  check bool "an unpinned stream does not finish this check" true
    (List.for_all (fun event -> Result.is_error (Check.decode sent ~event:"step" event)) legacy);
  match List.map heard said with
  | [
   {
     step = 0;
     outcome = Cannot_be_asked [ Nobody_answers { place = { owner = None; step = None } } ];
   };
   {
     step = 1;
     outcome =
       Cannot_be_asked
         [ Effort_not_taken { place = { owner = None; step = None }; takes = _ :: _ } ];
   };
   { step = 2; outcome = Silent { account = "lost"; why = Key_refused; _ } };
  ] ->
      ()
  | _ -> fail (String.concat "\n" (List.map Yojson.Safe.to_string said))

(* {1 The models of a server} *)

let test_the_models_of_a_server () =
  let listed =
    Server_model_answer.listed_by_account
      [
        ( {
            id = "house-1";
            context = Some 262_144;
            tools = Some true;
            supports_image_input = Some false;
          },
          { efforts = Takes [ Effort.Low; Effort.High ]; switch = false } );
        ( { id = "house-2"; context = None; tools = None; supports_image_input = None },
          { efforts = Unsaid; switch = true } );
      ]
  in
  let known : Listing.model =
    {
      model = "house-1";
      window = Some 262_144;
      takes_tools = Some true;
      takes_images = Some false;
      efforts = Some [ Effort_low; Effort_high ];
      thinking_switch = false;
    }
  in
  let unknown : Listing.model =
    {
      model = "house-2";
      window = None;
      takes_tools = None;
      takes_images = None;
      efforts = None;
      thinking_switch = true;
    }
  in
  let request = Listing.prepare ~account:"house" ~revision:"current" in
  let fields = Runtime_model_listing_result.receipt request in
  let answer = `Assoc (("models", listed) :: fields) in
  check bool (Yojson.Safe.to_string answer) true
    (Listing.decode request ~status:200 answer = Ok (Models [ known; unknown ]))

let () =
  let case name test = test_case name `Quick test in
  run "Tui_model_refusals"
    [
      ("a save", [ case "every refusal" test_every_refusal_of_a_save ]);
      ("a connection", [ case "every refusal" test_every_refusal_of_a_connection ]);
      ("a check", [ case "the steps nobody is asked for" test_the_steps_nobody_is_asked_for ]);
      ("a list", [ case "the models of a server" test_the_models_of_a_server ]);
    ]
