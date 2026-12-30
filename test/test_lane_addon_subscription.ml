open Alcotest
open Masc
module S = Lane_addon_subscription
module Store = Lane_addon_store
module T = Lane_addon_types
let ok_str = function Ok value -> value | Error error -> fail error
let ok = function Ok value -> value | Error error -> fail (S.error_to_string error)
let member = Yojson.Safe.Util.member
let append_observation store ~instance_id ~seq ~sources output =
  Store.append_observation store ~instance_id ~seq ~sources output
  |> Result.map_error Store.observation_write_error_to_string
let with_workspace f =
  let base = Filename.temp_dir "lane-subs-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f (Workspace.default_config base))
let with_wake wake = function
  | `Assoc fields -> `Assoc (("wake", `Bool wake) :: List.remove_assoc "wake" fields)
  | _ -> fail "expected subscription object"
let subscription = `Assoc ["keeper_name",`String "researcher";"run_id",`String "study";
  "installation_id",`String "documents";"output_id",`String "changes"]
let subscription_wire = with_wake false subscription
let selection = ["run_id",`String "study";"installation_id",`String "documents";"output_id",`String "changes"]
let args operation = `Assoc (("operation",`String operation)::selection)
let call config caller args =
  S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:(Lane_addon_sources.Keeper caller) ~config ~caller args
let operator_call config args = S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
  ~access:Lane_addon_sources.Operator_configuration ~config ~caller:"operator" args
let save config = operator_call config (`Assoc ["operation",`String "save";"subscriptions",`List [subscription]]) |> ok
let store config = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons")
let producer ?(installation="documents") ?(binding=`Assoc ["sources",`List []]) ?(visibility=`Assoc ["kind",`String "shared"]) ?(phase=T.phase_to_json T.Attached) store id seq = Store.save_binding store ~instance_id:id
  (`Assoc ["binding", binding; "visibility",visibility;
    "source_access",Lane_addon_sources.access_to_json Lane_addon_sources.Operator_configuration;
    "instance_id",`String id;"run_id",`String "study";"configuration",`Assoc ["id",`String installation];
    "phase",phase;"observation_seq",`Int seq;
    "package",`Assoc ["outputs",`Assoc ["changes",`Assoc ["lanes",`List [`String "changes"]]];
      "resources",`Assoc ["max_reply_bytes",`Int 8192]]]) |> ok_str
let append_rows ?(coverage=[]) store id seq rows =
  let named local = Printf.sprintf "%s/%d/%s" id seq local in
  let row (lane,title) : T.row = {id=named lane;lane_id=id ^ "/" ^ lane;
    kind=T.Event;title;observed_at=float_of_int seq;subject_id="document";
    clock=None;actor=None;fields=["raw",`String "private source body"];evidence=[];related_ids=[named "document"]} in
  append_observation store ~instance_id:id ~seq ~sources:(`List [])
    {rows=List.map row rows;coverage} |> ok_str
let append ?coverage store id seq =
  append_rows ?coverage store id seq ["changes","Source changed";"other-output","Source changed"]
let receipt result = member "receipt" result
let ack config receipt = call config "researcher"
  (`Assoc (("operation",`String "acknowledge")::("receipt",receipt)::selection))
let granted_records_stay_private () = with_workspace (fun config ->
  ignore (save config);
  let retained = store config and id = "retained-records" in
  append retained id 1;
  let read () = call config "researcher" (args "read") in
  producer retained id 1;
  let previous = receipt (read () |> ok) in
  let grant = `Assoc ["kind", `String "wiki"; "source_id", `String "notes"] in
  List.iter (fun records ->
    producer ~binding:(`Assoc ["sources", `List []; "records", records]) retained id 1;
    check bool "shared visibility cannot publish a grant to a Keeper" true (Result.is_error (read ()));
    check bool "an old receipt cannot consume a private observation" true (Result.is_error (ack config previous));
    check bool "the operator still reads the saved observation" true
      (Result.is_ok (S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~access:Lane_addon_sources.Operator_configuration ~config ~caller:"researcher" (args "read"))))
    [`List [grant]; `List []; `Null];
  producer ~binding:`Null retained id 1;
  check bool "unreadable binding has no audience" true (Result.is_error (read ()));
  producer retained id 1;
  check bool "no read or acknowledgment advanced the cursor" true (receipt (read () |> ok) = previous))

let private_producer_requires_real_owner_access () = with_workspace (fun config ->
  ignore (save config);
  let retained = store config in
  let visibility keeper = `Assoc ["kind",`String "keeper";"keeper",`String keeper] in
  producer ~visibility:(visibility "researcher") retained "private-instance" 1;
  append retained "private-instance" 1;
  let request = args "read" in
  check bool "local attribution cannot read private output" true
    (Result.is_error (S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:Lane_addon_sources.Unauthenticated ~config ~caller:"researcher" request));
  let hidden = S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:Lane_addon_sources.Unauthenticated ~config ~caller:"researcher"
    (`Assoc ["operation",`String "inspect"]) |> ok in
  check int "unverified attribution reveals no private subscription identity" 0
    (member "subscriptions" hidden |> Yojson.Safe.Util.to_list |> List.length);
  let first = call config "researcher" request |> ok in
  check int "actual owner receives complete named private output" 1
    (member "output" first |> member "rows" |> Yojson.Safe.Util.to_list |> List.length);
  producer ~visibility:(visibility "another-owner") retained "private-instance" 1;
  check bool "foreign owner cannot read retained bytes" true
    (Result.is_error (call config "researcher" request));
  check bool "foreign owner cannot acknowledge an old receipt" true
    (Result.is_error (ack config (receipt first)));
  producer ~visibility:(visibility "researcher") retained "private-instance" 1;
  check bool "denied acknowledgment preserved unread position" true
    (receipt (call config "researcher" request |> ok) = receipt first);
  producer ~visibility:(`Assoc ["kind",`String "unknown"]) retained "private-instance" 1;
  check bool "unknown durable visibility fails closed" true
    (Result.is_error (call config "researcher" request));
  Store.save_binding retained ~instance_id:"private-instance"
    (`Assoc ["instance_id",`String "private-instance";"run_id",`String "study";
      "configuration",`Assoc ["id",`String "documents"];"phase",`Assoc ["kind",`String "attached"]]) |> ok_str;
  check bool "missing durable visibility fails closed" true
    (Result.is_error (call config "researcher" request));
  producer ~visibility:(visibility "another-owner") retained "private-instance" 1;
  check bool "explicit operator authority can read retained private output" true
    (Result.is_ok (S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:Lane_addon_sources.Operator_configuration ~config ~caller:"researcher" request)))
let shared_producer_requires_subscription_owner_for_read_and_ack () = with_workspace (fun config ->
  ignore (save config);
  let retained = store config in
  producer retained "shared-instance" 1;
  append retained "shared-instance" 1;
  let read = args "read" in
  let untrusted operation = S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:Lane_addon_sources.Unauthenticated
    ~config ~caller:"researcher" operation in
  check bool "attributed name cannot read a shared subscribed source" true
    (Result.is_error (untrusted read));
  let first = call config "researcher" read |> ok in
  check int "authenticated owner reads one named shared row" 1
    (member "output" first |> member "rows" |> Yojson.Safe.Util.to_list |> List.length);
  check (option (pair string string)) "a read names the output its rows came from"
    (Some ("documents","changes"))
    (S.handle_attributed ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:(Lane_addon_sources.Keeper "researcher") ~config
      ~caller:"researcher" read |> ok |> snd);
  check bool "valid operator can read by explicit configuration authority" true
    (Result.is_ok (S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:Lane_addon_sources.Operator_configuration
      ~config ~caller:"researcher" read));
  let cursor_path = Filename.concat (Filename.concat (Store.root retained) "subscriptions")
    (Agent_core_sha256.hex (Yojson.Safe.to_string subscription) ^ ".json") in
  let acknowledge = `Assoc (("operation",`String "acknowledge")
    :: ("receipt",receipt first) :: selection) in
  check bool "attributed name cannot acknowledge the owner's shared cursor" true
    (Result.is_error (untrusted acknowledge));
  check bool "refused acknowledgment left no cursor" false (Sys.file_exists cursor_path);
  check bool "different verified Keeper cannot use the attributed owner name" true
    (Result.is_error (S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access:(Lane_addon_sources.Keeper "foreign")
      ~config ~caller:"researcher" read));
  check bool "owner's first receipt remains next after refusals" true
    (receipt (call config "researcher" read |> ok) = receipt first);
  ignore (ack config (receipt first) |> ok);
  check bool "verified owner's acknowledgment commits its cursor" true
    (Sys.file_exists cursor_path))
let keeper_save_preserves_hidden_subscriptions () = with_workspace (fun config ->
  let other = match subscription with `Assoc fields ->
    `Assoc (("keeper_name",`String "other") :: List.remove_assoc "keeper_name" fields)
    | _ -> assert false in
  ignore (operator_call config (`Assoc ["operation",`String "save";
    "subscriptions",`List [subscription;other]]) |> ok);
  let inspect caller = call config caller (`Assoc ["operation",`String "inspect"]) |> ok in
  let own = inspect "researcher" in
  check int "foreign rows remain hidden" 1 (member "subscriptions" own |> Yojson.Safe.Util.to_list |> List.length);
  let save access caller rows = S.handle ~keeper_caller:Keeper_access.Operator_keeper_turn ~access ~config ~caller (`Assoc ["operation",`String "save";
    "expected_source_revision",member "source_revision" (inspect caller);"subscriptions",`List rows]) in
  check bool "Keeper cannot submit foreign ownership" true
    (Result.is_error (save (Lane_addon_sources.Keeper "researcher") "researcher" [other]));
  check bool "unverified caller cannot replace the file" true
    (Result.is_error (save Lane_addon_sources.Unauthenticated "researcher" []));
  check bool "access/caller disagreement refuses save" true
    (Result.is_error (save (Lane_addon_sources.Keeper "other") "researcher" []));
  let edit_run run = function
    | `Assoc fields -> `Assoc (("run_id",`String run) :: List.remove_assoc "run_id" fields)
    | _ -> assert false in
  let edited = edit_run "study-edited" subscription in
  ignore (save (Lane_addon_sources.Keeper "researcher") "researcher" [edited] |> ok);
  let other_view = inspect "other" in
  check bool "A edit preserves B's filtered subscription" true
    (Yojson.Safe.sort (member "subscriptions" other_view) = Yojson.Safe.sort (`List [with_wake false other]));
  let edited_other = edit_run "study-other-edited" other in
  ignore (save (Lane_addon_sources.Keeper "other") "other" [edited_other] |> ok);
  check bool "B edit preserves A's filtered subscription" true
    (Yojson.Safe.sort (member "subscriptions" (inspect "researcher"))
     = Yojson.Safe.sort (`List [with_wake false edited]));
  ignore (save (Lane_addon_sources.Keeper "researcher") "researcher" [] |> ok);
  let all = operator_call config (`Assoc ["operation",`String "inspect"]) |> ok in
  check bool "removing own rows preserves every hidden foreign row" true
    (Yojson.Safe.sort (member "subscriptions" all) = Yojson.Safe.sort (`List [with_wake false edited_other]));
  ignore (operator_call config (`Assoc ["operation",`String "save";
    "expected_source_revision",member "source_revision" all;"subscriptions",`List []]) |> ok);
  check int "explicit operator can still replace the complete configuration" 0
    (operator_call config (`Assoc ["operation",`String "inspect"]) |> ok |> member "subscriptions"
      |> Yojson.Safe.Util.to_list |> List.length))
let hidden_and_absent_producers_have_identical_notices () = with_workspace (fun config ->
  ignore (save config);
  let notice () = call config "researcher" (`Assoc ["operation", `String "inspect"])
    |> ok |> member "reader_states" in
  let absent = notice () in
  let retained = store config in
  let visibility = `Assoc ["kind", `String "keeper"; "keeper", `String "foreign"] in
  producer ~visibility retained "private-a" 1;
  check bool "private producer is indistinguishable from absence" true (notice () = absent);
  producer ~visibility ~phase:(`Assoc ["kind", `String "invalid-private-phase"])
    retained "private-a" 1;
  check bool "private lifecycle errors do not reveal the producer" true (notice () = absent);
  producer ~visibility retained "private-b" 1;
  check bool "multiple private producers do not expose their count" true (notice () = absent))

let read_ack_and_restart () = with_workspace (fun config ->
  ignore(save config);let store=store config in producer store "instance-1" 2;
  append store "instance-1" 1;append store "instance-1" 2;
  check bool "unsubscribed Keeper receives no context" true
    (S.observe ~config ~keeper_name:"other"=Ok (`List []));
  let notice=S.observe ~config ~keeper_name:"researcher" |> ok_str in
  let expected_notice=`List [`Assoc ["subscription",subscription_wire;
    "instance_id",`String "instance-1";"after_sequence",`Int 0;
    "latest_sequence",`Int 2;"new_observations",`Bool true;"replaced",`Bool false]] in
  check bool "notice contains only exact references and sequence metadata" true
    (Yojson.Safe.sort notice=Yojson.Safe.sort expected_notice);
  let first=call config "researcher" (args "read") |> ok in
  check int "named output excludes other rows" 1 (List.length (member "output" first |> member "rows" |> Yojson.Safe.Util.to_list));
  let repeated=call config "researcher" (args "read") |> ok in
  check bool "lost response can be read again" true (receipt first=receipt repeated);
  let manager_state () = operator_call config (`Assoc ["operation",`String "inspect"])
    |> ok |> member "reader_states" |> Yojson.Safe.Util.to_list |> List.hd in
  check int "manager inspection does not turn reading into acknowledgment" 0
    (manager_state () |> member "after_sequence" |> Yojson.Safe.Util.to_int);
  ignore(ack config (receipt first) |> ok);
  check int "manager sees acknowledged position without impersonating reader" 1
    (manager_state () |> member "after_sequence" |> Yojson.Safe.Util.to_int);
  let second=call config "researcher" (args "read") |> ok in
  check int "new store handle resumes durable sequence" 2 (receipt second |> member "sequence" |> Yojson.Safe.Util.to_int);
  ignore (ack config (receipt first) |> ok);
  let same_second=call config "researcher" (args "read") |> ok in
  check bool "retrying the current receipt never acknowledges the next observation" true
    (receipt same_second=receipt second);
  ignore(ack config (receipt second) |> ok);
  check bool "unchanged consumed output adds no context" true (S.observe ~config ~keeper_name:"researcher"=Ok (`List []));
  check bool "another Keeper cannot read the subscription" true (Result.is_error (call config "other" (args "read"))))
let failures_preserve_position () = with_workspace (fun config ->
  ignore(save config);let store=store config in producer store "instance-1" 1;
  check bool "missing record fails instead of advancing" true (Result.is_error (call config "researcher" (args "read")));
  append store "instance-1" 1;
  let first=call config "researcher" (args "read") |> ok in
  check int "repaired record is still the next unread sequence" 1 (receipt first |> member "sequence" |> Yojson.Safe.Util.to_int);
  let saved=operator_call config (`Assoc ["operation",`String "inspect"]) |> ok in
  check bool "stale subscription save rejected" true
    (match operator_call config (`Assoc ["operation",`String "save";"subscriptions",`List []]) with
     | Error (S.Request_rejected _) -> true
     | Ok _ | Error (S.Policy_rejected _ | S.Authorization_unread _) -> false);
  let revision=member "source_revision" saved in
  ignore(operator_call config (`Assoc ["operation",`String "save";"expected_source_revision",revision;"subscriptions",`List []]) |> ok);
  check bool "removal stops next-turn discovery" true (S.observe ~config ~keeper_name:"researcher"=Ok (`List [])))
let cursor_identity_and_incomplete_source () = with_workspace (fun config ->
  ignore(save config);
  let retained=store config in producer retained "instance-1" 2;
  let coverage : T.coverage = {source_id="documents";incarnation="source-1";
    cursor=None;complete=false;detail=Some "upstream acquisition unavailable"} in
  append ~coverage:[coverage] retained "instance-1" 1;
  append retained "instance-1" 2;
  let first=call config "researcher" (args "read") |> ok in
  check bool "readable retained output does not imply complete source input" false
    (member "complete" first |> Yojson.Safe.Util.to_bool);
  ignore(ack config (receipt first) |> ok);
  let cursor_path=Filename.concat (Filename.concat (Store.root retained) "subscriptions")
    (Agent_core_sha256.hex (Yojson.Safe.to_string subscription) ^ ".json") in
  let saved=Fs_compat.load_file cursor_path in
  let replace key value json = match json with
    | `Assoc fields -> `Assoc ((key,value)::List.remove_assoc key fields)
    | _ -> fail "expected receipt object" in
  let foreign=replace "subscription" (replace "output_id" (`String "other-output") subscription)
    (receipt first) in
  let malformed=replace "output_sha256" (`String "not-a-sha256") (receipt first) in
  let incomplete=`Assoc ["instance_id",`String "instance-1";"sequence",`Int 1] in
  List.iter (fun corrupt ->
    Fs_compat.save_file_atomic_strict cursor_path (Yojson.Safe.to_string corrupt) |> ok_str;
    check bool "untrusted cursor cannot skip unread output" true
      (Result.is_error (call config "researcher" (args "read")));
    check bool "untrusted cursor cannot acknowledge the next record" true
      (Result.is_error (ack config (receipt first)));
    let notice=S.observe ~config ~keeper_name:"researcher" |> ok_str in
    check bool "cursor corruption remains visible to the Keeper" true
      (match notice with
       | `List [entry] -> (match member "unavailable" entry with `String _ -> true | _ -> false)
       | _ -> false)) [foreign;malformed;incomplete];
  Fs_compat.save_file_atomic_strict cursor_path saved |> ok_str;
  let second=call config "researcher" (args "read") |> ok in
  check int "repair resumes after only the acknowledged receipt" 2
    (receipt second |> member "sequence" |> Yojson.Safe.Util.to_int);
  ignore (ack config (receipt first) |> ok);
  check int "idempotent acknowledgement preserves the next unread sequence" 2
    (call config "researcher" (args "read") |> ok |> receipt |> member "sequence" |> Yojson.Safe.Util.to_int))

let producer_phase_preserves_position () = with_workspace (fun config ->
  let _saved = save config in
  let retained = store config in
  producer retained "instance-1" 2;
  append retained "instance-1" 1; append retained "instance-1" 2;
  let first = call config "researcher" (args "read") |> ok in
  let _acknowledged = ack config (receipt first) |> ok in
  let second = call config "researcher" (args "read") |> ok in
  let cursor_path = Filename.concat (Filename.concat (Store.root retained) "subscriptions")
    (Agent_core_sha256.hex (Yojson.Safe.to_string subscription) ^ ".json") in
  let saved_cursor = Fs_compat.load_file cursor_path in
  List.iter (fun phase ->
    producer ~phase retained "instance-1" 2;
    check bool "unavailable phase cannot authorize a read" true
      (Result.is_error (call config "researcher" (args "read")));
    check bool "prior valid receipt cannot acknowledge an unavailable producer" true
      (Result.is_error (ack config (receipt second)));
    check string "refusal preserves the acknowledged cursor bytes" saved_cursor
      (Fs_compat.load_file cursor_path);
    let notice = S.observe ~config ~keeper_name:"researcher" |> ok_str in
    check bool "producer lifecycle failure remains visible" true
      (match notice with
       | `List [entry] -> (match member "unavailable" entry with `String _ -> true | _ -> false)
       | _ -> false))
    [`Null; `Assoc []; `Assoc ["kind",`String "unknown"];
     `Assoc ["kind",`String "attached";"unexpected",`Bool true];
     `Assoc ["kind",`String "failed"];
     `Assoc ["kind",`String "failed";"message",`Int 1];
     `Assoc ["kind",`String "attached";"kind",`String "attached"];
     T.phase_to_json T.Detaching; T.phase_to_json T.Detached];
  producer ~phase:`Null retained "malformed-peer" 0;
  producer retained "instance-1" 2;
  check bool "malformed peer prevents choosing an attached replacement" true
    (Result.is_error (call config "researcher" (args "read")));
  check bool "malformed peer prevents acknowledgement" true
    (Result.is_error (ack config (receipt second)));
  Store.remove_binding retained ~instance_id:"malformed-peer" |> ok_str;
  producer retained "instance-1" 1;
  check bool "a file above the binding is not committed and is not read" true
    (Result.is_error (call config "researcher" (args "read")));
  List.iter (fun phase ->
    producer ~phase:(T.phase_to_json phase) retained "instance-1" 2;
    let readable = call config "researcher" (args "read") |> ok in
    check bool "valid live or failed phase keeps the same unread observation" true
      (receipt readable = receipt second)) [T.Attached; T.Observing; T.Failed "worker unavailable"];
  let _acknowledged = ack config (receipt second) |> ok in
  check bool "repaired lifecycle permits explicit acknowledgement" true
    (S.observe ~config ~keeper_name:"researcher" = Ok (`List [])))

let cursor_ahead_does_not_hide_other_outputs () = with_workspace (fun config ->
  let other = `Assoc ["keeper_name",`String "researcher"; "run_id",`String "study";
    "installation_id",`String "archive"; "output_id",`String "changes"] in
  ignore (operator_call config (`Assoc ["operation", `String "save";
    "subscriptions", `List [with_wake true subscription; with_wake true other]]) |> ok);
  let retained = store config in
  producer retained "first" 1;
  append retained "first" 1;
  let delivered = call config "researcher" (args "read") |> ok |> receipt in
  ignore (ack config delivered |> ok);
  producer retained "first" 0;
  producer ~installation:"archive" retained "other" 1;
  append retained "other" 1;
  let turn = S.observe ~config ~keeper_name:"researcher" |> ok_str |> Yojson.Safe.Util.to_list in
  let inspected = operator_call config (`Assoc ["operation", `String "inspect"]) |> ok
    |> member "reader_states" |> Yojson.Safe.Util.to_list in
  let for_installation id rows = List.find (fun row ->
    member "installation_id" (member "subscription" row) = `String id) rows in
  List.iter (fun rows ->
    check bool "the inconsistent cursor is reported" true
      (member "unavailable" (for_installation "documents" rows) <> `Null);
    check bool "the other unread reference remains visible" true
      (member "new_observations" (for_installation "archive" rows) = `Bool true))
    [turn; inspected];
  let wakes = S.unread_wake_candidates ~config |> ok_str in
  check (list string) "only the healthy producer wakes" ["other"]
    (List.map (fun (c : S.wake_candidate) -> c.instance_id) wakes);
  check bool "a mismatched sequence cannot acknowledge" true (Result.is_error (ack config delivered));
  producer retained "first" 2;
  append retained "first" 2;
  let recovered = call config "researcher" (args "read") |> ok |> receipt in
  check int "the cursor survived" 2 (member "sequence" recovered |> Yojson.Safe.Util.to_int))

let subscription_publication () = with_workspace (fun config ->
  let first = save config in
  let retained = store config in
  producer retained "worker" 1;
  append retained "worker" 1;
  let delivered = call config "researcher" (args "read") |> ok |> receipt in
  ignore (ack config delivered |> ok);
  let cursor = Filename.concat (Filename.concat (Store.root retained) S.cursors_directory)
    (S.key (S.decode subscription |> ok_str) ^ ".json") in
  let bytes = Fs_compat.load_file cursor in
  let removing state = `Assoc ["operation", `String "save";
    "subscriptions", `List []; "expected_source_revision", member "source_revision" state] in
  let fault ~before =
    let failed path = raise (Unix.Unix_error (Unix.EIO, "fsync", path)) in
    let replace_file = Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ?sync_file:(if before then Some failed else None) ~sync_parent:failed in
    S.For_testing.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~replace_file ~sync_file:Unix.fsync ~sync_parent:Unix.fsync
      ~config ~caller:"operator" (removing first) in
  check bool "before rename the save was refused" true (Result.is_error (fault ~before:true));
  check int "previous subscription still present" 1 (List.length (S.configured ~config |> ok_str));
  let changed = fault ~before:false |> ok in
  let write = member "write" changed in
  check bool "the changed file was published" true (member "published" write = `Bool true);
  check bool "the parent sync failed" true (member "durability" write = `String "unconfirmed");
  check int "a new reader sees the published removal" 0 (List.length (S.configured ~config |> ok_str));
  check string "no cursor cleanup while durability is unknown" bytes (Fs_compat.load_file cursor);
  check bool "an obsolete editor cannot overwrite the file" true
    (Result.is_error (operator_call config (removing first)));
  let saved = operator_call config (removing changed) |> ok in
  check bool "a subsequent successful save is durable" true
    (member "durability" (member "write" saved) = `String "durable");
  check bool "a durable removal prunes the retired cursor" false (Sys.file_exists cursor))

let broken_binding_isolated_by_installation () = with_workspace (fun config ->
  let other = `Assoc ["keeper_name",`String "researcher"; "run_id",`String "study";
    "installation_id",`String "archive"; "output_id",`String "changes"] in
  ignore (operator_call config (`Assoc ["operation",`String "save";
    "subscriptions",`List [with_wake true other; with_wake true subscription]]) |> ok);
  let retained = store config in
  producer retained "current" 1;
  append retained "current" 1;
  let damaged = Filename.concat (Store.root retained) (Store.binding_path "old") in
  let record ~id ~installation =
    Yojson.Safe.to_string (`Assoc ["instance_id",`String id; "run_id",`String "study";
      "configuration",`Assoc ["id",`String installation]; "phase",T.phase_to_json T.Detached]) in
  let save_record bytes = Fs_compat.save_file_atomic_strict damaged bytes |> ok_str in
  let old = record ~id:"old" ~installation:"archive" in
  save_record old;
  let reads = operator_call config (`Assoc ["operation",`String "inspect"]) |> ok
    |> member "reader_states" |> Yojson.Safe.Util.to_list in
  check bool "the affected producer alone is unavailable" true
    (match reads with
     | [broken; healthy] -> member "unavailable" broken <> `Null &&
          member "instance_id" healthy = `String "current"
     | _ -> false);
  check bool "the next turn finds the healthy producer" true
    (S.observe ~config ~keeper_name:"researcher" |> ok_str |> Yojson.Safe.Util.to_list
     |> List.exists (fun row -> member "instance_id" row = `String "current"));
  let wakes () = S.unread_wake_candidates ~config |> ok_str
    |> List.map (fun (c : S.wake_candidate) -> c.instance_id) in
  check (list string) "only healthy output wakes" ["current"] (wakes ());
  let read () = call config "researcher" (args "read") in
  let pending = receipt (read () |> ok) in
  producer ~visibility:(`Assoc ["kind",`String "unknown"]) retained "old" 1;
  check bool "an unreadable owner cannot make another worker the sole candidate" true
    (Result.is_error (read ()) && Result.is_error (ack config pending));
  check (list string) "an unresolved reader cannot cause a wake" [] (wakes ());
  producer ~visibility:(`Assoc ["kind",`String "keeper"; "keeper",`String "other"]) retained "old" 1;
  check bool "an explicitly hidden worker stays hidden" true (Result.is_ok (read ()));
  save_record (record ~id:"old" ~installation:"documents");
  check bool "a fault for this installation blocks an acknowledgement" true
    (Result.is_error (ack config pending));
  check (list string) "no guessed owner wakes" [] (wakes ());
  let current = Fs_compat.load_file (Filename.concat (Store.root retained) (Store.binding_path "current")) in
  save_record current;
  check bool "a second file claiming the current instance makes it ambiguous" true (Result.is_error (read ()));
  save_record "{";
  check bool "unattributed damage cannot authorize reading" true (Result.is_error (read ()));
  check bool "unattributed damage cannot authorize a wake" true
    (Result.is_error (S.unread_wake_candidates ~config));
  save_record old;
  check bool "the original observation can still be acknowledged" true
    (ack config pending |> ok |> member "acknowledged" |> Yojson.Safe.Util.to_bool);
  check (list string) "acknowledged output no longer wakes" [] (wakes ()))

let producer_address_must_be_known () = with_workspace (fun config ->
  ignore (operator_call config (`Assoc ["operation",`String "save";
    "subscriptions",`List [with_wake true subscription]]) |> ok);
  let retained = store config in
  producer retained "current" 1;
  append retained "current" 1;
  let read () = call config "researcher" (args "read") in
  let pending = receipt (read () |> ok) in
  let wake () = S.unread_wake_candidates ~config in
  let save_peer fields =
    Store.save_binding retained ~instance_id:"peer"
      (`Assoc (["instance_id",`String "peer"; "observation_seq",`Int 0] @ fields)) |> ok_str in
  let accessible () =
    check bool "the same receipt is still unread" true (receipt (read () |> ok) = pending);
    check (list string) "only the declared worker wakes" ["current"]
      (wake () |> ok_str |> List.map (fun (c : S.wake_candidate) -> c.instance_id)) in
  let refused () =
    check bool "no guessed reader" true (Result.is_error (read ()));
    check bool "no cursor advance" true (Result.is_error (ack config pending));
    check bool "no guessed wake" true (Result.is_error (wake ()));
    check bool "the turn sees the lookup failure" true
      (Result.is_error (S.observe ~config ~keeper_name:"researcher")) in
  let run = "run_id", `String "study" in
  let owner = "configuration", `Assoc ["id",`String "documents"] in
  List.iter (fun fields -> save_peer fields; accessible ())
    [[run]; [run; "configuration",`Null]];
  List.iter (fun fields -> save_peer fields; refused ())
    [[owner]; ["run_id",`String " "; owner]; [run; "configuration",`Assoc []];
     [run; "configuration",`Null; owner]; ["run_id",`String "other"; run; owner];
     [run; "configuration",`Assoc ["id",`String "other"; "id",`String "documents"]]];
  Store.remove_binding retained ~instance_id:"peer" |> ok_str;
  let path id = Filename.concat (Store.root retained) (Store.binding_path id) in
  let original = Fs_compat.load_file (path "current") |> Yojson.Safe.from_string in
  let ambiguous = `Assoc (Yojson.Safe.Util.to_assoc original @ ["observation_seq",`Int 2]) in
  Store.save_binding retained ~instance_id:"current" ambiguous |> ok_str;
  check bool "a duplicated sequence blocks this read" true (Result.is_error (read ()));
  check bool "a duplicated sequence blocks this acknowledgement" true (Result.is_error (ack config pending));
  check bool "a known installation fault leaves the wake scan available" true (wake () |> ok_str = []);
  Store.save_binding retained ~instance_id:"current" original |> ok_str;
  (* With no file at the original path there is no duplicate id to catch
     the mismatch. The wrong file alone must not authorize the receipt. *)
  Sys.rename (path "current") (path "peer");
  refused ();
  Sys.rename (path "peer") (path "current");
  accessible ();
  check bool "the original receipt still settles after repair" true
    (ack config pending |> ok |> member "acknowledged" |> Yojson.Safe.Util.to_bool);
  check bool "the acknowledged output is quiet" true (wake () |> ok_str = []))

let cursor_publication_requires_durable_visibility () = with_workspace (fun config ->
  ignore (operator_call config (`Assoc ["operation",`String "save";
    "subscriptions",`List [with_wake true subscription]]) |> ok);
  let retained=store config in producer retained "instance-1" 2;
  append retained "instance-1" 1;
  append_rows retained "instance-1" 2 ["changes", "a different observation"];
  let first=call config "researcher" (args "read") |> ok in
  let first_receipt=receipt first in
  let cursor_path=Filename.concat (Filename.concat (Store.root retained) "subscriptions")
    (Agent_core_sha256.hex (Yojson.Safe.to_string subscription) ^ ".json") in
  let staged ~before path bytes =
    Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
      ~sync_file:(fun path -> if before then raise (Unix.Unix_error (Unix.EIO,"fsync",path))
        else let fd=Unix.openfile path [Unix.O_RDONLY] 0 in
          Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd))
      ~sync_parent:(fun path -> raise (Unix.Unix_error (Unix.EIO,"fsync",path))) path bytes in
  let fault_call ~replace_file ~sync_parent operation = S.For_testing.handle ~keeper_caller:Keeper_access.Operator_keeper_turn
    ~access:(Lane_addon_sources.Keeper "researcher") ~replace_file ~sync_file:Unix.fsync ~sync_parent ~config ~caller:"researcher" operation in
  let ack_args=`Assoc (("operation",`String "acknowledge")::("receipt",first_receipt)::selection) in
  check bool "before-rename acknowledgement is rejected" true
    (Result.is_error (fault_call ~replace_file:(staged ~before:true) ~sync_parent:Unix.fsync ack_args));
  check bool "before-rename failure creates no cursor" false (Sys.file_exists cursor_path);
  check bool "before-rename preserves next unread receipt" true
    (receipt (call config "researcher" (args "read") |> ok)=first_receipt);
  let unknown=fault_call ~replace_file:(staged ~before:false) ~sync_parent:Unix.fsync ack_args |> ok in
  check bool "after-rename is not a durability acknowledgement" false
    (member "acknowledged" unknown |> Yojson.Safe.Util.to_bool);
  check bool "after-rename reports the actual publication" true
    (member "published" unknown |> Yojson.Safe.Util.to_bool);
  check string "durability remains explicit" "unconfirmed" (member "durability" unknown |> Yojson.Safe.Util.to_string);
  let published=Fs_compat.load_file cursor_path in
  check bool "the exact requested cursor is visible" true
    (Yojson.Safe.from_string published=first_receipt);
  let fail_sync _=raise (Unix.Unix_error (Unix.EIO,"fsync","cursor-parent")) in
  check bool "fresh reader refuses unresolved directory durability" true
    (Result.is_error (fault_call ~replace_file:Fs_compat.save_file_atomic_strict_staged
      ~sync_parent:fail_sync (args "read")));
  let notice=S.For_testing.observe ~sync_file:Unix.fsync ~sync_parent:fail_sync
    ~config ~keeper_name:"researcher" |> ok_str in
  check bool "restart-style discovery exposes unavailable instead of consumed output" true
    (match notice with `List [row] -> (match member "unavailable" row with `String _ -> true | _ -> false)
      | _ -> false);
  check bool "wake comparison cannot use the unconfirmed cursor" true
    (S.For_testing.unread_wake_candidates ~sync_parent:fail_sync ~config |> ok_str = []);
  check string "failed verification does not rewrite cursor bytes" published (Fs_compat.load_file cursor_path);
  let recovered=ack config first_receipt |> ok in
  check bool "the exact pending receipt can be durably retried" true
    (member "acknowledged" recovered |> Yojson.Safe.Util.to_bool);
  check bool "the second observation wakes after cursor recovery" true
    (match S.unread_wake_candidates ~config |> ok_str with
     | [{after_sequence=1; latest_sequence=2; _}] -> true
     | _ -> false);
  check string "idempotent recovery leaves exact cursor bytes" published (Fs_compat.load_file cursor_path);
  let second=call config "researcher" (args "read") |> ok in
  check int "pending receipt retry never skips the following record" 2
    (receipt second |> member "sequence" |> Yojson.Safe.Util.to_int);
  ignore (ack config (receipt second) |> ok);
  check bool "an older receipt cannot move the acknowledged cursor backwards" true
    (Result.is_error (ack config first_receipt)))

let shared_turn_inputs_keep_private_sources_and_original_owner () =
  let wiki_key = Env_config_keeper.KeeperWikiContents.enabled_env_key in
  let with_wiki enabled operation =
    let previous = Sys.getenv_opt wiki_key in
    Unix.putenv wiki_key (if enabled then "true" else "false");
    Fun.protect ~finally:(fun () -> match previous with
      | None -> Unix.unsetenv wiki_key | Some value -> Unix.putenv wiki_key value) operation in
  with_wiki true (fun () -> with_workspace (fun config ->
  ignore (save config);
  let retained = store config in
  let visibility = `Assoc ["kind",`String "keeper";"keeper",`String "researcher"] in
  producer ~visibility retained "private-turn-input" 1;
  append retained "private-turn-input" 1;
  let first_receipt = receipt (call config "researcher" (args "read") |> ok) in
  let wiki = {Tool_wiki.base_path=config.base_path;agent_name="fixture"} in
  ignore (Tool_wiki.dispatch wiki ~name:"masc_wiki_create"
    ~args:(`Assoc ["page",`String "retained-page";"title",`String "Retained page";
      "summary",`String "Reference only";"source",`String "research";
      "body",`String "PRIVATE_PAGE_BODY\n\n## Sources\n- url:https://example.org/page\n"]));
  check bool "the real wiki fixture was created" true
    (Sys.file_exists (Tool_wiki.page_path ~base_path:config.base_path "retained-page"));
  let ledger = Filename.concat (Workspace_memory_ledger.directory ~base_path:config.base_path) "ledger.json" in
  Fs_compat.mkdir_p (Filename.dirname ledger);
  Out_channel.with_open_text ledger (fun channel -> Out_channel.output_string channel "{invalid ledger");
  let read ?preview () = Keeper_turn_shared_inputs.observe ?preview ~config ~keeper_name:"researcher" () in
  let reference = read () in
  check bool "an unavailable ledger does not erase independent private references or wiki entries" true
    (match reference with
     | {lane_updates=Ok (`List [_]);workspace_memory=Unavailable _;wiki_contents=Listed [_];shared_storage=Ok []} -> true
     | {lane_updates=_;workspace_memory=_;wiki_contents=_;shared_storage=_} -> false);
  let previous = Domain_pool_ref.get () in
  Fun.protect ~finally:(fun () -> match previous with
    | Some pool -> Domain_pool_ref.set pool | None -> Domain_pool_ref.clear_for_tests ()) (fun () ->
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    Domain_pool_ref.clear_for_tests ();
    check bool "Eio without a process pool preserves all three source results" true (read () = reference);
    let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Domain_pool_ref.set pool;
    let owner = Keeper_interrupt_token.fresh () in
    let original = Ids.Turn_ref.make ~trace_id:"shared-input-owner" ~absolute_turn:5 in
    let preview = Keeper_turn_preview_owner.with_owner ~interrupt_token:owner ~observation:(Keeper_turn_preview_owner.create_turn_observation ()) (fun () ->
      Keeper_turn_preview.reset ~base_path:config.base_path ~keeper_name:"researcher" ~execution_scope:None ~turn_ref:(Some original)
        ~now:0. ~redaction:Keeper_secret_redaction.empty) in
    check bool "pool-backed input preparation preserves the original source products" true
      (read ~preview () = reference);
    let module P = Keeper_turn_preview in
    let current () = match P.current_for_turn ~base_path:config.base_path ~keeper_name:"researcher" ~interrupt_token:owner with
      | Some current -> current | None -> fail "original preparation writer missing" in
    let check_sources expected =
      let spans = P.preparation_spans (current ()).preparation_timeline in
      let parent = match List.find_opt (fun (span : P.preparation_span) ->
          span.preparation.phase=P.World_preparation) (List.rev spans) with
        | Some parent -> parent | None -> fail "world scope missing" in
      let children = List.filter (fun (span : P.preparation_span) ->
          span.parent_scope_id=Some parent.scope_id) spans in
      check int "all actual source branches retain the same proven world parent" 3 (List.length children);
      List.iter (fun (phase,outcome) ->
        match List.find_opt (fun (span : P.preparation_span) -> span.preparation.phase=phase) children with
        | Some {preparation={turn_ref=Some actual;state=Preparation_finished {outcome=actual_outcome;_};_};_} ->
          check bool "each source retains its original turn and actual availability outcome" true
            (Ids.Turn_ref.equal actual original && actual_outcome=outcome)
        | Some _ | None -> fail "source observation was lost or left active") expected;
      check bool "the world joins results without claiming all sources were available" true
        (match parent.preparation.state with Preparation_finished {outcome=Prepared;_} -> true
         | Preparation_active | Preparation_finished _ -> false)
    in
    check_sources [P.Lane_inputs_preparation,P.Prepared;
      P.Workspace_memory_preparation,P.Rejected;P.Wiki_preparation,P.Prepared];
    check bool "actual world preparation retains its original Owner and turn reference" true
      (match Keeper_turn_preview.current_for_turn ~base_path:config.base_path ~keeper_name:"researcher" ~interrupt_token:owner with
       | Some {preparation=Some {phase=World_preparation;turn_ref=Some actual;
           state=Preparation_finished {outcome=Prepared;_};_};_} -> Ids.Turn_ref.equal actual original
       | Some _ | None -> false);
    check bool "shared-input preparation remains usable inside a single existing worker" true
      (Domain_pool.submit_io ~name:__FUNCTION__ pool (fun () -> read ()) = reference);
    let foreign = Keeper_turn_shared_inputs.observe ~config ~keeper_name:"foreign" () in
    check bool "parallel discovery never adopts another Keeper's private subscription" true
      (foreign.lane_updates = Ok (`List []));
    check bool "discovery does not acknowledge the pending original receipt" true
      (receipt (call config "researcher" (args "read") |> ok) = first_receipt);
    (match
       P.preparation_timeline_of_json
         (P.preparation_timeline_to_json (current ()).preparation_timeline)
     with
     | Ok decoded_timeline ->
       check bool "all source phases round-trip through preparation_timeline codec" true
         (P.preparation_spans decoded_timeline
          = P.preparation_spans (current ()).preparation_timeline)
     | Error detail -> fail detail);
    let subscription_path = operator_call config (`Assoc ["operation",`String "inspect"])
      |> ok |> member "source_path" |> Yojson.Safe.Util.to_string in
    let original_subscriptions = In_channel.with_open_text subscription_path In_channel.input_all in
    Sys.remove ledger;
    let unavailable_lane = Fun.protect
        ~finally:(fun () -> Out_channel.with_open_text subscription_path (fun out ->
          Out_channel.output_string out original_subscriptions))
        (fun () ->
          Out_channel.with_open_text subscription_path (fun out -> output_string out "[broken subscriptions");
          let inputs = with_wiki false (fun () -> read ~preview ()) in
          check_sources [P.Lane_inputs_preparation,P.Rejected;
            P.Workspace_memory_preparation,P.Prepared;P.Wiki_preparation,P.Prepared];
          inputs) in
    check bool "unreadable Lane, missing memory and disabled wiki retain distinct original states" true
      (match unavailable_lane with
       | {lane_updates=Error _;workspace_memory=Missing;wiki_contents=Off;shared_storage=Ok []} -> true
       | {lane_updates=_;workspace_memory=_;wiki_contents=_;shared_storage=_} -> false);
    let wiki_root = Tool_wiki.wiki_root ~base_path:config.base_path in
    let backup = wiki_root ^ ".source-wait-fixture" in
    Sys.rename wiki_root backup;
    Fun.protect ~finally:(fun () ->
      if Sys.file_exists wiki_root then Sys.remove wiki_root;
      Sys.rename backup wiki_root) (fun () ->
      Out_channel.with_open_text wiki_root (fun out -> output_string out "not a wiki directory");
      let inputs = read ~preview () in
      check_sources [P.Lane_inputs_preparation,P.Prepared;
        P.Workspace_memory_preparation,P.Prepared;P.Wiki_preparation,P.Rejected];
      check bool "unavailable wiki retains its typed result without erasing private Lane references" true
        (match inputs with
         | {lane_updates=Ok (`List [_]);workspace_memory=Missing;wiki_contents=Unlisted _;shared_storage=Ok []} -> true
         | {lane_updates=_;workspace_memory=_;wiki_contents=_;shared_storage=_} -> false);
      List.iter (fun (name,args) ->
        match Tool_wiki.dispatch wiki ~name ~args with
        | Some result -> check bool "Wiki tools report an unavailable root as a typed runtime failure" true
            (Tool_result.failure_class result=Some Tool_result.Runtime_failure)
        | None -> fail "registered Wiki reader was not dispatched")
        ["masc_wiki_list",`Assoc [];
         "masc_wiki_read",`Assoc ["topic",`String "retained-page"];
         "masc_wiki_search",`Assoc ["query",`String "Reference"];
         "masc_wiki_lint",`Assoc []];
      Sys.remove wiki_root;
      let missing_wiki = read ~preview () in
      check_sources [P.Lane_inputs_preparation,P.Prepared;
        P.Workspace_memory_preparation,P.Prepared;P.Wiki_preparation,P.Prepared];
      check bool "a truly missing Wiki root remains an observed empty source" true
        (match missing_wiki.wiki_contents with Keeper_wiki_contents.Listed [] -> true
         | Off | Listed (_::_) | Unlisted _ -> false));
    check bool "later source repair never erases the original memory failure observation" true
      (List.exists (fun (span : P.preparation_span) ->
        span.preparation.phase=P.Workspace_memory_preparation
        && match span.preparation.state with Preparation_finished {outcome=Rejected;_} -> true
           | Preparation_active | Preparation_finished _ -> false)
        (P.preparation_spans (current ()).preparation_timeline));
    check bool "observation across failures never acknowledges original retained work" true
      (receipt (call config "researcher" (args "read") |> ok)=first_receipt))))))

let wake_flag_round_trip_cursor_stability_and_visibility () = with_workspace (fun config ->
  let saved_off = save config in
  let rev1 = member "source_revision" saved_off in
  check bool "default wake serializes as false" true
    (Yojson.Safe.sort (member "subscriptions" saved_off) = Yojson.Safe.sort (`List [with_wake false subscription]));
  let retained = store config in
  producer retained "instance-1" 2;
  append retained "instance-1" 1;
  append_rows retained "instance-1" 2 ["changes","Source changed again"];
  let first = call config "researcher" (args "read") |> ok in
  ignore (ack config (receipt first) |> ok);
  check int "wake=false produces no wake candidates" 0
    (S.unread_wake_candidates ~config |> ok_str |> List.length);
  (* Duplicate 4-tuple differing only in wake must be refused. *)
  check bool "duplicate identity with different wake rejected" true
    (Result.is_error
       (operator_call config (`Assoc [
          "operation", `String "save";
          "expected_source_revision", rev1;
          "subscriptions", `List [with_wake false subscription; with_wake true subscription]])));
  (* Non-boolean wake must be rejected strictly. *)
  let bad_wake = match subscription with
    | `Assoc fields -> `Assoc (("wake", `String "yes") :: fields)
    | _ -> fail "expected object" in
  check bool "non-boolean JSON wake rejected" true
    (Result.is_error
       (operator_call config (`Assoc [
          "operation", `String "save";
          "expected_source_revision", rev1;
          "subscriptions", `List [bad_wake]])));
  let saved_on = operator_call config (`Assoc [
    "operation", `String "save";
    "expected_source_revision", rev1;
    "subscriptions", `List [with_wake true subscription]]) |> ok in
  check bool "wake=true round-trips through TOML and JSON" true
    (Yojson.Safe.sort (member "subscriptions" saved_on) = Yojson.Safe.sort (`List [with_wake true subscription]));
  let candidates = S.unread_wake_candidates ~config |> ok_str in
  check int "wake=true reports unread candidate after preserved cursor" 1 (List.length candidates);
  let (cand : S.wake_candidate) = List.hd candidates in
  check int "cursor sequence preserved when wake toggled on" 1 cand.S.after_sequence;
  check int "latest sequence observed accurately" 2 cand.S.latest_sequence;
  (* Private producer belonging to another Keeper must not emit a wake candidate. *)
  producer ~visibility:(`Assoc ["kind", `String "keeper"; "keeper", `String "foreign"]) retained "instance-1" 2;
  check int "unreadable private producer emits no wake candidate" 0
    (S.unread_wake_candidates ~config |> ok_str |> List.length);
  (* Restore shared producer and toggle wake back off; cursor still advances from 1 to 2. *)
  producer retained "instance-1" 2;
  let rev2 = member "source_revision" saved_on in
  ignore (operator_call config (`Assoc [
    "operation", `String "save";
    "expected_source_revision", rev2;
    "subscriptions", `List [with_wake false subscription]]) |> ok);
  let second = call config "researcher" (args "read") |> ok in
  check int "toggling wake off preserves acknowledged cursor at 1" 2
    (receipt second |> member "sequence" |> Yojson.Safe.Util.to_int);
  (* Non-boolean wake written directly to TOML fails closed on load. *)
  let path = member "source_path" saved_on |> Yojson.Safe.Util.to_string in
  Fs_compat.save_file_atomic_strict path
    "[[subscriptions]]\nkeeper_name = \"researcher\"\nrun_id = \"study\"\ninstallation_id = \"documents\"\noutput_id = \"changes\"\nwake = \"true\"\n"
    |> ok_str;
  check bool "non-boolean TOML wake fails closed" true
    (Result.is_error (operator_call config (`Assoc ["operation", `String "inspect"])));
  Fs_compat.save_file_atomic_strict path
    "[[subscriptions]]\nkeeper_name = \"researcher\"\nrun_id = true\ninstallation_id = \"documents\"\noutput_id = \"changes\"\n"
    |> ok_str;
  check bool "boolean on string TOML field fails closed" true
    (Result.is_error (operator_call config (`Assoc ["operation", `String "inspect"]))))

(* A Keeper subscribed to [changes] with [wake = true]. [observe] commits one
   observation of the lanes and titles it is given: the number in the row ids and
   the time the rows were looked at differ in every one. [wakes] is what the
   server would wake the Keeper for, as acknowledged and newest sequence, and
   [acknowledge] reads the next unread observation and answers its sequence. *)
let with_waking_subscriber f = with_workspace (fun config ->
  ignore (operator_call config (`Assoc ["operation", `String "save";
    "subscriptions", `List [with_wake true subscription]]) |> ok);
  let retained = store config in
  let observe seq rows =
    append_rows retained "instance-1" seq rows;
    producer retained "instance-1" seq in
  let wakes () = S.unread_wake_candidates ~config |> ok_str
    |> List.map (fun (c : S.wake_candidate) -> c.after_sequence, c.latest_sequence) in
  let acknowledge () =
    let next = receipt (call config "researcher" (args "read") |> ok) in
    ignore (ack config next |> ok);
    member "sequence" next |> Yojson.Safe.Util.to_int in
  f retained ~observe ~wakes ~acknowledge)

let an_acknowledged_output_wakes_again_only_for_other_rows () =
  with_waking_subscriber (fun _ ~observe ~wakes ~acknowledge ->
    observe 1 ["changes","draft"; "other-output","first"];
    check (list (pair int int)) "rows nobody acknowledged wake the Keeper" [0,1] (wakes ());
    check int "the Keeper acknowledges them" 1 (acknowledge ());
    observe 2 ["changes","draft"; "other-output","first"];
    observe 3 ["changes","draft"; "other-output","second"];
    check (list (pair int int)) "the same rows, or new rows of another output, wake nobody" [] (wakes ());
    observe 4 ["changes","chosen"; "other-output","second"];
    check (list (pair int int)) "a changed row wakes" [1,4] (wakes ());
    observe 5 ["other-output","second"];
    check (list (pair int int)) "a row that went away wakes" [1,5] (wakes ()))

let a_change_nobody_acknowledged_keeps_waking () =
  with_waking_subscriber (fun _ ~observe ~wakes ~acknowledge ->
    observe 1 ["changes","draft"];
    check int "the first rows are acknowledged" 1 (acknowledge ());
    observe 2 ["changes","chosen"];
    observe 3 ["changes","chosen"];
    check (list (pair int int)) "the change is still unread after an observation that repeats it" [1,3] (wakes ());
    check int "the change is acknowledged" 2 (acknowledge ());
    check (list (pair int int)) "its repetition wakes nobody" [] (wakes ());
    check int "and can still be read" 3 (acknowledge ());
    observe 4 ["changes","draft"];
    observe 5 ["changes","chosen"];
    check (list (pair int int)) "returning to the acknowledged rows does not hide a change"
      [3,5] (wakes ());
    check int "the intermediate change can still be read" 4 (acknowledge ());
    check (list (pair int int)) "returning is also a change from the intermediate rows"
      [4,5] (wakes ());
    check int "the return can be read" 5 (acknowledge ());
    check (list (pair int int)) "nothing wakes once both changes are acknowledged" [] (wakes ()))

let an_output_without_rows_wakes_nobody_until_one_arrives () =
  with_waking_subscriber (fun _ ~observe ~wakes ~acknowledge:_ ->
    observe 1 ["other-output","first"];
    check (list (pair int int)) "nothing was selected yet" [] (wakes ());
    observe 2 ["changes","draft"; "other-output","first"];
    check (list (pair int int)) "the first selected row wakes" [0,2] (wakes ()))

let observation_file retained seq = List.fold_left Filename.concat (Store.root retained)
  [Store.observations_directory; Agent_core_sha256.hex "instance-1"; Printf.sprintf "%020d.json" seq]

(* The server checks after every change of an add-on, and rows that repeat
   leave every observation unread. The files of compared observations are gone
   here, so a check that reads one of them again wakes the Keeper. *)
let a_compared_observation_is_not_read_again () =
  with_waking_subscriber (fun retained ~observe ~wakes ~acknowledge ->
    observe 1 ["changes","draft"];
    check int "the first rows are acknowledged" 1 (acknowledge ());
    List.iter (fun seq -> observe seq ["changes","draft"]) [2; 3; 4; 5];
    check (list (pair int int)) "the same rows wake nobody" [] (wakes ());
    List.iter (fun seq -> Sys.remove (observation_file retained seq)) [3; 4; 5];
    check (list (pair int int)) "a check with nothing new reads nothing" [] (wakes ());
    observe 6 ["changes","draft"];
    check (list (pair int int)) "a new observation is compared without the ones before it" [] (wakes ());
    check int "the Keeper acknowledges one of the compared observations" 2 (acknowledge ());
    observe 7 ["changes","draft"];
    check (list (pair int int)) "the others stay compared" [] (wakes ());
    observe 8 ["changes","chosen"];
    check (list (pair int int)) "a changed row wakes" [2,8] (wakes ()))

let an_observation_that_cannot_be_compared_wakes () =
  with_waking_subscriber (fun retained ~observe ~wakes ~acknowledge ->
    let without seq f =
      let file = observation_file retained seq in
      let aside = file ^ ".aside" in
      Sys.rename file aside;
      Fun.protect ~finally:(fun () -> Sys.rename aside file) f in
    observe 1 ["changes","draft"];
    check int "the first rows are acknowledged" 1 (acknowledge ());
    observe 2 ["changes","draft"];
    without 1 (fun () ->
      check (list (pair int int)) "without the acknowledged rows the Keeper is woken" [1,2] (wakes ()));
    check (list (pair int int)) "once they can be read the same rows wake nobody" [] (wakes ());
    observe 3 ["changes","draft"];
    observe 4 ["changes","draft"];
    without 4 (fun () ->
      check (list (pair int int)) "an unread observation that cannot be read wakes too" [1,4] (wakes ()));
    Sys.remove (observation_file retained 3);
    check (list (pair int int)) "it is read at the next check, the one before it is not" [] (wakes ()))

let save_prunes_removed_and_orphan_cursors_preserving_active_and_hidden () = with_workspace (fun config ->
  let other = match subscription with
    | `Assoc fields ->
      `Assoc (("keeper_name", `String "other") :: List.remove_assoc "keeper_name" fields)
    | _ -> fail "expected subscription object" in
  ignore (operator_call config (`Assoc ["operation", `String "save";
    "subscriptions", `List [subscription; other]]) |> ok);
  let retained = store config in
  producer retained "instance-1" 2;
  append retained "instance-1" 1;
  append retained "instance-1" 2;
  let researcher_first = call config "researcher" (args "read") |> ok in
  ignore (ack config (receipt researcher_first) |> ok);
  let other_first = call config "other" (args "read") |> ok in
  ignore (call config "other"
    (`Assoc (("operation", `String "acknowledge") :: ("receipt", receipt other_first) :: selection))
    |> ok);
  let sub_dir = Filename.concat (Store.root retained) "subscriptions" in
  let researcher_cursor =
    Filename.concat sub_dir (S.key (S.decode subscription |> ok_str) ^ ".json") in
  let other_cursor =
    Filename.concat sub_dir (S.key (S.decode other |> ok_str) ^ ".json") in
  let orphan_cursor = Filename.concat sub_dir (String.make 64 'f' ^ ".json") in
  let notes_file = Filename.concat sub_dir "notes.txt" in
  Fs_compat.save_file_atomic_strict orphan_cursor "{}" |> ok_str;
  Fs_compat.save_file_atomic_strict notes_file "keep me" |> ok_str;
  check bool "researcher cursor differs from orphan" false (String.equal researcher_cursor orphan_cursor);
  check bool "other cursor differs from orphan" false (String.equal other_cursor orphan_cursor);
  check bool "researcher cursor exists" true (Sys.file_exists researcher_cursor);
  check bool "other cursor exists" true (Sys.file_exists other_cursor);
  check bool "orphan cursor exists" true (Sys.file_exists orphan_cursor);
  check bool "non-cursor file exists" true (Sys.file_exists notes_file);
  let researcher_rev =
    call config "researcher" (`Assoc ["operation", `String "inspect"])
    |> ok |> member "source_revision" in
  ignore (call config "researcher" (`Assoc [
    "operation", `String "save";
    "expected_source_revision", researcher_rev;
    "subscriptions", `List []]) |> ok);
  check bool "removed researcher cursor is unlinked" false (Sys.file_exists researcher_cursor);
  check bool "orphan cursor is unlinked" false (Sys.file_exists orphan_cursor);
  check bool "hidden other cursor is preserved" true (Sys.file_exists other_cursor);
  check bool "non-cursor file is preserved" true (Sys.file_exists notes_file);
  let other_cursor_bytes = Fs_compat.load_file other_cursor in
  let other_rev_1 =
    call config "other" (`Assoc ["operation", `String "inspect"])
    |> ok |> member "source_revision" in
  let other_on = call config "other" (`Assoc [
    "operation", `String "save";
    "expected_source_revision", other_rev_1;
    "subscriptions", `List [with_wake true other]]) |> ok in
  check bool "toggling wake true keeps other cursor" true (Sys.file_exists other_cursor);
  check string "toggling wake true preserves cursor bytes" other_cursor_bytes (Fs_compat.load_file other_cursor);
  let other_rev_2 = member "source_revision" other_on in
  ignore (call config "other" (`Assoc [
    "operation", `String "save";
    "expected_source_revision", other_rev_2;
    "subscriptions", `List [with_wake false other]]) |> ok);
  check bool "toggling wake false keeps other cursor" true (Sys.file_exists other_cursor);
  check string "toggling wake false preserves cursor bytes" other_cursor_bytes (Fs_compat.load_file other_cursor);
  let other_second = call config "other" (args "read") |> ok in
  check int "toggling wake preserves acknowledged sequence for other" 2
    (receipt other_second |> member "sequence" |> Yojson.Safe.Util.to_int);
  let op_rev =
    operator_call config (`Assoc ["operation", `String "inspect"])
    |> ok |> member "source_revision" in
  ignore (operator_call config (`Assoc [
    "operation", `String "save";
    "expected_source_revision", op_rev;
    "subscriptions", `List []]) |> ok);
  check bool "operator save empty unlinks other cursor" false (Sys.file_exists other_cursor);
  check bool "operator save empty still preserves non-cursor file" true (Sys.file_exists notes_file))

let () = run "Lane subscription use" ["operator scenarios",[
  test_case "save prunes removed and orphan cursors preserving active and hidden rows" `Quick
    save_prunes_removed_and_orphan_cursors_preserving_active_and_hidden;
  test_case "wake flag round-trips, preserves cursors, and enforces read visibility" `Quick
    wake_flag_round_trip_cursor_stability_and_visibility;
  test_case "an acknowledged output wakes again only for other rows" `Quick
    an_acknowledged_output_wakes_again_only_for_other_rows;
  test_case "a change nobody acknowledged keeps waking" `Quick a_change_nobody_acknowledged_keeps_waking;
  test_case "an output without rows wakes nobody until one arrives" `Quick
    an_output_without_rows_wakes_nobody_until_one_arrives;
  test_case "a compared observation is not read again" `Quick a_compared_observation_is_not_read_again;
  test_case "an observation that cannot be compared wakes" `Quick an_observation_that_cannot_be_compared_wakes;
  test_case "shared turn inputs retain source authority and original preparation ownership" `Quick
    shared_turn_inputs_keep_private_sources_and_original_owner;
  test_case "shared subscription requires verified cursor owner" `Quick
    shared_producer_requires_subscription_owner_for_read_and_ack;
  test_case "hidden and absent producers share one notice" `Quick hidden_and_absent_producers_have_identical_notices;
  test_case "Keeper saves preserve hidden subscriptions" `Quick keeper_save_preserves_hidden_subscriptions;
  test_case "retained record grants narrow a shared observation" `Quick granted_records_stay_private;
  test_case "private producer enforces durable owner and verified access" `Quick private_producer_requires_real_owner_access;
  test_case "staged cursor publication survives durability failure and exact retry" `Quick cursor_publication_requires_durable_visibility;
  test_case "an ahead cursor leaves other outputs available to its Keeper" `Quick cursor_ahead_does_not_hide_other_outputs;
  test_case "only a durably published removal prunes the cursor" `Quick subscription_publication;
  test_case "a damaged binding blocks only the installation it identifies" `Quick broken_binding_isolated_by_installation;
  test_case "a malformed subscription address cannot stand for a manual worker" `Quick
    producer_address_must_be_known;
  test_case "producer lifecycle must decode before reading or acknowledging" `Quick producer_phase_preserves_position;
  test_case "cursor identity and incomplete source remain distinct" `Quick cursor_identity_and_incomplete_source;
  test_case "reference discovery, explicit reading and durable acknowledgement" `Quick read_ack_and_restart;
  test_case "missing records and configuration conflicts preserve position" `Quick failures_preserve_position]]
