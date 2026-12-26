(** Scratch workspace and request/response boundary shared by record tests. *)
open Alcotest
module Records = Masc.Lane_addon_records
module Store = Masc.Lane_addon_store
module Request = Addon_records.Request
module Material = Addon_records.Material
module Pin = Addon_records.Pin

let binding records = `Assoc [ "sources", `List []; "records", `List records ]
let ok = function Ok value -> value | Error detail -> fail detail
let accepted result = ok (Result.map_error Addon_records.Errors.message result)
let grant_id grant = Yojson.Safe.Util.(to_string (member "source_id" grant))
let world ?(source_id = "study") kind fields : Yojson.Safe.t =
  `Assoc (["source_id", `String source_id; "kind", `String kind] @ fields)
let tasks = world "tasks" []
let goals = world "goals" []

let workspace test () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None);
  test config

let read ?(max_bytes = max_int) config grant start =
  let grants = ok (Records.grants ~operator_owned:true (binding [grant])) in
  let source_id = grant_id grant in
  Records.read_records ~config ~store:(Store.of_config config) ~grants ~source_id ~start
    ~github:(fun ~repository_id:_ -> fail "unexpected GitHub call")
    ~measure:(fun json -> String.length (Yojson.Safe.to_string json)) ~max_bytes

(* Hand a real host page to the worker parser. The reference in the
   worker's citation must resolve to the same records after reopening. *)
let page ?max_bytes config grant start =
  let source_id = grant_id grant in
  let value = match read ?max_bytes config grant start with
    | Records.Page json -> json
    | Not_allowed reason | Unavailable reason -> fail reason in
  let position = match start with
    | Records.From_beginning -> Request.After None
    | After cursor -> Request.After (Some cursor)
    | Since time -> Request.Since time in
  let request = Request.Read_records { request_id = "read"; source_id; position } in
  let grants = accepted (Addon_records.Grant.of_binding ["records", `List [grant]]) in
  match accepted (Addon_records.Read_result.parse request value grants) with
  | Answer (Page { next_cursor = Some cursor; complete; sha256; _ }), material ->
    let bytes = Yojson.Safe.to_string (Yojson.Safe.Util.member "records" value) in
    let reference = Store.blob_reference bytes in
    check (option string) "page address" (Some sha256) reference.sha256;
    check string "retained bytes" bytes (ok (Store.read_blob (Store.of_config config) reference));
    List.iter (fun (row : Material.t) ->
      check string "citation source" source_id row.source_id;
      check string "retained citation" sha256 row.sha256;
      check bool "material can be read from the log" true
        (row = accepted (Material.of_json (Material.to_json row)))) material;
    Records.After cursor, complete, material
  | _ -> fail "expected a page with a resume position"

let only = function [value] -> value | _ -> fail "expected one record"
let no_changes (_, complete, rows) = check bool "no other changes" true (complete && rows = [])

let write_goal config ~id procedure =
  ignore (ok (Result.map_error Goal_store.write_error_to_string
    (Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "operator")
      ~id ~title:"Observe the service" ~measure:(Goal_measure_fixture.done_when "ready") ~procedure ())))
