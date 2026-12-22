open Alcotest
open Masc

module Broadcast_wakeup = Server_bootstrap_loops.For_testing

let test_mention_wakes_target () =
  match Broadcast_wakeup.broadcast_mention_wakeup_action (Some "beta") with
  | `Wake_keeper "beta" -> ()
  | `Wake_keeper other -> failf "unexpected wake target: %s" other
  | `Suppress_no_target -> fail "expected explicit mention to wake target"

let test_none_is_passive () =
  match Broadcast_wakeup.broadcast_mention_wakeup_action None with
  | `Suppress_no_target -> ()
  | `Wake_keeper target -> failf "unexpected no-target wake: %s" target

let test_blank_is_passive () =
  match Broadcast_wakeup.broadcast_mention_wakeup_action (Some "  ") with
  | `Suppress_no_target -> ()
  | `Wake_keeper target -> failf "unexpected blank-target wake: %s" target

let make_meta name =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
  | Ok meta -> meta
  | Error detail -> failf "keeper meta fixture failed: %s" detail
;;

let delivery ~target ~request_id ~seq ~content : Workspace_broadcast.broadcast_delivery =
  { request_id
  ; seq
  ; rendered = content
  ; from_agent = "external-agent"
  ; sender_origin = None
  ; content
  ; mention = Some target
  ; routing = Masc_domain.Resolve_mentions []
  ; workspace_only = false
  ; msg_type = "broadcast"
  ; mention_delivery = Workspace_broadcast.Pending
  ; fanout_state = Workspace_broadcast.Fanout_active
  ; audience = Workspace_broadcast.Fleet_conversation
  }
;;

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:env#fs @@ fun config ->
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Fun.protect ~finally:(fun () -> if not was_ready then Eio_guard.disable ())
    (fun () ->
       ignore (Workspace.init config ~agent_name:None);
       f env config)
;;

let with_workspace f = with_workspace_env (fun _ config -> f config)
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then mkdir_p parent;
    Unix.mkdir path 0o755)
;;

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)
;;

let keeper_toml_path config name =
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:config.Workspace.base_path
  in
  mkdir_p keepers_dir;
  Filename.concat keepers_dir (name ^ ".toml")
;;

(* A snapshot alone does not make a keeper deliverable. The mention path reads
   the target through effective metadata, which merges the snapshot with the
   keeper's declared profile, and a keeper that declares none is rejected
   outright ("sandbox_profile is required") since #32078. Cases that only
   persist a snapshot still need the declaration, so it is written here --
   only when absent, so [configure_mention_targets] stays free to replace it
   with a version that also lists mention targets. *)
let persist_meta config name =
  let path = keeper_toml_path config name in
  if not (Sys.file_exists path)
  then
    write_file
      path
      "[keeper]\ninstructions = \"You are a focused test Keeper.\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n";
  match Keeper_meta_store.replace_snapshot config (make_meta name) with
  | Ok () -> ()
  | Error detail -> failf "keeper meta persistence failed: %s" detail
;;

let configure_mention_targets config name mention_targets =
  let path = keeper_toml_path config name in
  let rendered_targets =
    mention_targets
    |> List.map (fun target -> Yojson.Safe.to_string (`String target))
    |> String.concat ", "
  in
  write_file
    path
    (Printf.sprintf
       "[keeper]\ninstructions = \"You are a focused test Keeper.\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nmention_targets = [%s]\n"
       rendered_targets)
;;

let check_effective_mention_targets config name expected =
  match Keeper_meta_store.read_effective_meta config name with
  | Error detail -> failf "effective metadata read failed: %s" detail
  | Ok None -> fail "effective metadata disappeared"
  | Ok (Some meta) ->
    check
      (list string)
      "effective mention targets"
      expected
      meta.Keeper_meta_contract.mention_targets
;;

let count_delivery_rows ~base_path ~keeper_name ~request_id =
  Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name
  |> List.filter (fun (message : Keeper_chat_store.chat_message) ->
    message.external_message_id = Some request_id)
  |> List.length
;;

let test_delivery_appends_once_before_wake () =
  with_workspace @@ fun config ->
  let target = "beta" in
  let request_id = "wmsg-0011223344556677" in
  persist_meta config target;
  let wakes = ref 0 in
  let delivery = delivery ~target ~request_id ~seq:1 ~content:"review this" in
  let deliver () =
    Broadcast_wakeup.deliver_broadcast_mention
      ~config
      ~base_path:config.base_path
      ~is_running:(fun _ -> true)
      ~is_registered_keeper:(fun _ -> false)
      ~wakeup:(fun _ -> incr wakes)
      delivery
  in
  (match deliver () with
   | Workspace_broadcast.Accepted -> ()
   | _ -> fail "committed delivery did not wake the running keeper");
  (match deliver () with
   | Workspace_broadcast.Already_accepted -> ()
   | _ -> fail "idempotent replay did not preserve wake eligibility");
  check int "one accepted-user row" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:target ~request_id);
  check int "wake only follows successful append outcomes" 2 !wakes
;;

let test_stopped_keeper_persists_without_wake () =
  with_workspace @@ fun config ->
  let target = "stopped-keeper" in
  let request_id = "wmsg-8899aabbccddeeff" in
  persist_meta config target;
  let wakes = ref 0 in
  let outcome =
    Broadcast_wakeup.deliver_broadcast_mention
      ~config
      ~base_path:config.base_path
      ~is_running:(fun _ -> false)
      ~is_registered_keeper:(fun _ -> false)
      ~wakeup:(fun _ -> incr wakes)
      (delivery ~target ~request_id ~seq:2 ~content:"persist while stopped")
  in
  (match outcome with
   | Workspace_broadcast.Accepted -> ()
   | _ -> fail "stopped Keeper delivery was not durably deferred");
  check int "stopped delivery persisted" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:target ~request_id);
  check int "stopped Keeper not woken" 0 !wakes
;;

let delivery_message ~base_path ~keeper_name ~request_id =
  Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name
  |> List.find_opt (fun (message : Keeper_chat_store.chat_message) ->
    message.external_message_id = Some request_id)
;;

let test_configured_mention_alias_resolves_and_stamps_feed_target () =
  with_workspace @@ fun config ->
  let keeper_name = "beta" in
  let configured_alias = "Alpha" in
  let delivery_target = "alpha" in
  let request_id = "wmsg-1122334455667788" in
  persist_meta config keeper_name;
  configure_mention_targets config keeper_name [ configured_alias ];
  check_effective_mention_targets config keeper_name [ configured_alias ];
  let outcome =
    Broadcast_wakeup.deliver_broadcast_mention
      ~config
      ~base_path:config.base_path
      ~is_running:(String.equal keeper_name)
      ~is_registered_keeper:(fun _ -> false)
      ~wakeup:(fun _ -> ())
      (delivery
         ~target:delivery_target
         ~request_id
         ~seq:4
         ~content:"alias delivery")
  in
  (match outcome with
   | Workspace_broadcast.Accepted -> ()
   | _ -> fail "configured mention alias did not resolve");
  match delivery_message ~base_path:config.base_path ~keeper_name ~request_id with
  | None -> fail "configured alias delivery was not persisted"
  | Some message ->
    let mentions =
      List.map Keeper_identity.Keeper_id.to_string message.mentions
    in
    (* The row carries the Keeper's addresses. Its own name is not one of them,
       because the list leaves it out. *)
    check (list string) "persisted row carries exactly the configured feed target"
      [ delivery_target ] mentions;
    (* The chat history row names the same Keepers, so the dashboard can keep
       an addressed broadcast in view while it hides the unaddressed ones. *)
    let projected_mentions =
      Keeper_chat_projection.message_to_json
        ~trace_lookup_available:false ~trace_block:None message
      |> Yojson.Safe.Util.member "mentions"
      |> Yojson.Safe.Util.convert_each Yojson.Safe.Util.to_string
    in
    check (list string) "history row carries the persisted mentions"
      mentions projected_mentions
;;

let test_canonical_delivery_stamps_configured_feed_target () =
  with_workspace @@ fun config ->
  let keeper_name = "beta" in
  let alias = "alpha" in
  let request_id = "wmsg-8877665544332211" in
  persist_meta config keeper_name;
  configure_mention_targets config keeper_name [ keeper_name; alias ];
  check_effective_mention_targets config keeper_name [ keeper_name; alias ];
  ignore
    (Broadcast_wakeup.deliver_broadcast_mention
       ~config
       ~base_path:config.base_path
       ~is_running:(fun _ -> false)
       ~is_registered_keeper:(fun _ -> false)
       ~wakeup:(fun _ -> ())
       (delivery ~target:keeper_name ~request_id ~seq:5 ~content:"canonical delivery"));
  match delivery_message ~base_path:config.base_path ~keeper_name ~request_id with
  | None -> fail "canonical delivery was not persisted"
  | Some message ->
    let mentions =
      List.map Keeper_identity.Keeper_id.to_string message.mentions
    in
    check (list string) "canonical row carries every configured feed target"
      [ alias; keeper_name ] mentions
;;

let queued_workspace_messages ~base_path ~keeper_name =
  match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name with
  | Error detail -> failf "event queue load failed: %s" detail
  | Ok queue ->
    Keeper_event_queue.to_list queue
    |> List.filter_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Workspace_message message ->
        Some (stimulus.post_id, stimulus.urgency, message)
      | Keeper_event_queue.Board_signal _
      | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_attention _
      | Keeper_event_queue.Bootstrap
      | Keeper_event_queue.Fusion_completed _
      | Keeper_event_queue.Schedule_due _
      | Keeper_event_queue.Connector_attention _
      | Keeper_event_queue.Hitl_resolved _
      | Keeper_event_queue.Ask_answered _
      | Keeper_event_queue.Completion_authority_rejected _
      | Keeper_event_queue.Task_outcome _
      | Keeper_event_queue.Task_cancelled _
      | Keeper_event_queue.Delegate_completed _
      | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _ | Keeper_event_queue.Check_run_finished _
      | Keeper_event_queue.Fork_completed _
      | Keeper_event_queue.Composition_completed _
      | Keeper_event_queue.Patchbay_event _ -> None)
;;

let retry_row ?provenance ?surface ~id ~role content =
  let fields =
    [ "id", `String id; "role", `String role; "content", `String content
    ; "ts", `Float 1.0; "mentions", `List [ `String "beta" ] ]
  in
  let provenance_fields =
    match provenance with
    | None -> []
    | Some provenance ->
      Keeper_chat_delivery_identity.delivery_provenance_fields provenance
  in
  let origin = Option.to_list (Option.map (fun s -> "surface", Surface_ref.to_json s) surface) in
  Yojson.Safe.to_string (`Assoc (fields @ provenance_fields @ origin)) ^ "\n"
;;

let check_indexed_retry ?ack_id ?(running = true) ~rows ~outcome ~pending () =
  with_workspace @@ fun config ->
  let target = "beta" and request_id = "wmsg-indexed-retry" in
  persist_meta config target;
  let request =
    match Keeper_chat_delivery_identity.Request_id.of_string request_id with
    | Ok request -> request
    | Error detail -> failf "request fixture failed: %s" detail
  in
  let delivery_key = Keeper_chat_delivery_identity.Workspace_message request in
  let provenance transcript_slot =
    { Keeper_chat_delivery_identity.delivery_key; transcript_slot }
  in
  let path = Keeper_chat_store.chat_path ~base_dir:config.base_path ~keeper_name:target in
  mkdir_p (Filename.dirname path);
  write_file path (String.concat "" (rows provenance));
  let meta = make_meta target in
  let meta = { meta with runtime = { meta.runtime with message_scope_ack_id = ack_id } } in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> failf "ack fixture failed: %s" detail);
  (* Prove that even an unreadable observation row reaches Already_present,
     rather than testing the unrelated append-error deferral branch. *)
  (match Keeper_chat_store.append_user_message_once
      ~base_dir:config.base_path ~keeper_name:target ~delivery_key ~content:"retry" () with
   | Ok (Keeper_chat_store.Already_present { row_id }) ->
     check string "accepted row identity" "accepted" row_id
   | Ok (Keeper_chat_store.Appended _) -> fail "retry fixture was not already accepted"
   | Error detail -> failf "retry fixture append failed: %s" detail);
  let snapshot () =
    Keeper_chat_store.load_observation ~base_dir:config.base_path ~keeper_name:target
  in
  let before = snapshot () in
  let wakes = ref 0 in
  let retry () =
    let result = Broadcast_wakeup.deliver_broadcast_mention
        ~config ~base_path:config.base_path ~is_running:(fun _ -> running)
        ~is_registered_keeper:(fun _ -> false) ~wakeup:(fun _ -> incr wakes)
        (delivery ~target ~request_id ~seq:8 ~content:"retry") in
    check bool "duplicate delivery outcome" true (result = outcome)
  in
  retry ();
  retry ();
  check int "only pending running input wakes" (if pending && running then 2 else 0) !wakes;
  check int "only pending input enters the queue, once" (if pending then 1 else 0)
    (List.length (queued_workspace_messages ~base_path:config.base_path ~keeper_name:target));
  check bool "unchanged retries keep the same observation snapshot" true (before == snapshot ())
;;

let accepted_retry_row provenance content =
  retry_row ~surface:Surface_ref.Agent
    ~provenance:(provenance Keeper_chat_delivery_identity.Accepted_user)
    ~id:"accepted" ~role:"user" content
;;

let test_indexed_retry_after_ack () =
  check_indexed_retry ~ack_id:"accepted"
    ~rows:(fun provenance -> [ accepted_retry_row provenance "@beta request" ])
    ~outcome:Workspace_broadcast.Already_accepted ~pending:false ()
;;

let test_indexed_retry_with_historical_answer () =
  check_indexed_retry ~ack_id:"ack"
    ~rows:(fun provenance ->
      [ retry_row ~provenance:(provenance Keeper_chat_delivery_identity.Terminal_result)
          ~id:"answer" ~role:"assistant" "already answered"
      ; retry_row ~id:"ack" ~role:"system" "checkpoint"
      ; accepted_retry_row provenance "@beta request" ])
    ~outcome:Workspace_broadcast.Already_accepted ~pending:false ()
;;

let test_indexed_retry_with_duplicate_ids () =
  check_indexed_retry ~ack_id:"ack"
    ~rows:(fun provenance ->
      [ retry_row ~id:"accepted" ~role:"system" "first matching ID is not user input"
      ; retry_row ~id:"accepted" ~role:"user" "@beta earlier input"
      ; retry_row ~id:"ack" ~role:"system" "checkpoint"
      ; accepted_retry_row provenance "@beta pending input" ])
    ~outcome:Workspace_broadcast.Already_accepted ~pending:true ()
;;

let test_indexed_retry_with_missing_ack () =
  check_indexed_retry ~ack_id:"missing"
    ~rows:(fun provenance -> [ accepted_retry_row provenance "@beta request" ])
    ~outcome:Workspace_broadcast.Already_accepted ~pending:true ()
;;

let test_indexed_retry_with_unreadable_row () =
  check_indexed_retry
    ~rows:(fun provenance -> [ accepted_retry_row provenance "" ])
    ~outcome:(Workspace_broadcast.Deferred Workspace_broadcast.Intake_store_unavailable)
    ~pending:false ()
;;

let test_indexed_retry_with_broadcast_copy () =
  check_indexed_retry
    ~rows:(fun provenance ->
      [ retry_row ~surface:Surface_ref.Broadcast
          ~provenance:(provenance Keeper_chat_delivery_identity.Accepted_user)
          ~id:"accepted" ~role:"user" "@beta request" ])
    ~outcome:(Workspace_broadcast.Deferred Workspace_broadcast.Intake_store_unavailable)
    ~pending:false ()
;;

let test_indexed_retry_for_stopped_keeper () =
  check_indexed_retry ~running:false
    ~rows:(fun provenance -> [ accepted_retry_row provenance "@beta request" ])
    ~outcome:Workspace_broadcast.Already_accepted ~pending:true ()
;;

(* A workspace message that names a Keeper has to reach the same linear drain
   every other stimulus arrives on. Before this, the delivery boundary wrote a
   transcript row and flipped a wake flag, so the message existed for the
   transcript scan and for nothing else: it had no queue identity, no ordering
   against other stimuli, and nothing for the operator queue view to show. *)
let test_delivery_enqueues_linear_queue_entry () =
  with_workspace @@ fun config ->
  let target = "beta" in
  let request_id = "wmsg-1234567890abcdef" in
  persist_meta config target;
  let deliver () =
    Broadcast_wakeup.deliver_broadcast_mention
      ~config
      ~base_path:config.base_path
      ~is_running:(fun _ -> true)
      ~is_registered_keeper:(fun _ -> false)
      ~wakeup:(fun _ -> ())
      (delivery ~target ~request_id ~seq:6 ~content:"drain me")
  in
  ignore (deliver ());
  (match queued_workspace_messages ~base_path:config.base_path ~keeper_name:target with
   | [ (post_id, urgency, message) ] ->
     check string "queue entry keys on the workspace request"
       ("workspace-message:" ^ request_id) post_id;
     check bool "an addressed message is immediate" true
       (urgency = Keeper_event_queue.Immediate);
     check string "queue entry names its sender" "external-agent"
       message.Keeper_event_queue.wmsg_from
   | entries ->
     failf "expected one queued keeper message, got %d" (List.length entries));
  (* Redelivery of the same committed message is the same durable event. *)
  ignore (deliver ());
  check int "redelivery does not duplicate the queue entry" 1
    (List.length
       (queued_workspace_messages ~base_path:config.base_path ~keeper_name:target))
;;

(* The wake is a hint; the delivery is durable. A Keeper that is not running
   when the message commits still finds it in its queue on the next cycle. *)
let test_stopped_keeper_keeps_queue_entry () =
  with_workspace @@ fun config ->
  let target = "stopped-drain-keeper" in
  let request_id = "wmsg-fedcba0987654321" in
  persist_meta config target;
  ignore
    (Broadcast_wakeup.deliver_broadcast_mention
       ~config
       ~base_path:config.base_path
       ~is_running:(fun _ -> false)
       ~is_registered_keeper:(fun _ -> false)
       ~wakeup:(fun _ -> fail "a stopped Keeper must not be woken")
       (delivery ~target ~request_id ~seq:7 ~content:"queued while stopped"));
  check int "stopped Keeper still holds the queue entry" 1
    (List.length
       (queued_workspace_messages ~base_path:config.base_path ~keeper_name:target))
;;

(* A Keeper whose [mention_targets] leave its own name out does not answer to
   that name, on the Board or here. Nobody else claims it, so the mention is
   rejected and neither the transcript nor the queue receives it. *)
let test_own_name_left_out_of_the_targets_is_not_an_address () =
  with_workspace @@ fun config ->
  let keeper_name = "beta" in
  let request_id = "wmsg-8877665544332212" in
  persist_meta config keeper_name;
  configure_mention_targets config keeper_name [ "alpha" ];
  check_effective_mention_targets config keeper_name [ "alpha" ];
  let outcome =
    Broadcast_wakeup.deliver_broadcast_mention
      ~config
      ~base_path:config.base_path
      ~is_running:(fun _ -> true)
      ~is_registered_keeper:(fun _ -> false)
      ~wakeup:(fun _ -> fail "a name the Keeper does not answer to must not wake it")
      (delivery ~target:keeper_name ~request_id ~seq:9 ~content:"own name only")
  in
  check bool "own name outside the targets is not configured" true
    (outcome = Workspace_broadcast.Rejected Workspace_broadcast.Target_not_configured);
  check int "no transcript row" 0
    (count_delivery_rows ~base_path:config.base_path ~keeper_name ~request_id);
  check int "no queue entry" 0
    (List.length (queued_workspace_messages ~base_path:config.base_path ~keeper_name))
;;

let fleet_delivery ~request_id ~from_agent ~content
  : Workspace_broadcast.broadcast_delivery
  =
  { request_id
  ; seq = 40
  ; rendered = content
  ; from_agent
  ; sender_origin = None
  ; content
  ; mention = None
  ; routing = Masc_domain.Resolve_mentions []
  ; workspace_only = false
  ; msg_type = "broadcast"
  ; mention_delivery = Workspace_broadcast.Passive
  ; fanout_state = Workspace_broadcast.Fanout_active
  ; audience = Workspace_broadcast.Fleet_conversation
  }
;;

(* A Keeper broadcast reached no other Keeper's conversation window: without a
   mention the delivery was passive SSE plus a workspace row, and the chat
   scan's Scope lane admits only Owner-authored lines, so an External Keeper
   line could not arrive that way either. On the reference workspace 17 of 18
   retained messages were exactly this shape. *)
let test_fleet_projection_reaches_other_keepers () =
  with_workspace @@ fun config ->
  let request_id = "wmsg-00fleet0000000001" in
  List.iter (persist_meta config) [ "beta"; "alpha"; "fixture-keeper" ];
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () ->
       [ "beta", "beta"; "alpha", "alpha"; "fixture-keeper", "fixture-keeper" ])
    (fleet_delivery
       ~request_id
       ~from_agent:("beta")
       ~content:"task-209 is mine, do not claim it");
  let rows keeper_name =
    count_delivery_rows ~base_path:config.base_path ~keeper_name ~request_id
  in
  check int "listener sees the broadcast" 1 (rows "alpha");
  check int "second listener sees the broadcast" 1 (rows "fixture-keeper");
  (* The author already knows what it said; echoing it back would put the
     Keeper's own speech in front of it as someone else's line. *)
  check int "author does not receive its own broadcast" 0 (rows "beta")
;;

(* Visibility, not a request: the fanout must not put an entry in anyone's
   linear drain, or one status announcement opens a turn on every Keeper. *)
let test_fleet_projection_adds_no_queue_entry () =
  with_workspace @@ fun config ->
  let request_id = "wmsg-00fleet0000000002" in
  List.iter (persist_meta config) [ "beta"; "alpha" ];
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () ->
       [ "beta", "beta"; "alpha", "alpha" ])
    (fleet_delivery
       ~request_id
       ~from_agent:("beta")
       ~content:"status ping");
  check int "listener row is visibility only" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"alpha" ~request_id);
  check int "no queue entry for a fleet broadcast" 0
    (List.length
       (queued_workspace_messages ~base_path:config.base_path ~keeper_name:"alpha"))
;;

let test_broadcast_retry_recovers_interrupted_fleet_projection () =
  with_workspace @@ fun config ->
  List.iter (persist_meta config) ["alpha"; "beta"];
  let request_id = "wmsg-" ^ String.make 32 'c' in
  let attempts = ref 0 and committed_seq = ref None in
  let previous = Workspace_broadcast.For_testing.replace_on_broadcast_mention (fun delivery ->
    incr attempts;
    if !attempts=1 then committed_seq := Some delivery.Workspace_broadcast.seq;
    Broadcast_wakeup.project_workspace_message_to_fleet ~config
      ~registered_keepers:(fun () -> if !attempts=1 then ["alpha","alpha"]
        else ["alpha","alpha";"beta","beta"]) delivery;
    if !attempts=1 then raise (Eio.Cancel.Cancelled Exit);
    Workspace_broadcast.Passive) in
  Fun.protect ~finally:(fun () ->
    let (_ : Workspace_broadcast.broadcast_delivery -> Workspace_broadcast.mention_delivery) =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention previous in ()) (fun () ->
    let send config = Workspace_broadcast.broadcast_once ~request_id config
      ~from_agent:"external-agent" ~content:"retained evidence" in
    (match send config with
     | exception Eio.Cancel.Cancelled Exit -> ()
     | Ok _ | Error _ -> fail "the first fleet projection must be interrupted");
    let rows keeper_name = count_delivery_rows ~base_path:config.base_path ~keeper_name ~request_id in
    check int "first recipient was committed before cancellation" 1 (rows "alpha");
    check int "second recipient was not reached" 0 (rows "beta");
    let reopened = Workspace.default_config config.base_path in
    for _ = 1 to 2 do
      let receipt = match send reopened with
        | Ok receipt -> receipt
        | Error error -> fail (Workspace_broadcast.broadcast_error_to_string error) in
      check (option int) "retry preserves the original message sequence" !committed_seq (Some receipt.seq);
      check int "previous recipient is not duplicated" 1 (rows "alpha");
      check int "missed recipient is recovered exactly once" 1 (rows "beta")
    done;
    check int "each idle retry safely reconciles the retained projection" 3 !attempts)
;;

let test_active_retry_survives_cancelled_partial_fanout () =
  with_workspace @@ fun config ->
  Eio.Switch.run @@ fun sw ->
  List.iter (persist_meta config) ["alpha";"beta"];
  let request_id="wmsg-" ^ String.make 32 'e' in
  let entered, mark_entered=Eio.Promise.create () in
  let release, mark_release=Eio.Promise.create () in
  let owner_context, mark_owner_context=Eio.Promise.create () in
  let attempts=ref 0 in
  let previous=Workspace_broadcast.For_testing.replace_on_broadcast_mention (fun delivery ->
    incr attempts;
    Broadcast_wakeup.project_workspace_message_to_fleet ~config
      ~registered_keepers:(fun () -> if !attempts=1 then ["alpha","alpha"]
        else ["alpha","alpha";"beta","beta"]) delivery;
    if !attempts=1 then (
      Eio.Promise.resolve mark_entered ();
      Eio.Promise.await release);
    Workspace_broadcast.Passive) in
  Fun.protect ~finally:(fun () ->
    let (_ : Workspace_broadcast.broadcast_delivery -> Workspace_broadcast.mention_delivery) =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention previous in
    if not (Eio.Promise.is_resolved release) then Eio.Promise.resolve mark_release ()) (fun () ->
    let send () = Workspace_broadcast.broadcast_once ~request_id config
      ~from_agent:"external-agent" ~content:"retained evidence" in
    let owner=Eio.Fiber.fork_promise ~sw (fun () -> Eio.Cancel.sub (fun context ->
      Eio.Promise.resolve mark_owner_context context; send ())) in
    Eio.Promise.await entered;
    let active=match send () with Ok receipt -> receipt
      | Error error -> fail (Workspace_broadcast.broadcast_error_to_string error) in
    check bool "active retry returns row without waiting for fanout" true
      (active.fanout_state=Workspace_broadcast.Fanout_active);
    check bool "original fanout is still active" false (Eio.Promise.is_resolved owner);
    check int "active retry launches no second fanout" 1 !attempts;
    let rows name=count_delivery_rows ~base_path:config.base_path ~keeper_name:name ~request_id in
    check int "first recipient already has exact transcript row" 1 (rows "alpha");
    check int "later recipient remains missing before cancellation" 0 (rows "beta");
    Eio.Cancel.cancel (Eio.Promise.await owner_context) Exit;
    (match Eio.Promise.await owner with
     | Error (Eio.Cancel.Cancelled _) -> ()
     | Error error -> raise error
     | Ok _ -> fail "partial fanout owner cancellation must propagate");
    let recovered=match send () with Ok receipt -> receipt
      | Error error -> fail (Workspace_broadcast.broadcast_error_to_string error) in
    check bool "idle retry finishes its projection invocation" true
      (recovered.fanout_state=Workspace_broadcast.Fanout_finished);
    check string "recovery uses retained request identity" active.request_id recovered.request_id;
    check int "recovery uses original committed sequence" active.seq recovered.seq;
    check int "accepted recipient is never duplicated" 1 (rows "alpha");
    check int "cancelled remaining recipient is recovered exactly once" 1 (rows "beta"))
;;

type first_write_end = Reject_first_write | Cancel_first_write

let retry_after_uncommitted_attempt ?(fleet_delivery=Workspace_broadcast.Immediate_fleet) first_write_end =
  with_workspace @@ fun config ->
  Eio.Switch.run @@ fun sw ->
  let request_id = "wmsg-" ^ String.make 32 'd' in
  let before_commit, mark_before_commit = Eio.Promise.create () in
  let allow_first, mark_allow_first = Eio.Promise.create () in
  let retry_waiting, mark_retry_waiting = Eio.Promise.create () in
  let first_context, mark_first_context = Eio.Promise.create () in
  let writes = ref 0 and fanouts = ref 0 in
  let previous_write = Workspace_broadcast.For_testing.replace_write_json_commit
    (fun config path json ->
      incr writes;
      if !writes=1 then (
        Eio.Promise.resolve mark_before_commit ();
        Eio.Promise.await allow_first;
        Error "fixture primary row refused")
      else Workspace_utils.write_json_commit_result config path json) in
  let previous_wait = Workspace_broadcast.For_testing.replace_on_exact_request_wait
    (fun _request_id ->
      if not (Eio.Promise.is_resolved retry_waiting) then
        Eio.Promise.resolve mark_retry_waiting ()) in
  let previous_fanout = Workspace_broadcast.For_testing.replace_on_broadcast_mention
    (fun _ -> incr fanouts; Workspace_broadcast.Passive) in
  Fun.protect ~finally:(fun () ->
    let (_ : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t ->
        (Workspace_utils.write_json_commit, string) result) =
      Workspace_broadcast.For_testing.replace_write_json_commit previous_write in
    let (_ : string -> unit) =
      Workspace_broadcast.For_testing.replace_on_exact_request_wait previous_wait in
    let (_ : Workspace_broadcast.broadcast_delivery -> Workspace_broadcast.mention_delivery) =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention previous_fanout in
    if not (Eio.Promise.is_resolved allow_first) then Eio.Promise.resolve mark_allow_first ()) (fun () ->
    let send () = Workspace_broadcast.broadcast_once ~fleet_delivery ~request_id config
      ~from_agent:"external-agent" ~content:"retained evidence" in
    let first = Eio.Fiber.fork_promise ~sw (fun () ->
      Eio.Cancel.sub (fun context -> Eio.Promise.resolve mark_first_context context; send ())) in
    Eio.Promise.await before_commit;
    let retry = Eio.Fiber.fork_promise ~sw send in
    Eio.Promise.await retry_waiting;
    check bool "retry reached the precommit wait" false (Eio.Promise.is_resolved retry);
    (match first_write_end with
     | Reject_first_write -> Eio.Promise.resolve mark_allow_first ()
     | Cancel_first_write -> Eio.Cancel.cancel (Eio.Promise.await first_context) Exit);
    (match first_write_end, Eio.Promise.await first with
     | Reject_first_write, Ok (Error (Workspace_broadcast.Broadcast_not_persisted _)) -> ()
     | Cancel_first_write, Error (Eio.Cancel.Cancelled _) -> ()
     | _, Error error -> raise error
     | _ -> fail "uncommitted attempt must retain its failure or cancellation");
    let receipt = match Eio.Promise.await_exn retry with
      | Ok receipt -> receipt
      | Error error -> fail (Workspace_broadcast.broadcast_error_to_string error) in
    check string "waiting retry keeps the exact request identity" request_id receipt.request_id;
    check int "failed primary attempt was followed by one real commit" 2 !writes;
    let expected_fanouts=match fleet_delivery with
      | Workspace_broadcast.Immediate_fleet -> 1
      | Workspace_broadcast.Deferred_fleet -> 0 in
    check int "only immediate committed attempts reach inline fleet projection" expected_fanouts !fanouts;
    let replay = match send () with
      | Ok receipt -> receipt
      | Error error -> fail (Workspace_broadcast.broadcast_error_to_string error) in
    check int "idle replay keeps the authoritative sequence" receipt.seq replay.seq;
    check int "idle replay never creates another message" 2 !writes)
;;

let test_primary_refusal_wakes_precommit_retry () =
  retry_after_uncommitted_attempt Reject_first_write
let test_cancelled_primary_wakes_precommit_retry () =
  retry_after_uncommitted_attempt Cancel_first_write

let test_deferred_primary_refusal_wakes_precommit_retry () =
  retry_after_uncommitted_attempt ~fleet_delivery:Workspace_broadcast.Deferred_fleet Reject_first_write
let test_deferred_cancelled_primary_wakes_precommit_retry () =
  retry_after_uncommitted_attempt ~fleet_delivery:Workspace_broadcast.Deferred_fleet Cancel_first_write

let with_broadcast_handler config listeners f =
  List.iter (persist_meta config) listeners;
  let handler =
    Broadcast_wakeup.deliver_workspace_message
      ~config
      ~is_running:(fun _ -> false)
      ~is_registered_keeper:(fun name -> List.mem name listeners)
      ~wakeup:(fun keeper -> failf "a stopped Keeper was woken: %s" keeper)
      ~registered_keepers:(fun () -> List.map (fun name -> name, name) listeners)
  in
  let previous = Workspace_broadcast.For_testing.replace_on_broadcast_mention handler in
  let previous_confirm = Atomic.exchange Workspace_hooks.confirm_workspace_mention_fn
      Broadcast_wakeup.confirm_workspace_mention in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.confirm_workspace_mention_fn previous_confirm;
      Workspace_broadcast.set_on_broadcast_mention previous)
    f
;;

let committed = function
  | Ok receipt -> receipt
  | Error error -> fail (Workspace.broadcast_error_to_string error)
;;

let broadcast config content =
  Workspace.broadcast ~audience:Workspace_broadcast.Fleet_conversation
    ~sender_origin:Masc_domain.External_request config ~from_agent:"external-agent" ~content
  |> committed
;;

let test_retry_between_outbox_and_message ~refuse () =
  with_workspace @@ fun config ->
  Eio.Switch.run @@ fun sw ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let entered, note_entered = Eio.Promise.create () in
  let publish, allow_publish = Eio.Promise.create () in
  let observed, observe = Eio.Promise.create () in
  let finish, allow_finish = Eio.Promise.create () in
  let release signal resolver =
    if not (Eio.Promise.is_resolved signal) then Eio.Promise.resolve resolver () in
  let writes = ref 0 and admissions = ref 0 in
  let write = Workspace_broadcast.For_testing.replace_write_json_commit
      (fun config path json ->
        incr writes;
        release entered note_entered;
        Eio.Promise.await publish;
        if refuse then Error "fixture row refused"
        else Workspace_utils.write_json_commit_result config path json) in
  let wait = Workspace_broadcast.For_testing.replace_on_exact_request_wait
      (fun _ -> Eio.Promise.resolve observe `Waiting) in
  let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention
      (fun _ ->
        incr admissions;
        Eio.Promise.await finish;
        Workspace_broadcast.Accepted) in
  let send () =
    Workspace_broadcast.broadcast_once ~request_id config ~from_agent:"sender"
      ~content:"@alpha between writes" |> committed in
  Fun.protect ~finally:(fun () ->
    let (_ : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t ->
        (Workspace_utils.write_json_commit, string) result) =
      Workspace_broadcast.For_testing.replace_write_json_commit write in
    let (_ : string -> unit) =
      Workspace_broadcast.For_testing.replace_on_exact_request_wait wait in
    Workspace_broadcast.set_on_broadcast_mention original;
    release publish allow_publish;
    release finish allow_finish)
    (fun () ->
      let first = Eio.Fiber.fork_promise ~sw send in
      Eio.Promise.await entered;
      let second = Eio.Fiber.fork_promise ~sw (fun () ->
        Fun.protect ~finally:(fun () ->
          if not (Eio.Promise.is_resolved observed) then Eio.Promise.resolve observe `Returned)
          send) in
      check bool "a committed outbox cannot hide an active producer" true
        (Eio.Promise.await observed = `Waiting);
      release publish allow_publish;
      let receipt = Eio.Promise.await_exn second in
      if refuse then
        check bool "a failed owner leaves a durable deferred receipt" true
          (receipt.mention_delivery = Deferred Workspace_status_unavailable)
      else
        check bool "the retry sees the committed row before intake finishes" true
          (receipt.mention_delivery = Pending && receipt.fanout_state = Fanout_active);
      release finish allow_finish;
      check int "both calls identify one sequence" (Eio.Promise.await_exn first).seq receipt.seq;
      check int "one publication attempt" 1 !writes;
      check int "only the owner projects a committed mention" (if refuse then 0 else 1) !admissions)
;;

let test_addressed_broadcast_and_retry () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let request_id = "wmsg-" ^ String.make 32 'a' in
  let send () =
    Workspace_broadcast.broadcast_once ~request_id config ~from_agent:"external-agent"
      ~content:"@REVIEW please check `@beta`" |> committed
  in
  let first = send () in
  check bool "primary accepted" true (first.mention_delivery = Workspace_broadcast.Accepted);
  let retry = send () in
  check int "one workspace message" first.seq retry.seq;
  check bool "retry reconciled" true
    (retry.mention_delivery = Workspace_broadcast.Already_accepted);
  let base_path = config.Workspace.base_path in
  check int "alias owner has one transcript row" 1
    (count_delivery_rows ~base_path ~keeper_name:"alpha" ~request_id);
  check int "alias owner has one queue entry" 1
    (List.length (queued_workspace_messages ~base_path ~keeper_name:"alpha"));
  check int "bystander has no transcript row" 0
    (count_delivery_rows ~base_path ~keeper_name:"beta" ~request_id);
  check int "bystander has no queue entry" 0
    (List.length (queued_workspace_messages ~base_path ~keeper_name:"beta"));
  configure_mention_targets config "alpha" [ "alpha" ];
  configure_mention_targets config "beta" [ "review" ];
  check_effective_mention_targets config "beta" [ "review" ];
  check bool "alias moved after acceptance" true
    ((send ()).mention_delivery = Workspace_broadcast.Already_accepted);
  check int "the new alias owner gets no historical intake" 0
    (count_delivery_rows ~base_path ~keeper_name:"beta" ~request_id);
  check int "the new alias owner receives no wake" 0
    (List.length (queued_workspace_messages ~base_path ~keeper_name:"beta"));
  configure_mention_targets config "beta" [ "beta" ];
  check bool "the receipt survives the alias" true
    ((send ()).mention_delivery = Workspace_broadcast.Already_accepted);
  let records = Workspace.get_all_messages_raw config ~since_seq:(first.seq - 1) in
  check (list string) "workspace history retains the public message" [ request_id ]
    (List.map (fun (m : Masc_domain.message) -> m.request_id) records)
;;

let test_multiple_addresses_keep_only_named_context () =
  with_workspace @@ fun config ->
  configure_mention_targets config "beta" [ "qa" ];
  with_broadcast_handler config [ "alpha"; "beta"; "gamma" ] @@ fun () ->
  let receipt = broadcast config "@alpha @qa @QA inspect this, cc `@gamma`" in
  let request_id = receipt.request_id in
  check (option string) "only the primary owns the receipt" (Some "alpha") receipt.mention;
  check bool "accepted" true (receipt.mention_delivery = Workspace_broadcast.Accepted);
  let base_path = config.Workspace.base_path in
  let rows keeper_name = count_delivery_rows ~base_path ~keeper_name ~request_id in
  check int "primary receives one row" 1 (rows "alpha");
  check int "second address resolves once" 1 (rows "beta");
  check int "unrelated Keeper gets no copy" 0 (rows "gamma");
  check int "secondary address has no queue entry" 0
    (List.length (queued_workspace_messages ~base_path ~keeper_name:"beta"));
  let module Scope = Keeper_world_observation_message_scope in
  let messages = Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name:"beta" in
  check (list string) "secondary address reaches pending mentions"
    [ receipt.content ]
    (Scope.pending_messages_of_messages ~targets:[ "qa" ] messages
     |> List.map (fun (m : Scope.pending_message) -> m.content));
  check int "addressed row never becomes fleet context" 0
    (List.length (Scope.fleet_messages_of_messages ~limit:1 ~targets:[ "qa" ] messages))
;;

let test_korean_broadcast_aliases () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "리뷰어" ];
  configure_mention_targets config "beta" [ "개발자" ];
  with_broadcast_handler config [ "alpha"; "beta"; "gamma" ] @@ fun () ->
  let base_path = config.Workspace.base_path in
  let receipt = broadcast config "@리뷰어 @개발자 확인 부탁해요" in
  check (option string) "the primary alias survives publication" (Some "리뷰어") receipt.mention;
  check bool "the primary Keeper accepted the request" true
    (receipt.mention_delivery = Workspace_broadcast.Accepted);
  let module Scope = Keeper_world_observation_message_scope in
  let check_recipient keeper_name target queued =
    let rows = Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name in
    check (list string) "the alias owner sees the pending mention" [ receipt.content ]
      (Scope.pending_messages_of_messages ~targets:[ target ] rows
       |> List.map (fun (m : Scope.pending_message) -> m.content));
    check int "only the first address has a wake entry" queued
      (List.length (queued_workspace_messages ~base_path ~keeper_name))
  in
  check_recipient "alpha" "리뷰어" 1;
  check_recipient "beta" "개발자" 0;
  check int "an unrelated Keeper gets no context" 0
    (count_delivery_rows ~base_path ~keeper_name:"gamma" ~request_id:receipt.request_id)
;;

let test_deferred_addresses_survive_reconciliation () =
  with_workspace @@ fun config ->
  let listeners = [ "alpha"; "beta"; "gamma" ] in
  with_broadcast_handler config listeners @@ fun () ->
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "gamma" [ "review" ];
  let receipt = broadcast config "@review @beta inspect the change" in
  check bool "ambiguous alias defers the actual handler" true
    (receipt.mention_delivery =
     Workspace_broadcast.Deferred Workspace_broadcast.Ambiguous_alias);
  let rows keeper_name =
    count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name
      ~request_id:receipt.request_id
  in
  check (list int) "pending delivery has no ambient copies" [ 0; 0; 0 ]
    (List.map rows listeners);
  let reconcile () =
    match Workspace_broadcast.reconcile_pending_mentions config with
    | Error detail -> fail detail
    | Ok report -> report.accepted
  in
  configure_mention_targets config "gamma" [ "gamma" ];
  check_effective_mention_targets config "gamma" [ "gamma" ];
  check int "the primary was accepted on replay" 1 (reconcile ());
  check int "another replay owes no wake" 0 (reconcile ());
  check (list int) "the outbox preserved only the named listeners" [ 1; 1; 0 ]
    (List.map rows listeners)
;;

(* Interrupt after the outbox write, before the workspace row exists. *)
let interrupt_workspace_commit send =
  let previous = Workspace_broadcast.For_testing.replace_write_json_commit
    (fun _ _ _ -> Error "fixture workspace commit interrupted") in
  Fun.protect
    ~finally:(fun () ->
      let (_ : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t ->
          (Workspace_utils.write_json_commit, string) result) =
        Workspace_broadcast.For_testing.replace_write_json_commit previous in
      ())
    send
;;

let test_ambiguous_alias_does_not_hold_exact_keeper ~interrupt () =
  with_workspace @@ fun config ->
  let listeners = [ "alpha"; "beta"; "gamma" ] in
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "beta" [ "alpha" ];
  configure_mention_targets config "gamma" [ "alpha" ];
  with_broadcast_handler config listeners @@ fun () ->
  let ordinary = broadcast config "@alpha inspect this" in
  check bool "the ordinary alias has two owners" true
    (ordinary.mention_delivery = Workspace_broadcast.Deferred Workspace_broadcast.Ambiguous_alias);
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let request_id = "wmsg-" ^ String.make 32 'e' in
  let send () = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
    ~from_agent:"external-agent" ~content:"artifact comment" |> committed in
  if interrupt then (
    let exact = interrupt_workspace_commit send in
    check bool "the artifact is pending in the outbox" true
      (exact.mention_delivery = Workspace_broadcast.Deferred Workspace_broadcast.Workspace_status_unavailable);
    let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
    check int "only the artifact can recover" 1 report.accepted;
    check int "the ambiguous mention remains pending" 1 report.deferred)
  else
    check bool "the artifact can reach its selected Keeper immediately" true
      ((send ()).mention_delivery = Workspace_broadcast.Accepted);
  let rows request_id =
    List.map (fun keeper_name ->
      count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id) listeners in
  check (list int) "only the selected Keeper has the artifact" [ 1; 0; 0 ] (rows request_id);
  check (list int) "the ambiguous request still waits" [ 0; 0; 0 ] (rows ordinary.request_id);
  configure_mention_targets config "gamma" [ "gamma" ];
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "only the ordinary request needed recovery" 1 report.accepted;
  check (list int) "the original address recovers at its owner" [ 0; 1; 0 ] (rows ordinary.request_id)
;;

let test_retry_respects_known_predecessor () =
  with_workspace @@ fun config ->
  let open Workspace_broadcast in
  let unavailable = ref (Some Target_state_unavailable) and accepted = ref [] in
  let previous = For_testing.replace_on_broadcast_mention (fun delivery ->
    match delivery.routing, !unavailable with
    | Resolve_mentions _, Some reason -> Deferred reason
    | Routing_unrecorded, _ -> fail "a new request is missing its addressing mode"
    | Resolve_mentions _, None | Exact_keeper, _ ->
      accepted := delivery.request_id :: !accepted;
      Accepted) in
  Fun.protect ~finally:(fun () -> set_on_broadcast_mention previous) @@ fun () ->
  let ordinary = broadcast ~audience:Fleet_conversation config
    ~from_agent:"external-agent" ~content:"@alpha first" |> committed in
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let request_id = "wmsg-" ^ String.make 32 'f' in
  let send () = broadcast_once_to_keeper ~request_id ~recipient config
    ~from_agent:"external-agent" ~content:"artifact second" |> committed in
  check bool "an unavailable lookup preserves order" true
    ((send ()).mention_delivery = Deferred Predecessor_pending);
  unavailable := Some Intake_store_unavailable;
  check bool "retry cannot overtake an earlier failed intake" true
    ((send ()).mention_delivery = Deferred Predecessor_pending);
  check (list string) "neither request was accepted" [] !accepted;
  unavailable := None;
  check bool "the retry can settle both rows" true ((send ()).mention_delivery = Accepted);
  check (list string) "earlier row, then one artifact" [ ordinary.request_id; request_id ]
    (List.rev !accepted)
;;

let test_bad_address_is_not_a_fleet_announcement () =
  with_workspace @@ fun config ->
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let saved_requests () =
    Workspace.get_all_messages_raw config ~since_seq:0
    |> List.map (fun (m : Masc_domain.message) -> m.request_id)
  in
  let before = saved_requests () in
  List.iter (fun content ->
    check bool "malformed address rejected before deferred admission" true
      (Result.is_error (Workspace_broadcast.validate_deferred_fleet_content content));
    match Workspace.broadcast config ~audience:Workspace_broadcast.Fleet_conversation
            ~from_agent:"external-agent" ~content with
    | Error (Workspace_broadcast.Broadcast_policy_rejected _) -> ()
    | Error error -> fail (Workspace.broadcast_error_to_string error)
    | Ok _ -> fail "an unusable address was published")
    [ "@@code-reviewer"; "@alpha,@beta"; "@@all @@unknown"; "@alpha/path"
    ; "@@리뷰어 확인 부탁해요"; "@@all리뷰어"; "@alpha @@all/" ];
  check (list string) "a malformed address prevents publication" before (saved_requests ());
  check bool "an explicit fleet selector cannot override the host's audience" true
    (Result.is_error (Workspace_broadcast.validate_deferred_fleet_content "@@all @alpha"));
  check bool "quoted addresses do not change deferred admission" true
    (Result.is_ok (Workspace_broadcast.validate_deferred_fleet_content "report on `@alpha`"));
  List.iter (fun keeper_name ->
    check int "rejected before projection" 0
      (List.length (Keeper_chat_store.load_all ~base_dir:config.base_path ~keeper_name)))
    [ "alpha"; "beta" ]
;;

let test_producer_address_ignores_body () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "beta" [ "alpha" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let request_id = "wmsg-" ^ String.make 32 'b' in
  let send () =
    Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent:"external-agent" ~content:"artifact comment: @beta @@all" |> committed
  in
  let first = send () in
  let retry = send () in
  check int "one committed row" first.seq retry.seq;
  let base_path = config.Workspace.base_path in
  check int "producer target only" 1
    (count_delivery_rows ~base_path ~keeper_name:"alpha" ~request_id);
  check int "neither alias ownership nor quoted names can redirect a producer" 0
    (count_delivery_rows ~base_path ~keeper_name:"beta" ~request_id);
  let module Scope = Keeper_world_observation_message_scope in
  let messages = Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name:"alpha" in
  check (list string) "the selected Keeper can read the request via its configured targets"
    [ first.content ]
    (Scope.pending_messages_of_messages ~targets:[ "review" ] messages
     |> List.map (fun (m : Scope.pending_message) -> m.content))
;;

let expect_recipient_conflict = function
  | Error (Workspace_broadcast.Broadcast_policy_rejected _) -> ()
  | Error ((Broadcast_dependency_unavailable _ | Broadcast_not_persisted _) as error) ->
    fail (Workspace.broadcast_error_to_string error)
  | Ok _ -> fail "a request id changed recipient or addressing mode"
;;

let test_exact_keeper_recovery_does_not_follow_an_alias () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "beta" [ "alpha" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let from_agent = "external-agent" and content = "@alpha please review" in
  let exact request_id =
    Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config ~from_agent ~content
  and ordinary request_id =
    Workspace_broadcast.broadcast_once ~request_id config ~from_agent ~content
  in
  let request_id = "wmsg-" ^ String.make 32 'c' in
  let initial = interrupt_workspace_commit (fun () -> exact request_id |> committed) in
  check bool "outbox owns the interrupted delivery" true
    (initial.mention_delivery = Workspace_broadcast.Deferred Workspace_broadcast.Workspace_status_unavailable);
  expect_recipient_conflict (ordinary request_id);
  (match Workspace_broadcast.reconcile_pending_mentions config with
   | Error detail -> fail detail
   | Ok report -> check int "one recovered exact target" 1 report.accepted);
  let rows request_id keeper_name =
    count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id
  in
  check (list int) "recovery keeps the producer's identity" [ 1; 0 ]
    (List.map (rows request_id) [ "alpha"; "beta" ]);
  expect_recipient_conflict (ordinary request_id);
  let lookup recipient =
    Workspace_broadcast.find_broadcast ~recipient ~request_id config ~from_agent ~content
  in
  (match lookup recipient with
   | Ok (Some receipt) -> check int "receipt keeps the original sequence" initial.seq receipt.seq
   | Ok None -> fail "the recovered receipt is missing"
   | Error error -> fail (Workspace.broadcast_error_to_string error));
  expect_recipient_conflict (lookup (Keeper_id.Keeper_name.of_string "beta" |> Result.get_ok));
  let ordinary_id = "wmsg-" ^ String.make 32 'd' in
  let _ = ordinary ordinary_id |> committed in
  expect_recipient_conflict (exact ordinary_id);
  check (list int) "a text mention still goes to the alias owner" [ 0; 1 ]
    (List.map (rows ordinary_id) [ "alpha"; "beta" ])
;;

(* Write a row that has an authoritative mention and receipt, but predates
   the routing field. Do not use the current message encoder for this input. *)
let seed_unrecorded_route ?sender_origin config ~request_id ~from_agent ~content ~state =
  let seq = Workspace_state.next_seq config in
  let path =
    match state with
    | Masc_domain.Mention_pending ->
      Filename.concat
        (Filename.concat (Workspace_utils.masc_dir config) Workspace_broadcast.mention_outbox_dirname)
        (request_id ^ ".json")
    | Mention_passive | Mention_accepted | Mention_rejected ->
      Filename.concat (Workspace_utils.messages_dir config)
        (Printf.sprintf "%09d_%s_%s%s" seq (Workspace_utils.safe_filename from_agent)
           request_id Workspace_utils.committed_message_suffix)
  in
  let origin = Option.to_list (Option.map (fun sender -> "sender_origin", `String sender) sender_origin) in
  Workspace_utils.write_json config path
    (`Assoc
       (origin @ [ "request_id", `String request_id; "seq", `Int seq; "from", `String from_agent
       ; "type", `String "broadcast"; "mention", `String "alpha"; "content", `String content
       ; "mention_delivery", Masc_domain.message_mention_delivery_to_yojson state
       ; "timestamp", `String (Masc_domain.now_iso ())
       ]));
  seq
;;

let seed_intake config ~keeper_name ~surface ~request_id ~content =
  let request = Keeper_chat_delivery_identity.Request_id.of_string request_id |> Result.get_ok in
  match Keeper_chat_store.append_user_message_once
          ~base_dir:config.Workspace.base_path ~keeper_name ~surface ~content
          ~external_message_id:request_id
          ~delivery_key:(Keeper_chat_delivery_identity.Workspace_message request) () with
  | Ok (Appended _) -> ()
  | Ok (Already_present _) -> fail "duplicate intake fixture"
  | Error detail -> fail detail
;;

let test_unrecorded_terminal_receipt () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "beta" [ "alpha" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let from_agent = "external-agent" and content = "artifact comment: @alpha" in
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  List.iter (fun (digit, state, expected) ->
    let request_id = "wmsg-" ^ String.make 32 digit in
    let seq = seed_unrecorded_route config ~request_id ~from_agent ~content ~state in
    let accepted = state = Masc_domain.Mention_accepted in
    if accepted then seed_intake config ~keeper_name:"alpha" ~surface:Surface_ref.Agent
        ~request_id ~content;
    let lookup recipient =
      Workspace_broadcast.find_broadcast ~recipient ~request_id config ~from_agent ~content
    in
    (match lookup recipient with
     | Ok (Some receipt) ->
       check bool "stored result is readable" true (receipt.mention_delivery = expected);
       check bool "unrecorded is distinct from ordinary" true
         (receipt.routing = Masc_domain.Routing_unrecorded)
     | Ok None -> fail "missing receipt"
     | Error e -> fail (Workspace.broadcast_error_to_string e));
    expect_recipient_conflict (lookup (Keeper_id.Keeper_name.of_string "beta" |> Result.get_ok));
    let retry = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
        ~from_agent ~content |> committed in
    check int "same committed request" seq retry.seq;
    check bool "retry keeps the historical verdict" true (retry.mention_delivery = expected);
    check bool "no change to the stored route" true
      (retry.routing = Masc_domain.Routing_unrecorded);
    List.iter (fun keeper_name ->
      let base_path = config.Workspace.base_path in
      check int "a completed receipt never becomes a new delivery"
        (if accepted && String.equal keeper_name "alpha" then 1 else 0)
        (count_delivery_rows ~base_path ~keeper_name ~request_id);
      check int "no new queue entry" 0 (List.length (queued_workspace_messages ~base_path ~keeper_name)))
      [ "alpha"; "beta" ])
    [ 'a', Masc_domain.Mention_accepted, Workspace_broadcast.Already_accepted
    ; 'b', Masc_domain.Mention_rejected, Workspace_broadcast.Rejected Workspace_broadcast.Invalid_request
    ]
;;

let test_unconfirmed_terminal_receipt () =
  with_workspace @@ fun config ->
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let from_agent = "external-agent" and content = "artifact comment: @alpha" in
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let expect_unconfirmed = function
    | Error (Workspace_broadcast.Broadcast_dependency_unavailable _) -> ()
    | Error ((Broadcast_policy_rejected _ | Broadcast_not_persisted _) as e) ->
      fail (Workspace.broadcast_error_to_string e)
    | Ok _ -> fail "a different Keeper's direct receipt was credited to alpha"
  in
  List.iter (fun (digit, copy) ->
    let request_id = "wmsg-" ^ String.make 32 digit in
    ignore (seed_unrecorded_route config ~request_id ~from_agent ~content
              ~state:Masc_domain.Mention_accepted);
    seed_intake config ~keeper_name:"beta" ~surface:Surface_ref.Agent ~request_id ~content;
    if copy then seed_intake config ~keeper_name:"alpha" ~surface:Surface_ref.Broadcast
        ~request_id ~content;
    expect_unconfirmed (Workspace_broadcast.find_broadcast ~recipient ~request_id config ~from_agent ~content);
    expect_unconfirmed (Workspace_broadcast.broadcast_once_to_keeper ~recipient ~request_id config
                          ~from_agent ~content);
    let base_path = config.Workspace.base_path in
    check int "unverified terminal receipt never triggers a new intake" (if copy then 1 else 0)
      (count_delivery_rows ~base_path ~keeper_name:"alpha" ~request_id);
    check int "the copy does not wake alpha" 0
      (List.length (queued_workspace_messages ~base_path ~keeper_name:"alpha")))
    [ 'c', false; 'd', true ]
;;

let test_unrecorded_pending_recipient ~alias_owner ~recover_first () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  if alias_owner then configure_mention_targets config "beta" [ "alpha" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let request_id = "wmsg-" ^ String.make 32 'e' in
  let from_agent = "external-agent" and content = "artifact comment: @beta @@all" in
  let seq = seed_unrecorded_route config ~request_id ~from_agent ~content
      ~state:Masc_domain.Mention_pending in
  let retry name =
    let recipient = Keeper_id.Keeper_name.of_string name |> Result.get_ok in
    Workspace_broadcast.broadcast_once_to_keeper ~recipient ~request_id config ~from_agent ~content
  in
  let reconcile () =
    match Workspace_broadcast.reconcile_pending_mentions config with
    | Ok report -> report
    | Error detail -> fail detail
  in
  let ordinary () = Workspace_broadcast.broadcast_once ~request_id config ~from_agent ~content in
  expect_recipient_conflict (ordinary ());
  if recover_first then (
    check int "recovery cannot guess the route" 1 (reconcile ()).deferred;
    expect_recipient_conflict (ordinary ()));
  expect_recipient_conflict (retry "beta");
  let receipt = retry "alpha" |> committed in
  check int "retry preserves the pending sequence" seq receipt.seq;
  expect_recipient_conflict (ordinary ());
  if not recover_first then
    check int "outbox remembers the selected recipient" 1 (reconcile ()).accepted;
  let rows keeper_name =
    count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id
  in
  check (list int) "only the original Keeper receives a row" [ 1; 0 ]
    (List.map rows [ "alpha"; "beta" ])
;;

let test_pending_route_orders_exact_retries () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "beta" [ "alpha" ];
  configure_mention_targets config "gamma" [ "alpha" ];
  with_broadcast_handler config [ "alpha"; "beta"; "gamma" ] @@ fun () ->
  let earlier = broadcast config "@alpha ambiguous alias" in
  let open Workspace_broadcast in
  check bool "the first address has two owners" true
    (earlier.mention_delivery = Deferred Ambiguous_alias);
  let from_agent = "external-agent" and content = "artifact comment: @alpha" in
  let first = "wmsg-" ^ String.make 32 '1' and second = "wmsg-" ^ String.make 32 '2' in
  ignore (seed_unrecorded_route config ~request_id:first ~from_agent ~content
            ~state:Masc_domain.Mention_pending);
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let exact request_id = broadcast_once_to_keeper ~recipient ~request_id config ~from_agent ~content
      |> committed in
  check bool "a pending address could be an exact predecessor" true
    ((exact second).mention_delivery = Deferred Predecessor_pending);
  let ordinary = broadcast_once ~request_id:first config ~from_agent ~content |> committed in
  check bool "ordinary retry cannot bind a pending route" true
    (ordinary.routing = Masc_domain.Routing_unrecorded);
  check bool "a matching exact retry can pass the ambiguous alias" true
    ((exact first).mention_delivery = Accepted);
  let report = reconcile_pending_mentions config |> Result.get_ok in
  check int "the second exact request can now recover" 1 report.accepted;
  check int "the address with two owners still waits" 1 report.deferred;
  let rows = Keeper_chat_store.load_all ~base_dir:config.Workspace.base_path ~keeper_name:"alpha" in
  check (list string) "the two exact requests were accepted in order" [ first; second ]
    (List.filter_map (fun (m : Keeper_chat_store.chat_message) -> m.external_message_id) rows)
;;

let test_recorded_origin_does_not_hold_exact_recipient () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  configure_mention_targets config "beta" [ "alpha" ];
  configure_mention_targets config "gamma" [ "alpha" ];
  with_broadcast_handler config [ "alpha"; "beta"; "gamma" ] @@ fun () ->
  let from_agent = "external-agent" and content = "@alpha request" in
  let seed digit =
    let request_id = "wmsg-" ^ String.make 32 digit in
    ignore (seed_unrecorded_route ~sender_origin:"external_request" config
              ~request_id ~from_agent ~content ~state:Masc_domain.Mention_pending);
    request_id
  in
  let first = seed '1' in
  let second = seed '2' in
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let exact request_id = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent ~content in
  let selected = exact ("wmsg-" ^ String.make 32 '3') |> committed in
  check bool "neither ambiguous address blocks the selected Keeper" true
    (selected.mention_delivery = Workspace_broadcast.Accepted);
  List.iter (fun id -> expect_recipient_conflict (exact id)) [ first; second ];
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "both text addresses still wait" 2 report.deferred
;;

let speaker_of_row ~base_path ~keeper_name ~request_id =
  match delivery_message ~base_path ~keeper_name ~request_id with
  | None -> fail "delivery row was not persisted"
  | Some message ->
    (match message.speaker with
     | None -> fail "delivery row carries no speaker"
     | Some speaker -> speaker)
;;

(* A broadcast from a registered Keeper reaches the other
   Keepers as that Keeper, with its id, not as an anonymous external author. *)
let test_fleet_projection_from_a_keeper_is_keeper_speech () =
  with_workspace @@ fun config ->
  let request_id = "wmsg-00fleet0000000006" in
  List.iter (persist_meta config) [ "beta"; "alpha" ];
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () -> [ "beta", "beta"; "alpha", "alpha" ])
    { (fleet_delivery ~request_id ~from_agent:"beta" ~content:"task-209 is mine")
      with sender_origin = Some Masc_domain.Keeper_runtime
    };
  let speaker =
    speaker_of_row ~base_path:config.base_path ~keeper_name:"alpha" ~request_id
  in
  check (option string) "keeper speaker id" (Some "beta") speaker.speaker_id;
  check bool "keeper authority" true
    (speaker.speaker_authority = Keeper_chat_store.Keeper)
;;

(* An author the registry does not hold stays external, even when its name
   has the same shape as a Keeper id. *)
let test_fleet_projection_from_an_unregistered_author_is_external () =
  with_workspace @@ fun config ->
  let request_id = "wmsg-00fleet0000000007" in
  List.iter (persist_meta config) [ "alpha" ];
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () -> [ "alpha", "alpha" ])
    (fleet_delivery ~request_id ~from_agent:"external-agent" ~content:"hello");
  let speaker =
    speaker_of_row ~base_path:config.base_path ~keeper_name:"alpha" ~request_id
  in
  check (option string) "external speaker id" (Some "external-agent")
    speaker.speaker_id;
  check bool "external authority" true
    (speaker.speaker_authority = Keeper_chat_store.External)
;;

let test_sender_origin_with_keeper_name ~origin ~authority ~urgency ~expected_wakeups () =
  with_workspace @@ fun config ->
  List.iter (persist_meta config) [ "beta"; "alpha" ];
  let from_agent = "beta" in
  let content = "@@all status from a credential holder" in
  let receipt =
    match
      Workspace.broadcast config ~from_agent ~content
        ~audience:Workspace_broadcast.Fleet_conversation
        ~sender_origin:origin
    with
    | Ok receipt -> receipt
    | Error error -> fail (Workspace.broadcast_error_to_string error)
  in
  let request_id = receipt.request_id in
  let reloaded =
    match Workspace_broadcast.find_broadcast ~request_id config ~from_agent ~content with
    | Ok (Some delivery) -> delivery
    | Ok None -> fail "expected a committed broadcast"
    | Error error -> fail (Workspace.broadcast_error_to_string error)
  in
  check bool "source authorization survives the durable row" true
    (reloaded.sender_origin = Some origin);
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () -> [ "beta", "beta"; "alpha", "alpha" ])
    reloaded;
  List.iter (fun keeper_name ->
    let speaker = speaker_of_row ~base_path:config.base_path ~keeper_name ~request_id in
    check (option string) "credential name retained" (Some from_agent) speaker.speaker_id;
    check bool "name collision does not manufacture Keeper speech" true
      (speaker.speaker_authority = authority)) [ "beta"; "alpha" ];
  let mention_request = "wmsg-00fleet0000000109" in
  let wakeups = ref [] in
  ignore
    (Broadcast_wakeup.deliver_broadcast_mention
       ~config ~base_path:config.base_path ~is_running:(fun _ -> true)
       ~is_registered_keeper:(String.equal from_agent)
       ~wakeup:(fun keeper -> wakeups := keeper :: !wakeups)
       { (delivery ~target:"alpha" ~request_id:mention_request ~seq:42 ~content:"@alpha hello")
         with from_agent; sender_origin = reloaded.sender_origin
       });
  let speaker =
    speaker_of_row ~base_path:config.base_path ~keeper_name:"alpha" ~request_id:mention_request
  in
  check bool "mention transcript also uses committed origin" true
    (speaker.speaker_authority = authority);
  check (list string) "mention wake matches the sender authority" expected_wakeups !wakeups;
  match queued_workspace_messages ~base_path:config.base_path ~keeper_name:"alpha" with
  | [ (_, observed, _) ] ->
    check bool "queued mention has the expected urgency" true (observed = urgency)
  | queued -> failf "expected one queued mention, got %d" (List.length queued)
;;

let localhost_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "invalid localhost test authority"
;;

let post_http_broadcast ~router ~headers content =
  Server_request_authority.with_current (localhost_authority ()) (fun () ->
    let body = Yojson.Safe.to_string (`Assoc ["message", `String content]) in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
      |> String.concat ""
    in
    let request =
      Printf.sprintf
        "POST /api/v1/broadcast HTTP/1.1\r\nHost: localhost:8935\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
        extra_headers (String.length body) body
    in
    let connection = Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length request) request in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let response = Buffer.create 512 in
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string response (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total + iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    match Astring.String.cut ~sep:"\r\n\r\n" (Buffer.contents response) with
    | Some (head, body) when String.starts_with ~prefix:"HTTP/1.1 200 " head ->
      Yojson.Safe.from_string body
    | Some (head, _) -> failf "unexpected broadcast response: %s" head
    | None -> fail "the broadcast produced no HTTP receipt")
;;

let test_http_broadcast_records_external_sender () =
  with_workspace_env @@ fun env config ->
  Eio.Switch.run @@ fun sw ->
  Mirage_crypto_rng_unix.use_default ();
  Masc_test_rbac_fixture.with_fixture ~base_path:config.base_path @@ fun fx ->
  let from_agent = Masc_test_rbac_fixture.worker_actor fx in
  List.iter (persist_meta config) [from_agent; "alpha"];
  let content = "@@all status sent over HTTP" in
  let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let state = Mcp_server.For_testing.create_state ~base_path:config.base_path in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Eio.Switch.on_release sw (fun () -> Server_auth.For_testing.restore_server_state previous_state);
  Server_auth.publish_server_state state;
  let router = Server_routes_http_routes_dashboard.add_routes
    ~sw ~clock:(Eio.Stdenv.clock env) (Http_server_eio.Router.create ()) in
  let open Yojson.Safe.Util in
  let public = post_http_broadcast ~router ~headers "status sent over HTTP" in
  check bool "a plain status is recorded" true (public |> member "ok" |> to_bool);
  check bool "no automatic copies" true (public |> member "workspace_only" |> to_bool);
  let receipt = post_http_broadcast ~router ~headers content in
  check bool "explicit announcement" false (receipt |> member "workspace_only" |> to_bool);
  check bool "the real route admitted this broadcast" true (receipt |> member "ok" |> to_bool);
  check string "the authenticated sender is retained" from_agent
    (receipt |> member "from_agent" |> to_string);
  let request_id = receipt |> member "request_id" |> to_string in
  let stored =
    match Workspace_broadcast.find_broadcast ~request_id config ~from_agent ~content with
    | Ok (Some delivery) -> delivery
    | Ok None -> fail "the HTTP broadcast was not committed"
    | Error error -> fail (Workspace.broadcast_error_to_string error)
  in
  check bool "the durable origin describes the authenticated HTTP request" true
    (stored.sender_origin = Some Masc_domain.External_request);
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config ~registered_keepers:(fun () -> [from_agent, from_agent; "alpha", "alpha"])
    stored;
  let speaker = speaker_of_row ~base_path:config.base_path ~keeper_name:from_agent ~request_id in
  check bool "the matching Keeper receives the message as external speech" true
    (speaker.speaker_authority = Keeper_chat_store.External)
;;

(* The mention path records the same sender the same way. *)
let test_mention_from_a_keeper_is_keeper_speech () =
  with_workspace @@ fun config ->
  let target = "alpha" in
  let request_id = "wmsg-00fleet0000000008" in
  List.iter (persist_meta config) [ "beta"; target ];
  ignore
    (Broadcast_wakeup.deliver_broadcast_mention
       ~config
       ~base_path:config.base_path
       ~is_running:(fun _ -> true)
       ~is_registered_keeper:(String.equal "beta")
       ~wakeup:(fun _ -> ())
       { (delivery ~target ~request_id ~seq:42 ~content:"@alpha please review")
         with Workspace_broadcast.from_agent = "beta"
       });
  let speaker =
    speaker_of_row ~base_path:config.base_path ~keeper_name:target ~request_id
  in
  check (option string) "keeper speaker id" (Some "beta") speaker.speaker_id;
  check bool "keeper authority" true
    (speaker.speaker_authority = Keeper_chat_store.Keeper)
;;

(* The task FSM announces every claim/start/release through the same
   broadcast entry point. Those are a record of what the system did, not
   conversation, and projecting them would cost one full transcript
   read-and-scan per registered Keeper for 17 of every 18 messages. A
   producer that declares no audience gets none of that. *)
let test_system_record_is_not_projected () =
  with_workspace @@ fun config ->
  let request_id = "wmsg-00fleet0000000004" in
  List.iter (persist_meta config) [ "beta"; "alpha" ];
  let record =
    { (fleet_delivery
         ~request_id
         ~from_agent:("beta")
         ~content:"Claimed task-209")
      with Workspace_broadcast.audience = Workspace_broadcast.System_record
    }
  in
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () ->
       [ "beta", "beta"; "alpha", "alpha" ])
    record;
  check int "a system record reaches no conversation window" 0
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"alpha" ~request_id)
;;

(* The default is the record, so a producer added later cannot silently fan a
   machine announcement out to every Keeper. *)
let test_undeclared_broadcast_is_a_system_record () =
  with_workspace @@ fun config ->
  match
    Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Claimed task-1"
  with
  | Error _ -> fail "broadcast was not persisted"
  | Ok delivery ->
    check bool "an undeclared producer is a system record" true
      (delivery.Workspace_broadcast.audience = Workspace_broadcast.System_record)
;;

(* Author exclusion has to compare the identities the registry holds. Minting a
   [Keeper_id] does not round-trip a name of three or more hyphenated parts:
   with the minted comparison this case fails on the second assertion —
   `Expected: 0 / Received: 1` — because the author is not recognised and gets
   its own speech back. Both names exist in the reference workspace. *)
let test_hyphenated_names_do_not_collide_on_the_author () =
  with_workspace @@ fun config ->
  let author = "adm-race-cf-000" in
  let listener = "adm-race-sf-000" in
  let request_id = "wmsg-00fleet0000000005" in
  List.iter (persist_meta config) [ author; listener ];
  Broadcast_wakeup.project_workspace_message_to_fleet
    ~config
    ~registered_keepers:(fun () ->
      [ author, author
      ; listener, listener
      ])
    (fleet_delivery
       ~request_id
       ~from_agent:(author)
       ~content:"a name-shaped collision must not eat this");
  check int "the listener is not mistaken for the author" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:listener ~request_id);
  check int "the author still gets nothing back" 0
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:author ~request_id)
;;

let test_interrupted_acceptance_does_not_move_to_a_new_alias_owner () =
  with_workspace @@ fun config ->
  let listeners = ["alpha"; "beta"; "gamma"] in
  configure_mention_targets config "alpha" ["review"];
  with_broadcast_handler config listeners @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
        ~content:"@review @gamma review this" |> committed in
  (* Interrupt after actual chat admission, before the workspace can
     record the terminal result. The next process sees only pending rows. *)
  let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention
      (fun _ -> fail "uninstalled handler") in
  Workspace_broadcast.set_on_broadcast_mention (fun delivery ->
    let result = original delivery in
    check bool "the first owner accepted" true (result = Workspace_broadcast.Accepted);
    raise (Eio.Cancel.Cancelled Exit));
  Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original)
    (fun () ->
      match send () with
      | exception Eio.Cancel.Cancelled Exit -> ()
      | _ -> fail "the first admission was not interrupted");
  let rows keeper_name =
    count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id in
  check (list int) "one primary and one context copy" [1;0;1] (List.map rows listeners);
  configure_mention_targets config "alpha" ["alpha"];
  configure_mention_targets config "beta" ["review"];
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check (list int) "recovery cannot transfer an accepted alias" [1;0;1] (List.map rows listeners);
  check int "the original owner confirms its intake" 1 report.already_accepted;
  let receipt = send () in
  check bool "the producer can retry" true (receipt.mention_delivery = Already_accepted);
  check (list int) "the retry cannot transfer it either" [1;0;1] (List.map rows listeners)
;;

let delivery_memory disk =
  let backend = Backend.Memory.create () in
  let config = { disk with Workspace_utils.backend = Workspace_utils.Memory backend } in
  List.iter (fun path ->
      let key = Workspace_utils.key_of_path config path |> Option.get in
      let raw = In_channel.with_open_bin path In_channel.input_all in
      Backend.Memory.set backend key raw |> Result.get_ok)
    [Workspace_utils.state_path disk; Workspace_utils.backlog_path disk];
  config

let marker_file config request_id =
  Filename.concat
    (Filename.concat (Workspace_utils.masc_dir config) Workspace_broadcast.mention_outbox_dirname)
    (request_id ^ ".json")

let receipt_file config request_id =
  let dir = Workspace_utils.messages_dir config in
  let suffix = request_id ^ Workspace_utils.committed_message_suffix in
  let name = Sys.readdir dir |> Array.to_list
      |> List.find (fun name -> Filename.check_suffix name suffix) in
  Filename.concat dir name

let with_intake_transform transform f =
  let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention
      (fun _ -> fail "uninstalled handler") in
  Workspace_broadcast.set_on_broadcast_mention (fun delivery ->
      let result = original delivery in
      transform result);
  Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original) f

let test_replaced_owner_survives_terminal_cleanup ~marker () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" [ "review" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let path () = if marker then marker_file config request_id else receipt_file config request_id in
  let replace result =
    let fields = Workspace_utils.read_json config (path ()) |> Yojson.Safe.Util.to_assoc in
    Workspace_utils.write_json config (path ())
      (`Assoc (("resolved_primary_keeper", `String "beta") ::
             List.remove_assoc "resolved_primary_keeper" fields));
    result in
  let receipt = with_intake_transform replace
      (fun () -> Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
           ~content:"@review original" |> committed) in
  check int "the original Keeper received it" 1
    (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"alpha" ~request_id);
  check bool "a changed owner cannot receive the terminal result" true
    (receipt.mention_delivery = Deferred Workspace_status_unavailable);
  let check_new () =
    check bool "changed owner survives settlement" true (Sys.file_exists (path ()));
    check string "replacement owner" "beta"
      (Workspace_utils.read_json config (path ()) |> Yojson.Safe.Util.member "resolved_primary_keeper"
        |> Yojson.Safe.Util.to_string)
  in
  check_new ();
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "one-sided ownership cannot authorize a new intake" 1 report.deferred;
  check_new ();
  check int "no transfer" 0
    (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"beta" ~request_id)
;;

let test_terminal_mirror_failure ~retry_memory () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  configure_mention_targets config "alpha" [ "review" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let marker = marker_file disk request_id in
  let restore = ref (fun () -> ()) in
  let refuse result =
    let path = receipt_file disk request_id in
    let saved = path ^ ".held" in
    Unix.rename path saved;
    Unix.mkdir path 0o700;
    restore := (fun () -> Unix.rmdir path; Unix.rename saved path);
    result in
  Fun.protect ~finally:(fun () -> !restore ()) (fun () ->
      with_intake_transform refuse (fun () ->
        ignore (Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
                  ~content:"@review hold until settled" |> committed));
      check bool "a failed terminal mirror cannot retire the marker" true (Sys.file_exists marker);
      ignore (Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok);
      check bool "repeated failure keeps the recovery path" true (Sys.file_exists marker));
  if retry_memory then ignore (Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok);
  configure_mention_targets disk "alpha" [ "alpha" ];
  configure_mention_targets disk "beta" [ "review" ];
  with_broadcast_handler disk [ "alpha"; "beta" ] @@ fun () ->
  ignore (Workspace_broadcast.reconcile_pending_mentions disk |> Result.get_ok);
  let stored = Workspace_utils.read_json disk (receipt_file disk request_id)
      |> Masc_domain.message_of_yojson |> Result.get_ok in
  check bool "disk has the accepted receipt" true (stored.mention_delivery = Mention_accepted);
  check bool "the matching marker can now retire" false (Sys.file_exists marker);
  let rows keeper_name =
    count_delivery_rows ~base_path:disk.Workspace.base_path ~keeper_name ~request_id in
  check (list int) "only the first Keeper accepted" [ 1; 0 ] (List.map rows [ "alpha"; "beta" ])
;;

let test_pending_replacement_survives_notification () =
  with_workspace @@ fun config ->
  with_broadcast_handler config [ "alpha" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let path = marker_file config request_id in
  let replace config ~request_id ~mention_delivery =
    if mention_delivery = Masc_domain.Mention_accepted then
      Workspace_utils.write_json config (receipt_file config request_id)
        (Workspace_utils.read_json config path) in
  let observer = Workspace_hooks.on_workspace_message_mutation_fn in
  let previous = Atomic.exchange observer replace in
  Fun.protect ~finally:(fun () -> Atomic.set observer previous)
    (fun () -> ignore (Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
          ~content:"@alpha interrupted notification" |> committed));
  check bool "a pending replacement still needs the marker" true (Sys.file_exists path);
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "the same Keeper can repair it" 1 report.already_accepted;
  check bool "the repaired row is terminal" false (Sys.file_exists path)
;;

let test_divergent_receipt_mirror ~during_recovery () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  with_broadcast_handler config [ "alpha" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
      ~content:"@alpha preserve other evidence" |> committed in
  let other = "different local obligation" in
  let damage () = write_file (receipt_file disk request_id) other in
  if during_recovery then (
    let previous = Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun _ -> Workspace_broadcast.Deferred Handler_unavailable) in
    Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention previous)
      (fun () -> ignore (send ()));
    let path = receipt_file disk request_id in
    let key = Workspace_utils.key_of_path config path |> Option.get in
    Workspace_utils.backend_delete config ~key |> Result.get_ok |> ignore;
    damage ();
    let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
    check int "a divergent mirror blocks reconstruction" 1 report.corrupt_rows)
  else
    ignore (with_intake_transform (fun result -> damage (); result) send);
  check string "no overwrite of a divergent receipt" other
    (In_channel.with_open_bin (receipt_file disk request_id) In_channel.input_all);
  check bool "the recovery path is retained" true
    (Sys.file_exists (marker_file disk request_id))
;;

let test_assigned_retry_preserves_current_mirrors () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  configure_mention_targets config "alpha" [ "review" ];
  with_broadcast_handler config [ "alpha" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
      ~content:"@review retry" |> committed in
  with_intake_transform (fun _ -> Workspace_broadcast.Deferred Handler_unavailable) (fun () ->
    ignore (send ());
    let files = [marker_file disk request_id; receipt_file disk request_id] in
    let held = List.map (fun path -> Unix.openfile path [Unix.O_RDONLY] 0) files in
    Fun.protect ~finally:(fun () -> List.iter Unix.close held) (fun () ->
      ignore (send ());
      List.iter2 (fun fd path ->
        check int "an unchanged obligation retains its file" (Unix.fstat fd).st_ino (Unix.stat path).st_ino)
        held files))
;;

let test_reconstruct_an_assigned_memory_receipt () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  configure_mention_targets config "alpha" [ "review" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
      ~content:"@review recover the assigned request" |> committed in
  let receipt = with_intake_transform (fun _ -> Workspace_broadcast.Deferred Handler_unavailable) send in
  let key = Workspace_utils.key_of_path config (receipt_file disk request_id) |> Option.get in
  Workspace_utils.backend_delete config ~key |> Result.get_ok |> ignore;
  configure_mention_targets config "alpha" [ "alpha" ];
  configure_mention_targets config "beta" [ "review" ];
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "the matching assigned mirror is usable" 0 report.corrupt_rows;
  check int "recovery confirms the previous intake" 1 report.already_accepted;
  check int "the receipt retains its sequence" receipt.seq (send ()).seq;
  let rows keeper_name =
    count_delivery_rows ~base_path:disk.Workspace.base_path ~keeper_name ~request_id in
  check (list int) "no transfer on reconstruction" [1; 0] (List.map rows ["alpha"; "beta"])
;;

let test_empty_memory_cannot_republish_a_disk_request ~terminal () =
  with_workspace @@ fun disk ->
  let listeners = [ "alpha"; "beta" ] in
  configure_mention_targets disk "alpha" [ "review" ];
  with_broadcast_handler disk listeners @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send config = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
      ~content:"@review do not switch" in
  let first () = send disk |> committed in
  if terminal then ignore (first ())
  else (
    match with_intake_transform (fun _ -> raise (Eio.Cancel.Cancelled Exit)) first with
    | exception Eio.Cancel.Cancelled Exit -> ()
    | _ -> fail "expected interruption before settlement");
  let path = receipt_file disk request_id in
  let read () = In_channel.with_open_bin path In_channel.input_all in
  let before = read () in
  let config = delivery_memory disk in
  configure_mention_targets config "alpha" [ "alpha" ];
  configure_mention_targets config "beta" [ "review" ];
  (* Restore the disk session's handler before resuming its work. *)
  let result = with_broadcast_handler config listeners (fun () -> send config) in
  let rows keeper_name =
    count_delivery_rows ~base_path:disk.Workspace.base_path ~keeper_name ~request_id in
  check (list int) "a new backend cannot take over an existing request" [1; 0]
    (List.map rows listeners);
  (match result with
   | Error (Workspace_broadcast.Broadcast_dependency_unavailable _) -> ()
   | _ -> fail "the selected store must report the competing disk claim");
  check string "the existing receipt survives" before (read ());
  check int "no new publication" 0 (List.length (Workspace.get_all_messages_raw config ~since_seq:0));
  if not terminal then (
    let report = Workspace_broadcast.reconcile_pending_mentions disk |> Result.get_ok in
    check int "the original backend retains its obligation" 1 report.already_accepted)
;;

let test_assignment_mirror_failure () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  let backend = match config.Workspace_utils.backend with
    | Memory backend -> backend | FileSystem _ -> fail "expected memory fixture" in
  configure_mention_targets config "alpha" [ "review" ];
  with_broadcast_handler config [ "alpha"; "beta" ] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
        ~content:"@review pending mirror" |> committed in
  let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention
      (fun _ -> fail "uninstalled handler") in
  let directory = Filename.concat (Workspace_utils.masc_dir config)
      Workspace_broadcast.mention_outbox_dirname in
  let path = Filename.concat directory (request_id ^ ".json") in
  let saved = path ^ ".saved" in
  Workspace_broadcast.set_on_broadcast_mention (fun delivery ->
    (* Keep an unassigned local mirror while preventing atomic replacement.
       The Memory key remains available for the next attempt. *)
    Unix.rename path saved;
    Unix.mkdir path 0o700;
    Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename saved path)
      (fun () -> original delivery));
  Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original)
    (fun () ->
      for attempt = 1 to 2 do
        if attempt = 2 then (
          (* Reopen the window between committing the Memory key and the
             failed disk replacement, even on a filesystem that rejected
             the first write before its Memory commit. *)
          let fields = Workspace_utils.read_json config path |> Yojson.Safe.Util.to_assoc in
          let payload = `Assoc (("resolved_primary_keeper", `String "alpha") ::
              List.remove_assoc "resolved_primary_keeper" fields) in
          let key = Workspace_utils.key_of_path config path |> Option.get in
          Backend.Memory.set backend key (Yojson.Safe.to_string payload) |> Result.get_ok);
        let pending = send () in
        check int "cannot append while the local marker still allows transfer" 0
          (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"alpha" ~request_id);
        check bool "a failed assignment mirror remains retryable" true
          (pending.mention_delivery = Deferred Workspace_status_unavailable)
      done);
  Workspace_broadcast.set_on_broadcast_mention (fun delivery ->
    let result = original delivery in
    check bool "the repaired Memory intake succeeds" true (result = Workspace_broadcast.Accepted);
    raise (Eio.Cancel.Cancelled Exit));
  Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original)
    (fun () ->
      match send () with
      | exception Eio.Cancel.Cancelled Exit -> ()
      | _ -> fail "expected an interruption before recording the status");
  configure_mention_targets disk "alpha" [ "alpha" ];
  configure_mention_targets disk "beta" [ "review" ];
  with_broadcast_handler disk [ "alpha"; "beta" ] @@ fun () ->
  let report = Workspace_broadcast.reconcile_pending_mentions disk |> Result.get_ok in
  check int "FileSystem confirms the previous intake" 1 report.already_accepted;
  let rows keeper_name =
    count_delivery_rows ~base_path:disk.Workspace.base_path ~keeper_name ~request_id in
  check (list int) "the mirror cannot give an accepted request to the new alias owner"
    [ 1; 0 ] (List.map rows [ "alpha"; "beta" ])
;;

let test_exact_retry_preserves_assignment ~from () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" ["alpha"];
  with_broadcast_handler config ["alpha"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let from_agent = "sender" and content = "@alpha held work" in
  let seq = seed_unrecorded_route config ~request_id ~from_agent ~content ~state:Masc_domain.Mention_pending in
  let recover () = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  let initial = with_intake_transform (fun _ -> Workspace_broadcast.Deferred Handler_unavailable) recover in
  check int "keep this admission pending" 1 initial.deferred;
  let assigned path =
    Workspace_utils.read_json config path |> Yojson.Safe.Util.member "resolved_primary_keeper" in
  check bool "the original owner is recorded" true
    (assigned (receipt_file config request_id) = `String "alpha");
  let marker = marker_file config request_id and receipt = receipt_file config request_id in
  let extension = "external_metadata", `Assoc ["delivered", `Bool false] in
  let retain path project =
    let fields = Workspace_utils.read_json config path |> Yojson.Safe.Util.to_assoc in
    Workspace_utils.write_json config path (`Assoc (extension :: project fields)) in
  retain marker Fun.id;
  (match from with
   | `Marker_only -> Sys.remove receipt
   | `Interrupted -> retain receipt (List.remove_assoc "resolved_primary_keeper")
   | `Both -> retain receipt Fun.id);
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let retry () = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent ~content |> committed in
  let result = retry () in
  check int "retry retains the sequence" seq result.seq;
  if from = `Marker_only then (
    check bool "the outbox retains a bound Keeper" true
      (assigned (marker_file config request_id) = `String "alpha");
    check int "reconstruct the same intake" 1 (recover ()).already_accepted)
  else check bool "an already admitted request can settle" true
      (result.mention_delivery = Already_accepted);
  check bool "unrelated envelope data is preserved" true
    (Workspace_utils.read_json config receipt |> Yojson.Safe.Util.member (fst extension) = snd extension);
  check bool "terminal row keeps the owner" true
    (assigned (receipt_file config request_id) = `String "alpha");
  check bool "no stale predecessor" false (Sys.file_exists (marker_file config request_id));
  check int "one direct intake" 1
    (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"alpha" ~request_id)
;;

let test_unrecorded_route_survives_receipt_loss ~marker () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" ["review"];
  with_broadcast_handler config ["alpha"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let content = "artifact comment: @beta" and from_agent = "sender" in
  let seq = seed_unrecorded_route config ~request_id ~from_agent ~content
      ~state:Masc_domain.Mention_pending in
  let recover () = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "the old pair is pending without a chosen owner" 1 (recover ()).deferred;
  let receipt = receipt_file config request_id and path = marker_file config request_id in
  if marker <> `Present then Sys.remove path;
  if marker = `Conflicting then (
    let fields = Workspace_utils.read_json config receipt |> Yojson.Safe.Util.to_assoc in
    Workspace_utils.write_json config receipt (`Assoc (("resolved_primary_keeper", `String "beta") :: fields)));
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let retry () = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent ~content in
  if marker = `Conflicting then (
    check bool "no transfer on an exact retry" true (Result.is_error (retry ()));
    check bool "no new outbox for a disputed target" false (Sys.file_exists path))
  else (
    let first = with_intake_transform (fun _ -> Workspace_broadcast.Deferred Handler_unavailable)
        retry |> committed in
    check int "same legacy request" seq first.seq;
    check int "alpha already accepted" 1
      (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"alpha" ~request_id);
    Sys.remove receipt;
    Keeper_meta_store.remove_snapshot config ~name:"alpha" |> Result.get_ok;
    Sys.remove (keeper_toml_path config "alpha");
    check int "the surviving marker identifies the original intake" 1 (recover ()).already_accepted;
    let settled = Workspace_utils.read_json config receipt |> Masc_domain.message_of_yojson |> Result.get_ok in
    check bool "recovered route and receipt" true
      (settled.routing = Exact_keeper && settled.mention_delivery = Mention_accepted))
;;

let with_only_route_key config ~request_id ~keep f =
  let marker = marker_file config request_id and receipt = receipt_file config request_id in
  let key path = Workspace_utils.key_of_path config path |> Option.get in
  let remove, surviving = match keep with
    | `Marker -> receipt, marker
    | `Receipt -> marker, receipt in
  Workspace_utils.backend_delete config ~key:(key remove) |> Result.get_ok |> ignore;
  f ~missing:remove ~surviving ~marker ~receipt
;;

let test_split_memory_route ~keep ~local () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  configure_mention_targets config "alpha" ["review"];
  with_broadcast_handler config ["alpha"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let from_agent = "sender" and content = "artifact comment: @beta" in
  let seq = seed_unrecorded_route config ~request_id ~from_agent ~content
      ~state:Masc_domain.Mention_pending in
  let recover () = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "a legacy pair needs the producer" 1 (recover ()).deferred;
  with_only_route_key config ~request_id ~keep @@ fun ~missing ~surviving ~marker ~receipt ->
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let retry () = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent ~content in
  let observed path = Workspace_utils.read_json disk path |> Yojson.Safe.Util.to_assoc in
  let publish path fields = Workspace_utils.write_json disk path (`Assoc fields) in
  let row_count () = count_delivery_rows ~base_path:config.Workspace.base_path
      ~keeper_name:"alpha" ~request_id in
  (match local with
   | `Legacy -> ()
   | `Advanced | `Recovered | `Advanced_extension ->
       let row = Workspace_utils.read_json disk receipt |> Masc_domain.message_of_yojson |> Result.get_ok in
       let routing = Masc_domain.message_to_yojson {row with routing = Exact_keeper}
          |> Yojson.Safe.Util.member "routing" in
       let extra = if local = `Advanced_extension then ["other", `Bool true] else [] in
       publish receipt (extra @ (("routing", routing) :: List.remove_assoc "routing" (observed receipt)))
   | `Interrupted ->
       let row = Workspace_utils.read_json config surviving |> Masc_domain.message_of_yojson |> Result.get_ok in
       let routing = Masc_domain.message_to_yojson {row with routing = Exact_keeper}
         |> Yojson.Safe.Util.member "routing" in
       let bound = `Assoc (("routing", routing) :: List.remove_assoc "routing" (observed surviving)) in
       let key = Workspace_utils.key_of_path config surviving |> Option.get in
       Workspace_utils.backend_set config ~key ~value:(Workspace_utils.encode_json_pretty bound :> string)
       |> Result.get_ok
   | `Extension -> publish missing (("independent_extension", `Int 0) :: observed missing)
   | `Terminal ->
       publish missing (("mention_delivery", Masc_domain.message_mention_delivery_to_yojson Mention_accepted)
           :: List.remove_assoc "mention_delivery" (observed missing))
   | `Duplicate ->
       let other = Filename.concat (Workspace_utils.messages_dir config)
           (Printf.sprintf "%09d_other_%s%s" (seq+1) request_id Workspace_utils.committed_message_suffix) in
       publish other (observed receipt));
  let documents () =
    let contents path = In_channel.with_open_bin path In_channel.input_all in
    contents marker, contents receipt, Workspace_utils.read_json config surviving in
  let before = documents () in
  let result = if local = `Recovered then None else Some (retry ()) in
  match local with
  | `Legacy | `Interrupted | `Advanced | `Recovered ->
      Option.iter (fun result -> check int "same sequence" seq (committed result : Workspace_broadcast.broadcast_delivery).seq) result;
      ignore (recover ());
      let committed = Workspace_utils.read_json disk receipt |> Masc_domain.message_of_yojson |> Result.get_ok in
      check bool "exact disk receipt" true
        (committed.routing = Exact_keeper && committed.mention_delivery = Mention_accepted);
      check int "one direct intake" 1 (row_count ());
      check bool "the matching disk marker is retired" false (Sys.file_exists marker)
  | `Extension | `Terminal | `Duplicate | `Advanced_extension ->
      ignore (recover ());
      check int "a competing disk claim forbids intake" 0 (row_count ());
      check bool "keep both stores unchanged on a conflict" true (before = documents ())
;;

let test_interrupted_route_mirror ~row () =
  with_workspace @@ fun disk ->
  let config = delivery_memory disk in
  let backend = match config.Workspace_utils.backend with
    | Memory backend -> backend | FileSystem _ -> fail "expected memory fixture" in
  with_broadcast_handler config ["alpha"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let from_agent = "sender" and content = "@alpha route mirror" in
  ignore (seed_unrecorded_route config ~request_id ~from_agent ~content ~state:Masc_domain.Mention_pending);
  let recover () = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  let deferred _ = Workspace_broadcast.Deferred Workspace_broadcast.Handler_unavailable in
  let path =
    match row with
    | `Marker -> marker_file config request_id
    | `Assigned ->
        ignore (with_intake_transform deferred recover);
        receipt_file config request_id
    | `Unassigned | `Other_envelope ->
        let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention deferred in
        Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original)
          (fun () -> ignore (recover ()));
        receipt_file config request_id in
  (* Reopen the actual gap between writing the Memory key and replacing
     its filesystem mirror. An unrelated local extension must survive. *)
  let previous = Workspace_utils.read_json config path in
  let message = Masc_domain.message_of_yojson previous |> Result.get_ok in
  let route = Masc_domain.message_to_yojson {message with routing = Exact_keeper}
      |> Yojson.Safe.Util.member "routing" in
  let fields = List.remove_assoc "routing" (Yojson.Safe.Util.to_assoc previous) in
  let key = Workspace_utils.key_of_path config path |> Option.get in
  Backend.Memory.set backend key (Workspace_utils.encode_json_pretty (`Assoc (("routing", route) :: fields)) :> string)
  |> Result.get_ok;
  if row = `Other_envelope then
    Workspace_utils.write_json disk path (`Assoc (("another_claim", `Bool true) :: fields));
  let outcome = recover () in
  let rows () = count_delivery_rows ~base_path:config.Workspace.base_path
      ~keeper_name:"alpha" ~request_id in
  if row = `Other_envelope then (
    check int "a conflicting mirror forbids chat intake" 0 (rows ());
    check bool "the unrelated extension survives" true
      (Workspace_utils.read_json disk path |> Yojson.Safe.Util.member "another_claim" = `Bool true))
  else (
    check int "route commit can finish after a failed mirror" 1
        (outcome.accepted + outcome.already_accepted);
    check int "one published user" 1 (rows ());
    let installed = Workspace_utils.read_json disk (receipt_file disk request_id)
        |> Masc_domain.message_of_yojson |> Result.get_ok in
    check bool "a disk retry sees the same terminal exact row" true
      (installed.routing = Exact_keeper && installed.mention_delivery = Mention_accepted);
    check bool "the local marker is retired" false (Sys.file_exists (marker_file disk request_id)))
;;

let test_exact_retry_refuses_another_owner () =
  with_workspace @@ fun config ->
  with_broadcast_handler config ["alpha"; "beta"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let from_agent = "sender" and content = "@alpha held work" in
  ignore (seed_unrecorded_route config ~request_id ~from_agent ~content ~state:Masc_domain.Mention_pending);
  let path = marker_file config request_id in
  let fields = Workspace_utils.read_json config path |> Yojson.Safe.Util.to_assoc in
  let original = `Assoc (("resolved_primary_keeper", `String "beta") :: fields) in
  Workspace_utils.write_json config path original;
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let retry () = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent ~content in
  let refuse () =
    (match retry () with
     | Error (Broadcast_dependency_unavailable _) -> ()
     | Error error -> fail (Workspace.broadcast_error_to_string error)
     | Ok _ -> fail "a retry reassigned an earlier request");
    check bool "leave the outbox unchanged" true (Workspace_utils.read_json config path = original)
  in
  refuse ();
  let file = Filename.concat (Workspace_utils.messages_dir config)
      (Printf.sprintf "%09d_%s_%s%s" (Yojson.Safe.Util.member "seq" original |> Yojson.Safe.Util.to_int)
         from_agent request_id Workspace_utils.committed_message_suffix) in
  Workspace_utils.write_json config file original;
  refuse ();
  check bool "no route written on a conflict" true (Workspace_utils.read_json config file = original);
  List.iter (fun keeper_name -> check int "no attempted intake" 0
    (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id)) ["alpha";"beta"]
;;

let test_removed_assignee_does_not_block_the_next_address ~accepted () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" ["review"];
  with_broadcast_handler config ["alpha"; "beta"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let from_agent = "sender" and content = "@review original" in
  let first () = Workspace_broadcast.broadcast_once ~request_id config ~from_agent ~content |> committed in
  let deferred _ = Workspace_broadcast.Deferred Workspace_broadcast.Handler_unavailable in
  if accepted then ignore (with_intake_transform deferred first)
  else (
    let prior = Workspace_broadcast.For_testing.replace_on_broadcast_mention (fun delivery ->
      (match Workspace_mention_intake.pending config delivery with
       | Ok (Unassigned assign) ->
           assign (Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok) |> Result.get_ok
       | _ -> fail "expected a new assignment");
      deferred ()) in
    Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention prior)
      (fun () -> ignore (first ())));
  Keeper_meta_store.remove_snapshot config ~name:"alpha" |> Result.get_ok;
  Sys.remove (keeper_toml_path config "alpha");
  configure_mention_targets config "beta" ["review"];
  with_broadcast_handler config ["beta"] @@ fun () ->
  let next = Workspace_broadcast.broadcast_once ~request_id:Workspace_request_id.(create () |> to_string)
      config ~from_agent ~content:"@review next" |> committed in
  check bool "a new request reaches the new owner" true (next.mention_delivery = Accepted);
  let rows id keeper_name =
    count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id:id in
  check (list int) "never transfer the earlier request" [Bool.to_int accepted; 0]
    (List.map (rows request_id) ["alpha"; "beta"]);
  check int "one new intake" 1 (rows next.request_id "beta");
  let previous = Workspace_broadcast.find_broadcast ~request_id config ~from_agent ~content
      |> Result.get_ok |> Option.get in
  (match accepted, previous.mention_delivery with
   | true, Already_accepted | false, Rejected _ -> ()
   | _ -> fail "the first result must agree with direct intake");
  check bool "the predecessor no longer needs a marker" false
    (Sys.file_exists (marker_file config request_id))
;;

let test_recover_missing_assigned_marker () =
  with_workspace @@ fun config ->
  configure_mention_targets config "alpha" ["review"];
  with_broadcast_handler config ["alpha"; "beta"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once ~request_id config ~from_agent:"sender"
      ~content:"@review restore" |> committed in
  let first = with_intake_transform (fun _ -> Workspace_broadcast.Deferred Handler_unavailable) send in
  Sys.remove (marker_file config request_id);
  configure_mention_targets config "alpha" ["alpha"];
  configure_mention_targets config "beta" ["review"];
  let result = send () in
  check bool "a recorded owner can finish a missing-marker retry" true
    (result.mention_delivery = Already_accepted);
  check int "no new sequence" first.seq result.seq;
  let rows keeper_name =
    count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name ~request_id in
  check (list int) "only the recorded owner accepted" [1; 0] (List.map rows ["alpha"; "beta"])
;;

let test_pending_without_marker ~exact () =
  with_workspace @@ fun config ->
  with_broadcast_handler config ["alpha"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let from_agent = "sender" and content = "@alpha approved build" in
  let recipient = Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok in
  let send () =
    if exact then Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
        ~from_agent ~content
    else Workspace_broadcast.broadcast_once ~request_id config ~from_agent ~content in
  let prior = Workspace_broadcast.For_testing.replace_on_broadcast_mention
      (fun _ -> Workspace_broadcast.Deferred Handler_unavailable) in
  let first = Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention prior)
      (fun () -> send () |> committed) in
  Sys.remove (marker_file config request_id);
  if exact then (
    let retry = send () |> committed in
    check int "use the existing exact receipt" first.seq retry.seq;
    check bool "replay with a known destination" true (retry.mention_delivery = Accepted))
  else (
    match send () with
    | Error (Broadcast_dependency_unavailable _) -> ()
    | _ -> fail "an alias with no surviving assignment is indeterminate");
  check int "no speculative intake" (Bool.to_int exact)
    (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"alpha" ~request_id);
  check bool "no stale marker" false (Sys.file_exists (marker_file config request_id))
;;

let test_removed_exact_destination ~intake () =
  with_workspace @@ fun config ->
  with_broadcast_handler config ["alpha"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let keeper_name = "alpha" and base_dir = config.Workspace.base_path in
  let from_agent = "sender" and content = "scheduled" in
  let recipient = Keeper_id.Keeper_name.of_string keeper_name |> Result.get_ok in
  let send () = Workspace_broadcast.broadcast_once_to_keeper ~request_id ~recipient config
      ~from_agent ~content |> committed in
  ignore (interrupt_workspace_commit send);
  Keeper_meta_store.remove_snapshot config ~name:keeper_name |> Result.get_ok;
  Sys.remove (keeper_toml_path config keeper_name);
  (match intake with
   | `Direct -> seed_intake config ~keeper_name ~surface:Surface_ref.Agent ~request_id ~content
   | `Context -> seed_intake config ~keeper_name ~surface:Surface_ref.Broadcast ~request_id ~content
   | `Unreadable -> Fs_compat.mkdir_p (Keeper_chat_store.chat_path ~base_dir ~keeper_name));
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  let received = intake = `Direct in
  check int "only direct intake counts" (Bool.to_int received) report.already_accepted;
  check int "an uncertain intake remains pending" (Bool.to_int (not received)) report.deferred;
  check bool "keep evidence until confirmed" (not received)
    (Sys.file_exists (marker_file config request_id))
;;

let test_pending_owner_evidence () =
  with_workspace @@ fun config ->
  let listeners = [ "alpha"; "beta" ] in
  configure_mention_targets config "beta" [ "review" ];
  with_broadcast_handler config listeners @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
      ~content:"@review held work" |> committed in
  let first = interrupt_workspace_commit send in
  let path = Filename.concat
      (Filename.concat (Workspace_utils.masc_dir config) Workspace_broadcast.mention_outbox_dirname)
      (request_id ^ ".json") in
  let old = Workspace_utils.read_json config path |> Yojson.Safe.Util.to_assoc in
  let rows name = count_delivery_rows ~base_path:config.Workspace.base_path
      ~keeper_name:name ~request_id in
  let set owner =
    Workspace_utils.write_json config path (`Assoc (("resolved_primary_keeper", owner) :: old)) in
  let recover () = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  persist_meta config "absent";
  write_file (Keeper_types_profile.keeper_meta_path config "absent") "{invalid snapshot";
  List.iter (fun owner ->
    set owner;
    let report = recover () in
    check int "damaged or unavailable owner keeps the work pending" 1
      (report.corrupt_rows + report.deferred);
    check (list int) "a fresh alias cannot take over" [ 0; 0 ] (List.map rows listeners))
    [ `Int 9; `String ""; `String "absent" ];
  set (`String "alpha");
  check int "changing a valid assignment on only one side cannot transfer it" 1 (recover ()).deferred;
  check (list int) "a conflicting repair still cannot deliver" [ 0; 0 ] (List.map rows listeners);
  set (`String "absent");
  persist_meta config "absent";
  check int "restore the original owner before any chat append" 1 (recover ()).accepted;
  check (list int) "only the recorded owner receives input" [ 0; 0; 1 ]
    (List.map rows (listeners @ ["absent"]));
  check int "the producer retries the same message" first.seq (send ()).seq
;;

let test_removed_assignment_does_not_block_later_alias_deliveries () =
  with_workspace @@ fun config ->
  configure_mention_targets config "beta" ["review"];
  with_broadcast_handler config ["beta"] @@ fun () ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let handler (delivery : Workspace_broadcast.broadcast_delivery) =
    let assign = match Workspace_mention_intake.pending config delivery with
      | Ok (Unassigned assign) -> assign
      | Ok (Assigned _) | Error _ -> fail "new mention must permit assignment" in
    assign (Keeper_id.Keeper_name.of_string "absent" |> Result.get_ok) |> Result.get_ok;
    Workspace_broadcast.Deferred Intake_store_unavailable in
  let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention handler in
  Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original)
    (fun () ->
      let receipt = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
          ~content:"@review held work" |> committed in
      check bool "old assignment was left pending" true
        (receipt.mention_delivery = Deferred Intake_store_unavailable));
  let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
  check int "missing assigned Keeper is terminal" 1 report.rejected;
  check int "old work does not transfer to the current alias owner" 0
    (count_delivery_rows ~base_path:config.Workspace.base_path ~keeper_name:"beta" ~request_id);
  let next = broadcast config "@review new work" in
  check bool "current alias can accept later work" true
    (next.mention_delivery = Accepted)
;;

let test_changed_marker_during_resolution () =
  with_workspace @@ fun config ->
  let request_id = Workspace_request_id.(create () |> to_string) in
  let handler (delivery : Workspace_broadcast.broadcast_delivery) =
    let assign = match Workspace_mention_intake.pending config delivery with
      | Ok (Unassigned assign) -> assign
      | Ok (Assigned _) | Error _ -> fail "new mention must permit assignment" in
    let path = Filename.concat
        (Filename.concat (Workspace_utils.masc_dir config) Workspace_broadcast.mention_outbox_dirname)
        (request_id ^ ".json") in
    let replacement = `Assoc [ "replacement", `Bool true ] in
    Workspace_utils.write_json config path replacement;
    check bool "cannot bind over a replacement" true
      (Result.is_error (assign (Keeper_id.Keeper_name.of_string "alpha" |> Result.get_ok)));
    check bool "the replacement survives" true (Workspace_utils.read_json config path = replacement);
    Workspace_broadcast.Deferred Workspace_status_unavailable in
  let original = Workspace_broadcast.For_testing.replace_on_broadcast_mention handler in
  Fun.protect ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention original)
    (fun () ->
       let receipt = Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
           ~content:"@review still pending" |> committed in
       check bool "unable to commit before append" true
         (receipt.mention_delivery = Deferred Workspace_status_unavailable))
;;

let test_rejected_primary_stays_rejected_after_registration () =
  with_workspace @@ fun config ->
  with_broadcast_handler config [ "beta" ] @@ fun () ->
  let base_path = config.Workspace.base_path in
  let request_id = Workspace_request_id.(create () |> to_string) in
  let send () =
    Workspace_broadcast.broadcast_once config ~request_id ~from_agent:"sender"
      ~content:"@alpha @beta please review" |> committed in
  let receipt = send () in
  check bool "primary was unregistered" true
    (receipt.mention_delivery = Workspace_broadcast.Rejected Target_not_configured);
  persist_meta config "alpha";
  let replay = send () in
  check bool "the stored rejection is final" true
    (replay.mention_delivery = Workspace_broadcast.Rejected Invalid_request);
  check int "no late admission to alpha" 0
    (count_delivery_rows ~base_path ~keeper_name:"alpha" ~request_id);
  check int "one copy for the context recipient" 1
    (count_delivery_rows ~base_path ~keeper_name:"beta" ~request_id)
;;

let test_unknown_mention_does_not_widen () =
  with_workspace @@ fun config ->
  let listeners = [ "alpha"; "beta" ] in
  with_broadcast_handler config listeners @@ fun () ->
  let receipt = broadcast config "@리뷰어 확인 부탁해요" in
  check bool "no Keeper answers to the name" true
    (receipt.mention_delivery
     = Workspace_broadcast.Rejected Workspace_broadcast.Target_not_configured);
  check (list string) "a valid but unregistered alias remains in the workspace log"
    [ receipt.request_id ]
    (Workspace.get_all_messages_raw config ~since_seq:(receipt.seq - 1)
     |> List.map (fun (m : Masc_domain.message) -> m.request_id));
  List.iter (fun keeper_name ->
    check int "rejection cannot create an ambient copy" 0
      (count_delivery_rows ~base_path:config.base_path ~keeper_name ~request_id:receipt.request_id))
    listeners;
  let mixed = broadcast config "@missing @beta please review" in
  check int "another valid address still gets context" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"beta" ~request_id:mixed.request_id);
  check int "only valid addresses get context" 0
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"alpha" ~request_id:mixed.request_id)
;;

let test_external_public_notice_and_replay () =
  with_workspace @@ fun config ->
  let listeners = [ "alpha"; "beta"; "external-agent" ] in
  let base_path = config.Workspace.base_path in
  with_broadcast_handler config listeners @@ fun () ->
  List.iter (fun content ->
    let receipt = broadcast config content in
    let request_id = receipt.request_id in
    check bool "the public log is the only destination" true receipt.workspace_only;
    check bool "no mention receipt" true (receipt.mention_delivery = Workspace_broadcast.Passive);
    let retry = Workspace_broadcast.broadcast_once ~request_id config
        ~from_agent:receipt.from_agent ~content |> committed in
    check int "the retry reuses the public row" receipt.seq retry.seq;
    check bool "a retry cannot turn the record into an announcement" true retry.workspace_only;
    let registered_keepers () = fail "no registry traversal for a public record" in
    Broadcast_wakeup.project_workspace_message_to_fleet ~config ~registered_keepers retry;
    check bool "a deferred copy cannot expand the audience" true
      (Result.is_error (Broadcast_wakeup.append_workspace_message_to_recipient
        ~base_path ~sender_authority:Lane_addon_broadcast_delivery.External_sender
        retry ~keeper_name:"beta"));
    let rows = Workspace.get_all_messages_raw config ~since_seq:(receipt.seq - 1) in
    check (list (triple string string bool)) "one persisted public notice"
      [ request_id, content, true ]
      (List.map (fun (m : Masc_domain.message) -> m.request_id, m.content, m.workspace_only) rows);
    List.iter (fun keeper_name ->
      check int "no transcript copy" 0 (count_delivery_rows ~base_path ~keeper_name ~request_id);
      check int "no pending work" 0
        (List.length (queued_workspace_messages ~base_path ~keeper_name))) listeners)
    [ "maintenance window"; "try `@beta`"; "example `@@all`"; "owner@example.org" ]
;;

let test_explicit_fleet_and_plain_announcement () =
  with_workspace @@ fun config ->
  let listeners = [ "alpha"; "beta"; "all" ] in
  with_broadcast_handler config listeners @@ fun () ->
  let check_announcement receipt =
    check bool "announcement permits context" false receipt.Workspace_broadcast.workspace_only;
    check (option string) "no directed wake" None receipt.mention;
    List.iter (fun keeper_name ->
      let base_path = config.Workspace.base_path in
      check int "announcement reaches the fleet" 1
        (count_delivery_rows ~base_path ~keeper_name ~request_id:receipt.request_id);
      let row = delivery_message ~base_path ~keeper_name ~request_id:receipt.request_id in
      check bool "announcement never stamps a mention" true
        (Option.fold ~none:false ~some:(fun (m : Keeper_chat_store.chat_message) ->
           m.mentions = []) row);
      check int "announcement has no pending queue entry" 0
        (List.length (queued_workspace_messages ~base_path ~keeper_name)))
      listeners
  in
  check_announcement (broadcast config "@@all maintenance window");
  check_announcement (broadcast config "@@ALL announcement from @alpha");
  List.iter (fun sender_origin ->
    Workspace.broadcast ~audience:Workspace_broadcast.Fleet_conversation
      ~sender_origin config ~from_agent:"publisher" ~content:"maintenance window"
    |> committed |> check_announcement)
    [ Masc_domain.Keeper_runtime; Masc_domain.Authenticated_operator ];
  let receipt = broadcast config "@all specifically you" in
  check int "single @all names the Keeper only" 0
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"beta" ~request_id:receipt.request_id);
  check int "Keeper named all gets the mention" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"all" ~request_id:receipt.request_id)
;;

let test_workspace_message_mutation_invalidates_workspace_and_health () =
  with_workspace_env @@ fun env config ->
  Eio.Switch.run @@ fun sw ->
  let state = Mcp_server.For_testing.create_state ~base_path:config.base_path in
  let unrelated_projection = ref 0 in
  let full_health_invalidations = ref 0 in
  let read key counter =
    Dashboard_cache.get_or_compute key ~ttl:120.0 (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      incr counter;
      `Int !counter))
  in
  let recent ~posted_only =
    let payload = Dashboard_workspace.payload ~config ~posted_only ~limit:1 ~ttl:120.0 () in
    Yojson.Safe.from_string payload.raw_json
    |> Yojson.Safe.Util.member "messages"
    |> Yojson.Safe.Util.to_list
    |> List.map (fun row -> Yojson.Safe.Util.(row |> member "request_id" |> to_string))
  in
  ignore (read "unrelated:message-mutation" unrelated_projection);
  let previous = Atomic.get Workspace_hooks.on_workspace_message_mutation_fn in
  let received = Eio.Stream.create 8 in
  let scope = Mcp_server.workspace_scope state in
  Server_observation_input.subscribe ~sw ~base_path:config.base_path
    ~observer_instance_id:(Server_observer_scope.instance_id scope) (fun input ->
      match input with
      | Server_observation_input.Workspace_messages _ -> Eio.Stream.add received input
      | _ -> ());
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.on_workspace_message_mutation_fn previous;
      Dashboard_cache.invalidate_all ())
    (fun () ->
      Broadcast_wakeup.install_workspace_message_mutation_invalidation
        ~state ~sw ~mono_clock:(Eio.Stdenv.mono_clock env)
        ~invalidate_full_health_snapshot:(fun () ->
          incr full_health_invalidations)
        ();
      (Atomic.get Workspace_hooks.on_workspace_message_mutation_fn)
        config
        ~request_id:"wmsg-00health00000001"
        ~mention_delivery:Masc_domain.Mention_accepted;
      ignore (read "unrelated:message-mutation" unrelated_projection);
      check int "unrelated projection preserved" 1 !unrelated_projection;
      check int "full health invalidated once" 1 !full_health_invalidations;
      ignore (Eio.Stream.take received);
      check (list string) "full log starts empty" [] (recent ~posted_only:false);
      check (list string) "post view starts empty" [] (recent ~posted_only:true);
      let content = "Original committed system-record observation" in
      let delivery = match Workspace.broadcast ~audience:Workspace_broadcast.System_record
          config ~from_agent:"source-writer" ~content with
        | Ok delivery -> delivery
        | Error _ -> fail "the original workspace message did not commit" in
      check bool "actual durable broadcast reaches its direct consumer" true
        (Eio.Stream.take received = Server_observation_input.Workspace_messages {
          request_id = delivery.request_id; mention_delivery = Masc_domain.Mention_passive });
      (match Workspace.find_broadcast ~request_id:delivery.request_id config
          ~from_agent:"source-writer" ~content with
       | Ok (Some stored) -> check string "hint retains the exact committed message"
           delivery.request_id stored.request_id
       | Ok None | Error _ -> fail "hint had no matching original message");
      check (list string) "commit replaces the cached full log" [delivery.request_id]
        (recent ~posted_only:false);
      check (list string) "system record stays out of posts" [] (recent ~posted_only:true);
      let posted =
        Workspace.broadcast ~audience:Workspace_broadcast.Fleet_conversation
          ~sender_origin:Masc_domain.External_request config ~from_agent:"source-writer" ~content
        |> Result.get_ok
      in
      check (list string) "post replaces the cached post view" [posted.request_id]
        (recent ~posted_only:true);
      check (list string) "the same commit also replaces the full log" [posted.request_id]
        (recent ~posted_only:false))
;;

let test_durable_fleet_recipient_projection_is_idempotent () =
  with_workspace @@ fun config ->
  persist_meta config "beta";
  let request_id="wmsg-" ^ String.make 32 'c' in
  let message=fleet_delivery ~request_id ~from_agent:"external-operator"
    ~content:"Retained artifact marker; reading remains separately observed" in
  let append ()=Broadcast_wakeup.append_workspace_message_to_recipient
    ~base_path:config.base_path ~sender_authority:Masc.Lane_addon_broadcast_delivery.External_sender message ~keeper_name:"beta" in
  check bool "actual durable recipient append succeeds" true (Result.is_ok (append ()));
  check bool "same workspace message retry is accepted idempotently" true (Result.is_ok (append ()));
  check int "repeated recipient attempt stores one transcript row" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"beta" ~request_id);
  List.iter (fun keeper_name ->
    check bool "invalid recipient does not become accepted" true
      (Result.is_error (Broadcast_wakeup.append_workspace_message_to_recipient
        ~base_path:config.base_path ~sender_authority:Masc.Lane_addon_broadcast_delivery.External_sender
        message ~keeper_name));
    check int "invalid recipient gets no transcript row" 0
      (count_delivery_rows ~base_path:config.base_path ~keeper_name ~request_id))
    ["../outside"; ""; "bad/name"];
  persist_meta config "edgar.a.poe";
  check bool "dotted Keeper recipient remains valid" true
    (Result.is_ok (Broadcast_wakeup.append_workspace_message_to_recipient
      ~base_path:config.base_path ~sender_authority:Masc.Lane_addon_broadcast_delivery.External_sender
      message ~keeper_name:"edgar.a.poe"))
;;

let test_deferred_keeper_identity_matches_ordinary_projection () =
  with_workspace @@ fun config ->
  List.iter (persist_meta config) ["alpha";"beta"];
  let sender="BeTa" in
  let ordinary_id="wmsg-" ^ String.make 32 'd' in
  let deferred_id="wmsg-" ^ String.make 32 'e' in
  let make request_id=fleet_delivery ~request_id ~from_agent:sender ~content:"same Keeper identity" in
  Broadcast_wakeup.project_workspace_message_to_fleet ~config
    ~registered_keepers:(fun () -> [sender,sender;"alpha","alpha"]) (make ordinary_id);
  let append ()=Broadcast_wakeup.append_workspace_message_to_recipient
    ~base_path:config.base_path ~sender_authority:Masc.Lane_addon_broadcast_delivery.Keeper_sender
    (make deferred_id) ~keeper_name:"alpha" in
  check bool "mixed-case deferred Keeper append succeeds" true (Result.is_ok (append ()));
  check bool "same deferred Keeper projection remains idempotent" true (Result.is_ok (append ()));
  let speaker request_id=speaker_of_row ~base_path:config.base_path ~keeper_name:"alpha" ~request_id in
  let ordinary=speaker ordinary_id and deferred=speaker deferred_id in
  check (option string) "ordinary canonical Keeper id" (Some "beta") ordinary.speaker_id;
  check (option string) "deferred shares ordinary canonical Keeper id" ordinary.speaker_id deferred.speaker_id;
  check (option string) "deferred shares ordinary canonical Keeper name" ordinary.speaker_name deferred.speaker_name;
  check bool "retained authority remains Keeper" true
    (deferred.speaker_authority=Keeper_chat_store.Keeper);
  check int "canonical retry stores one recipient row" 1
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"alpha" ~request_id:deferred_id);
  let external_id="wmsg-" ^ String.make 32 'f' in
  check bool "retained external authority is accepted" true
    (Result.is_ok (Broadcast_wakeup.append_workspace_message_to_recipient
      ~base_path:config.base_path ~sender_authority:Masc.Lane_addon_broadcast_delivery.External_sender
      (make external_id) ~keeper_name:"alpha"));
  let external_speaker=speaker external_id in
  check (option string) "external id remains its opaque original spelling" (Some sender) external_speaker.speaker_id;
  check bool "external is not promoted by Keeper-shaped identity" true
    (external_speaker.speaker_authority=Keeper_chat_store.External);
  let invalid_id="wmsg-" ^ String.make 32 'a' in
  check bool "invalid admitted Keeper identity refuses projection" true
    (Result.is_error (Broadcast_wakeup.append_workspace_message_to_recipient
      ~base_path:config.base_path ~sender_authority:Masc.Lane_addon_broadcast_delivery.Keeper_sender
      (fleet_delivery ~request_id:invalid_id ~from_agent:"   " ~content:"invalid sender")
      ~keeper_name:"alpha"));
  check int "invalid Keeper identity writes no transcript row" 0
    (count_delivery_rows ~base_path:config.base_path ~keeper_name:"alpha" ~request_id:invalid_id)
;;

let () =
  run
    "broadcast_wakeup_policy"
    [
      ( "mention_policy"
      , [
          test_case "explicit mention wakes target" `Quick test_mention_wakes_target
        ; test_case "no mention is passive" `Quick test_none_is_passive
        ; test_case "blank mention is passive" `Quick test_blank_is_passive
        ; test_case "delivery appends once before wake" `Quick
            test_delivery_appends_once_before_wake
        ; test_case "stopped Keeper persists without wake" `Quick
            test_stopped_keeper_persists_without_wake
        ; test_case "configured mention alias resolves and stamps feed target" `Quick
            test_configured_mention_alias_resolves_and_stamps_feed_target
        ; test_case "canonical delivery stamps configured feed target" `Quick
            test_canonical_delivery_stamps_configured_feed_target
        ; test_case "delivery enqueues a linear queue entry" `Quick
            test_delivery_enqueues_linear_queue_entry
        ; test_case "stopped Keeper keeps the queue entry" `Quick
            test_stopped_keeper_keeps_queue_entry
        ; test_case "own name left out of the targets is not an address" `Quick
            test_own_name_left_out_of_the_targets_is_not_an_address
        ; test_case "indexed retry after exact ack does not wake" `Quick
            test_indexed_retry_after_ack
        ; test_case "indexed retry keeps answers before ack" `Quick
            test_indexed_retry_with_historical_answer
        ; test_case "indexed retry finds pending duplicate IDs after ack" `Quick
            test_indexed_retry_with_duplicate_ids
        ; test_case "indexed retry with missing ack remains pending" `Quick
            test_indexed_retry_with_missing_ack
        ; test_case "indexed retry defers an unreadable accepted row" `Quick
            test_indexed_retry_with_unreadable_row
        ; test_case "indexed retry cannot wake from a context copy" `Quick
            test_indexed_retry_with_broadcast_copy
        ; test_case "indexed retry queues stopped Keeper without waking" `Quick
            test_indexed_retry_for_stopped_keeper
        ] )
    ; ( "fleet_projection"
      , [
          test_case "durable single-recipient retry retains one transcript row" `Quick
            test_durable_fleet_recipient_projection_is_idempotent
        ; test_case "broadcast reaches other Keepers' windows" `Quick
            test_fleet_projection_reaches_other_keepers
        ; test_case "fleet projection adds no queue entry" `Quick
            test_fleet_projection_adds_no_queue_entry
        ; test_case "Broadcast retry recovers interrupted fleet projection" `Quick
            test_broadcast_retry_recovers_interrupted_fleet_projection
        ; test_case "active retry survives cancelled partial fanout" `Quick
            test_active_retry_survives_cancelled_partial_fanout
        ; test_case "primary refusal wakes a precommit Broadcast retry" `Quick
            test_primary_refusal_wakes_precommit_retry
        ; test_case "cancelled primary wakes a precommit Broadcast retry" `Quick
            test_cancelled_primary_wakes_precommit_retry
        ; test_case "deferred primary refusal wakes a precommit Broadcast retry" `Quick
            test_deferred_primary_refusal_wakes_precommit_retry
        ; test_case "deferred cancelled primary wakes a precommit Broadcast retry" `Quick
            test_deferred_cancelled_primary_wakes_precommit_retry
        ; test_case "addressed retry waits for commit through the outbox" `Quick
            (test_retry_between_outbox_and_message ~refuse:false)
        ; test_case "addressed retry sees refusal after the outbox" `Quick
            (test_retry_between_outbox_and_message ~refuse:true)
        ; test_case "addressed broadcast and retry reach only the alias owner" `Quick
            test_addressed_broadcast_and_retry
        ; test_case "multiple addresses narrow the context copies" `Quick
            test_multiple_addresses_keep_only_named_context
        ; test_case "Korean aliases reach only the named Keepers" `Quick
            test_korean_broadcast_aliases
        ; test_case "reconciliation preserves named context recipients" `Quick
            test_deferred_addresses_survive_reconciliation
        ; test_case "an ambiguous alias does not hold the exact Keeper" `Quick
            (test_ambiguous_alias_does_not_hold_exact_keeper ~interrupt:false)
        ; test_case "recovery can pass an ambiguous alias for an exact Keeper" `Quick
            (test_ambiguous_alias_does_not_hold_exact_keeper ~interrupt:true)
        ; test_case "a pending retry respects its earlier recipient" `Quick
            test_retry_respects_known_predecessor
        ; test_case "malformed addresses do not open a fleet announcement" `Quick
            test_bad_address_is_not_a_fleet_announcement
        ; test_case "producer recipient wins over text and selectors" `Quick
            test_producer_address_ignores_body
        ; test_case "producer identity survives outbox recovery and request retries" `Quick
            test_exact_keeper_recovery_does_not_follow_an_alias
        ; test_case "existing receipt survives a retry without redispatch" `Quick
            test_unrecorded_terminal_receipt
        ; test_case "accepted status needs a direct intake, even when a copy exists" `Quick
            test_unconfirmed_terminal_receipt
        ; test_case "producer retries before pending outbox recovery" `Quick
            (test_unrecorded_pending_recipient ~alias_owner:true ~recover_first:false)
        ; test_case "producer retries after ambiguous outbox recovery" `Quick
            (test_unrecorded_pending_recipient ~alias_owner:true ~recover_first:true)
        ; test_case "a Keeper need not answer to its name for a producer retry" `Quick
            (test_unrecorded_pending_recipient ~alias_owner:false ~recover_first:true)
        ; test_case "a pending route preserves exact recipient order after an alias conflict" `Quick
            test_pending_route_orders_exact_retries
        ; test_case "recorded sender origins keep ambiguous aliases independent" `Quick
            test_recorded_origin_does_not_hold_exact_recipient
        ; test_case "deferred Keeper identity matches ordinary projection" `Quick
            test_deferred_keeper_identity_matches_ordinary_projection
        ; test_case "a Keeper's broadcast is Keeper speech" `Quick
            test_fleet_projection_from_a_keeper_is_keeper_speech
        ; test_case "an unregistered author stays external" `Quick
            test_fleet_projection_from_an_unregistered_author_is_external
        ; test_case "external credential with a Keeper name stays external" `Quick
            (test_sender_origin_with_keeper_name ~origin:Masc_domain.External_request
               ~authority:Keeper_chat_store.External ~urgency:Keeper_event_queue.Normal
               ~expected_wakeups:[])
        ; test_case "authenticated operator sharing a Keeper name stays an operator" `Quick
            (test_sender_origin_with_keeper_name ~origin:Masc_domain.Authenticated_operator
               ~authority:Keeper_chat_store.Owner ~urgency:Keeper_event_queue.Immediate
               ~expected_wakeups:[ "alpha" ])
        ; test_case "authenticated HTTP broadcast records external speech" `Quick
            test_http_broadcast_records_external_sender
        ; test_case "a Keeper's mention is Keeper speech" `Quick
            test_mention_from_a_keeper_is_keeper_speech
        ; test_case "a system record is not projected" `Quick
            test_system_record_is_not_projected
        ; test_case "an undeclared broadcast is a system record" `Quick
            test_undeclared_broadcast_is_a_system_record
        ; test_case "hyphenated names do not collide on the author" `Quick
            test_hyphenated_names_do_not_collide_on_the_author
        ; test_case "unknown mention never widens the audience" `Quick
            test_unknown_mention_does_not_widen
        ; test_case "interrupted acceptance keeps the first alias owner" `Quick
            test_interrupted_acceptance_does_not_move_to_a_new_alias_owner
        ; test_case "assigned mentions retain unavailable and damaged owners" `Quick
            test_pending_owner_evidence
        ; test_case "a removed assignment does not block later uses of the alias" `Quick
            test_removed_assignment_does_not_block_later_alias_deliveries
        ; test_case "an exact retry preserves the assigned pending receipt" `Quick
            (test_exact_retry_preserves_assignment ~from:`Both)
        ; test_case "an exact retry preserves the assigned marker" `Quick
            (test_exact_retry_preserves_assignment ~from:`Marker_only)
        ; test_case "an exact retry repairs a marker-only assignment" `Quick
            (test_exact_retry_preserves_assignment ~from:`Interrupted)
        ; test_case "exact intake survives loss of receipt and Keeper" `Quick
            (test_unrecorded_route_survives_receipt_loss ~marker:`Present)
        ; test_case "an exact retry supplies the missing legacy destination" `Quick
            (test_unrecorded_route_survives_receipt_loss ~marker:`Absent)
        ; test_case "a disputed owner cannot recreate the marker" `Quick
            (test_unrecorded_route_survives_receipt_loss ~marker:`Conflicting)
        ; test_case "resume local copy with only the marker key" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Legacy)
        ; test_case "complete interrupted local copy with only the marker key" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Interrupted)
        ; test_case "preserve a different local copy with only the marker key" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Extension)
        ; test_case "respect a terminal local copy with only the marker key" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Terminal)
        ; test_case "reject a duplicate local copy with only the marker key" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Duplicate)
        ; test_case "resume local copy with only the receipt key" `Quick
            (test_split_memory_route ~keep:`Receipt ~local:`Legacy)
        ; test_case "complete interrupted local copy with only the receipt key" `Quick
            (test_split_memory_route ~keep:`Receipt ~local:`Interrupted)
        ; test_case "preserve a different local copy with only the receipt key" `Quick
            (test_split_memory_route ~keep:`Receipt ~local:`Extension)
        ; test_case "respect a terminal local copy with only the receipt key" `Quick
            (test_split_memory_route ~keep:`Receipt ~local:`Terminal)
        ; test_case "reject a duplicate local copy with only the receipt key" `Quick
            (test_split_memory_route ~keep:`Receipt ~local:`Duplicate)
        ; test_case "reuse an exact local receipt ahead of the surviving marker" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Advanced)
        ; test_case "reconcile the exact local receipt without the original producer" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Recovered)
        ; test_case "decline an unrelated envelope with an exact local route" `Quick
            (test_split_memory_route ~keep:`Marker ~local:`Advanced_extension)
        ; test_case "finish a route mirror after admission" `Quick
            (test_interrupted_route_mirror ~row:`Assigned)
        ; test_case "finish a route mirror before admission" `Quick
            (test_interrupted_route_mirror ~row:`Unassigned)
        ; test_case "finish a route mirror for an outbox-only row" `Quick
            (test_interrupted_route_mirror ~row:`Marker)
        ; test_case "preserve a disputed local envelope before intake" `Quick
            (test_interrupted_route_mirror ~row:`Other_envelope)
        ; test_case "an exact retry cannot displace another owner" `Quick
            test_exact_retry_refuses_another_owner
        ; test_case "restore a missing marker with a known exact destination" `Quick
            (test_pending_without_marker ~exact:true)
        ; test_case "do not guess an owner from an unassigned receipt" `Quick
            (test_pending_without_marker ~exact:false)
        ; test_case "acknowledge direct intake before removal" `Quick
            (test_removed_exact_destination ~intake:`Direct)
        ; test_case "context intake before removal remains unconfirmed" `Quick
            (test_removed_exact_destination ~intake:`Context)
        ; test_case "an unreadable intake before removal stays pending" `Quick
            (test_removed_exact_destination ~intake:`Unreadable)
        ; test_case "reject an unreceived assignment after Keeper removal" `Quick
            (test_removed_assignee_does_not_block_the_next_address ~accepted:false)
        ; test_case "honour prior intake after Keeper removal" `Quick
            (test_removed_assignee_does_not_block_the_next_address ~accepted:true)
        ; test_case "recover a lost marker from the assigned receipt" `Quick
            test_recover_missing_assigned_marker
        ; test_case "a replacement owner survives terminal cleanup" `Quick
            (test_replaced_owner_survives_terminal_cleanup ~marker:true)
        ; test_case "a replacement receipt cannot inherit a previous result" `Quick
            (test_replaced_owner_survives_terminal_cleanup ~marker:false)
        ; test_case "reopen a failed terminal mirror directly on disk" `Quick
            (test_terminal_mirror_failure ~retry_memory:false)
        ; test_case "repair a terminal mirror before retiring it in memory" `Quick
            (test_terminal_mirror_failure ~retry_memory:true)
        ; test_case "a current assignment mirror needs no write" `Quick
            test_assigned_retry_preserves_current_mirrors
        ; test_case "recheck terminal state after mutation observers" `Quick
            test_pending_replacement_survives_notification
        ; test_case "preserve a divergent local receipt on settlement" `Quick
            (test_divergent_receipt_mirror ~during_recovery:false)
        ; test_case "preserve a divergent local receipt on reconstruction" `Quick
            (test_divergent_receipt_mirror ~during_recovery:true)
        ; test_case "an unassigned mirror cannot publish a transferable intake" `Quick
            test_assignment_mirror_failure
        ; test_case "reconstruct a missing assigned Memory receipt" `Quick
            test_reconstruct_an_assigned_memory_receipt
        ; test_case "a disk marker blocks republication by empty Memory" `Quick
            (test_empty_memory_cannot_republish_a_disk_request ~terminal:false)
        ; test_case "a terminal disk receipt blocks republication by empty Memory" `Quick
            (test_empty_memory_cannot_republish_a_disk_request ~terminal:true)
        ; test_case "owner assignment cannot replace a changed outbox" `Quick
            test_changed_marker_during_resolution
        ; test_case "rejection is final across registration" `Quick
            test_rejected_primary_stays_rejected_after_registration
        ; test_case "a public external notice stays out of transcripts on retry" `Quick
            test_external_public_notice_and_replay
        ; test_case "explicit fleet, Keeper and operator announcements stay ambient" `Quick
            test_explicit_fleet_and_plain_announcement
        ; test_case "message mutation invalidates workspace and health" `Quick
            test_workspace_message_mutation_invalidates_workspace_and_health
        ] )
    ]
