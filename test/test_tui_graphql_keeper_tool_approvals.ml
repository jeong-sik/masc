(** TUI GraphQL [Query.keeperToolApprovals] contract tests.

    Exercises the exact query generated from
    [lib/masc_tui/protocol/keeper_tool_approvals_graphql.atd] against live
    [Masc.Graphql_api.handle_query] and decodes the server's JSON response
    through [Masc_tui_protocol.Wire_approvals.decode_tool_approvals]. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Registry = Masc.Keeper_tool_approval_registry
module Wire_approvals = Masc_tui_protocol.Wire_approvals
module Approvals_query = Masc_tui_protocol.Keeper_tool_approvals_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_keeper_tool_approvals_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  let rec loop i =
    if i + nlen > hlen then false
    else if String.equal (String.sub haystack i nlen) needle then true
    else loop (i + 1)
  in
  nlen = 0 || loop 0

(* A selected field name counts only as a whole name: "keeper" and "tool"
   are substrings of "keeperToolApprovals" and "toolCallId", so a substring
   test finds them whether or not the field is selected. *)
let is_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false

let contains_name ~name text =
  let n = String.length name and len = String.length text in
  let rec at i =
    i + n <= len
    && ((String.equal (String.sub text i n) name
         && (i = 0 || not (is_name_char text.[i - 1]))
         && (i + n = len || not (is_name_char text.[i + n])))
        || at (i + 1))
  in
  n > 0 && at 0

let read_first_existing candidates =
  match List.find_opt Sys.file_exists candidates with
  | Some path -> In_channel.with_open_bin path In_channel.input_all
  | None ->
      Alcotest.failf "file not found in candidates: %s"
        (String.concat ", " candidates)

let test_generated_query_covers_atd_and_fits_get_budget () =
  Alcotest.(check bool)
    "path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query="
       Wire_approvals.keeper_tool_approvals_path);
  Alcotest.(check bool)
    "path well under the 7500-char GET limit" true
    (String.length Wire_approvals.keeper_tool_approvals_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiKeeperToolApprovalsQuery" Approvals_query.operation_name;
  let atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/keeper_tool_approvals_graphql.atd"
      ; "lib/masc_tui/protocol/keeper_tool_approvals_graphql.atd"
      ]
  in
  List.iter
    (fun tok ->
      Alcotest.(check bool)
        ("atd mentions " ^ tok) true
        (contains_name ~name:tok atd);
      Alcotest.(check bool)
        ("generated query selects " ^ tok) true
        (contains_name ~name:tok Approvals_query.query))
    [ "keeperToolApprovals"
    ; "approvalId"
    ; "toolCallId"
    ; "keeperName"
    ; "tool"
    ; "args"
    ; "question"
    ; "because"
    ; "askedAt"
    ; "timeoutSec"
    ; "viewerCanAnswer"
    ]

(* Opens the waits in [held], runs [body] once they are all listed, then
   answers them so the waiting fibers end. *)
let with_open_waits ~clock ~workspace
    (held : (string * string * string) list) body =
  let registry = Registry.shared () in
  let wait (keeper, approval_id, because) () =
    ignore
      (Registry.await registry ~base_path:workspace ~clock
         ~on_registered:Fun.id ~keeper_name:keeper
         ~tool_call_id:("call-" ^ approval_id) ~approval_id ~tool_name:"Execute"
         ~args:"{\"command\":\"ls\"}"
         ~question:("Run Execute for " ^ approval_id ^ "?")
         ~because ~timeout_sec:5.0
        : Registry.outcome)
  in
  let settle_all () =
    List.iter
      (fun (keeper, approval_id, _) ->
        ignore
          (Registry.settle registry ~keeper_name:keeper
             ~tool_call_id:("call-" ^ approval_id) ~approval_id Registry.Approve
            : bool))
      held
  in
  let drive () =
    let rec until_listed attempts =
      if
        List.length (Registry.pending registry ~base_path:workspace)
        < List.length held
        && attempts > 0
      then begin
        Eio.Time.sleep clock 0.005;
        until_listed (attempts - 1)
      end
    in
    until_listed 200;
    Fun.protect ~finally:settle_all body
  in
  Eio.Fiber.all (drive :: List.map wait held)

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config ~clock:(Eio.Stdenv.clock env))

let run_generated_query ~config ?reads_keeper () =
  let resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ?reads_keeper ~query:Approvals_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  Yojson.Safe.from_string resp.body

let test_live_graphql_roundtrip_via_atdgen () =
  with_workspace @@ fun ~config ~clock ->
  let workspace = config.Workspace.base_path in
  with_open_waits ~clock ~workspace
    [ ("keeper.one", "ap-1", "fs tools change something outside this turn")
    ; ("keeper.two", "ap-2", "")
    ]
  @@ fun () ->
  let rows =
    match
      Wire_approvals.decode_tool_approvals
        (run_generated_query ~config ~reads_keeper:(fun _ -> true) ())
    with
    | Ok rows -> rows
    | Error msg -> Alcotest.failf "decode_tool_approvals failed: %s" msg
  in
  let by_id id =
    match
      List.find_opt
        (fun (row : Wire_approvals.held_tool_approval) ->
          String.equal row.approval_id id)
        rows
    with
    | Some row -> row
    | None -> Alcotest.failf "no row for %s" id
  in
  Alcotest.(check int) "two rows" 2 (List.length rows);
  let one = by_id "ap-1" in
  Alcotest.(check string) "keeper" "keeper.one" one.keeper;
  Alcotest.(check string) "tool" "Execute" one.tool;
  Alcotest.(check string) "tool_call_id" "call-ap-1" one.tool_call_id;
  Alcotest.(check string) "args reach the row as the preview"
    "{\"command\":\"ls\"}" one.args_preview;
  Alcotest.(check string) "question" "Run Execute for ap-1?" one.question;
  Alcotest.(check (option string))
    "because" (Some "fs tools change something outside this turn") one.because;
  Alcotest.(check bool) "asked_at is a real time" true (one.asked_at > 0.0);
  Alcotest.(check (option (float 0.0)))
    "the registered timeout is carried, not askedAt" (Some 5.0) one.timeout_sec;
  Alcotest.(check (option string))
    "a blank because decodes as none" None (by_id "ap-2").because;
  let only_one =
    match
      Wire_approvals.decode_tool_approvals
        (run_generated_query ~config
           ~reads_keeper:(String.equal "keeper.two") ())
    with
    | Ok rows -> List.map (fun (r : Wire_approvals.held_tool_approval) -> r.keeper) rows
    | Error msg -> Alcotest.failf "decode_tool_approvals failed: %s" msg
  in
  Alcotest.(check (list string))
    "the TUI sees only the waits of Keepers the caller reads" [ "keeper.two" ]
    only_one

let test_a_read_without_a_judge_is_an_error_not_an_empty_list () =
  with_workspace @@ fun ~config ~clock:_ ->
  match Wire_approvals.decode_tool_approvals (run_generated_query ~config ()) with
  | Ok rows ->
      Alcotest.failf "expected an error, got %d rows" (List.length rows)
  | Error msg ->
      Alcotest.(check bool)
        "the GraphQL error reaches the TUI" true
        (contains_substring ~needle:"judge" msg)

(* The answer a server would send for one wait; each case changes one field. *)
let answer ?(approval_id = "ap-1") ?(tool_call_id = "tc-1") ?(keeper = "k1")
    ?(tool = "bash") ?(because = "shell") ?(asked_at = 1795252000.0)
    ?(timeout_sec = 60.0) () =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "keeperToolApprovals"
            , `List
                [ `Assoc
                    [ ("approvalId", `String approval_id)
                    ; ("toolCallId", `String tool_call_id)
                    ; ("keeperName", `String keeper)
                    ; ("tool", `String tool)
                    ; ("args", `String "{}")
                    ; ("question", `String "ok?")
                    ; ("because", `String because)
                    ; ("askedAt", `Float asked_at)
                    ; ("timeoutSec", `Float timeout_sec)
                    ; ("viewerCanAnswer", `Bool true)
                    ]
                ] )
          ] )
    ]

let check_rejected label json =
  match Wire_approvals.decode_tool_approvals json with
  | Ok rows ->
      Alcotest.failf "%s: expected an error, got %d rows" label
        (List.length rows)
  | Error _ -> ()

let test_a_malformed_answer_is_rejected () =
  (match Wire_approvals.decode_tool_approvals (answer ()) with
   | Ok [ row ] ->
       Alcotest.(check string) "baseline row decodes" "ap-1" row.approval_id;
       Alcotest.(check (float 0.0)) "askedAt" 1795252000.0 row.asked_at;
       Alcotest.(check (option (float 0.0))) "timeoutSec" (Some 60.0) row.timeout_sec
   | Ok rows -> Alcotest.failf "baseline: expected one row, got %d" (List.length rows)
   | Error msg -> Alcotest.failf "baseline: %s" msg);
  check_rejected "blank approvalId" (answer ~approval_id:"  " ());
  check_rejected "blank toolCallId" (answer ~tool_call_id:"" ());
  check_rejected "blank keeper" (answer ~keeper:" " ());
  check_rejected "blank tool" (answer ~tool:"" ());
  check_rejected "negative timeoutSec" (answer ~timeout_sec:(-1.0) ());
  check_rejected "non-finite askedAt" (answer ~asked_at:Float.infinity ());
  check_rejected "errors envelope"
    (`Assoc
      [ ("errors", `List [ `Assoc [ ("message", `String "denied") ] ])
      ; ("data", `Null)
      ]);
  check_rejected "no data" (`Assoc []);
  check_rejected "list missing"
    (`Assoc [ ("data", `Assoc [ ("keeperToolApprovals", `Null) ]) ])

let () =
  let open Alcotest in
  run "Tui_graphql_keeper_tool_approvals"
    [ ( "query"
      , [ test_case "generated query covers ATD fields and fits GET budget"
            `Quick test_generated_query_covers_atd_and_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api keeperToolApprovals decodes via atdgen"
            `Quick test_live_graphql_roundtrip_via_atdgen
        ; test_case "a read without a judge is an error, not an empty list"
            `Quick test_a_read_without_a_judge_is_an_error_not_an_empty_list
        ] )
    ; ( "decode"
      , [ test_case "a malformed answer is rejected" `Quick
            test_a_malformed_answer_is_rejected
        ] )
    ]
