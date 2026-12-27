(* A patch's judge, asked about one tool call (RFC
   a-patch-chooses-what-sits-in-an-agent-core-hook §2.3): whom an order lets it
   ask, what it is told, and what its answer comes to. A fake provider on
   loopback and a stand-in for the official client answer; no model is called. *)

open Alcotest
open Masc
module Fixture = Exact_output_fixture
module Judges = Patchbay_judges
module Judgment = Patchbay_judgment
module Laws = Tool_cable_laws
module Order_slots = Runtime_order_slots
module Reasons = Patch_walk_laws
module Registry = Runtime_exact_output_registry

let provider = "openrouter.z-ai-glm-5.3-flash"
let client = "claude_code.claude-sonnet-5"

(* [quiet] says nothing of how many of its client run at once, so it takes no
   question of the host. The default order lists it first all the same. *)
let runtime_toml ~endpoint =
  Printf.sprintf
    {|[runtime]
default = "main"

[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "%s"
connect-timeout-s = 60.0
exact-body-timeout-s = 60.0
[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"

[providers.claude_code]
protocol = "claude-code"
command = "/usr/bin/true"
max-concurrent = 1

[providers.quiet]
protocol = "claude-code"
command = "/usr/bin/true"

[runtime.services.claude-code]
accounts = ["quiet", "claude_code"]
[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 200000
[runtime.services.openrouter.models."z-ai/glm-5.3-flash"]
tools-support = true
max-context = 128000

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-sonnet-5" },
  { service = "openrouter", model = "z-ai/glm-5.3-flash" },
]
[runtime.orders.provider-first]
steps = [
  { service = "openrouter", model = "z-ai/glm-5.3-flash" },
  { service = "claude-code", model = "claude-sonnet-5" },
]
[runtime.orders.provider-only]
steps = [{ service = "openrouter", model = "z-ai/glm-5.3-flash" }]
[runtime.orders.nobody]
steps = [{ service = "claude-code", model = "claude-sonnet-5", accounts = ["quiet"] }]
|}
    endpoint
;;

type fixture =
  { base_path : string
  ; server : Fixture.test_server
  ; sw : Eio.Switch.t
  }

let never_answers (_ : int) (_ : string) = failwith "the provider was not to be asked"

(* The orders above, published as the server publishes them at boot, with
   [reply] as the provider. *)
let with_fixture reply f =
  Eio_main.run
  @@ fun stdenv ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs stdenv);
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net stdenv in
  let clock = Eio.Stdenv.clock stdenv in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock stdenv) ~sw
  @@ fun () ->
  Adopted_workspace.with_adopted None
  @@ fun () ->
  Masc_test_deps.with_process_env "OPENROUTER_API_KEY" (Some "synthetic-loopback")
  @@ fun () ->
  let root = Filename.temp_dir "patchbay-judgment-" "" in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      (match Registry.unpublish () with
       | Ok () -> ()
       | Error error ->
         failf "the registry was not taken away: %s" (Registry.publication_error_to_string error));
      Runtime_config_commit.For_testing.restore previous_runtime;
      Runtime_startup_state.set previous_startup;
      Llm_provider.Catalog_snapshot.publish previous_catalog;
      Fs_compat.remove_tree root)
  @@ fun () ->
  Llm_provider.Catalog_snapshot.reset ();
  let prompts = Masc_test_deps.source_path "config/prompts" in
  Prompt_registry.set_markdown_dir prompts;
  Prompt_registry.load_prompts_from_directory prompts;
  let server = Fixture.start_server ~sw ~net ~clock (Fixture.Reply_with reply) in
  let config_path = Filename.concat root "runtime.toml" in
  Fs_compat.save_file config_path (runtime_toml ~endpoint:server.base_url);
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "runtime initialization: %s" detail);
  Server_runtime_bootstrap.publish_exact_output_registry ();
  f { base_path = root; server; sw }
;;

(* {1 Whom an order lets a judge ask} *)

let slot_ids (order : Registry.resolved_lane) = List.map Registry.lane_slot_id order.slots

let resolved order =
  match Order_slots.resolve ~order with
  | Ok order -> slot_ids order
  | Error unavailable -> fail (Order_slots.unavailable_to_string unavailable)
;;

let test_an_order_gives_its_models_in_turn () =
  with_fixture never_answers
  @@ fun (_ : fixture) ->
  check (list string) "as its steps are written" [ provider; client ]
    (resolved (Some "provider-first"));
  let job =
    match Registry.current () with
    | Error error -> fail (Registry.publication_error_to_string error)
    | Ok registry ->
      (match
         Registry.resolve_lane registry
           ~lane_id:(Standalone_lane.to_id Standalone_lane.Board_attention)
       with
       | Ok lane -> slot_ids lane
       | Error error -> fail (Registry.lane_resolution_error_to_string error))
  in
  check (list string) "without a name, whom a job that follows the default order asks" job
    (resolved None);
  check (list string) "so not an account that takes no question" [ client; provider ] job;
  check (list string) "and nobody, where it is the only one" [] (resolved (Some "nobody"))
;;

let test_an_order_that_is_gone_is_said () =
  with_fixture never_answers
  @@ fun (_ : fixture) ->
  match Order_slots.resolve ~order:(Some "gone") with
  | Error (Order_slots.Order_missing name) -> check string "by its name" "gone" name
  | Error ((Order_slots.No_default_order | Order_slots.Registry_unavailable _) as other) ->
    fail (Order_slots.unavailable_to_string other)
  | Ok (_ : Registry.resolved_lane) -> fail "an order the file does not have gave models"
;;

(* A save holds every reader of the registry off while it writes the file. The
   judge of a call that waits now has no later moment to come back in. *)
let test_a_question_waits_out_a_save () =
  with_fixture never_answers
  @@ fun fixture ->
  let kept =
    match Registry.prepare_retention () with
    | Some kept -> kept
    | None -> fail "no registry was published"
  in
  let asked = ref None in
  let written =
    Registry.transact_replacement kept ~apply_write:(fun () ->
      let order = Eio.Fiber.fork_promise ~sw:fixture.sw (fun () -> resolved None) in
      Eio.Fiber.yield ();
      check bool "no answer while the file is written" false (Eio.Promise.is_resolved order);
      asked := Some order;
      Registry.Committed ())
  in
  (match written with
   | Ok (Registry.Committed ()) -> ()
   | Ok (Registry.Not_committed _) -> fail "the save was not committed"
   | Error error -> fail (Registry.publication_error_to_string error));
  match !asked with
  | None -> fail "nothing was asked during the save"
  | Some order ->
    check (list string) "and the models once it is" [ client; provider ]
      (Eio.Promise.await_exn order)
;;

(* {1 What an answer comes to} *)

let judge ?order () : Judges.judge =
  match Patchbay_first_class.validate_slug "post-check" with
  | Error reason -> fail reason
  | Ok id -> { id; order; instructions = "Let a post run when it answers the person who asked." }
;;

let turn = {|{"initial":{"user_message":"when is the release <today>?"}}|}
let call = {|{"tool":"post","effect":"answers_here","arguments":{"text":"tomorrow & <later>"}}|}

let ask ?runner ?(tells_place = false) ?(tells_results = false) fixture judge =
  Judgment.ask ?runner ~base_path:fixture.base_path ~keeper_name:"keeper-a" ~call_id:"a-call"
    ~patch_id:"owner-mention" ~judge ~tells_place ~tells_results ~turn ~call ()
;;

let answer ?(note = "") verdict = `Assoc [ "note", `String note; "verdict", `String verdict ]

let provider_says json (_ : int) (_ : string) : Cohttp.Code.status_code * string =
  `OK, Fixture.openai_response json
;;

let client_says text ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ = Ok text

let judgment_text : Judgment.judgment -> string = function
  | Laws.Said Laws.Run_it -> "run"
  | Laws.Said (Laws.Ask_a_person note) -> "ask a person: " ^ note
  | Laws.Said (Laws.Stop_it (reason, note)) ->
    Printf.sprintf "stop (%s): %s" (Patch_walk_names.block_reason_name reason) note
  | Laws.Said_nothing Judges.Nobody_to_ask -> "nobody to ask"
  | Laws.Said_nothing Judges.Every_model_resting -> "every model rests"
  | Laws.Said_nothing Judges.No_verdict -> "no verdict"
  | Laws.Said_nothing Judges.Call_withdrawn -> "the call was withdrawn"
;;

let check_judgment label expected found =
  check string label (judgment_text expected) (judgment_text found)
;;

let test_the_first_verdict_decides () =
  with_fixture never_answers
  @@ fun fixture ->
  check_judgment "the first model lets the call run" (Laws.Said Laws.Run_it)
    (ask fixture (judge ())
       ~runner:(client_says (Yojson.Safe.to_string (answer "run"))));
  check int "and the next one is not asked" 0 (Fixture.post_count fixture.server)
;;

let test_an_answer_that_says_nothing_passes_to_the_next_model () =
  with_fixture (provider_says (answer ~note:"The post names a record id." "stop_internal_id"))
  @@ fun fixture ->
  let stopped = Laws.Said (Laws.Stop_it (Reasons.Internal_id, "The post names a record id.")) in
  List.iter
    (fun (label, said) ->
       check_judgment label stopped (ask fixture (judge ()) ~runner:(client_says said)))
    [ "after one that is no JSON", "I would let it run."
    ; "after one that names no verdict of ours", Yojson.Safe.to_string (answer ~note:"fine" "allow")
    ; "after a stop that says no reason", Yojson.Safe.to_string (answer "stop_secret")
    ]
;;

let test_silence_says_why () =
  with_fixture (provider_says (answer ~note:"fine" "allow"))
  @@ fun fixture ->
  check_judgment "no model gave a verdict" (Laws.Said_nothing Judges.No_verdict)
    (ask fixture (judge ~order:"provider-only" ()));
  check_judgment "the order is gone" (Laws.Said_nothing Judges.Nobody_to_ask)
    (ask fixture (judge ~order:"gone" ()));
  check_judgment "no account of the order takes a question"
    (Laws.Said_nothing Judges.Nobody_to_ask)
    (ask fixture (judge ~order:"nobody" ()))
;;

let test_a_limit_is_told_from_a_failure () =
  let limited (_ : int) (_ : string) : Cohttp.Code.status_code * string =
    `Too_many_requests, {|{"error":{"message":"slow down","type":"rate_limit_exceeded"}}|}
  in
  with_fixture limited
  @@ fun fixture ->
  check_judgment "every model of the order is at its limit"
    (Laws.Said_nothing Judges.Every_model_resting)
    (ask fixture (judge ~order:"provider-only" ()))
;;

let test_a_cancelled_question_has_no_judgment () =
  with_fixture never_answers
  @@ fun fixture ->
  let asked, tell_asked = Eio.Promise.create () in
  let waits_for_ever ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
    Eio.Promise.resolve tell_asked ();
    Eio.Fiber.await_cancel ()
  in
  let ended = ref None in
  Eio.Fiber.first
    (fun () -> ended := Some (ask fixture (judge ()) ~runner:waits_for_ever))
    (fun () -> Eio.Promise.await asked);
  check bool "it ends with its caller" true (Option.is_none !ended)
;;

(* {1 What a judge is told} *)

let messages body =
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string body
  |> member "messages"
  |> to_list
  |> List.map (fun message ->
    ( member "role" message |> to_string
    , match member "content" message with
      | `String text -> text
      | `List parts ->
        String.concat "" (List.map (fun part -> member "text" part |> to_string) parts)
      | _ -> fail "a message carries no text" ))
;;

let holds part text = String_util.contains_substring text part

let check_holds label part text = if not (holds part text) then failf "%s: no %S" label part

let test_every_model_is_told_the_same () =
  with_fixture (provider_says (answer "run"))
  @@ fun fixture ->
  let told = ref None in
  let listens ~runtime:_ ~system_prompt ~output_schema:_ ~prompt =
    told := Some (system_prompt, prompt);
    Ok "no verdict"
  in
  let judge = judge () in
  check_judgment "the second model answers" (Laws.Said Laws.Run_it)
    (ask fixture judge ~runner:listens);
  let system, prompt =
    match !told with
    | Some told -> told
    | None -> fail "the client was not asked"
  in
  check_holds "the judge's own instructions" judge.instructions system;
  check_holds "what the marks on the messages of the turn mean"
    (Prompt_registry.get_prompt Prompt_names.judge_input_speaker) system;
  check_holds "the turn, with its tags escaped" "when is the release &lt;today&gt;?" prompt;
  check_holds "the call, with its quotes left alone"
    {|"arguments":{"text":"tomorrow &amp; &lt;later&gt;"}|} prompt;
  match Fixture.request_bodies fixture.server with
  | [ body ] ->
    let sent = messages body in
    check bool "the provider reads the same instructions" true
      (List.exists (fun (role, text) -> String.equal role "system" && String.equal text system) sent);
    check bool "and the same turn and call" true
      (List.exists
         (fun (role, text) ->
            String.equal role "user" && holds "<call>" text && String.starts_with ~prefix:text prompt)
         sent)
  | bodies -> failf "the provider was asked %d times" (List.length bodies)
;;

(* The words of a text that are spelled as the host spells its names. *)
let names_in text =
  String.map
    (function
      | ('a' .. 'z' | '_') as letter -> letter
      | _ -> ' ')
    text
  |> String.split_on_char ' '
;;

(* The host reads a closed set of verdicts and names a closed set of effects. A
   judge that is not told one of them can neither use it nor read it. *)
let test_the_prompt_tells_every_name () =
  with_fixture never_answers
  @@ fun fixture ->
  let told = ref "" in
  let listens ~runtime:_ ~system_prompt ~output_schema:_ ~prompt:_ =
    told := system_prompt;
    Ok (Yojson.Safe.to_string (answer "run"))
  in
  ignore (ask fixture (judge ()) ~runner:listens : Judgment.judgment);
  let told = names_in !told in
  List.iter
    (fun name -> if not (List.mem name told) then failf "the judge is not told of %s" name)
    (Judgment.verdict_names
     @ List.map Outside_text_vocabulary.effect_name Outside_text_vocabulary.askable_effects)
;;

(* A judge that is not told a field reads nothing of it, not even its name. *)
let test_a_field_is_explained_where_it_is_told () =
  with_fixture never_answers
  @@ fun fixture ->
  let judge = judge () in
  let text_for ?tells_place ?tells_results () =
    let told = ref "" in
    let listens ~runtime:_ ~system_prompt ~output_schema:_ ~prompt:_ =
      told := system_prompt;
      Ok (Yojson.Safe.to_string (answer "run"))
    in
    check_judgment "its answer decides" (Laws.Said Laws.Run_it)
      (ask fixture judge ?tells_place ?tells_results ~runner:listens);
    check_holds "the judge's own instructions" judge.instructions !told;
    !told
  in
  let untold = text_for () in
  List.iter
    (fun (field, slot, told) ->
       check_holds ("what " ^ field ^ " means") (Prompt_registry.get_prompt slot) told;
       check bool ("nothing of " ^ field) false (holds ("`" ^ field ^ "`") untold))
    [ Keeper_gate.destination_key, Prompt_names.judge_destination, text_for ~tells_place:true ()
    ; ( Keeper_gate.returned_key
      , Prompt_names.judge_tool_call_results
      , text_for ~tells_results:true () )
    ]
;;

(* {1 Reading an answer} *)

let test_an_answer_is_read_strictly () =
  let read = Judgment.verdict_of_json in
  let read_back name =
    match read (answer ~note:"because" name) with
    | Ok verdict -> judgment_text (Laws.Said verdict)
    | Error detail -> failf "%s: %s" name detail
  in
  let names = Judgment.verdict_names in
  check int "every name is a verdict of its own" (List.length names)
    (List.length (List.sort_uniq String.compare (List.map read_back names)));
  List.iter
    (fun name ->
       check bool (name ^ " with a blank note") (String.equal name "run")
         (Result.is_ok (read (answer ~note:"  " name))))
    names;
  List.iter
    (fun (label, json) -> check bool label true (Result.is_error (read json)))
    [ "a verdict nobody asked for", answer ~note:"because" "allow"
    ; "no verdict", `Assoc [ "note", `String "because" ]
    ; "no note", `Assoc [ "verdict", `String "run" ]
    ; "a note that is no text", `Assoc [ "note", `Int 1; "verdict", `String "run" ]
    ; ( "a third field"
      , `Assoc [ "note", `String ""; "verdict", `String "run"; "confidence", `Float 0.4 ] )
    ; ( "two verdicts"
      , `Assoc [ "verdict", `String "run"; "verdict", `String "stop_secret"; "note", `String "x" ] )
    ; "a bare word", `String "run"
    ]
;;

let () =
  run "patchbay_judgment"
    [ ( "order"
      , [ test_case "models in turn" `Quick test_an_order_gives_its_models_in_turn
        ; test_case "a missing order" `Quick test_an_order_that_is_gone_is_said
        ; test_case "a save under way" `Quick test_a_question_waits_out_a_save
        ] )
    ; ( "answer"
      , [ test_case "read strictly" `Quick test_an_answer_is_read_strictly
        ; test_case "the first verdict" `Quick test_the_first_verdict_decides
        ; test_case "the next model" `Quick
            test_an_answer_that_says_nothing_passes_to_the_next_model
        ; test_case "silence" `Quick test_silence_says_why
        ; test_case "a limit" `Quick test_a_limit_is_told_from_a_failure
        ; test_case "a cancelled question" `Quick test_a_cancelled_question_has_no_judgment
        ] )
    ; ( "question"
      , [ test_case "the same for every model" `Quick test_every_model_is_told_the_same
        ; test_case "every name told" `Quick test_the_prompt_tells_every_name
        ; test_case "a field explained" `Quick test_a_field_is_explained_where_it_is_told
        ] )
    ]
;;
