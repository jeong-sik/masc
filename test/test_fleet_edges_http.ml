open Alcotest
open Masc

module Fixture = Masc_test_rbac_fixture
module FC = Patchbay_first_class
module Passage = Patchbay_passage
module Json = Yojson.Safe.Util

let with_routes run =
  Eio_main.run @@ fun env ->
  let previous = Server_auth.For_testing.snapshot_server_state () in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:(fun () ->
    Server_auth.For_testing.restore_server_state previous;
    Fs_compat.clear_fs ()) @@ fun () ->
  Fixture.with_fixture ~operator_keepers:["alpha"; "beta"; "gamma"] @@ fun fx ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  let state = Mcp_server.For_testing.create_state ~base_path:fx.base_path in
  let config = Mcp_server.workspace_config state in
  ignore (Workspace.init config ~agent_name:None);
  Server_auth.publish_server_state state;
  let router = Server_routes_http_routes_keepers.add_routes ~sw ~clock
      (Http_server_eio.Router.create ()) in
  let get headers query =
    Admin_route_fixture.response router ~headers ~method_:"GET" ~body:""
      ~path:("/api/v1/keepers/fleet-edges" ^ query)
  in
  run ~fx ~config ~get

let status raw = int_of_string (List.nth (String.split_on_char ' ' raw) 1)

let optional_header name raw =
  let find line =
    match String.index_opt line ':' with
    | Some i when String.equal (String.lowercase_ascii (String.sub line 0 i)) name ->
      Some (String.trim (String.sub line (i + 1) (String.length line - i - 1)))
    | Some _ | None -> None
  in
  List.find_map find (String.split_on_char '\n' raw)

let header name raw =
  match optional_header name raw with
  | Some value -> value
  | None -> fail ("missing header " ^ name)

let with_expiry ~at read =
  let before = Time_compat.now () in
  let raw = read () in
  let after = Time_compat.now () in
  let ms = int_of_string (header "x-masc-revalidate-after-ms" raw) in
  let delay = float_of_int ms /. 1000. in
  check bool "expiry follows the first contributing dependency" true
    (ms > 0 && before +. delay <= at +. 0.002 && after +. delay >= at -. 0.001);
  raw

let body_text raw =
  check int "read succeeds" 200 (status raw);
  let start = Str.search_forward (Str.regexp_string "\r\n\r\n") raw 0 + 4 in
  String.sub raw start (String.length raw - start)

let body raw = Yojson.Safe.from_string (body_text raw)

let strings key json = Json.member key json |> Json.to_list |> List.map Json.to_string

let edges json =
  Json.member "edges" json |> Json.to_list |> List.map (fun edge ->
    let text key = Json.member key edge |> Json.to_string in
    (text "source", text "target"), (text "kind", Json.member "weight" edge |> Json.to_int))

let edge_list = list (pair (pair string string) (pair string int))

let turn config ?causal_origin ~at keeper n =
  let trace_id = "opaque-" ^ string_of_int n in
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:n in
  let record : Turn_record.t =
    { execution_ids = []; keeper; agent_name = keeper; turn_kind = Turn_record.Direct
    ; prompt_link = Prompt_capture_link.Legacy_prompt_link
    ; trace_id; absolute_turn = n; turn_ref; blocks = []; input_components = None
    ; runtime_profile = "test"; selected_model = None; finish_reason = None
    ; tool_surface_ref = None; context_window = None; provider_context_window = None
    ; price_input_per_million = None; price_output_per_million = None
    ; request_latency_ms = None; ttfrc_ms = None; request_wire_observation = None
    ; model_input_window = None; response_observed_model_input = None
    ; refused_model_input = None; raw_trace_run_ref = None; request_observations = []
    ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
    ; usage = Turn_record.usage_unavailable; turn_output_tokens = None; causal_origin; ts = at
    }
  in
  Dated_jsonl.append_at (Keeper_types_support.keeper_turn_record_store config keeper)
    ~ts:at (Turn_record.to_json record);
  turn_ref

let delegate config ~at source target n =
  let causal_origin = Causal_origin.Delegated_turn
      { parent_keeper = source; origin_turn_ref = None; operation_id = None } in
  ignore (turn config ~causal_origin ~at target n)

let submission (config : Workspace.config) ~worker ~origin_turn_ref =
  match Verification.create_request ~base_path:config.base_path ~worker ~origin_turn_ref
          ~task_id:"task-1" ~criteria:["test"] ~output:(`Assoc []) () with
  | Ok request -> request.id
  | Error detail -> fail detail

let followup config ~at ?(verification_id = "unrecorded") ?(task_id = "task-1") origin target n =
  let causal_origin = Causal_origin.Verification_followup
      { task_id; verification_id; origin_turn_ref = Some origin } in
  ignore (turn config ~causal_origin ~at target n)

let passage config ~at ?actor ?origin_turn_ref ?(outcome = Passage.Delivered { row_id = None })
    ?(fact = Patchbay_signal.Turn_closed) source target event_id =
  let line : Passage.t =
    { at; patch_id = "rack"; patch_revision = None; cable_id = "wire"
    ; ends = { from_end = { FC.owner = source; port = FC.Out_all }
             ; to_end = { FC.target = FC.Mod_keeper target; port = FC.In_keeper_inbox } }
    ; envelope = { event_id; source; subject_key = "private subject"; fact; refs = []
                 ; actor }
    ; receiver = Passage.Keeper { name = target; wake = FC.Wake_now }
    ; outcome; origin_turn_ref }
  in
  match Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config) line with
  | Ok () -> ()
  | Error detail -> fail detail

let woken_turn config ~at ~event_id keeper n =
  let causal_origin = Causal_origin.Patchbay_passage
      { event_id; patch_id = None; cable_id = None
      ; origin_turn_ref = Ids.Turn_ref.of_string event_id } in
  turn config ~at ~causal_origin keeper n

let tool_chain () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 60. in
  let deliver ~at ~actor origin_turn_ref target event_id =
    passage config ~at ~actor ~origin_turn_ref
      ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" })
      (FC.Mod_tool "read") target event_id
  in
  let alpha = turn config ~at "alpha" 1 in
  let event_id = "tool-opaque-event" in
  deliver ~at:(at +. 1.) ~actor:"alpha" alpha "beta" event_id;
  let beta = woken_turn config ~at:(at +. 2.) ~event_id "beta" 2 in
  deliver ~at:(at +. 3.) ~actor:"beta" beta "gamma" "tool-next-event";
  let json = get (Fixture.admin_headers fx) "" |> body in
  check edge_list "each delivery uses its sender's turn, even after an opaque wake"
    [ ("beta", "gamma"), ("patchbay", 1); ("alpha", "beta"), ("patchbay", 1) ]
    (edges json);
  check (list string) "an opaque wake is valid" [] (strings "degraded_sources" json)

let aggregate () =
  with_routes @@ fun ~fx ~config ~get ->
  let read query = get (Fixture.admin_headers fx) query |> body in
  let ago seconds = Time_compat.now () -. seconds in
  let origin_at = ago 240. in
  let origin = turn config ~at:origin_at "alpha" 1 in
  delegate config ~at:(ago 220.) "alpha" "beta" 2;
  delegate config ~at:(ago 210.) "alpha" "beta" 3;
  delegate config ~at:(ago 200.) "alpha" "alpha" 4;
  let verification_id = submission config ~worker:"alpha" ~origin_turn_ref:origin in
  followup config ~at:(ago 180.) ~verification_id origin "gamma" 5;
  passage config ~at:(ago 178.) ~origin_turn_ref:origin
    ~fact:(Patchbay_signal.Verification_verdict
             { verdict = Patchbay_signal.Verdict_approved; producer = Some "alpha"; flaw_progress = None })
    FC.Mod_verifier "gamma" "verdict-with-ref";
  passage config ~at:(ago 175.)
    ~fact:(Patchbay_signal.Verification_verdict
             { verdict = Patchbay_signal.Verdict_approved; producer = Some "beta"; flaw_progress = None })
    FC.Mod_verifier "gamma" "verdict";
  passage config ~at:(ago 150.) ~actor:"alpha" ~origin_turn_ref:origin
    ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" }) (FC.Mod_tool "read") "beta" "event-1";
  let newest = ago 120. in
  passage config ~at:newest (FC.Mod_keeper "alpha") "beta" "event-2";
  passage config ~at:newest (FC.Mod_keeper "alpha") "beta" "event-2";
  passage config ~at:(ago 90.) ~outcome:(Passage.Already_held { row_id = "duplicate" })
    (FC.Mod_keeper "gamma") "beta" "event-3";
  passage config ~at:(ago 60.) ~outcome:(Passage.Refused { detail = "private" })
    (FC.Mod_keeper "beta") "alpha" "event-4";
  delegate config ~at:(ago 4000.) "gamma" "alpha" 6;
  delegate config ~at:(ago (-600.)) "beta" "alpha" 7;
  let json = read "" in
  check int "default window" 3600 (Json.member "window_s" json |> Json.to_int);
  check edge_list "directed kinds, joins, delivery deduplication and window"
    [ ("alpha", "beta"), ("patchbay", 2)
    ; ("beta", "gamma"), ("verification", 1)
    ; ("alpha", "gamma"), ("verification", 2)
    ; ("alpha", "beta"), ("delegation", 2) ] (edges json);
  check bool "complete" false (Json.member "truncated" json |> Json.to_bool);
  check (list string) "all sources readable" [] (strings "degraded_sources" json);
  let selected headers =
    with_expiry ~at:(origin_at +. 300.) (fun () -> get headers "?window_s=1&max_edges=0")
  in
  let admin = Fixture.admin_headers fx in
  let first = selected admin in
  let top = body first in
  let cached = selected (("if-none-match", header "etag" first) :: admin) in
  check int "unchanged body still carries the time remaining" 304 (status cached);
  check int "minimum window" 300 (Json.member "window_s" top |> Json.to_int);
  check edge_list "limit after aggregation" [ ("alpha", "beta"), ("patchbay", 2) ] (edges top);
  check (float 0.001) "latest event"
    newest Json.(member "edges" top |> index 0 |> member "last_at" |> to_number);
  check (list string) "no orphan from truncated edge" ["alpha"; "beta"] (strings "nodes" top);
  check bool "another visible edge exists" true (Json.member "truncated" top |> Json.to_bool);
  let day = read "?window_s=999999&max_edges=99999" in
  check int "maximum window" 86400 (Json.member "window_s" day |> Json.to_int);
  check int "maximum edges" 200 (Json.member "max_edges" day |> Json.to_int);
  check bool "older delegation returns inside the longer window" true
    (List.mem (("gamma", "alpha"), ("delegation", 1)) (edges day));
  List.iter (fun query ->
    check int "invalid or duplicate bounds" 400 (get (Fixture.admin_headers fx) query |> status))
    ["?window_s="; "?max_edges=1.5"; "?window_s=20&window_s=21"; "?max_edges=1&max_edges=1"]

let grouped_expiry () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 120. in
  delegate config ~at:(at -. 60.) "gamma" "beta" 1;
  delegate config ~at "alpha" "beta" 2;
  delegate config ~at:(at +. 60.) "alpha" "beta" 3;
  let raw = with_expiry ~at:(at +. 3600.)
      (fun () -> get (Fixture.admin_headers fx) "?max_edges=1") in
  check edge_list "older omitted group does not set the deadline"
    [("alpha", "beta"), ("delegation", 2)] (edges (body raw))

let capped () =
  with_routes @@ fun ~fx ~config ~get ->
  let extra = List.init 12 (fun n -> Printf.sprintf "op-%02d" n) in
  List.iter (Fixture.register_operator_keeper fx) extra;
  let names = ["alpha"; "beta"; "gamma"] @ extra in
  let now = Time_compat.now () in
  let pairs = List.concat_map (fun source ->
    List.filter_map (fun target ->
      if String.equal source target then None else Some (source, target)) names) names
  in
  let write i (source, target) =
    delegate config ~at:(now -. float_of_int (i + 1)) source target (i + 1)
  in
  let read () = get (Fixture.admin_headers fx) "?max_edges=999" |> body in
  List.iteri write (List.take 200 pairs);
  let full = read () in
  check bool "exactly full is complete" false (Json.member "truncated" full |> Json.to_bool);
  List.iteri (fun i pair -> write (200 + i) pair) (List.drop 200 pairs);
  let page = read () in
  check bool "more than 200 visible links" true (Json.member "truncated" page |> Json.to_bool);
  check edge_list "200 most recent distinct visible edges"
    (List.map (fun pair -> pair, ("delegation", 1)) (List.take 200 pairs)) (edges page)

let ambiguous () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 10. in
  let origin = turn config ~at "alpha" 1 in
  ignore (turn config ~at "beta" 1);
  followup config ~at origin "gamma" 2;
  passage config ~at ~origin_turn_ref:origin ~fact:(Patchbay_signal.Tool_called { tool_name = "read" })
    (FC.Mod_tool "read") "gamma" "cannot-join";
  delegate config ~at "alpha" "beta" 3;
  let json = get (Fixture.admin_headers fx) "" |> body in
  check edge_list "never guess between two authors of one Turn_ref"
    [ ("alpha", "beta"), ("delegation", 1) ] (edges json);
  check (list string) "unknown links do not make isolated nodes" ["alpha"; "beta"] (strings "nodes" json);
  check (list string) "a valid local id collision is not damage" [] (strings "degraded_sources" json)

let outside_window () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 20. in
  let origin_turn_ref = turn config ~at:(at -. 600.) "alpha" 1 in
  let verification_id = submission config ~worker:"alpha" ~origin_turn_ref in
  (* The only copy of this reference in the short window belongs to beta. *)
  ignore (turn config ~at "beta" 1);
  followup config ~at ~verification_id origin_turn_ref "gamma" 2;
  followup config ~at ~verification_id ~task_id:"another" origin_turn_ref "gamma" 3;
  followup config ~at origin_turn_ref "gamma" 4;
  let tool ?actor id =
    passage config ~at ?actor ~origin_turn_ref
      ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" }) (FC.Mod_tool "read") "gamma" id in
  tool ~actor:"alpha" "alpha-tool";
  tool "legacy-without-sender";
  passage config ~at ~actor:"beta" ~origin_turn_ref
    ~fact:(Patchbay_signal.Verification_verdict
             { verdict = Patchbay_signal.Verdict_approved; producer = None; flaw_progress = None })
    FC.Mod_verifier "gamma" "verdict-without-producer";
  let read query = get (Fixture.admin_headers fx) query |> body |> edges in
  let verified = ("alpha", "gamma"), ("verification", 1) in
  check edge_list "the request binds the producer even outside the turn page"
    [verified] (read "?window_s=300");
  check edge_list "a wider window confirms only the explicitly named sender"
    [("alpha", "gamma"), ("patchbay", 1); verified] (read "")

let outside_page () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 20. in
  let origin_turn_ref = turn config ~at "alpha" 1 in
  ignore (turn config ~at "beta" 1);
  passage config ~at ~actor:"alpha" ~origin_turn_ref
    ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" })
    (FC.Mod_tool "read") "gamma" "tool-beyond-page";
  for n = 2 to 258 do delegate config ~at "gamma" "alpha" n done;
  let page = get (Fixture.admin_headers fx) "" |> body in
  check bool "a full page stops the source scan" true (Json.member "truncated" page |> Json.to_bool);
  check edge_list "a missing sender is never substituted by another Keeper with the same turn"
    [("gamma", "alpha"), ("delegation", 256)] (edges page)

let isolation () =
  with_routes @@ fun ~fx ~config ~get ->
  let person = "kp-other" and mine = "kp-mine" in
  Fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"other" ~engine_name:person;
  Fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"peer" ~engine_name:"kp-peer";
  Fixture.create_person_keeper fx ~owner:fx.admin_user_id ~keeper_id:"mine" ~engine_name:mine;
  let keeper_id = match Authz_types.Keeper_id.of_string "other" with
    | Ok id -> id | Error error -> fail (Authz_id.error_to_string error) in
  (match Authz_keeper.set_readers fx.zone ~user_id:fx.worker_user_id ~keeper_id Authz_keeper_event.Shared_pool with
   | Ok () -> () | Error error -> fail (Authz_keeper.error_detail error));
  let read () = get (Fixture.admin_headers fx) "?max_edges=2" in
  let at = Time_compat.now () -. 40. in
  delegate config ~at "alpha" mine 1;
  let issuer = turn config ~at mine 2 in
  let verification_id = submission config ~worker:mine ~origin_turn_ref:issuer in
  followup config ~at:(at +. 1.) ~verification_id issuer "gamma" 3;
  let sender = woken_turn config ~at ~event_id:"tool-wake" mine 4 in
  passage config ~at:(at +. 2.) ~origin_turn_ref:sender
    ~fact:(Patchbay_signal.Verification_verdict
             { verdict = Patchbay_signal.Verdict_approved; producer = Some mine; flaw_progress = None })
    FC.Mod_verifier "gamma" "visible-verdict";
  let before = read () in
  check edge_list "own Person Keeper is visible in either direction"
    [ (mine, "gamma"), ("verification", 2); ("alpha", mine), ("delegation", 1) ]
    (edges (body before));
  let visible_expiry = at +. 3600. in
  let at = at +. 20. in
  let origin = turn config ~at person 10 in
  delegate config ~at person "kp-peer" 15;
  delegate config ~at "alpha" person 11;
  delegate config ~at person "alpha" 12;
  delegate config ~at "unregistered" "alpha" 13;
  (* Followups from another account must not displace visible links. *)
  let hidden = submission config ~worker:person ~origin_turn_ref:origin in
  for n = 20 to 280 do
    followup config ~at ~verification_id:hidden origin mine n
  done;
  passage config ~at (FC.Mod_keeper person) "alpha" "hidden-source";
  passage config ~at (FC.Mod_keeper "alpha") person "hidden-target";
  passage config ~at ~origin_turn_ref:issuer
    ~fact:(Patchbay_signal.Verification_verdict
             { verdict = Patchbay_signal.Verdict_approved; producer = Some person; flaw_progress = None })
    FC.Mod_verifier "gamma" "private-producer";
  passage config ~at ~origin_turn_ref:origin ~fact:(Patchbay_signal.Tool_called { tool_name = "read" })
    (FC.Mod_tool "read") "alpha" "hidden-ref";
  Dated_jsonl.append_at (Keeper_types_support.keeper_turn_record_store config person)
    ~ts:at (`String "unreadable private row");
  delegate config ~at:(at -. 300.) person mine 282;
  let after = with_expiry ~at:visible_expiry read in
  check bool "private activity changes no node, weight, time, count, truncation or degradation"
    true (Yojson.Safe.equal (body before) (body after));
  check string "private activity changes no validator" (header "etag" before) (header "etag" after);
  check string "notice does not encode private counts" "현재 권한 범위 내 협업만 표시"
    (Json.member "scope_notice" (body after) |> Json.to_string);
  check (list string) "only visible endpoints" ["alpha"; "gamma"; mine] (strings "nodes" (body after));
  let worker = get (Fixture.worker_headers fx) "" |> body in
  check bool "the same private link reaches its owner" true
    (List.mem ((person, "kp-peer"), ("delegation", 1)) (edges worker));
  check bool "the worker cannot see the administrator's Person Keeper" false
    (List.mem mine (strings "nodes" worker))

(* A blank queue row id fails the outcome decoder, leaving the routing intact. *)
let damaged_delivery = Passage.Delivered { row_id = Some "" }

let damaged_private_passages () =
  with_routes @@ fun ~fx ~config ~get ->
  let person = "kp-other" and peer = "kp-peer" in
  Fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"other" ~engine_name:person;
  Fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"peer" ~engine_name:peer;
  let admin = Fixture.admin_headers fx in
  let at = Time_compat.now () -. 20. in
  passage config ~at (FC.Mod_keeper "alpha") "beta" "visible";
  let before = get admin "" in
  let tag = header "etag" before in
  check (list string) "healthy shared store" [] (strings "degraded_sources" (body before));
  passage config ~at ~outcome:damaged_delivery (FC.Mod_keeper person) peer "between-private";
  passage config ~at ~outcome:damaged_delivery (FC.Mod_keeper person) "alpha" "private-source";
  passage config ~at ~outcome:damaged_delivery (FC.Mod_keeper "alpha") person "private-target";
  let origin_turn_ref = turn config ~at person 1 in
  passage config ~at ~origin_turn_ref ~outcome:damaged_delivery
    ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" })
    (FC.Mod_tool "read") "beta" "private-tool";
  let location =
    Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Patchbay_passages
  in
  Dated_jsonl.append_at (Dated_jsonl.open_store location) ~ts:at `Null;
  let path = (Dated_jsonl.Store.dated_path location ~ts:at).path in
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0 path (fun channel ->
    Out_channel.output_string channel "{\"event\":\n");
  let after = get admin "" in
  check string "no change to another caller's body" (body_text before) (body_text after);
  check string "no change to another caller's validator" tag (header "etag" after);
  check int "conditional GET still validates" 304 (status (get (("if-none-match", tag) :: admin) ""));
  let owner = get (Fixture.worker_headers fx) "" |> body in
  check (list string) "the owner sees damage to a readable route" ["patchbay_passages"]
    (strings "degraded_sources" owner)

let cache () =
  with_routes @@ fun ~fx ~config:_ ~get ->
  check int "reader credentials required" 401 (get [] "" |> status);
  let admin = Fixture.admin_headers fx and worker = Fixture.worker_headers fx in
  let first = get admin "" in
  let tag = header "etag" first in
  let conditional headers = get (("if-none-match", tag) :: headers) "" in
  let again = conditional admin and other = conditional worker in
  check int "same account revalidates" 304 (status again);
  check bool "identical empty view across accounts" true
    (Yojson.Safe.equal (body first) (body other));
  check bool "another account cannot reuse the validator" false
    (String.equal tag (header "etag" other));
  List.iter (fun response ->
    check (option string) "no deadline for an empty graph" None
      (optional_header "x-masc-revalidate-after-ms" response);
    check string "private revalidation" "private, no-cache" (header "cache-control" response);
    check string "credential variance" "Cookie, Authorization" (header "vary" response))
    [first; again; other];
  Fixture.register_operator_keeper fx "delta";
  let revised = conditional admin in
  check int "authorization ledger change invalidates the tag" 200 (status revised);
  check bool "same body, new revision" true (Yojson.Safe.equal (body first) (body revised))

let degraded () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 10. in
  delegate config ~at "beta" "alpha" 1;
  Dated_jsonl.append_at (Keeper_types_support.keeper_turn_record_store config "alpha")
    ~ts:at (`String "corrupt");
  passage config ~at ~outcome:damaged_delivery (FC.Mod_keeper "alpha") "beta" "bad-row";
  let json = get (Fixture.admin_headers fx) "" |> body in
  check edge_list "keep remaining readable data" [ ("beta", "alpha"), ("delegation", 1) ] (edges json);
  check (list string) "no raw storage errors" ["turn_records"; "patchbay_passages"]
    (strings "degraded_sources" json)

let check_wire_keys label json =
  let keys = Json.keys json |> List.sort String.compare in
  check (list string) (label ^ ": strict wire schema")
    [ "degraded_sources"; "edges"; "max_edges"; "nodes"; "scope_notice"; "truncated"; "window_s" ]
    keys

let append_repeated_lines path line count =
  Fs_compat.mkdir_p (Filename.dirname path);
  let buf = Buffer.create (count * (String.length line + 1)) in
  for _ = 1 to count do
    Buffer.add_string buf line;
    Buffer.add_char buf '\n'
  done;
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_creat; Open_binary] 0o644 path
    (fun ch -> Out_channel.output_string ch (Buffer.contents buf))

let plain_turn_line ~at keeper =
  let trace_id = "plain-budget" in
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:1 in
  let record : Turn_record.t =
    { execution_ids = []; keeper; agent_name = keeper; turn_kind = Turn_record.Direct
    ; prompt_link = Prompt_capture_link.Legacy_prompt_link
    ; trace_id; absolute_turn = 1; turn_ref; blocks = []; input_components = None
    ; runtime_profile = "test"; selected_model = None; finish_reason = None
    ; tool_surface_ref = None; context_window = None; provider_context_window = None
    ; price_input_per_million = None; price_output_per_million = None
    ; request_latency_ms = None; ttfrc_ms = None; request_wire_observation = None
    ; model_input_window = None; response_observed_model_input = None
    ; refused_model_input = None; raw_trace_run_ref = None; request_observations = []
    ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
    ; usage = Turn_record.usage_unavailable; turn_output_tokens = None
    ; causal_origin = None; ts = at
    }
  in
  Yojson.Safe.to_string (Turn_record.to_json record)

let excluded_passage_line ~at =
  let line : Passage.t =
    { at; patch_id = "rack"; patch_revision = None; cable_id = "wire"
    ; ends = { from_end = { FC.owner = FC.Mod_keeper "alpha"; port = FC.Out_all }
             ; to_end = { FC.target = FC.Mod_keeper "beta"; port = FC.In_keeper_inbox } }
    ; envelope = { event_id = "excluded"; source = FC.Mod_keeper "alpha"
                 ; subject_key = "noise"; fact = Patchbay_signal.Turn_closed
                 ; refs = []; actor = None }
    ; receiver = Passage.Keeper { name = "beta"; wake = FC.Wake_now }
    ; outcome = Passage.Not_delivered Passage.Gate_shut
    ; origin_turn_ref = None
    }
  in
  Yojson.Safe.to_string (Passage.to_yojson line)

let passage_line ~at ?actor ?origin_turn_ref ?(outcome = Passage.Delivered { row_id = None })
    ?(fact = Patchbay_signal.Turn_closed) source target event_id =
  let line : Passage.t =
    { at; patch_id = "rack"; patch_revision = None; cable_id = "wire"
    ; ends = { from_end = { FC.owner = source; port = FC.Out_all }
             ; to_end = { FC.target = FC.Mod_keeper target; port = FC.In_keeper_inbox } }
    ; envelope = { event_id; source; subject_key = "private"; fact; refs = []; actor }
    ; receiver = Passage.Keeper { name = target; wake = FC.Wake_now }
    ; outcome; origin_turn_ref
    }
  in
  Yojson.Safe.to_string (Passage.to_yojson line)

let delegated_turn_line ~at ~parent keeper =
  let trace_id = "hidden-del" in
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:1 in
  let causal_origin =
    Some (Causal_origin.Delegated_turn
      { parent_keeper = parent; origin_turn_ref = None; operation_id = None })
  in
  let record : Turn_record.t =
    { execution_ids = []; keeper; agent_name = keeper; turn_kind = Turn_record.Direct
    ; prompt_link = Prompt_capture_link.Legacy_prompt_link
    ; trace_id; absolute_turn = 1; turn_ref; blocks = []; input_components = None
    ; runtime_profile = "test"; selected_model = None; finish_reason = None
    ; tool_surface_ref = None; context_window = None; provider_context_window = None
    ; price_input_per_million = None; price_output_per_million = None
    ; request_latency_ms = None; ttfrc_ms = None; request_wire_observation = None
    ; model_input_window = None; response_observed_model_input = None
    ; refused_model_input = None; raw_trace_run_ref = None; request_observations = []
    ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
    ; usage = Turn_record.usage_unavailable; turn_output_tokens = None
    ; causal_origin; ts = at
    }
  in
  Yojson.Safe.to_string (Turn_record.to_json record)

let scan_budget_turns () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 10. in
  delegate config ~at "beta" "gamma" 1;
  let alpha_loc =
    Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
      ~keeper:"alpha" Dated_jsonl.Store.Keeper.Turn_records
  in
  let alpha_path = (Dated_jsonl.Store.dated_path alpha_loc ~ts:at).path in
  let line = plain_turn_line ~at "alpha" in
  append_repeated_lines alpha_path line 8192;
  let exact = get (Fixture.admin_headers fx) "" |> body in
  check_wire_keys "exact turn scan budget" exact;
  check bool "exact per-keeper scan budget is not truncated" false
    (Json.member "truncated" exact |> Json.to_bool);
  check edge_list "sibling keeper edge remains visible"
    [ ("beta", "gamma"), ("delegation", 1) ] (edges exact);
  check (list string) "no degradation at budget" [] (strings "degraded_sources" exact);
  append_repeated_lines alpha_path line 1;
  let over = get (Fixture.admin_headers fx) "" |> body in
  check_wire_keys "over turn scan budget" over;
  check bool "exceeding per-keeper scan budget sets truncated" true
    (Json.member "truncated" over |> Json.to_bool);
  check edge_list "noisy keeper does not starve sibling keeper"
    [ ("beta", "gamma"), ("delegation", 1) ] (edges over);
  check (list string) "scan budget stop is not degradation" [] (strings "degraded_sources" over)

let scan_budget_passages () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 10. in
  delegate config ~at "alpha" "beta" 1;
  let loc =
    Dated_jsonl.Store.at (Workspace.dated_store_root config)
      Dated_jsonl.Store.Root.Patchbay_passages
  in
  let path = (Dated_jsonl.Store.dated_path loc ~ts:at).path in
  let line = excluded_passage_line ~at in
  append_repeated_lines path line 32768;
  let exact = get (Fixture.admin_headers fx) "" |> body in
  check_wire_keys "exact passage scan budget" exact;
  check bool "exact passage scan budget is not truncated" false
    (Json.member "truncated" exact |> Json.to_bool);
  check edge_list "turn edge remains visible at passage budget"
    [ ("alpha", "beta"), ("delegation", 1) ] (edges exact);
  append_repeated_lines path line 1;
  let over = get (Fixture.admin_headers fx) "" |> body in
  check_wire_keys "over passage scan budget" over;
  check bool "exceeding passage scan budget sets truncated" true
    (Json.member "truncated" over |> Json.to_bool);
  check edge_list "turn edge still returned when passage scan stops at budget"
    [ ("alpha", "beta"), ("delegation", 1) ] (edges over);
  check (list string) "passage scan budget stop is not degradation" []
    (strings "degraded_sources" over)

let invisible_activity_past_scan_budget () =
  with_routes @@ fun ~fx ~config ~get ->
  let person = "kp-other" and mine = "kp-mine" in
  Fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"other" ~engine_name:person;
  Fixture.create_person_keeper fx ~owner:fx.admin_user_id ~keeper_id:"mine" ~engine_name:mine;
  let admin = Fixture.admin_headers fx in
  let at = Time_compat.now () -. 20. in
  passage config ~at:(at -. 5.) (FC.Mod_keeper "alpha") "beta" "visible-passage";
  delegate config ~at:(at -. 5.) "alpha" mine 1;
  let before = get admin "" in
  let tag = header "etag" before in
  check bool "baseline is not truncated" false
    (Json.member "truncated" (body before) |> Json.to_bool);
  let passage_loc =
    Dated_jsonl.Store.at (Workspace.dated_store_root config)
      Dated_jsonl.Store.Root.Patchbay_passages
  in
  let passage_path = (Dated_jsonl.Store.dated_path passage_loc ~ts:at).path in
  (* Exceed [max_scanned_passages] (32768) with invisible private passages on the same date. *)
  append_repeated_lines passage_path
    (passage_line ~at (FC.Mod_keeper person) "alpha" "hidden-src") 11000;
  append_repeated_lines passage_path
    (passage_line ~at (FC.Mod_keeper "alpha") person "hidden-dst") 11000;
  append_repeated_lines passage_path
    (passage_line ~at ~fact:(Patchbay_signal.Tool_called { tool_name = "read" })
       (FC.Mod_tool "read") "alpha" "hidden-tool") 11000;
  (* Exceed [max_scanned_turns_per_keeper] (8192) with hidden cross-account delegations in [mine]. *)
  let mine_loc =
    Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
      ~keeper:mine Dated_jsonl.Store.Keeper.Turn_records
  in
  let mine_path = (Dated_jsonl.Store.dated_path mine_loc ~ts:at).path in
  append_repeated_lines mine_path (delegated_turn_line ~at ~parent:person mine) 8200;
  let after = get admin "" in
  check bool "invisible passages and turns past cap change no body, weight, or truncation"
    true (Yojson.Safe.equal (body before) (body after));
  check string "invisible activity past cap changes no ETag" tag (header "etag" after);
  check int "conditional GET still returns 304" 304
    (status (get (("if-none-match", tag) :: admin) ""))

let fair_share_no_alphabetical_starvation () =
  with_routes @@ fun ~fx ~config ~get ->
  let noisy = List.init 8 (fun i -> Printf.sprintf "aa-%02d" (i + 1)) in
  List.iter (Fixture.register_operator_keeper fx) (noisy @ [ "zz-sender"; "zz-target" ]);
  let at = Time_compat.now () -. 15. in
  (* 13 visible Keepers => fair share is 65536 / 13 = 5041 per Keeper;
     8 * 8200 = 65600 > 65536 would exhaust a sequential total budget before zz-*. *)
  List.iter (fun keeper ->
    let loc =
      Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
        ~keeper Dated_jsonl.Store.Keeper.Turn_records
    in
    let path = (Dated_jsonl.Store.dated_path loc ~ts:at).path in
    append_repeated_lines path (plain_turn_line ~at keeper) 8200)
    noisy;
  delegate config ~at "zz-sender" "zz-target" 1;
  let origin = turn config ~at:(at -. 1.) "zz-sender" 2 in
  passage config ~at ~actor:"zz-sender" ~origin_turn_ref:origin
    ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" })
    (FC.Mod_tool "read") "zz-target" "zz-tool-ev";
  let json = get (Fixture.admin_headers fx) "" |> body in
  check_wire_keys "fair share" json;
  check bool "noisy early Keepers trigger truncated" true
    (Json.member "truncated" json |> Json.to_bool);
  let found = edges json in
  check bool "late Keeper delegation is not starved" true
    (List.mem (("zz-sender", "zz-target"), ("delegation", 1)) found);
  check bool "late Keeper cited Tool_turn confirmation is not starved" true
    (List.mem (("zz-sender", "zz-target"), ("patchbay", 1)) found);
  check (list string) "no degradation under fair-share cap" [] (strings "degraded_sources" json)

let missing_submission_followups_preserve_budget () =
  with_routes @@ fun ~fx ~config ~get ->
  let at = Time_compat.now () -. 10. in
  delegate config ~at:(at -. 5.) "beta" "alpha" 1;
  let missing_origin = Ids.Turn_ref.make ~trace_id:"deleted-origin" ~absolute_turn:1 in
  let missing_followup_origin =
    Causal_origin.Verification_followup
      { task_id = "task-1"; verification_id = "deleted-vrf-id"
      ; origin_turn_ref = Some missing_origin }
  in
  let cited_turn = turn config ~at:(at -. 2.) ~causal_origin:missing_followup_origin "alpha" 2 in
  passage config ~at:(at -. 1.) ~actor:"alpha" ~origin_turn_ref:cited_turn
    ~fact:(Patchbay_signal.Tool_succeeded { tool_name = "read" })
    (FC.Mod_tool "read") "gamma" "cited-on-deleted-vrf";
  let alpha_loc =
    Dated_jsonl.Store.keeper (Workspace.dated_store_root config)
      ~keeper:"alpha" Dated_jsonl.Store.Keeper.Turn_records
  in
  let alpha_path = (Dated_jsonl.Store.dated_path alpha_loc ~ts:at).path in
  let followup_line =
    let trace_id = "missing-vrf-followup" in
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:3 in
    let record : Turn_record.t =
      { execution_ids = []; keeper = "alpha"; agent_name = "alpha"; turn_kind = Turn_record.Direct
      ; prompt_link = Prompt_capture_link.Legacy_prompt_link
      ; trace_id; absolute_turn = 3; turn_ref; blocks = []; input_components = None
      ; runtime_profile = "test"; selected_model = None; finish_reason = None
      ; tool_surface_ref = None; context_window = None; provider_context_window = None
      ; price_input_per_million = None; price_output_per_million = None
      ; request_latency_ms = None; ttfrc_ms = None; request_wire_observation = None
      ; model_input_window = None; response_observed_model_input = None
      ; refused_model_input = None; raw_trace_run_ref = None; request_observations = []
      ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
      ; usage = Turn_record.usage_unavailable; turn_output_tokens = None
      ; causal_origin = Some missing_followup_origin; ts = at
      }
    in
    Yojson.Safe.to_string (Turn_record.to_json record)
  in
  append_repeated_lines alpha_path followup_line 8200;
  let json = get (Fixture.admin_headers fx) "" |> body in
  check_wire_keys "missing submission followups" json;
  check bool "deleted-submission followups past cap do not trigger truncated" false
    (Json.member "truncated" json |> Json.to_bool);
  let found = edges json in
  check bool "older visible edge is not displaced" true
    (List.mem (("beta", "alpha"), ("delegation", 1)) found);
  check bool "cited confirmation on deleted-submission followup still succeeds" true
    (List.mem (("alpha", "gamma"), ("patchbay", 1)) found);
  check (list string) "missing submission followups cause no degradation" []
    (strings "degraded_sources" json)

let () =
  Mirage_crypto_rng_unix.use_default ();
  run "Fleet collaboration" [
    "GET /api/v1/keepers/fleet-edges",
    [ test_case "bounded directed activity" `Quick aggregate
    ; test_case "tool chain after an opaque Patchbay wake" `Quick tool_chain
    ; test_case "grouped weights and omitted records" `Quick grouped_expiry
    ; test_case "at and beyond the 200-edge cap" `Quick capped
    ; test_case "ambiguous Turn_ref" `Quick ambiguous
    ; test_case "only a namesake turn survives the time window" `Quick outside_window
    ; test_case "a page cut hides a namesake turn" `Quick outside_page
    ; test_case "both ends private, including shared Person Keepers" `Quick isolation
    ; test_case "damaged private passages do not change another caller's response" `Quick damaged_private_passages
    ; test_case "Read_auth and caller-scoped validators on the wire" `Quick cache
    ; test_case "partial sources" `Quick degraded
    ; test_case "per-keeper turn scan work budget" `Quick scan_budget_turns
    ; test_case "shared passage scan work budget" `Quick scan_budget_passages
    ; test_case "invisible passages and turns past scan caps preserve body and ETag" `Quick
        invisible_activity_past_scan_budget
    ; test_case "fair-share turn scan budget prevents alphabetical starvation" `Quick
        fair_share_no_alphabetical_starvation
    ; test_case "deleted-submission followups do not consume visible budget and keep cited checks" `Quick
        missing_submission_followups_preserve_budget ]]
