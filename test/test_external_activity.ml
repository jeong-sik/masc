open Masc
open Alcotest
module A = External_activity

let in_workspace run =
  Eio_main.run @@ fun _ ->
  let base_path = Filename.temp_dir "external-activity-" "" |> Unix.realpath in
  let directory = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir directory 0o700;
  Fun.protect ~finally:(fun () ->
    Array.iter (fun name -> Unix.unlink (Filename.concat directory name)) (Sys.readdir directory);
    Unix.rmdir directory;
    Unix.rmdir base_path) (fun () -> run base_path directory)

let keeper = A.Keeper { name = "studio"; principal = "owner-a" }
let other = A.Keeper { name = "studio"; principal = "owner-b" }
let chat ?team_id interaction = A.Chat { channel = Slack { team_id }; room = Some "team"; interaction }
let webhook delivery = A.Webhook { installation = "reports"; binding = "release"; delivery }
let entries json = Yojson.Safe.Util.(json |> member "entries" |> to_list)
let next json = Yojson.Safe.Util.(json |> member "next" |> to_string_option)
let field key json = Yojson.Safe.Util.(json |> member key |> to_string)

let read ~base_path ~readers before =
  match A.page ~base_path ~readers ~before with
  | Ok page -> page
  | Error Invalid_cursor -> fail "cursor refused"
  | Error Unavailable -> fail "store unavailable"

let upload_evidence () =
  in_workspace @@ fun base_path directory ->
  let module U = Connector_upload in
  let module J = Yojson.Safe.Util in
  let row ~at ~key ?(uploads = []) event =
    A.observe ~base_path ~owner:keeper ~at ~key ~uploads event in
  let page () = read ~base_path ~readers:[keeper] None in
  let slack = chat ~team_id:"T1" (Reply Unconfirmed) in
  row ~key:"before" ~at:1. slack;
  let unreadable row = J.member "uploads_unreadable" row in
  let old = List.hd (entries (page ())) in
  check bool "old rows lack upload data" true
    (J.member "uploads" old = `Null && unreadable old = `Null);
  let files = (), [()] in
  let shared = U.slack ~required:true ~files (Ok ["F1"; "F2"]) in
  let partial = U.interrupted Slack ~required:true ~files ~in_flight:true in
  let stopped = U.refused Slack ~required:true in
  let discord = U.discord ~required:false ~files (Ok "18446744073709551615") in
  let foreign = U.discord ~required:true ~files (Ok "222") in
  row ~key:"multiple" ~at:2. ~uploads:[shared; partial; stopped] slack;
  row ~key:"multiple" ~at:3. ~uploads:[stopped] slack;
  row ~key:"wrong" ~at:4. ~uploads:[foreign] slack;
  row ~key:"incoming" ~at:5. ~uploads:[shared] (chat Message);
  row ~key:"discord" ~at:6. ~uploads:[discord]
    (A.Chat { channel = Discord { guild_id = Some "88" }; room = None; interaction = Reply Confirmed });
  let hidden_id = U.slack ~required:true ~files (Ok ["F2"; "https://example.invalid/private"]) in
  row ~key:"hidden" ~at:7. ~uploads:[hidden_id] (chat (Post Confirmed));
  let stored = page () in
  let rows = entries (External_activity_message.enrich_page ~base_path stored) in
  check int "one row per operation" 6 (List.length rows);
  check int "reassigned keeper has no receipts" 0
    (List.length (entries (read ~base_path ~readers:[other] None)));
  let uploads index = J.member "uploads" (List.nth rows index) in
  let references batch = J.member "remote_ids" batch in
  check bool "typed references only" true (references (List.hd (J.to_list (uploads 0))) = `Null);
  let media = List.hd (J.to_list (uploads 1)) in
  check bool "one Discord message for both attachments" true
    (references media = `List [`String "18446744073709551615"]
     && J.member "required" media = `Bool false && J.member "count" media = `Int 2);
  check bool "not attached to inbound or cross-service rows" true
    (uploads 2 = `Null && uploads 3 = `Null && uploads 5 = `Null);
  let groups = J.to_list (uploads 4) in
  check (list string) "preserve first receipt with no answer source"
    ["confirmed";"unconfirmed";"not_sent"] (List.map (field "state") groups);
  check bool "only the acknowledged group has file ids" true
    (List.map references groups = [`List [`String "F1";`String "F2"]; `Null; `Null]);
  let latest = A.latest ~base_path ~readers:[keeper] |> Result.get_ok in
  check bool "latest provider result uses the same index" true
    (List.exists (fun row -> J.member "uploads" row = uploads 1) (entries latest));
  let path = Filename.concat directory "external-activity.sqlite3" in
  let sql statement =
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) @@ fun () ->
    let values = ref [] in
    let rc = Sqlite3.exec db ~cb:(fun row _ -> values := row.(0) :: !values) statement in
    if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db);
    !values
  in
  let stored_reports = sql "SELECT batches FROM upload_receipts" in
  check int "only valid outbound rows have batches" 3 (List.length stored_reports);
  check bool "raw provider text is not retained" false
    (List.exists (Option.exists (String_util.string_contains_substring ~needle:"private")) stored_reports);
  check bool "no warning on readable groups" true
    (List.for_all (fun row -> unreadable row = `Null) rows);
  let invalid = {|[{"state":"confirmed","required":true,"count":1},
                   {"state":"confirmed","required":true,"count":1,"remote_ids":["https://invalid/private.pdf"]}]|} in
  List.iter (fun stored ->
    ignore (sql ("UPDATE upload_receipts SET batches='" ^ stored ^ "'") : string option list);
    let visible = entries (page ()) in
    check int "a broken receipt never hides the activity" 6 (List.length visible);
    check bool "unchecked identifiers stay private" true
      (List.for_all (fun row -> J.member "uploads" row = `Null) visible);
    check bool "only the three damaged reports carry a warning" true
      (List.map unreadable visible = [`Bool true; `Bool true; `Null; `Null; `Bool true; `Null]);
    let latest = A.latest ~base_path ~readers:[keeper] |> Result.get_ok in
    check bool "the latest report carries the same warning" true
      (List.exists (fun row -> unreadable row = `Bool true) (entries latest));
    check bool "the unreadable report never leaves storage" false
      (String_util.string_contains_substring ~needle:"private.pdf"
         (Yojson.Safe.to_string (`List [`List visible; latest]))))
    [ invalid; "private.pdf"; "[]"; {|[{"state":"unknown","required":true,"count":1}]|} ];
  List.iter (fun (service, limit) ->
      let set count =
        let json = Printf.sprintf {|[{"state":"confirmed","required":true,"count":%d}]|} count in
        ignore (sql ("UPDATE upload_receipts SET batches='" ^ json
                     ^ "' WHERE activity_id IN (SELECT id FROM activity WHERE service='"
                     ^ service ^ "')") : string option list);
        entries (page ()) |> List.exists (fun row ->
          field "service" row = service && J.member "uploads" row <> `Null)
      in
      check bool "provider limit is valid" true (set limit);
      check bool "an oversized group never reaches the reader" false (set (limit + 1)))
    [ "slack", Slack_rest_client.max_files_per_upload
    ; "discord", Discord_rest_client.max_files_per_message ];
  check bool "prune original receipts" true (A.prune ~base_path ~retention_days:1 = Ok 6);
  check (list (option string)) "cascade to batches" [Some "0"]
    (sql "SELECT count(*) FROM upload_receipts")

let webhook_run_scope () =
  in_workspace @@ fun base_path directory ->
  let read ?(readers = [A.Installation]) installation_id run_id =
    A.webhook_receipts ~base_path ~readers ~installation_id ~run_id in
  let count expected = function
    | Ok rows -> check int "visible receipts" expected (List.length rows)
    | Error _ -> fail "receipt lookup failed" in
  count 0 (read "reports" "desk");
  check int "empty lookup leaves storage absent" 0 (Array.length (Sys.readdir directory));
  A.observe ~base_path ~owner:Installation ~key:"legacy" ~at:1. (webhook Received);
  A.observe ~base_path ~owner:Installation ~key:"legacy" ~at:5. ~webhook_run:"desk" (webhook Received);
  A.observe ~base_path ~owner:Installation ~key:"one" ~at:2. ~webhook_run:"desk" (webhook Received);
  A.observe ~base_path ~owner:Installation ~key:"one" ~at:3. ~webhook_run:"other" (webhook Received);
  A.observe ~base_path ~owner:keeper ~key:"private" ~at:4. ~webhook_run:"desk" (webhook Received);
  count 1 (read "reports" "desk");
  count 0 (read "reports" "other");
  let page = match A.page ~base_path ~readers:[A.Installation] ~before:None with
    | Ok page -> page
    | Error _ -> fail "activity lookup failed" in
  check int "legacy retry and run replacement keep the first rows" 2
    (List.length (entries page));
  count 0 (read "neighbor" "desk");
  count 0 (read ~readers:[] "reports" "desk");
  count 0 (read ~readers:[other] "reports" "desk");
  count 1 (read ~readers:[keeper] "reports" "desk");
  let path = Filename.concat directory "external-activity.sqlite3" in
  Unix.chmod path 0o644;
  check bool "unsafe store fails closed" true (read "reports" "desk" = Error A.Unavailable)

let kept_webhooks_are_marked () =
  in_workspace @@ fun base_path directory ->
  let readers = [A.Installation] in
  let put key at delivery = A.observe ~base_path ~owner:Installation ~key ~at (webhook delivery) in
  let marks () = entries (read ~base_path ~readers None)
    |> List.map (Yojson.Safe.Util.member "kept") in
  put "offered" 1. Received;
  check bool "a store without a kept arrival reads" true (marks () = [`Null]);
  put "refused" 2. Kept;
  put "refused" 3. Received;
  put "offered" 4. Kept;
  check bool "the first arrival's decision stays" true (marks () = [`Bool true; `Null]);
  check (list string) "both were received" ["received"; "received"]
    (List.map (field "state") (entries (read ~base_path ~readers None)));
  (match A.prune ~base_path ~retention_days:1 with
   | Ok removed -> check int "old rows go" 2 removed
   | Error _ -> fail "prune failed");
  let db = Sqlite3.db_open (Filename.concat directory "external-activity.sqlite3") in
  let left = ref "" in
  let rc = Sqlite3.exec db "SELECT count(*) FROM webhook_kept"
    ~cb:(fun row _ -> left := Option.value ~default:"" row.(0)) in
  ignore (Sqlite3.db_close db : bool);
  check bool "the count is read" true (Sqlite3.Rc.is_success rc);
  check string "a mark goes with its row" "0" !left

let latest ~base_path readers =
  match A.latest ~base_path ~readers with
  | Error _ -> fail "could not read latest receipts"
  | Ok view ->
      check string "distinct read contract" "masc.external_activity.latest.v1" (field "schema" view);
      check (option string) "no paging" None (next view);
      entries view

let latest_channels () =
  in_workspace @@ fun base_path directory ->
  let another = A.Keeper { name = "gallery"; principal = "gallery-owner" } in
  let read_latest = latest ~base_path in
  check int "unused connector" 0 (List.length (read_latest [keeper]));
  check int "does not create storage" 0 (Array.length (Sys.readdir directory));
  let put owner key at event = A.observe ~base_path ~owner ~key ~at event in
  put keeper "before" 1. (chat Message);
  put another "studio" 2. (chat Message);
  put another "reply" 3. (chat (Reply Confirmed));
  put keeper "post" 4. (chat (Post Confirmed));
  put keeper "pending" 5. (chat (Reply Unconfirmed));
  put keeper "refused" 6. (chat (Reply Not_sent));
  put keeper "observed" 7. (chat Ambient);
  put keeper "thread" 8. (Chat {channel=Discord {guild_id=Some "G"};room=None;interaction=Message});
  put another "tie-a" 9. (chat (Reply Confirmed));
  put keeper "tie-b" 9. (chat (Reply Confirmed));
  put other "former-owner" 10. (chat Message);
  put other "former-owner-only" 11. (Chat {channel=Imessage;room=None;interaction=Message});
  let readers = [keeper; another; keeper] in
  let rows = read_latest readers in
  let identify row = field "service" row, field "kind" row, field "state" row in
  let events = entries (read ~base_path ~readers None) in
  let expected = List.filter (fun event ->
    List.find (fun row -> identify row = identify event) events = event) events in
  check bool "same winner as timeline, even for ties across principals" true (expected = rows);
  check int "message, observation, post, three reply outcomes and another service" 7 (List.length rows);
  check int "nothing for revoked readers" 0 (List.length (read_latest []));
  check (list string) "same name does not inherit the prior principal"
    ["imessage"; "slack"] (List.map (field "service") (read_latest [other]));
  Unix.chmod (Filename.concat directory "external-activity.sqlite3") 0o644;
  check bool "unreadable is not an unused connector" true (A.latest ~base_path ~readers = Error A.Unavailable)

let webhook_visibility () =
  in_workspace @@ fun base_path _ ->
  let readers = [keeper; A.Installation] in
  let page webhooks before =
    match A.page_with_visibility ~webhooks ~base_path ~readers ~before with
    | Ok page -> page
    | Error _ -> fail "could not read filtered page" in
  let add owner i event =
    A.observe ~base_path ~owner ~key:(string_of_int i) ~at:(float_of_int i) event in
  for i = 1 to 101 do add keeper i (chat Message) done;
  add other 102 (chat (Reply Unconfirmed));
  add A.Installation 103 (webhook (Rejected 401));
  add keeper 104 (webhook Not_dispatched);
  add A.Installation 105 (webhook (Unknown None));
  for i = 106 to 210 do
    if i mod 2 = 0 then add keeper i (webhook (Acknowledged 204))
    else add A.Installation i (webhook Received)
  done;
  let ordinary = page All None in
  check bool "unfiltered first page contains only Webhooks" true
    (List.for_all (fun row -> field "service" row = "webhook") (entries ordinary));
  let last_outcomes = latest ~base_path readers in
  check (list string) "bursts do not hide older failures or the last chat"
    ["confirmed"; "received"; "unconfirmed"; "not_sent"; "rejected"; "received"]
    (List.map (field "state") last_outcomes);
  check string "scoped last chat" "slack" (field "service" (List.nth last_outcomes 5));
  let hidden = page Hidden None in
  check int "chat fills the first page" 100 (List.length (entries hidden));
  check bool "only visible chat" true
    (List.for_all (fun row -> field "service" row = "slack") (entries hidden));
  let last = page Hidden (next hidden) in
  check int "owner's last message" 1 (List.length (entries last));
  check (option string) "last page" None (next last);
  let problems = page Problems None in
  check (list string) "issues and chat share chronological order"
    ["unconfirmed"; "not_sent"; "rejected"; "received"]
    (List.take 4 (List.map (field "state") (entries problems)));
  check int "filter before taking a page" 4 (List.length (entries (page Problems (next problems))));
  check bool "a hidden success cannot anchor a filtered page" true
    (A.page_with_visibility ~webhooks:Problems ~base_path ~readers ~before:(next ordinary)
     = Error A.Invalid_cursor);
  check bool "display preference does not change stored activity" true
    (Yojson.Safe.equal ordinary (read ~base_path ~readers None))

let reception_and_dispatch () =
  in_workspace @@ fun base_path directory ->
  let all = read ~base_path ~readers:[keeper; Installation] in
  check int "empty" 0 (List.length (entries (all None)));
  check int "reads do not create a store" 0 (Array.length (Sys.readdir directory));
  let put owner at event = A.observe ~base_path ~key:"same-event" ~owner ~at event in
  put keeper 1. (chat Message);
  put keeper 10. (chat Message);
  put keeper 2. (chat (Reply Confirmed));
  put other 3. (chat (Reply Unconfirmed));
  put Installation 4. (webhook Received);
  put Installation 5. (webhook (Unknown (Some 503)));
  let rows = entries (all None) in
  check (list string) "one receipt per scoped direction, newest first"
    ["webhook_out"; "webhook_in"; "reply"; "message"] (List.map (field "kind") rows);
  check (list string) "a non-2xx is unconfirmed"
    ["unconfirmed"; "received"; "confirmed"; "received"] (List.map (field "state") rows);
  let first = List.hd rows in
  check int "HTTP result retained" 503 Yojson.Safe.Util.(first |> member "http_status" |> to_int);
  check bool "unassigned webhook" true (Yojson.Safe.Util.member "keeper" first = `Null);
  let own = read ~base_path ~readers:[other] None |> entries in
  check (list string) "same name, different private owner" ["unconfirmed"] (List.map (field "state") own);
  check int "unknown scope" 0 (List.length (entries (read ~base_path ~readers:[] None)));
  let file = Filename.concat directory (Sys.readdir directory).(0) in
  Unix.chmod file 0o644;
  check bool "cannot trust an exposed index" true
    (A.page ~base_path ~readers:[keeper] ~before:None = Error A.Unavailable)

let resumed_reply () =
  in_workspace @@ fun base_path _ ->
  let reply first_seq at outcome =
    let key = External_activity_capture.reply_key ~operation_id:"operation" ~first_seq in
    A.observe ~base_path ~owner:keeper ~key ~at (chat (Reply outcome))
  in
  reply 0 1. Confirmed;
  reply 7 2. Unconfirmed;
  reply 7 3. Confirmed;
  let rows = entries (read ~base_path ~readers:[keeper] None) in
  check (list string) "one outcome per reply, including the resumed segment"
    ["unconfirmed"; "confirmed"] (List.map (field "state") rows)

let continuation () =
  in_workspace @@ fun base_path _ ->
  for i = 1 to 101 do
    A.observe ~base_path ~owner:keeper ~at:10. ~key:(string_of_int i) (chat Ambient)
  done;
  A.observe ~base_path ~owner:other ~at:11. ~key:"hidden" (chat Message);
  let page = read ~base_path ~readers:[keeper] in
  let first = page None in
  let before = next first in
  check int "private rows never consume a slot" 100 (List.length (entries first));
  check bool "has continuation" true (Option.is_some before);
  A.observe ~base_path ~owner:keeper ~at:12. ~key:"new" (chat Message);
  let last = page before in
  check (option string) "end" None (next last);
  let ids = List.map (field "id") (entries first @ entries last) in
  check int "tie order survives concurrent insert" 101 (List.length ids);
  check int "no repeats" 101 (List.length (List.sort_uniq String.compare ids));
  check bool "recheck scope when paging" true
    (A.page ~base_path ~readers:[other] ~before = Error A.Invalid_cursor)

let workspace_cursor () =
  let same_delivery base_path =
    A.observe ~base_path ~owner:keeper ~key:"same-provider-id" ~at:1. (chat Message) in
  let before = in_workspace (fun base_path _ ->
    same_delivery base_path;
    let rows = entries (read ~base_path ~readers:[keeper] None) in
    Some (field "id" (List.hd rows))) in
  in_workspace @@ fun base_path _ ->
  same_delivery base_path;
  check bool "a provider event id can recur in a different workspace" true
    (A.page ~base_path ~readers:[keeper] ~before = Error A.Invalid_cursor)

let interleaved () =
  in_workspace @@ fun base_path _ ->
  for i = 1 to 112 do
    let owner = if i mod 2 = 0 then keeper else other in
    A.observe ~base_path ~owner ~key:(string_of_int i) ~at:(float_of_int i) (chat Message)
  done;
  let page = read ~base_path ~readers:[keeper;other;Installation] in
  let first = page None in
  let remaining = page (next first) in
  let times = List.map (fun json -> Yojson.Safe.Util.(json |> member "ts" |> to_float))
      (entries first @ entries remaining) in
  check (list (float 0.)) "global newest first across scopes"
    (List.init 112 (fun i -> float_of_int (112 - i))) times

let linked_history () =
  in_workspace @@ fun base_path directory ->
  let readers = [keeper; other; A.Installation] in
  let from readers id before = A.from_receipt ~id ~base_path ~readers ~before in
  let missing = String.make 64 'a' in
  check bool "absent and unauthorized links both fail" true
    (from readers missing None = Error Invalid_cursor && from [] missing None = Error Invalid_cursor);
  check bool "reading a link does not initialize storage" false
    (Sys.file_exists (Filename.concat directory "external-activity.sqlite3"));
  let add owner key at event = A.observe ~base_path ~owner ~key ~at event in
  let team = chat ~team_id:"A" in
  for i = 1 to A.page_size + 1 do
    add keeper (string_of_int i) (float_of_int i) (team Message)
  done;
  let pick owner = field "id" (List.hd (entries (read ~base_path ~readers:[owner] None))) in
  add keeper "old issue" 500. (team (Reply Not_sent));
  let anchor = pick keeper in
  add keeper "different team" 410. (chat ~team_id:"B" Message);
  add keeper "unknown team" 420. (chat Message);
  add keeper "other room" 430. (Chat {channel=Slack {team_id=Some "A"}; room=Some "announcements"; interaction=Message});
  add keeper "another service" 440. (Chat {channel=Discord {guild_id=Some "A"}; room=Some "team"; interaction=Message});
  add other "reused name" 450. (team Message);
  let different = pick other in
  add keeper "newer reply" 501. (team (Reply Confirmed));
  let newer = pick keeper in
  for i = 1 to A.page_size + 1 do
    add Installation ("burst-" ^ string_of_int i) 502. (webhook Received)
  done;
  let ordinary = entries (read ~base_path ~readers None) in
  check bool "an installation is never a chat record" true
    (A.chat_receipt ~id:(field "id" (List.hd ordinary)) ~base_path ~readers = Error A.Invalid_cursor);
  check bool "the ordinary page only contains Webhooks" true
    (List.for_all (fun row -> field "service" row = "webhook") ordinary);
  let page id before = match from readers id before with
    | Ok value -> value
    | Error _ -> fail "authorized receipt history was unavailable" in
  let first = page anchor None in
  check string "the linked row leads" anchor (field "id" (List.hd (entries first)));
  let older = page anchor (next first) in
  let times = entries first @ entries older |> List.map (fun row -> Yojson.Safe.Util.(member "ts" row |> to_float)) in
  check (list (float 0.)) "the original room, tenant, owner and service across both pages"
    (500. :: List.init (A.page_size + 1) (fun n -> float_of_int (A.page_size + 1 - n))) times;
  List.iter (fun id ->
    check bool "a continuation cannot leave the anchored history" true
      (from readers anchor (Some id) = Error Invalid_cursor))
    [newer; different; field "id" (List.hd ordinary); missing];
  check bool "the original owner is checked again for older pages" true
    (from [other] anchor (next first) = Error Invalid_cursor);
  check bool "an authorized continuation does not grant access to a missing start" true
    (from readers missing (next first) = Error Invalid_cursor);
  let tied = page (field "id" (List.nth ordinary 1)) None in
  check (list string) "equal timestamps start at the selected id in stable order"
    (List.map (field "id") (List.tl ordinary))
    (List.map (field "id") (List.take (A.page_size - 1) (entries tied)))

let linked_port () =
  in_workspace @@ fun base_path _ ->
  let readers = [keeper; A.Installation] in
  let add owner key at event = A.observe ~owner ~base_path ~key ~at event in
  add keeper "first" 1. (webhook (Acknowledged 204));
  add other "unreadable" 2. (webhook Not_dispatched);
  add Installation "another port" 3. (Webhook {installation="reports"; binding="beta"; delivery=Received});
  add Installation "different installation" 4. (Webhook {installation="other"; binding="release"; delivery=Received});
  add Installation "reject" 5. (webhook (Rejected 401));
  let recent = entries (read ~base_path ~readers None) in
  let id = field "id" (List.hd recent) in
  let from readers before = A.from_receipt ~id ~base_path ~readers ~before in
  check bool "a personal view cannot use an installation link" true
    (from [keeper] None = Error Invalid_cursor);
  check bool "a visible row on a different port is not a cursor" true
    (from readers (Some (field "id" (List.nth recent 2))) = Error Invalid_cursor);
  match from readers None with
  | Error _ -> fail "expected a Webhook history"
  | Ok page ->
      check (list string) "port history across allowed owners" ["rejected"; "confirmed"]
        (List.map (field "state") (entries page))

let tenant_identity () =
  in_workspace @@ fun base_path _ ->
  let put ?team_id ~owner at =
    A.observe ~base_path ~owner ~key:"event-id" ~at (chat ?team_id Message) in
  put ~team_id:"T1" ~owner:keeper 1.;
  put ~team_id:"T2" ~owner:keeper 2.;
  put ~team_id:"T1" ~owner:keeper 3.;
  put ~team_id:"T2" ~owner:other 4.;
  put ~owner:keeper 5.;
  let rows = entries (read ~base_path ~readers:[keeper] None) in
  check (list (option string)) "same channel and event, separate teams and private owners"
    [None; Some "T2"; Some "T1"]
    (List.map (fun row -> Yojson.Safe.Util.(row |> member "tenant_id" |> to_string_option)) rows)

let webhook_diagnostics_and_v0_migration () =
  in_workspace @@ fun base_path directory ->
  (* Seed a legacy v0 database (no receipt_id/detail columns, user_version = 0). *)
  let db_path = Filename.concat directory "external-activity.sqlite3" in
  let fd = Unix.openfile db_path [Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC] 0o600 in
  Unix.close fd;
  let db = Sqlite3.db_open ~mode:`NO_CREATE db_path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
    let rc = Sqlite3.exec db {|
      CREATE TABLE activity (
        id TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(32)))),
        event_key TEXT UNIQUE NOT NULL, scope TEXT NOT NULL, at REAL NOT NULL CHECK(at>0),
        service TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL,
        label TEXT, installation TEXT, http INTEGER
      ) STRICT;
      INSERT INTO activity(event_key,scope,at,service,kind,state,label,installation,http)
        VALUES ('legacy-key-1','installation',10.0,'webhook','webhook_in','received','incoming','webhook',NULL);
    |} in
    if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db));
  (* Read-only page on v0 succeeds without modifying schema. *)
  let legacy_rows = entries (read ~base_path ~readers:[Installation] None) in
  check int "legacy v0 row readable" 1 (List.length legacy_rows);
  check bool "legacy row emits null receipt_id" true
    (Yojson.Safe.Util.member "receipt_id" (List.hd legacy_rows) = `Null);
  let legacy_id = field "id" (List.hd legacy_rows) in
  let linked () = A.from_receipt ~base_path ~readers:[Installation] ~id:legacy_id ~before:None in
  let check_link () = match linked () with
    | Ok page -> check (list string) "the same link starts with the original event" [legacy_id]
        (List.map (field "id") (entries page))
    | Error _ -> fail "could not open the original receipt" in
  check_link ();
  (* The first write updates the schema and preserves the original row. *)
  let event_id = "webhook:" ^ String.make 64 'a' in
  A.observe ~base_path ~owner:Installation ~key:"v1-in" ~at:20. ~receipt_id:event_id (webhook Received);
  A.observe ~base_path ~owner:Installation ~key:"v1-rej" ~at:30. ~detail:A.Signature_invalid (webhook (Rejected 401));
  A.observe ~base_path ~owner:Installation ~key:"v1-to" ~at:40. ~detail:A.Timeout (webhook (Unknown None));
  let rows = entries (read ~base_path ~readers:[Installation] None) in
  check int "all 4 rows present after migration" 4 (List.length rows);
  check (list string) "kinds newest first"
    ["webhook_out"; "webhook_rejected"; "webhook_in"; "webhook_in"] (List.map (field "kind") rows);
  check (option string) "timeout detail code" (Some "timeout")
    Yojson.Safe.Util.(List.nth rows 0 |> member "detail" |> to_string_option);
  check (option string) "rejected detail code" (Some "signature_invalid")
    Yojson.Safe.Util.(List.nth rows 1 |> member "detail" |> to_string_option);
  check int "rejected http status" 401
    Yojson.Safe.Util.(List.nth rows 1 |> member "http_status" |> to_int);
  check_link ();
  check (option string) "received receipt_id retained" (Some event_id)
    Yojson.Safe.Util.(List.nth rows 2 |> member "receipt_id" |> to_string_option)

let continuation_tenants () =
  in_workspace @@ fun base_path _ ->
  let continuation = Keeper_continuation_channel.slack_direct_message ~sender_team_id:None
    ~direct_messages_team_id:"T123" ~team_id:(Some "T456")
    ~channel_id:"D1" ~thread_ts:None ~user_id:"U1" |> Result.get_ok in
  let put service channel_id at interaction =
    let channel = External_activity_capture.post_channel service ~channel_id (Some continuation) in
    A.observe ~base_path ~owner:keeper ~key:(string_of_float at) ~at
      (A.Chat {channel; room = None; interaction}) in
  put `Slack "D1" 1. (Reply Confirmed);
  put `Slack "D1" 2. (Post Confirmed);
  put `Slack "D2" 3. (Post Confirmed);
  put `Discord "D1" 4. (Post Confirmed);
  let rows = entries (read ~base_path ~readers:[keeper] None) in
  check (list (option string)) "only the matching provider and channel get the DM workspace"
    [None; None; Some "T123"; Some "T123"]
    (List.map (fun row -> Yojson.Safe.Util.(row |> member "tenant_id" |> to_string_option)) rows);
  check bool "no DM address recorded" true
    (List.for_all (fun row -> Yojson.Safe.Util.member "label" row = `Null) rows)

let visibility_upgrade () =
  in_workspace @@ fun base_path directory ->
  let path = Filename.concat directory "external-activity.sqlite3" in
  let sql ?cb query =
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
      let rc = Sqlite3.exec db ?cb query in
      if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db)) in
  let values query =
    let rows = ref [] in
    sql ~cb:(fun row _ -> rows := row.(0) :: !rows) query;
    List.rev !rows in
  let add key at event = A.observe ~base_path ~owner:keeper ~key ~at event in
  add "chat" 1. (chat ~team_id:"T1" Message);
  add "issue" 2. (webhook (Rejected 401));
  add "delivery" 3. (webhook Received);
  add "older-delivery" 0.5 (webhook Received);
  let index () = values "SELECT name FROM pragma_index_list('activity') WHERE name='by_scope_outcome'" in
  let expected = latest ~base_path [keeper] in
  sql "DROP INDEX by_scope_outcome";
  check bool "pre-index v3 reads the same latest outcomes" true
    (latest ~base_path [keeper] = expected);
  check (list (option string)) "v3 read stays read-only" [] (index ());
  add "delivery" 3. (webhook Received);
  check (list (option string)) "v3 write installs the access path" [Some "by_scope_outcome"] (index ());
  (* v2 has exactly the same rows and only the unfiltered scope index. *)
  sql "DROP INDEX by_scope_outcome; DROP INDEX IF EXISTS by_scope_problems; DROP INDEX IF EXISTS by_scope_hidden; PRAGMA user_version=2;";
  let previous = read ~base_path ~readers:[keeper] None in
  check bool "v2 reads the same latest outcomes" true (latest ~base_path [keeper] = expected);
  check (list (option string)) "read keeps v2 unchanged" [Some "2"] (values "PRAGMA user_version");
  check (list (option string)) "no index created on read" []
    (values "SELECT name FROM pragma_index_list('activity') WHERE partial=1");
  add "delivery" 3. (webhook Received);
  check (list (option string)) "upgrade recorded after the first write" [Some "3"] (values "PRAGMA user_version");
  check bool "index migration preserves every id and tenant" true
    (Yojson.Safe.equal previous (read ~base_path ~readers:[keeper] None));
  (* INDEXED BY rejects indexes whose predicate cannot serve the requested view. *)
  check (list (option string)) "chat and failed deliveries" [Some "rejected"; Some "received"]
    (values "SELECT state FROM activity INDEXED BY by_scope_problems \
             WHERE (service <> 'webhook' OR state NOT IN ('received','confirmed')) ORDER BY at DESC");
  check (list (option string)) "only chat" [Some "slack"]
    (values "SELECT service FROM activity INDEXED BY by_scope_hidden WHERE service <> 'webhook'")

let tenant_upgrade () =
  in_workspace @@ fun base_path directory ->
  let path = Filename.concat directory "external-activity.sqlite3" in
  let use_db f =
    let db = Sqlite3.db_open path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () -> f db) in
  use_db (fun db ->
    Unix.chmod path 0o600;
    let rc = Sqlite3.exec db {|
      CREATE TABLE activity (
        id TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(32)))),
        event_key TEXT UNIQUE NOT NULL, scope TEXT NOT NULL, at REAL NOT NULL,
        service TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL,
        label TEXT, installation TEXT, http INTEGER, receipt_id TEXT, detail TEXT
      ) STRICT;
      INSERT INTO activity(event_key,scope,at,service,kind,state,label,installation,http,detail)
        VALUES ('e','installation',10.0,'webhook','webhook_rejected','rejected','deploy','ops',401,'signature_invalid');
      PRAGMA user_version=1;
    |} in
    if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db));
  let all () = entries (read ~base_path ~readers:[Installation; keeper] None) in
  let old = List.hd (all ()) in
  check bool "latest can read the previous format without upgrading" true
    (latest ~base_path [Installation; keeper] = [old]);
  check string "v1 detail" "signature_invalid" (field "detail" old);
  check bool "no invented tenant" true (Yojson.Safe.Util.member "tenant_id" old = `Null);
  use_db (fun db ->
    let rc = Sqlite3.exec db ~cb:(fun row _ ->
      check (option string) "read has not upgraded the database" (Some "1") row.(0)) "PRAGMA user_version" in
    if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db));
  A.observe ~base_path ~owner:keeper ~at:20. ~key:"new" (chat ~team_id:"T1" Message);
  match all () with
  | [fresh; previous] ->
      check string "new team" "T1" (field "tenant_id" fresh);
      check bool "old id and receipt preserved" true (Yojson.Safe.equal old previous)
  | _ -> fail "upgrade lost a receipt"

let decision_history () =
  in_workspace @@ fun base_path directory ->
  let load readers before = A.settlements ~base_path ~readers ~before in
  let page readers before = match load readers before with
    | Ok result -> result
    | Error _ -> fail "decision history unavailable" in
  check int "new workspace" 0 (List.length (entries (page [keeper] None)));
  check int "read never creates storage" 0 (Array.length (Sys.readdir directory));
  A.observe ~base_path ~owner:keeper ~key:"chat" ~at:2. (chat Message);
  check int "old receipt-only DB" 0 (List.length (entries (page [keeper] None)));
  let add owner i outcome =
    A.observe_settlement ~base_path ~owner ~approval_id:(string_of_int i)
      ~tool:"github_get_pr_info" ~asked_at:1. ~at:(float_of_int i) outcome in
  for i = 1 to 101 do add keeper i Keeper_chat_events.Answered_deny done;
  add keeper 101 Answered_approve;
  add other 102 Timed_out;
  let current = page [keeper; Installation] None in
  let admitted = entries current in
  check int "decisions are independently paged" 100 (List.length admitted);
  let latest = List.hd admitted in
  check string "the visible owner, not an identical engine name" "101" (field "approval_id" latest);
  check string "the first observation wins" "deny" (field "outcome" latest);
  check (list string) "allowlist"
    ["approval_id"; "asked_at"; "id"; "keeper"; "outcome"; "tool"; "ts"]
    (Yojson.Safe.Util.keys latest |> List.sort String.compare);
  let cursor = next current in
  check int "remaining" 1 (List.length (entries (page [keeper] cursor)));
  check bool "scope-bound cursor" true (load [other] cursor = Error Invalid_cursor);
  check bool "a decision cursor cannot read receipts" true
    (A.page ~base_path ~readers:[keeper] ~before:cursor = Error Invalid_cursor);
  check int "decisions do not crowd out receipts" 1
    (List.length (entries (read ~base_path ~readers:[keeper] None)))

let identity_history () = in_workspace @@ fun base_path _ ->
  let write ~owner ~approval_id remote_name =
    A.observe_gate_identity ~base_path ~owner ~approval_id ~provider_id:"atlassian" ~remote_name
  in
  let read requests = A.gate_identities ~base_path requests in
  check int "older Gate rows have no inferred provider" 0 (List.length (read [keeper, "id"]));
  check bool "new observation invalidates Gate" true
    (write ~owner:keeper ~approval_id:"id" "addCommentToJiraIssue");
  check bool "duplicate is quiet" false (write ~owner:keeper ~approval_id:"id" "second");
  check bool "invalid label is quiet" false (write ~owner:keeper ~approval_id:"bad" "do not echo arguments");
  check bool "no public identity observation" false (write ~owner:Installation ~approval_id:"id" "public");
  check int "a different principal cannot resolve a reused name or public scope" 0
    (List.length (read [other, "id"; keeper, "bad"; Installation, "id"]));
  let rows = read [keeper, "absent"; keeper, "id"; other, "id"] in
  check int "exact private lookup" 1 (List.length rows);
  let row = List.hd rows in
  check (list string) "metadata only" ["approval_id"; "keeper"; "provider_id"; "remote_name"]
    (List.sort String.compare (Yojson.Safe.Util.keys row));
  check string "first service label" "addCommentToJiraIssue" (field "remote_name" row)

(* A source is an address of the Keeper's own record, kept in a table of its
   own. The first write that carries one leaves earlier rows, cursors,
   decisions, service names and latest times as they were. *)
let chat_sources () =
  in_workspace @@ fun base_path directory ->
  let path = Filename.concat directory "external-activity.sqlite3" in
  let values query =
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
      let rows = ref [] in
      let rc = Sqlite3.exec db ~cb:(fun row _ -> rows := Array.to_list row :: !rows)
        ("PRAGMA foreign_keys=ON; " ^ query) in
      if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db);
      List.rev !rows) in
  let sources () = values "SELECT kind,event_id,operation_id,turn_ref,message_id FROM message_sources ORDER BY kind" in
  let has_table () =
    values "SELECT name FROM sqlite_master WHERE name='message_sources'" <> [] in
  let discord interaction = A.Chat { channel = Discord { guild_id = Some "G" }; room = Some "general"; interaction } in
  let add ?source ?(owner = keeper) key at event = A.observe ~base_path ~owner ~key ~at ?source event in
  add "older" 2. (chat Message);
  add "sent" 3. (discord (Reply Confirmed));
  for i = 1 to 101 do add (Printf.sprintf "page-%d" i) (10. +. float_of_int i) (chat Ambient) done;
  A.observe_settlement ~base_path ~owner:keeper ~approval_id:"approval" ~tool:"github_get_pr_info"
    ~asked_at:1. ~at:4. Keeper_chat_events.Answered_approve;
  ignore (A.observe_gate_identity ~base_path ~owner:keeper ~approval_id:"approval"
    ~provider_id:"atlassian" ~remote_name:"addCommentToJiraIssue" : bool);
  let first = read ~base_path ~readers:[keeper] None in
  let rest = read ~base_path ~readers:[keeper] (next first) in
  let decisions = A.settlements ~base_path ~readers:[keeper] ~before:None in
  let services = A.gate_identities ~base_path [keeper, "approval"] in
  let latest_before = latest ~base_path [keeper] in
  check bool "reads and source-less writes leave no table" false (has_table ());
  let attention = A.Attention { event_id = "evt-1" } in
  add ~source:attention "evt-1" 1. (chat Message);
  check bool "the first sourced write adds the table" true (has_table ());
  check (list (list (option string))) "an inbound row keeps its attention item"
    [[Some "attention"; Some "evt-1"; None; None; None]] (sources ());
  check bool "the newest page is unchanged" true (read ~base_path ~readers:[keeper] None = first);
  check bool "an older cursor still reads its rows" true
    (List.length (entries (read ~base_path ~readers:[keeper] (next first))) = List.length (entries rest) + 1);
  check bool "decisions stay" true (A.settlements ~base_path ~readers:[keeper] ~before:None = decisions);
  check bool "service names stay" true (A.gate_identities ~base_path [keeper, "approval"] = services);
  check bool "latest times stay" true (latest ~base_path [keeper] = latest_before);
  let first_source = sources () in
  add ~source:(A.Attention { event_id = "evt-other" }) "evt-1" 5. (chat Message);
  check bool "a retry keeps the first source" true (sources () = first_source);
  let rows () = List.length (values "SELECT id FROM activity") in
  let before = rows () in
  add ~source:attention "wrong-kind" 6. (chat (Reply Confirmed));
  add ~source:attention "telegram" 6. (A.Chat { channel = Telegram; room = None; interaction = Message });
  add ~source:(A.Attention { event_id = "" }) "empty" 6. (chat Message);
  add ~source:(A.Operation_reply { operation_id = "op"; turn_ref = "" }) "no-turn" 6. (discord (Reply Confirmed));
  add ~owner:Installation ~source:attention "public" 6. (webhook Received);
  check int "a source that does not fit is left out, never its row" (before + 5) (rows ());
  check bool "and nothing points at those rows" true (sources () = first_source);
  (* The row and its source commit together or not at all. *)
  ignore (values "ALTER TABLE message_sources RENAME TO message_sources_kept; CREATE TABLE message_sources (x TEXT)");
  add ~source:attention "rolled-back" 6. (chat Message);
  check int "a failed source write takes its row back" (before + 5) (rows ());
  ignore (values "DROP TABLE message_sources; ALTER TABLE message_sources_kept RENAME TO message_sources");
  add ~source:(A.Operation_reply { operation_id = "op"; turn_ref = "trace#3" }) "reply" 7. (discord (Reply Confirmed));
  add ~source:(A.Posted_message { message_id = "row-1" }) "post" 8. (discord (Post Confirmed));
  check (list (list (option string))) "replies and posts keep their own address"
    [[Some "attention"; Some "evt-1"; None; None; None];
     [Some "post"; None; None; None; Some "row-1"];
     [Some "reply"; None; Some "op"; Some "trace#3"; None]] (sources ());
  ignore (values "DELETE FROM activity WHERE id IN (SELECT activity_id FROM message_sources WHERE kind='post')");
  check int "a source goes with its row" 2 (List.length (sources ()))

(* The first reference table, [chat_sources], is left to older binaries: the
   store keeps format 3, so a rolled-back server still reads and writes it,
   and this binary neither reads nor changes it. *)
let first_reference_table_untouched () =
  in_workspace @@ fun base_path directory ->
  let path = Filename.concat directory "external-activity.sqlite3" in
  let values query =
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
      let rows = ref [] in
      let rc = Sqlite3.exec db ~cb:(fun row _ -> rows := Array.to_list row :: !rows)
        ("PRAGMA foreign_keys=ON; " ^ query) in
      if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db);
      List.rev !rows) in
  A.observe ~base_path ~owner:keeper ~key:"old" ~at:1. (chat Message);
  ignore (values {|
    CREATE TABLE chat_sources (
      activity_id TEXT PRIMARY KEY REFERENCES activity(id) ON DELETE CASCADE,
      kind TEXT NOT NULL,
      event_id TEXT, operation_id TEXT, first_seq INTEGER, last_seq INTEGER, execution_id TEXT,
      CHECK (CASE kind
        WHEN 'attention' THEN event_id IS NOT NULL AND event_id <> ''
          AND operation_id IS NULL AND first_seq IS NULL AND last_seq IS NULL AND execution_id IS NULL
        ELSE 0 END)
    ) STRICT;
    INSERT INTO chat_sources(activity_id,kind,event_id) SELECT id,'attention','evt-old' FROM activity;|});
  let old_id = match values "SELECT id FROM activity" with
    | [[Some id]] -> id
    | _ -> fail "one activity row" in
  let first_table () = values "SELECT activity_id,kind,event_id FROM chat_sources" in
  let before = first_table () in
  check bool "a row known only to the first table has no source" true
    (A.chat_sources ~base_path [old_id] = Ok []);
  A.observe ~base_path ~owner:keeper ~key:"evt-new" ~at:2.
    ~source:(A.Attention { event_id = "evt-new" }) (chat Message);
  check (list (list (option string))) "the format stays 3" [[Some "3"]] (values "PRAGMA user_version");
  check bool "the first table is unchanged" true (first_table () = before);
  check (list (list (option string))) "the new source is in the new table" [[Some "evt-new"]]
    (values "SELECT event_id FROM message_sources")

let same_event_in_two_workspaces () =
  Eio_main.run @@ fun _ ->
  let module Attention = Keeper_external_attention in
  let base_path = Filename.temp_dir "activity-places-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Unix.mkdir (Common.masc_dir_from_base_path ~base_path) 0o700;
  let event_id = Attention.event_id_of_dedupe_key "slack:slack:channel:C:1.0" in
  let path = Attention.attention_path ~base_path ~keeper_name:"studio" in
  Fs_compat.mkdir_p (Filename.dirname path);
  let record id team content_preview =
    let item : Attention.item =
      { event_id = id; dedupe_key = id; keeper_name = "studio";
        conversation = { conversation_id = "slack:channel:C"; surface = Surface_ref.Slack {
          team_id = Some team; channel_id = "C"; channel_name = Some "team"; thread_ts = None } };
        external_message = None; source_label = "slack";
        actor = { actor_id = Some "U"; display_name = None;
                  authority = Keeper_chat_store.External; account = None };
        urgency = Mention; content_preview; content_ref = None; received_at = 1.; metadata = []; attachments = None } in
    Fs_compat.append_jsonl path (Attention.event_to_json (Attention.Recorded item)) in
  (* Legacy logs could hold two rows for the same event_id across workspaces. *)
  record event_id "A" "first";
  record event_id "B" "second";
  List.iteri (fun index team_id ->
    A.observe ~base_path ~owner:keeper ~key:event_id ~at:(float_of_int (index + 1))
      ~source:(A.Attention { event_id }) (chat ~team_id Message)) ["A"; "B"; "C"];
  let page = read ~base_path ~readers:[keeper] None |> External_activity_message.enrich_page ~base_path in
  let open Yojson.Safe.Util in
  check (list (pair string (option string))) "resolve each workspace against its own original"
    ["withheld", None; "shown", Some "second"; "shown", Some "first"]
    (List.map (fun entry ->
       let message = member "message" entry in
       field "status" message, member "text" message |> to_string_option) (entries page))

let chat_messages () =
  Eio_main.run @@ fun _ ->
  let module Attention = Keeper_external_attention in
  let base_path = Filename.temp_dir "external-activity-message-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let directory = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir directory 0o700;
  let secrets = List.fold_left Filename.concat directory ["secrets"; "studio"; "env"] in
  Fs_compat.mkdir_p secrets;
  let secret name value =
    Out_channel.with_open_bin (Filename.concat secrets name) (fun file -> output_string file value) in
  secret "SERVICE_KEY" "studio.private!";
  let record id content =
    let item : Attention.item =
      { event_id = id; dedupe_key = id; keeper_name = "studio";
        conversation = { conversation_id = "C"; surface = Surface_ref.Discord {
          guild_id = Some "G"; channel_id = "C"; channel_name = Some "general";
          parent_channel_id = None; thread_id = None } };
        external_message = None; source_label = "discord";
        actor = { actor_id = Some "U"; display_name = Some "Mina";
                  authority = Keeper_chat_store.External; account = None };
        urgency = Direct_message; content_preview = content; content_ref = None;
        received_at = 1.; metadata = []; attachments = None } in
    match Attention.record_original ~base_path item with
    | Ok (`Recorded _) -> ()
    | Ok (`Duplicate _) | Error _ -> fail "attention item not recorded" in
  let add ?(guild = "G") ?source key at =
    A.observe ~base_path ~owner:keeper ~key ~at
      ?source:(Option.map (fun event_id -> A.Attention { event_id }) source)
      (A.Chat { channel = Discord { guild_id = Some guild }; room = Some "general"; interaction = Message }) in
  let long_line = String.concat "" (List.init 200 (fun _ -> "가")) in
  record "long" (long_line ^ "\n\tend studio.private! https://example.org/inbox#hidden");
  record "secret" "  https://example.org/ref?opaque=hidden the key is studio.private!  ";
  record "attachment" "";
  record "later" "and later.private!";
  secret "LATER_KEY" "later.private!";
  add "before sources" 1.;
  add ~source:"long" "long" 2.;
  add ~source:"secret" "secret" 3.;
  add ~source:"attachment" "attachment" 4.;
  add ~source:"deleted" "deleted" 5.;
  add ~guild:"elsewhere" ~source:"long" "long" 6.;
  add ~source:"later" "later" 7.;
  let page = read ~base_path ~readers:[keeper] None in
  let enrich () = External_activity_message.enrich_page ~base_path page in
  let shown text truncated =
    Some (`Assoc ["status", `String "shown"; "author", `String "Mina"; "author_id", `String "U";
                  "text", `String text; "truncated", `Bool truncated; "writer", `String "sender"]) in
  let status value = Some (`Assoc ["status", `String value]) in
  let messages page = List.map (fun entry -> List.assoc_opt "message" (Yojson.Safe.Util.to_assoc entry)) (entries page) in
  let expected = [
    shown "and [REDACTED]" false; status "withheld"; status "missing"; shown "" false;
    shown "https://example.org/ref?… the key is [REDACTED]" false;
    shown (String.concat "" (List.init 160 (fun _ -> "가"))) true; None ] in
  check bool "each row says what its own record says" true (messages (enrich ()) = expected);
  let expand readers index =
    let id = field "id" (List.nth (entries page) index) in
    External_activity_message.full_message ~base_path ~readers ~id
  in
  let full i =
    match expand [keeper] i with
    | Error _ -> fail "visible receipt rejected"
    | Ok exact ->
      check (option string) "no neighbouring page" None (next exact);
      match messages exact with
      | [one] -> one
      | _ -> fail "expected one message"
  in
  check bool "single masked message keeps spacing beyond the preview" true
    (full 5 = shown (long_line ^ "\n\tend [REDACTED] https://example.org/inbox#…") false);
  check bool "different workspace stays withheld" true (full 1 = status "withheld");
  check bool "missing link is never filled from another record" true (Option.is_none (full 6));
  List.iter (fun readers ->
    check bool "ownership checked on every expansion" true
      (expand readers 5 = Error A.Invalid_cursor))
    [ []; [other]; [A.Installation] ];
  let without_messages = function
    | `Assoc fields -> `Assoc (List.map (function
        | "entries", `List rows -> "entries", `List (List.map (fun row ->
            `Assoc (List.remove_assoc "message" (Yojson.Safe.Util.to_assoc row))) rows)
        | pair -> pair) fields)
    | json -> json in
  check bool "rows, order and cursor are unchanged" true (without_messages (enrich ()) = page);
  check int "another owner of the same name has no row to read from" 0
    (List.length (entries (External_activity_message.enrich_page ~base_path
       (read ~base_path ~readers:[other] None))));
  Sys.remove (Filename.concat secrets "SERVICE_KEY");
  check bool "a secret taken away later stays masked" true (messages (enrich ()) = expected);
  (* A record that cannot be read now leaves the page as it was, and the next
     read tries again. *)
  let log = Attention.attention_path ~base_path ~keeper_name:"studio" in
  let kept = In_channel.with_open_bin log In_channel.input_all in
  let rewrite text = Out_channel.with_open_bin log (fun file -> output_string file text) in
  rewrite (kept ^ "not json\n");
  check bool "an unreadable record leaves the page alone" true (enrich () = page);
  rewrite kept;
  check bool "and is read again" true (messages (enrich ()) = expected);
  Sys.remove log;
  check bool "expanding a deleted record reads no cached text" true (full 5 = status "missing");
  check bool "a deleted record takes its text with it" true
    (messages (enrich ()) = List.map (Option.map (fun _ -> `Assoc ["status", `String "missing"])) expected)

(* An inbound row shows what was written, not the file lines the Keeper reads,
   and lists the files beside it. *)
let inbound_files () =
  Eio_main.run @@ fun _ ->
  let module Attention = Keeper_external_attention in
  let base_path = Filename.temp_dir "external-activity-files-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let directory = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir directory 0o700;
  let secrets = List.fold_left Filename.concat directory ["secrets"; "studio"; "env"] in
  Fs_compat.mkdir_p secrets;
  let secret_file = Filename.concat secrets "SERVICE_KEY" in
  Out_channel.with_open_bin secret_file (fun file -> output_string file "studio.private!");
  let record id ~written content attachments =
    let item : Attention.item =
      { event_id = id; dedupe_key = id; keeper_name = "studio";
        conversation = { conversation_id = "C"; surface = Surface_ref.Discord {
          guild_id = Some "G"; channel_id = "C"; channel_name = Some "general";
          parent_channel_id = None; thread_id = None } };
        external_message = None; source_label = "discord";
        actor = { actor_id = Some "U"; display_name = Some "Mina";
                  authority = Keeper_chat_store.External; account = None };
        urgency = Direct_message; content_preview = content; content_ref = None;
        received_at = 1.; metadata = []; attachments } in
    match Attention.record_original ~activity_text:written ~base_path item with
    | Ok (`Recorded _) -> ()
    | Ok (`Duplicate _) | Error _ -> fail "attention item not recorded" in
  let cat = Attention.attachment ~name:(Some "cat.png") ~media_type:(Some "image/png") ~bytes:(Some 68) in
  let key = Attention.attachment ~name:(Some "studio.private!.txt") ~media_type:None ~bytes:None in
  record "photo" ~written:"사진이에요" "사진이에요\n[file] cat.png (68 bytes, image/png)" (Some [cat]);
  record "alone" ~written:"" "[file] cat.png (68 bytes, image/png)" (Some [cat]);
  record "plain" ~written:"그냥 글" "그냥 글" (Some []);
  record "named" ~written:"" "[file] studio.private!.txt" (Some [key]);
  List.iteri (fun index key ->
    A.observe ~base_path ~owner:keeper ~key ~at:(float_of_int (index + 1)) ~source:(A.Attention { event_id = key })
      (A.Chat { channel = Discord { guild_id = Some "G" }; room = Some "general"; interaction = Message }))
    ["photo"; "alone"; "plain"; "named"];
  (* The name was masked when the file arrived: a secret taken away later
     does not bring it back. *)
  Sys.remove secret_file;
  let page = read ~base_path ~readers:[keeper] None |> External_activity_message.enrich_page ~base_path in
  let file = `Assoc ["name", `String "cat.png"; "media_type", `String "image/png"; "bytes", `Int 68] in
  let masked = `Assoc ["name", `String "[REDACTED].txt"; "media_type", `Null; "bytes", `Null] in
  let shown text files =
    `Assoc ["status", `String "shown"; "author", `String "Mina"; "author_id", `String "U";
            "text", `String text; "truncated", `Bool false; "writer", `String "sender";
            "attachments", `List files] in
  check (list string) "the written text beside its files"
    (List.map Yojson.Safe.to_string
       [shown "" [masked]; shown "그냥 글" []; shown "" [file]; shown "사진이에요" [file]])
    (List.map (fun entry -> Yojson.Safe.to_string (Yojson.Safe.Util.member "message" entry)) (entries page))

let slack_inbound_files () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let module Attention = Keeper_external_attention in
  let module Chat = Keeper_chat_store in
  let base_path = Filename.temp_dir "external-activity-slack-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Unix.mkdir (Common.masc_dir_from_base_path ~base_path) 0o700;
  let store = Attachment_store.create ~base_path in
  let name = Some "notes.txt" in
  let meta =
    match Attachment_store.put ~declared_mime:"text/plain" ?filename:name
      ~origin:Attachment_store.Connector_inbound ~created_by:"studio"
      ~retention:Attachment_store.Durable store ~bytes:"notes" with
    | Ok meta -> meta
    | Error err -> fail (Attachment_store.put_error_to_string err) in
  let file = Attention.attachment ~name
      ~media_type:(Some (Attachment_store.mime_type_of_content meta.content)) ~bytes:(Some meta.bytes) in
  let surface ~team ~channel thread_ts =
    Surface_ref.Slack { team_id = Some team; channel_id = channel; channel_name = Some "team"; thread_ts } in
  let record ?(team = "T") ?(channel = "C") ?(author = "U") ?accepted_id
      id message_id observed_thread accepted_thread =
    let observed = surface ~team:"T" ~channel:"C" observed_thread in
    let item : Attention.item =
      { event_id = id; dedupe_key = id; keeper_name = "studio";
        conversation = { conversation_id = "slack:channel:C"; surface = observed };
        external_message = Some { surface = observed; message_id; reply_to_message_id = observed_thread };
        source_label = "slack";
        actor = { actor_id = Some "U"; display_name = None; authority = Chat.External; account = None };
        urgency = Mention; content_preview = id; content_ref = None; received_at = 1.;
        metadata = []; attachments = Some [file] } in
    (match Attention.record_original ~base_path item with
     | Ok (`Recorded _) -> ()
     | Error detail -> fail detail
     | Ok (`Duplicate _) -> fail "duplicate Slack event");
    A.observe ~base_path ~owner:keeper ~key:id ~at:(float_of_string message_id)
      ~source:(A.Attention {event_id = id}) (chat ~team_id:"T" Message);
    let delivery_key = match Keeper_chat_delivery_identity.Request_id.of_string id with
      | Ok request -> Keeper_chat_delivery_identity.Operation request
      | Error detail -> fail detail in
    match Chat.append_user_message_once ~base_dir:base_path ~keeper_name:"studio"
      ~delivery_key ~content:id ~surface:(surface ~team ~channel accepted_thread)
      ~conversation_id:("slack:channel:" ^ channel) ~workspace_id:team
      ~external_message_id:(Option.value accepted_id ~default:message_id)
      ~speaker:{ speaker_id = Some author; speaker_name = None; speaker_authority = Chat.External }
      ~attachments:[Keeper_chat_attachment.of_meta ~name meta] () with
    | Ok (Appended _) -> ()
    | Ok (Already_present _) -> fail "duplicate Slack acceptance"
    | Error detail -> fail detail in
  let parent = Some "100.01" in
  record "root" "100.01" None parent;
  record "reply" "100.02" parent parent;
  record "reverse" "100.03" (Some "100.03") None;
  record "other-root" "100.04" None parent;
  record "other-parent" "100.05" parent (Some "99.01");
  record ~team:"T2" "other-team" "100.06" parent parent;
  record ~channel:"C2" "other-room" "100.07" parent parent;
  record ~author:"U2" "other-sender" "100.08" parent parent;
  record ~accepted_id:"100.10" "other-message" "100.09" parent parent;
  let page = read ~base_path ~readers:[keeper] None in
  let linked () =
    let open Yojson.Safe.Util in
    let rows = entries (External_activity_message.enrich_page ~base_path page) in
    check int "all records remain visible" 9 (List.length rows);
    rows |> List.filter_map (fun row ->
      let message = member "message" row in
      check (list string) "provider filename survives" ["notes.txt"]
        (message |> member "attachments" |> to_list |> List.map (field "name"));
      match List.assoc_opt "media" (to_assoc message) with
      | None -> None
      | Some media ->
        check (list string) "canonical attachment" [meta.id] (List.map (field "id") (to_list media));
        Some (field "text" message)) in
  check (list string) "only the matching Slack message gets a link" ["reverse"; "reply"; "root"] (linked ());
  let hex = Agent_core_sha256.to_hex meta.sha256 in
  let blob = List.fold_left Filename.concat (Attachment_store.root_dir store)
      ["blobs"; String.sub hex 0 2; hex] in
  let unavailable label expected =
    let open Yojson.Safe.Util in
    let rows = entries (External_activity_message.enrich_page ~base_path page) in
    let missing = List.filter_map (fun row ->
      let message = member "message" row in
      match member "unavailable_media" message with
      | `Null -> None
      | files ->
        check (list string) "only the redacted name and a public status"
          [ "name"; "status" ]
          (to_list files |> List.hd |> to_assoc |> List.map fst |> List.sort String.compare);
        check (list (pair string string)) label [ "notes.txt", expected ]
          (to_list files |> List.map (fun entry -> field "name" entry, field "status" entry));
        check bool "no reference, hash, path or diagnostic" false
          (List.exists (String_util.contains_substring (Yojson.Safe.to_string files))
             [meta.id; hex; base_path; "not-json"]);
        Some (field "text" message)) rows in
    check (list string) "unavailable only for the accepted origin"
      ["reverse"; "reply"; "root"] missing
  in
  Unix.truncate blob 1;
  check (list string) "a short blob loses its link" [] (linked ());
  unavailable "failure reading the byte range" "read_failed";
  Unix.unlink blob;
  check (list string) "the sidecar alone gives no link" [] (linked ());
  unavailable "the file is unavailable" "unavailable";
  let sidecar = List.fold_left Filename.concat (Attachment_store.root_dir store)
      ["meta"; String.sub hex 0 2; hex ^ ".json"] in
  Out_channel.with_open_bin sidecar (fun channel -> output_string channel "not-json");
  check (list string) "a broken permission read gives no link" [] (linked ());
  unavailable "store failures are visible without detail" "read_failed"

(* A reply shows the answer its operation wrote for the turn the channel
   received; a post shows the row it wrote and the files it sent. *)
let outgoing_messages () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "external-activity-outgoing-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let directory = Common.masc_dir_from_base_path ~base_path in
  Unix.mkdir directory 0o700;
  let secrets = List.fold_left Filename.concat directory ["secrets"; "studio"; "env"] in
  Fs_compat.mkdir_p secrets;
  Out_channel.with_open_bin (Filename.concat secrets "SERVICE_KEY")
    (fun file -> output_string file "studio.private!");
  let discord = Surface_ref.Discord { guild_id = Some "G"; channel_id = "C"; channel_name = Some "general";
                                      parent_channel_id = None; thread_id = None } in
  let slack = Surface_ref.Slack { team_id = Some "T"; channel_id = "C"; channel_name = Some "general";
                                  thread_ts = None } in
  let turn n = Ids.Turn_ref.make ~trace_id:"outgoing" ~absolute_turn:n in
  let operation = match Keeper_chat_delivery_identity.Request_id.of_string "op-1" with
    | Ok id -> id
    | Error detail -> fail detail in
  (match Keeper_chat_store.append_assistant_message_once ~base_dir:base_path ~keeper_name:"studio"
           ~delivery_key:(Keeper_chat_delivery_identity.Operation operation)
           ~content:"the key is studio.private!" ~surface:discord ~turn_ref:(turn 2) () with
   | Ok _ -> ()
   | Error detail -> fail detail);
  let post ?blocks surface content =
    match Keeper_chat_store.append_assistant_message_result ~base_dir:base_path ~keeper_name:"studio"
            ~content ~surface ?blocks () with
    | Ok id -> id
    | Error detail -> fail detail in
  let file name mime_type size_bytes = Keeper_chat_blocks.Attach
      { name; dims = None; src = None; svg = None; ph = None; via = None; size = None; data = None;
        mime_type = Some mime_type; size_bytes = Some size_bytes; kind = None } in
  let with_files = post ~blocks:[file "score.mid" "audio/midi" 14; file "cat.png" "image/png" 68]
      discord "악보와 그림이에요" in
  let on_slack = post slack "slack only" in
  let fork_answer = post discord "fork 가 방에 남긴 답" in
  let operator_reply =
    let operation_id = match Keeper_chat_delivery_identity.Request_id.of_string "reply-1" with
      | Ok id -> id
      | Error detail -> fail detail in
    let operator = match Authz_types.User_id.of_string "mina" with
      | Ok id -> id
      | Error error -> fail (Authz_id.error_to_string error) in
    match Keeper_chat_store.append_operator_reply_once ~base_dir:base_path ~keeper_name:"studio"
            ~operation_id ~operator ~content:"운영자가 대신 쓴 답" ~surface:discord () with
    | Ok (Appended { row_id }) -> row_id
    | Ok (Already_present _) -> fail "the first operator reply was already there"
    | Error detail -> fail detail in
  let add key at source interaction =
    A.observe ~base_path ~owner:keeper ~key ~at ~source
      (A.Chat { channel = Discord { guild_id = Some "G" }; room = None; interaction }) in
  add "answer" 1. (A.Operation_reply { operation_id = "op-1"; turn_ref = Ids.Turn_ref.to_string (turn 2) })
    (Reply Confirmed);
  add "status" 2. (A.Operation_reply { operation_id = "op-1"; turn_ref = Ids.Turn_ref.to_string (turn 1) })
    (Reply Confirmed);
  add "files" 3. (A.Posted_message { message_id = with_files }) (Post Confirmed);
  add "other service" 4. (A.Posted_message { message_id = on_slack }) (Post Confirmed);
  add "gone" 5. (A.Posted_message { message_id = "never-written" }) (Post Confirmed);
  (* A fork's reply has no turn and names the row its answer wrote. *)
  add "fork reply" 6. (A.Posted_message { message_id = fork_answer }) (Reply Confirmed);
  (* An operator's Discord reply names the row the reply route wrote. *)
  add "operator reply" 7. (A.Posted_message { message_id = operator_reply }) (Reply Confirmed);
  let page = read ~base_path ~readers:[keeper] None |> External_activity_message.enrich_page ~base_path in
  let status value = `Assoc ["status", `String value] in
  let shown ?(writer = "keeper") ?attachments text =
    `Assoc (["status", `String "shown"; "author", `Null; "author_id", `Null;
             "text", `String text; "truncated", `Bool false; "writer", `String writer]
            @ Option.fold ~none:[] ~some:(fun files -> ["attachments", `List files]) attachments) in
  let attachment name media_type bytes =
    `Assoc ["name", `String name; "media_type", `String media_type; "bytes", `Int bytes] in
  check (list string) "each outgoing row says what its own row says"
    (List.map Yojson.Safe.to_string
       [ shown ~writer:"operator" "운영자가 대신 쓴 답" ~attachments:[];
         shown "fork 가 방에 남긴 답" ~attachments:[];
         status "missing";
         status "withheld";
         shown "악보와 그림이에요"
           ~attachments:[attachment "score.mid" "audio/midi" 14; attachment "cat.png" "image/png" 68];
         status "missing";
         shown "the key is [REDACTED]" ])
    (List.map (fun entry -> Yojson.Safe.to_string (Yojson.Safe.Util.member "message" entry))
       (entries page));
  let thread channel_id =
    Surface_ref.Discord { guild_id = Some "G"; channel_id; channel_name = Some "general";
                          parent_channel_id = Some "C"; thread_id = Some channel_id } in
  let store = Attachment_store.create ~base_path in
  let meta =
    match Attachment_store.put ~declared_mime:"text/plain" ~filename:"details.txt"
      ~origin:Attachment_store.Model_generated ~created_by:"studio"
      ~retention:Attachment_store.Durable store ~bytes:"details" with
    | Ok meta -> meta
    | Error err -> fail (Attachment_store.put_error_to_string err) in
  let blocks = Keeper_chat_blocks.with_sent_files ~attachment_ids:[meta.sha256]
    "```chart\n{\"title\":\"studio.private!\",\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```\n\n| Name | Count |\n| --- | --- |\n| A | 2 |"
    [ file "details.txt" (Attachment_store.mime_type_of_content meta.content) meta.bytes ]
    |> Option.get in
  let old_key = Filename.concat secrets "BLOCK_KEY" in
  let raw = {|studio&<>'"key|} in
  Out_channel.with_open_bin old_key (fun file -> output_string file raw);
  let escaped = "studio&amp;&lt;&gt;&#39;&quot;key" in
  let blocks = Keeper_chat_blocks.Thinking { content = "do-not-share"; redacted = false }
               :: Keeper_chat_blocks.Svg { svg = "<svg>do-not-show</svg>"; cap = None }
               :: Keeper_chat_blocks.Unordered_list
                    { items = [ "scope"; raw; escaped; "[REDACTED]"; "later&amp;key";
                                "plan? HTTPS://example.org/r?opaque=do-not-share then #4" ] }
               :: Keeper_chat_blocks.Callout
                    { severity = Some Severity_warn; html = escaped ^ " &amp;lt; &lt;b&gt; later&amp;key" }
               :: Keeper_chat_blocks.Text { html = escaped }
               :: Keeper_chat_blocks.Heading { html = "later&amp;key" }
               :: blocks
               @ List.map (fun url -> Keeper_chat_blocks.Link { url; title = "example.org"; meta = "" })
                   [ "https://example.org/a&b?sig=do-not-show"; "https://example.org/run#L10";
                     "https://example.org/plan" ] in
  let enriched channel_id at =
    let id = post ~blocks (thread channel_id) "summary" in
    add id at (A.Posted_message {message_id=id}) (Post Confirmed)
  in
  enriched "D1" 8.; enriched "D1" 9.; enriched "D2" 10.;
  (* A removed value must already be masked in the stored blocks. The new
     value is visible to the read-time mask only. *)
  Unix.unlink old_key;
  Out_channel.with_open_bin (Filename.concat secrets "NEW_BLOCK_KEY")
    (fun file -> output_string file "later&key");
  let page = read ~base_path ~readers:[keeper] None |> External_activity_message.enrich_page ~base_path in
  let open Yojson.Safe.Util in
  let full =
    let id = field "id" (List.hd (entries page)) in
    External_activity_message.full_message ~base_path ~readers:[keeper] ~id
    |> Result.get_ok |> entries |> List.hd |> member "message"
  in
  check string "one original post" "summary" (full |> member "text" |> to_string);
  check bool "no duplicate files or blocks on expansion" true
    (List.for_all (fun name -> member name full = `Null) [ "attachments"; "blocks"; "media" ]);
  let receipts = List.map (member "message") (entries page) in
  let route value = value |> member "context" |> member "id" |> to_string in
  (match receipts with
   | different :: first :: second :: _ ->
     check string "same actual thread" (route first) (route second);
     check bool "same channel label alone cannot join threads" false (route first = route different);
     check (list string) "public content in order"
       ["ul";"callout";"p";"h4";"chart";"table";"p";"p";"link"]
       (member "blocks" first |> to_list |> List.map (fun block -> member "t" block |> to_string));
     let block i = first |> member "blocks" |> index i in
     check (list string) "raw, escaped, already masked and newly protected list items"
       [ "scope"; "[REDACTED]"; "[REDACTED]"; "[REDACTED]"; "[REDACTED]";
         "plan? HTTPS://example.org/r?… then #4" ]
       (block 0 |> member "items" |> to_list |> List.map to_string);
     check string "severity" "warn" (block 1 |> member "severity" |> to_string);
     check string "callout masks both values and preserves literal entities and tags"
       "[REDACTED] &amp;lt; &lt;b&gt; [REDACTED]" (block 1 |> member "text" |> to_string);
     check string "paragraph masked at write" "[REDACTED]" (block 2 |> member "text" |> to_string);
     check string "heading masked at read" "[REDACTED]" (block 3 |> member "text" |> to_string);
     check string "redacted chart" "[REDACTED]" (block 4 |> member "title" |> to_string);
     check (list string) "an address keeps its line without the query or fragment"
       [ "https://example.org/a&amp;b?…"; "https://example.org/run#…" ]
       (List.map (fun i -> block i |> member "text" |> to_string) [ 6; 7 ]);
     check string "verified local file" meta.id (first |> member "media" |> index 0 |> member "id" |> to_string);
     check bool "no private reasoning" false
       (String_util.contains_substring (Yojson.Safe.to_string first) "do-not-")
   | _ -> fail "expected three rich messages")

let written_documents () =
  let content = {|## 결과

- 첫째
- 둘째

> [!WARNING]
> 아직 배포 전이에요.

| 이름 | 수 |
| --- | --- |
| A | 2 ||} in
  let kinds blocks =
    match List.assoc_opt "blocks" (External_activity_rich.document ~content blocks) with
    | Some (`List blocks) -> List.map Yojson.Safe.Util.(fun block -> block |> member "t" |> to_string) blocks
    | Some _ | None -> [] in
  let sent = Keeper_chat_blocks.sent_file ~name:"notes.txt" ~mime_type:"text/plain" ~size_bytes:1 in
  let drawn = ["h4"; "ul"; "callout"; "table"] in
  check (list string) "a message known by its text" drawn (kinds None);
  check (list string) "a post that also sent a file" drawn
    (kinds (Keeper_chat_blocks.with_sent_files content [sent]));
  let nested = "- report\n  https://example.org/details?opaque=hidden\n\n" ^ content in
  let projected = External_activity_rich.document ~content:nested None in
  let first_item = Yojson.Safe.Util.(
    List.assoc "blocks" projected |> index 0 |> member "items" |> index 0 |> to_string) in
  check string "a continued list item cannot restore an address's hidden query"
    "report\nhttps://example.org/details?…" first_item;
  check bool "a list without a figure stays in the preview" true
    (External_activity_rich.document ~content:"- 첫째\n- 둘째" None = [])

let prune_and_auto_vacuum () =
  in_workspace @@ fun base_path directory ->
  let path = Filename.concat directory "external-activity.sqlite3" in
  check bool "missing store is a no-op" true (A.prune ~base_path ~retention_days:1 = Ok 0);
  check int "pruning creates no store" 0 (Array.length (Sys.readdir directory));
  let now = Time_compat.now () in
  let old_at = now -. Masc_time_constants.days_to_seconds 2 in
  A.observe ~base_path ~owner:keeper ~key:"old" ~at:old_at
    ~source:(A.Attention { event_id = "evt-old" }) (chat Message);
  A.observe ~base_path ~owner:keeper ~key:"fresh" ~at:now
    ~source:(A.Attention { event_id = "evt-fresh" }) (chat Message);
  let values query =
    let db = Sqlite3.db_open ~mode:`NO_CREATE path in
    Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
      let rows = ref [] in
      let rc = Sqlite3.exec db ~cb:(fun row _ -> rows := row.(0) :: !rows) query in
      if not (Sqlite3.Rc.is_success rc) then fail (Sqlite3.errmsg db);
      List.rev !rows) in
  check (list (option string)) "new store uses incremental auto_vacuum (2)"
    [Some "2"] (values "PRAGMA auto_vacuum");
  check bool "retention_days = 0 is a no-op" true (A.prune ~base_path ~retention_days:0 = Ok 0);
  check bool "negative retention_days is a no-op" true (A.prune ~base_path ~retention_days:(-1) = Ok 0);
  check int "both rows survive disabled retention" 2
    (List.length (entries (read ~base_path ~readers:[keeper] None)));
  check bool "prunes old activity row" true (A.prune ~base_path ~retention_days:1 = Ok 1);
  let remaining = entries (read ~base_path ~readers:[keeper] None) in
  check int "only the fresh row remains" 1 (List.length remaining);
  check (float 0.001) "fresh row timestamp preserved" now
    Yojson.Safe.Util.(List.hd remaining |> member "ts" |> to_float);
  check (list (option string)) "old chat source cascaded away"
    [Some "evt-fresh"] (values "SELECT event_id FROM message_sources")

let () =
  run "external activity" [
    "timeline", [test_case "upload outcomes have the same owner, lifetime and order" `Quick upload_evidence;
                 test_case "latest visible outcomes" `Quick latest_channels;
                 test_case "private Gate identity" `Quick identity_history;
                 test_case "tool decision history" `Quick decision_history;
                 test_case "scoped receipts" `Quick reception_and_dispatch;
                 test_case "host receipts require an exact run and owner" `Quick webhook_run_scope;
                 test_case "an arrival that was not offered is marked" `Quick kept_webhooks_are_marked;
                 test_case "link to an older chat" `Quick linked_history;
                 test_case "link to an older Webhook" `Quick linked_port;
                 test_case "Webhook visibility before pagination" `Quick webhook_visibility;
                 test_case "index v2 activity on the first write" `Quick visibility_upgrade;
                 test_case "post and reply tenant evidence" `Quick continuation_tenants;
                 test_case "independent provider tenants" `Quick tenant_identity;
                 test_case "preserve unscoped activity" `Quick tenant_upgrade;
                 test_case "resumed reply" `Quick resumed_reply;
                 test_case "workspace cursor" `Quick workspace_cursor;
                 test_case "overlapping time windows" `Quick interleaved;
                 test_case "private cursor" `Quick continuation;
                 test_case "webhook diagnostics and v0 migration" `Quick webhook_diagnostics_and_v0_migration;
                 test_case "chat sources beside earlier rows" `Quick chat_sources;
                 test_case "first reference table left to older binaries" `Quick first_reference_table_untouched;
                 test_case "chat messages from their record" `Quick chat_messages;
                 test_case "outgoing messages from the conversation" `Quick outgoing_messages;
                 test_case "lists and callouts around a table" `Quick written_documents;
                 test_case "inbound files beside the written text" `Quick inbound_files;
                 test_case "Slack files join only matching accepted messages" `Quick slack_inbound_files;
                 test_case "one event id in two workspaces" `Quick same_event_in_two_workspaces;
                 test_case "prune and incremental auto_vacuum" `Quick prune_and_auto_vacuum]]
