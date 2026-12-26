(** Exercise the cursor through the host and worker, then reopen the
    retained position using the same grant as the host. *)
open Alcotest
open Lane_addon_record_fixture

let hash = function
  | Records.After hash -> hash
  | From_beginning | Since _ -> fail "expected a returned cursor"

let scope grant =
  let field name = Yojson.Safe.Util.member name grant in
  `List [field "source_id"; field "kind"]

let saved config grant cursor =
  match ok (Store.read_record_cursor (Store.of_config config) ~scope:(scope grant) (hash cursor)) with
  | Some value -> value
  | None -> fail "the cursor has no link for this grant"

let full config grant cursor =
  match saved config grant cursor with
  | `Assoc fields -> fields
  | _ -> fail "expected an independent cursor"

let same label one other = check string label (hash one) (hash other)

let unchanged config grant cursor =
  let ((again, _, _) as result) = page config grant cursor in
  no_changes result;
  same "unchanged collection reuses its cursor" cursor again

let snapshot_id (row : Material.t) =
  match row.pin with
  | Pin.Task { id; _ } | Pin.Goal { id; _ } -> id
  | _ -> fail "expected a Task or Goal"

let ids label expected rows =
  check (list string) label (List.sort String.compare expected)
    (List.sort String.compare (List.map snapshot_id rows))

(* Compare with a separate full read. The change set must omit untouched
   entries and those not yet delivered, even when the next page exists. *)
let changes config grant ~base cursor changed =
  let complete, _, _ = page config grant From_beginning in
  let all = full config grant complete in
  let expected id =
    match List.assoc_opt id all with
    | Some (`String _ as value) -> id, value
    | None -> id, `Null
    | Some _ -> fail "a snapshot needs its digest" in
  match saved config grant cursor with
  | `List [`String parent; `Assoc fields] ->
    check string "directly names the full base" (hash base) parent;
    let by_id = List.sort (fun (left, _) (right, _) -> String.compare left right) in
    check bool "only the delivered changes against the base" true
      (by_id fields = by_id (List.map expected changed))
  | _ -> fail "expected a set of changes against the full cursor"

let backlog config = ok (Workspace_backlog.read_backlog_r config)
let replace config rows = Workspace_backlog.write_backlog config { (backlog config) with tasks = rows }

let seed config =
  List.iter (fun title ->
    ignore (Masc_test_deps.add_task config ~title ~description:"Initial plan" ~priority:1))
    ["Design"; "Implement"; "Test"; "Release"];
  let base, _, _ = page config tasks From_beginning in
  match (backlog config).tasks with
  | first :: second :: rest -> base, first, second, rest
  | _ -> fail "expected several tasks"

let interrupted_page config =
  let base, one, two, rest = seed config in
  let edit (row : Masc_domain.task) = { row with description = "Revised plan" } in
  replace config (edit one :: edit two :: rest);
  let part, complete, first = page ~max_bytes:1 config tasks base in
  check bool "one more change" false complete;
  let delivered = snapshot_id (only first) in
  changes config tasks ~base part [delivered];
  let finish, complete, second = page config tasks part in
  check bool "the second page completes the read" true complete;
  ids "no lost or duplicate edits" [one.id; two.id] (first @ second);
  changes config tasks ~base finish [one.id; two.id];
  unchanged config tasks finish;
  let retry, _, both = page config tasks base in
  ids "a prior full cursor can replay the edits" [one.id; two.id] both;
  same "page boundaries do not alter this position" finish retry;
  replace config (List.map edit (one :: two :: rest));
  let replacement, _, latest = page config tasks finish in
  let remaining = List.map (fun (row : Masc_domain.task) -> row.id) rest in
  ids "only the remaining tasks changed" remaining latest;
  let current, _, _ = page config tasks From_beginning in
  same "replacing the whole base yields a new independent position" current replacement;
  let _, _, replay = page config tasks part in
  ids "the older partial position still works" (snapshot_id (only second) :: remaining) replay

let removed_and_returned config =
  let base, one, two, rest = seed config in
  replace config (two :: rest);
  let ((removed, _, _) as result) = page config tasks base in
  no_changes result;
  changes config tasks ~base removed [one.id];
  unchanged config tasks removed;
  replace config (one :: two :: rest);
  let restored, _, rows = page config tasks removed in
  ids "the same content reappeared after a deletion" [one.id] rows;
  same "all entries match the original base again" base restored;
  unchanged config tasks restored

let goal_positions config =
  let write id procedure = write_goal config ~id procedure in
  List.iter (fun id -> write id "initial") ["build"; "measure"; "report"; "repeat"];
  let base, _, _ = page config goals From_beginning in
  write "measure" "observe delivery";
  let edited, _, rows = page config goals base in
  ids "one goal changed" ["measure"] rows;
  changes config goals ~base edited ["measure"];
  write "publish" "publish the result";
  let added, _, rows = page config goals edited in
  ids "the new goal is the only further change" ["publish"] rows;
  changes config goals ~base added ["measure"; "publish"];
  unchanged config goals added;
  List.iter (fun id -> write id "additional goal") ["recheck"; "record"];
  let grown, _, rows = page config goals added in
  ids "the new goals are delivered" ["recheck"; "record"] rows;
  let current, _, _ = page config goals From_beginning in
  same "changes as large as their base start a new independent map" current grown

let unavailable config grant cursor =
  match read config grant cursor with
  | Records.Unavailable _ -> ()
  | Page _ | Not_allowed _ -> fail "an unreadable base must leave the request pending"

let scoped_bases config =
  let base, one, two, rest = seed config in
  replace config (two :: rest);
  let child, _, _ = page config tasks base in
  let save grant position =
    Records.After (ok (Store.keep_record_cursor (Store.of_config config) ~scope:(scope grant) position)) in
  List.iter (fun grant ->
    (match read config grant child with
     | Records.Not_allowed _ -> ()
     | Page _ | Unavailable _ -> fail "a different grant accepted the cursor");
    (* Preserve only the child under a second grant. Knowledge of the base
       digest does not authorize this grant to open it. *)
    unavailable config grant (save grant (saved config tasks child)))
    [goals; world ~source_id:"other" "tasks" []];
  let nested = save tasks (`List [`String (hash child); `Assoc [two.id, `Null]]) in
  unavailable config tasks nested;
  let repeated = save tasks (`List [`String (hash base); `Assoc [one.id, `Null; one.id, `Null]]) in
  unavailable config tasks repeated;
  unchanged config tasks child

let missing_or_corrupt_base config =
  let base, _, two, rest = seed config in
  replace config (two :: rest);
  let child, _, _ = page config tasks base in
  let digest = hash base in
  let path = List.fold_left Filename.concat (Store.root (Store.of_config config))
      ["evidence"; String.sub digest 0 2; digest ^ ".json"] in
  let backup = path ^ ".backup" in
  Sys.rename path backup;
  unavailable config tasks child;
  Fs_compat.save_file path "{}";
  unavailable config tasks child;
  Sys.rename backup path;
  unchanged config tasks child

let cases =
  let case name test = test_case name `Quick (workspace test) in
  [ case "a page advances only over the Task edits it returned" interrupted_page;
    case "a removed Task can come back unchanged" removed_and_returned;
    case "Goal additions and edits reference one full position" goal_positions;
    case "a changed position cannot borrow another grant's base" scoped_bases;
    case "a missing or damaged base can be restored and retried" missing_or_corrupt_base ]
