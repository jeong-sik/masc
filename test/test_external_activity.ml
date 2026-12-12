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
let chat interaction = A.Chat { channel = Slack; room = Some "team"; interaction }
let webhook delivery = A.Webhook { installation = "reports"; binding = "release"; delivery }
let entries json = Yojson.Safe.Util.(json |> member "entries" |> to_list)
let next json = Yojson.Safe.Util.(json |> member "next" |> to_string_option)
let field key json = Yojson.Safe.Util.(json |> member key |> to_string)

let read ~base_path ~readers before =
  match A.page ~base_path ~readers ~before with
  | Ok page -> page
  | Error Invalid_cursor -> fail "cursor refused"
  | Error Unavailable -> fail "store unavailable"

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

let () =
  run "external activity" [
    "timeline", [test_case "scoped receipts" `Quick reception_and_dispatch;
                 test_case "resumed reply" `Quick resumed_reply;
                 test_case "workspace cursor" `Quick workspace_cursor;
                 test_case "overlapping time windows" `Quick interleaved;
                 test_case "private cursor" `Quick continuation]]
