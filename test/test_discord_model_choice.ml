open Alcotest
open Masc

module Choice = Keeper_model_choice
module Menu = Server_discord_model_menu
module Payload = Keeper_chat_operation_payload
module Operation = Keeper_chat_operation

let require = function Ok x -> x | Error detail -> fail detail
let keeper_name = "luna"
let lane = Runtime_lane.make ~id:"writing" [ "host.red"; "host.blue"; "host.red"; "unknown" ]
let name_of = function
  | "host.red" -> Some "red"
  | "host.blue" | "another.blue" -> Some "blue"
  | _ -> None
;;
let roster = Choice.For_testing.options ~name_of ~keeper_name
let blue = List.nth (roster lane) 1

let origin : Menu.origin =
  { guild = Some "90"; channel = "91"; bot = Some "92"; author = "93"
  ; binding = Channel_gate_discord_binding.Channel "91"; keeper = keeper_name }
;;

let fixture () =
  let clock = ref 2. and revision = ref 0 and models = ref (roster lane) in
  let capture ~keeper_name:_ =
    let before = !revision in
    fun () -> !revision = before
  in
  let menu =
    Menu.create ~now:(fun () -> !clock) ~capture
      ~available:(fun ~keeper_name:_ -> !models)
  in
  menu, clock, revision, models
;;

let send ?(explicit_mentions_bot = true) ?(who = origin) ?(reply = Some "99") ?(channel = Some origin.channel)
    ?(author = origin.bot) ?(attached = false) ?(human = true) ?(render = Fun.id)
    menu message_id text =
  Menu.handle menu ~origin:who ~explicit_mentions_bot ~author_is_user_message:human ~message_id
    ~reply_channel:channel ~reply_author:author ~reply_message:reply
    ~has_attachments:attached ~render text
;;

let ask ?(id = "10") ?(message = "<@92> /모델 sky") ?(render = Fun.id) menu =
  match send ~reply:None ~render menu id message with
  | Menu { posted; content } -> posted, content
  | _ -> fail "expected a local reply with a send receipt callback"
;;

let posted menu = fst (ask menu) "99"
let notice = function Menu.Notice _ -> () | _ -> fail "expected a local notice only"

let confirmed ~question ~choice = function
  | Menu.Confirmed selected ->
    check string "submitted content" question selected.question;
    check (option string) "one preference" choice (Option.map Choice.label selected.choice)
  | _ -> fail "expected one confirmed turn"
;;

let test_identity_and_walk () =
  List.iter (fun model -> check bool "catalog name" true (Choice.For_testing.displayable model))
    ["gemma4:31b";"org/model:latest";"chat-1.2"];
  List.iter (fun name -> check bool "untrusted label" false (Choice.For_testing.displayable name))
    ["file:///data";"http://example.org";"<@93>";"/tmp/name";"`ping`";"org/../file"];
  let route = Runtime_lane.make ~id:"writing"
      [ "host.red"; "host.blue"; "another.blue"; "host.red"; "missing" ] in
  check (list string) "no account duplicates or unavailable entries" ["red"; "blue"]
    (List.map Choice.label (roster route));
  let selected = Choice.to_json blue |> Choice.of_json |> require in
  let apply = Choice.For_testing.prioritize ~name_of ~keeper_name selected in
  check (list string) "every account of the chosen model comes first, the rest keep their order"
    ["host.blue";"another.blue";"host.red";"host.red";"missing"]
    (Runtime_lane.ordered_candidates (require (apply route)));
  let off_the_spare = Runtime_lane.of_steps ~takes_spare:false ~id:"writing" (Runtime_lane.steps route) in
  check (list bool) "a choice does not open an order to the spare one" [ true; false ]
    (List.map (fun lane -> Runtime_lane.takes_spare (require (apply lane))) [ route; off_the_spare ]);
  check bool "the next direct turn keeps its normal lane" true
    (Choice.for_request ~keeper_name:(Some keeper_name) None route = Ok route);
  check bool "cross-Keeper reuse" true
    (Result.is_error (Choice.For_testing.prioritize ~name_of ~keeper_name:"elsewhere" selected lane));
  check bool "changed API name" true
    (Result.is_error (Choice.For_testing.prioritize ~name_of:(fun _ -> Some "new") ~keeper_name selected lane));
  check bool "same lane label, missing member" true
    (Result.is_error (apply (Runtime_lane.make ~id:"writing" ["host.red"])));
  check bool "same runtime, different assignment" true
    (Result.is_error (apply (Runtime_lane.make ~id:"elsewhere" ["host.blue"])));
  check bool "a previously visible model now belongs to a different binding" true
    (Result.is_error (apply (Runtime_lane.make ~id:"writing" ["another.blue";"host.blue"])));
  check bool "unknown owner" true (Result.is_error (Choice.for_request ~keeper_name:None (Some selected) lane));
  let rotated = Runtime_lane.make ~order:Spread_by_keeper ~id:"writing"
      ["host.red";"host.blue";"unknown"] in
  let walked = Runtime_lane.ordered_candidates_for ~keeper_name rotated in
  check (list string) "the selected walk cannot rotate a second time"
    ("host.blue" :: List.filter (fun id -> id <> "host.blue") walked)
    (Runtime_lane.ordered_candidates_for ~keeper_name (require (apply rotated)))
;;

let test_materialized_candidates () =
  let config assignment = Printf.sprintf {|
[runtime]
default = "red"
spare = "reserve"
[runtime.assignments]
luna = "%s"
[providers.host]
display-name = "A private provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[runtime.orders.red]
steps = [{ service = "host", model = "red" }]
[runtime.orders.writing]
steps = [
  { service = "host", model = "red" },
  { service = "host", model = "blue:31b" },
]
[runtime.orders.reserve]
steps = [{ service = "host", model = "green" }]
[runtime.services.host.models.red]
max-context = 200000
tools-support = true
[runtime.services.host.models."blue:31b"]
max-context = 200000
tools-support = true
[runtime.services.host.models.green]
max-context = 200000
tools-support = true
|} assignment in
  let saved = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "model-choice" ".toml" in
  let load text =
    Out_channel.with_open_bin path (fun file -> output_string file text);
    Runtime.init_default ~config_path:path |> require
  in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved; Sys.remove path) @@ fun () ->
  load (config "writing");
  let before = Runtime.keeper_dispatch_snapshot ~keeper_name in
  let roster = Choice.available ~keeper_name in
  check (list string) "only assigned models, no spare" ["red"; "blue:31b"] (List.map Choice.label roster);
  let preferred = List.nth roster 1 in
  let assigned = match Runtime.resolve_assignment_for_keeper ~keeper_name "writing" with
    | `Lane lane -> lane
    | `Missing -> fail "missing test lane"
  in
  let changed = Choice.apply ~keeper_name preferred assigned |> require in
  let walk = Runtime.lane_walk ~keeper_name ~spill:Operator_keeper_spill changed in
  check (list string) "same fallback set with the preferred head"
    ["host.blue-31b"; "host.red"; "host.green"] (Runtime_lane.walk_ids walk);
  check bool "no persistent edit" true
    (Runtime.same_keeper_dispatch before (Runtime.keeper_dispatch_snapshot ~keeper_name));
  load (config "red");
  check bool "a queued preference cannot outlive reassignment" true
    (Result.is_error (Choice.apply ~keeper_name preferred assigned))
;;

let test_text_and_receipt () =
  let menu, _, _, _ = fixture () in
  let posted, content = ask menu ~render:(fun text -> text ^ "!") in
  check bool "private binding is absent" false (String.split_on_char ' ' content |> List.exists (String.starts_with ~prefix:"`host."));
  notice (send menu "11" "/선택 3");
  posted "99";
  posted "88";
  notice (send ~reply:(Some "88") menu "12" "/선택 3");
  confirmed ~question:"sky!" ~choice:(Some "blue") (send menu "13" "<@!92> /선택 3");
  check bool "a repeated event is ignored" true (send menu "13" "/선택 3" = Ignore);
  notice (send menu "14" "/선택 3");
  check bool "a replay cannot re-open the question" true
    (send menu "10" "/모델 sky" = Ignore)
;;

let test_ordinary_and_invalid () =
  let menu, _, _, _ = fixture () in
  List.iter (fun text ->
    check bool "ordinary input" true (send ~reply:None menu "9" text = Ordinary))
    ["3";"<@92> hello";"say /model";"`/모델`";"/modelled";"<@11> /model"];
  check bool "a webhook cannot start a menu" true
    (send ~human:false menu "1" "/모델 sky" = Ignore);
  notice (send ~attached:true menu "2" "/model sky");
  posted menu;
  notice (send ~attached:true menu "3" "/선택 1");
  notice (send menu "4" "/선택 0");
  notice (send menu "5" "/선택 03");
  notice (send menu "6" "/선택 host.red");
  notice (send menu "7" "/선택 2 replace the question");
  notice (send menu "8" "3");
  confirmed ~question:"sky" ~choice:None (send menu "11" "/choose 1")
;;

let test_scope () =
  let menu, _, _, _ = fixture () in
  posted menu;
  let select = "/선택 2" in
  notice (send ~who:{origin with author = "94"} menu "11" select);
  notice (send ~who:{origin with guild = None} menu "12" select);
  notice (send ~who:{origin with keeper = "another"} menu "13" select);
  notice (send ~who:{origin with channel = "88"} ~channel:(Some "88") menu "14" select);
  notice (send ~who:{origin with bot = Some "77"} ~author:(Some "77") menu "15" select);
  notice (send ~who:{origin with binding = Server "90"} menu "16" select);
  notice (send ~author:None menu "17" select);
  notice (send ~channel:None menu "18" select);
  notice (send ~reply:None menu "19" select);
  notice (send ~reply:(Some "71") menu "20" select);
  confirmed ~question:"sky" ~choice:(Some "red") (send menu "21" select)
;;

let test_question_and_cancel () =
  let menu, _, _, _ = fixture () in
  fst (ask menu ~message:"<@92>/model") "99";
  notice (send menu "11" "/choose 2");
  confirmed ~question:"hello" ~choice:(Some "red")
    (send menu "12" "<@92> /선택 2 hello");
  fst (ask ~id:"13" menu) "98";
  notice (send ~reply:(Some "98") menu "14" "/선택 취소");
  notice (send ~reply:(Some "98") menu "15" "/선택 1");
  notice (send ~reply:(Some "98") ~author:None menu "16" "1");
  let reserved = Menu.reserved menu ~bot:origin.bot ~explicit_mentions_bot:false in
  check bool "unconfirmed mention is not a command prefix" false
    (reserved ~reply_message:None "<@92> /모델 sky");
  (match send ~reply:None ~explicit_mentions_bot:false menu "17" "<@92> /모델 sky" with
   | Ordinary -> ()
   | _ -> fail "an example in the message became a menu");
  check bool "an old prompt can never wake the ambient path" true
    (reserved ~reply_message:(Some "98") "1");
  check bool "a control is reserved without a ping" true
    (reserved ~reply_message:None "/모델 sky");
  check bool "ordinary numeric reply" false
    (reserved ~reply_message:(Some "100") "1")
;;

let test_stale_menu () =
  let menu, clock, revision, models = fixture () in
  let old, _ = ask menu in
  fst (ask ~id:"11" menu) "99";
  old "98";
  notice (send ~reply:(Some "98") menu "12" "/선택 2");
  incr revision;
  notice (send menu "13" "/선택 2");
  fst (ask ~id:"14" menu) "97";
  models := List.rev !models;
  notice (send ~reply:(Some "97") menu "15" "/선택 2");
  fst (ask ~id:"16" menu) "96";
  clock := !clock +. 900.;
  notice (send ~reply:(Some "96") menu "17" "/선택 1");
  notice (send ~reply:(Some "96") menu "22" "2");
  models := [blue];
  fst (ask ~id:"18" menu) "95";
  notice (send ~reply:(Some "95") menu "19" "/선택 2");
  confirmed ~question:"sky" ~choice:(Some "blue") (send ~reply:(Some "95") menu "20" "/선택 1");
  models := [];
  notice (send ~reply:None menu "21" "/모델")
;;

let test_competing_replies () =
  let cancel_during_read = ref ignore in
  let menu = Menu.create ~now:(fun () -> 1.) ~capture:(fun ~keeper_name:_ () -> true)
      ~available:(fun ~keeper_name:_ -> !cancel_during_read (); roster lane) in
  posted menu;
  cancel_during_read := (fun () -> notice (send menu "12" "/선택 취소"));
  notice (send menu "11" "/선택 3");
  notice (send menu "13" "/선택 1")
;;

let test_single_message () =
  let menu, _, _, models = fixture () in
  let long = String.make Discord_rest_client.message_content_limit 'z' in
  let name_of id = Some (if id = "large" then long else id) in
  models := Choice.For_testing.options ~name_of ~keeper_name
      (Runtime_lane.make ~id:"wide" ["large"; "short"; "other"]);
  let posted, body = ask menu in
  check string "menu fits one Discord reply" body (Discord_rest_client.truncate_to_limit body);
  posted "99";
  notice (send menu "12" "/선택 4");
  confirmed ~question:"sky" ~choice:(Some "short") (send menu "13" "/선택 2")
;;

let plain ?(user_id = "93") ?(reply_to_message_id = "11") ~external_id () =
  let channel_id = "91" in
  let continuation_channel =
    Keeper_continuation_channel.discord ~guild_id:None ~channel_id ~parent_channel_id:None
      ~thread_id:None ~reply_to_message_id ~user_id () |> require
  in
  Payload.source_to_json ~submitted_by:"discord-author" ~thread_id:"keeper:luna"
    ~continuation_channel
    ~surface:(Surface_ref.Discord { guild_id = None; channel_id; channel_name = None;
               parent_channel_id = None; thread_id = None })
    ~channel:"discord" ~channel_user_id:user_id ~channel_user_name:"nickname"
    ~channel_workspace_id:"" ~conversation_id:None ~external_message_id:(Some external_id)
    ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
    ~user_row_origin:Keeper_chat_store.Needs_append |> require
;;

let test_durable_snowflakes () =
  let max_id = "18446744073709551615" and overflow = "18446744073709551616" in
  let original id = plain ~reply_to_message_id:id ~external_id:id () in
  let choice source question_message_id =
    Payload.with_model_choice ~source { question_message_id; preferred = None }
  in
  let attachment source attachment_id =
    Payload.with_connector_attachments ~source
      [Payload.Discord_file { attachment_id }]
  in
  let source = original "11" in
  check bool "full-width question ID" true (Result.is_ok (choice source max_id));
  check bool "overflowing question ID" true (Result.is_error (choice source overflow));
  check bool "overflowing confirmation ID" true (Result.is_error (choice (original overflow) "10"));
  check bool "overflowing speaker ID" true
    (Result.is_error (choice (plain ~user_id:overflow ~external_id:"11" ()) "10"));
  check bool "full-width original and attachment IDs" true
    (Result.is_ok (attachment (original max_id) "9223372036854775808"));
  check bool "overflowing attachment ID" true (Result.is_error (attachment source overflow));
  check bool "overflowing original ID" true (Result.is_error (attachment (original overflow) "94"))
;;

let test_durable_message () =
  let source = plain ~external_id:"11" () in
  let selection : Payload.discord_selection = { question_message_id = "10"; preferred = Some blue } in
  let selected = Payload.with_model_choice ~source selection |> require in
  let automatic = Payload.with_model_choice ~source { selection with preferred = None } |> require in
  let decoded = selected |> Operation.canonical_json |> Result.get_ok |> Payload.source_of_json |> require in
  check bool "the original preference survives the store" true (decoded.model_choice = Some selection);
  List.iter (fun source ->
    let source = Payload.source_of_json source |> require in
    check (option string) "quote the original question" (Some "10") (Payload.discord_context_message_id source);
    check (option string) "respond to the confirmation" (Some "11") source.external_message_id)
    [selected; automatic];
  check (option string) "ordinary context" (Some "11")
    (Payload.discord_context_message_id (require (Payload.source_of_json source)));
  check bool "plain messages carry no preference" true
    ((require (Payload.source_of_json source)).model_choice = None);
  check bool "different continuation" true
    (Result.is_error (Payload.with_model_choice ~source:(plain ~external_id:"12" ()) selection));
  check bool "never load the confirmation as question context" true
    (Result.is_error (Payload.with_model_choice ~source { selection with question_message_id = "11" }));
  check bool "cannot override an earlier selection" true
    (Result.is_error (Payload.with_model_choice ~source:selected selection));
  let photo = Payload.with_connector_attachments ~source (Payload.discord_files [ "94" ]) |> require in
  check bool "image sources keep their existing version" true
    ((require (Payload.source_of_json photo)).model_choice = None);
  check bool "no attachment and model mix" true
    (Result.is_error (Payload.with_model_choice ~source:photo selection));
  let fields = Yojson.Safe.Util.to_assoc (Choice.to_json blue) in
  check bool "duplicate fields cannot shadow the original model" true
    (Result.is_error (Choice.of_json (`Assoc (("model", `String "other") :: fields))));
  let queued source id : Operation.t =
    let input = Payload.input_to_json ~message:"hello" ~user_blocks:[] ~attachments:[]
        ~turn_instructions:None ~surface_context:None in
    let digest = Operation.admission_digest ~source ~input |> require in
    { operation_id = Operation.Operation_id.of_string id |> require
    ; sequence = 1L; source; input = Some input; state = Queued; created_at = 1.
    ; admission_digest = digest; execution_digest = digest; batch_membership = None }
  in
  let can_batch source =
    let first = queued source "one" in
    Option.is_some (require (Keeper_chat_operation_batch.select first [first; queued source "two"]))
  in
  check bool "plain requests still coalesce" true (can_batch source);
  check bool "automatic confirmations stay isolated" false (can_batch automatic);
  check bool "each explicit preference is isolated" false (can_batch selected)
;;

let () =
  run "Discord request model"
    [ "route",
      [ test_case "move one visit on the assigned lane" `Quick test_identity_and_walk
      ; test_case "resolve an operator lane without editing it" `Quick test_materialized_candidates ]
    ; "dialogue",
      [ test_case "a posted menu confirms once" `Quick test_text_and_receipt
      ; test_case "ordinary and malformed messages" `Quick test_ordinary_and_invalid
      ; test_case "origin and reply ownership" `Quick test_scope
      ; test_case "a question supplied later and cancellation" `Quick test_question_and_cancel
      ; test_case "a concurrent cancellation wins at most once" `Quick test_competing_replies
      ; test_case "only numbered models in a single reply can be chosen" `Quick test_single_message
      ; test_case "replacement, binding changes and expiry" `Quick test_stale_menu ]
    ; "queue",
      [ test_case "unsigned IDs for choices and attachments" `Quick test_durable_snowflakes
      ; test_case "round trip, strict IDs and batch ownership" `Quick test_durable_message ] ]
;;
