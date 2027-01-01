(* The records below have the shape Kimi Code 2.7.3 writes to
   [agents/main/wire.jsonl]: the [metadata] record that opens the file, and the
   three records of one automatic compaction, with the fields they carried on
   2026-11-27. The summary text of [context.apply_compaction] is replaced,
   because the application event and its agent identify the replacement. *)

open Alcotest
module Log = Runtime_kimi_session_log

let metadata_record ~version =
  Printf.sprintf
    {|{"type":"metadata","protocol_version":"%s","created_at":1795719946656,"min_protocol_version":"1.5"}|}
    version
;;

let binding_record =
  {|{"type":"environment.set_binding","environmentId":"local","agentId":"main","time":1795719946672}|}
;;

let prompt_record = {|{"type":"turn.prompt","agentId":"main","time":1795719947000}|}

let compaction_records =
  [ {|{"type":"full_compaction.begin","source":"auto","agentId":"main","time":1795711868403}|}
  ; {|{"type":"context.apply_compaction","agentId":"main","summary":"(summary)"}|}
  ; {|{"type":"full_compaction.complete","agentId":"main","time":1795712047889}|}
  ]
;;

(* The [turn.ended] record of a prompt the weekly usage limit refused, with the
   fields Kimi Code 2.7.3 wrote on 2026-11-27 (trace id and time replaced). *)
let weekly_limit_record =
  {|{"type":"turn.ended","agentId":"main","turnId":0,"reason":"failed","durationMs":1194,"modelSteps":1,"error":{"code":"provider.api_error","message":"You've reached your weekly (7-day) usage limit.","name":"APIProviderQuotaExhaustedError","details":{"requestId":null,"statusCode":429,"traceId":"t"},"retryable":false},"time":1795768797761}|}
;;

let completed_record =
  {|{"type":"turn.ended","agentId":"main","turnId":1,"reason":"completed","durationMs":900,"modelSteps":2,"time":1795768800000}|}
;;

let text_of records = String.concat "" (List.map (fun record -> record ^ "\n") records)

(* ── A sessions directory in a temporary home ────────────────────────────── *)

let with_home f =
  let home = Filename.temp_dir "kimi-session-log-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree home) (fun () -> f home)
;;

let rec make_directories path =
  if not (Sys.file_exists path)
  then (
    make_directories (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let record_path home ~workspace ~id =
  List.fold_left
    Filename.concat
    home
    [ "sessions"; workspace; id; "agents"; "main"; "wire.jsonl" ]
;;

let write_file path contents =
  make_directories (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc contents)
;;

let append_file path contents =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o644 path (fun oc ->
    Out_channel.output_string oc contents)
;;

let error_t =
  testable (fun ppf err -> Format.pp_print_string ppf (Log.error_to_string err)) ( = )
;;

let root_of home =
  match Log.root_of_environment [| "KIMI_CODE_HOME=" ^ home |] with
  | Ok root -> root
  | Error err -> failf "no root for %s: %s" home (Log.error_to_string err)
;;

let session_id = "session_1ab767e7-b14a-402b-b453-596fc06b7a68"
let workspace = "wd_masc-acp-iso-keeper-uncle_60671a603fa0"

let mark_of home =
  match Log.mark (root_of home) ~session_id with
  | Ok mark -> mark
  | Error err -> failf "mark failed: %s" (Log.error_to_string err)
;;

let compactions_t =
  testable
    (fun ppf -> function
       | Log.No_compactions -> Format.pp_print_string ppf "none"
       | Log.Unconfirmed -> Format.pp_print_string ppf "unconfirmed"
       | Log.Applied n -> Format.fprintf ppf "applied %d" n)
    ( = )
;;

let check_compactions name expected mark =
  check
    (result compactions_t error_t)
    name
    (Ok expected)
    (Result.map (fun (record, _) -> record.Log.compactions) (Log.read_prompt mark))
;;

let next_of mark =
  match Log.read_prompt mark with
  | Ok (_, next) -> next
  | Error err -> failf "count failed: %s" (Log.error_to_string err)
;;

(* ── Where the record is ─────────────────────────────────────────────────── *)

let test_root_of_environment () =
  let root env = Result.map Log.root_directory (Log.root_of_environment env) in
  let check_root name expected env = check (result string error_t) name expected (root env) in
  check_root "KIMI_CODE_HOME wins" (Ok "/k/sessions") [| "HOME=/h"; "KIMI_CODE_HOME=/k" |];
  check_root "HOME when KIMI_CODE_HOME is unset" (Ok "/h/.kimi-code/sessions") [| "HOME=/h" |];
  check_root
    "an empty KIMI_CODE_HOME is unset"
    (Ok "/h/.kimi-code/sessions")
    [| "HOME=/h"; "KIMI_CODE_HOME=" |];
  check_root
    "a variable with a longer name is not KIMI_CODE_HOME"
    (Ok "/h/.kimi-code/sessions")
    [| "HOME=/h"; "KIMI_CODE_HOME_OLD=/k" |];
  (* The host would read a relative KIMI_CODE_HOME against its own working
     directory, which masc does not resolve. *)
  check_root
    "a relative KIMI_CODE_HOME is not guessed"
    (Error Log.Home_unavailable)
    [| "HOME=/h"; "KIMI_CODE_HOME=kimi" |];
  check_root "a relative HOME is no directory" (Error Log.Home_unavailable) [| "HOME=h" |];
  check_root "an empty environment" (Error Log.Home_unavailable) [||]
;;

let test_locate_errors () =
  with_home (fun home ->
    let root = root_of home in
    let mark id = Result.map (fun _ -> ()) (Log.mark root ~session_id:id) in
    check
      (result unit error_t)
      "a missing sessions directory"
      (Error (Log.Session_record_not_found { searched = Log.root_directory root; session_id }))
      (mark session_id);
    check
      (result unit error_t)
      "an id that names a parent directory"
      (Error (Log.Session_id_invalid ".."))
      (mark "..");
    check
      (result unit error_t)
      "an id with a separator"
      (Error (Log.Session_id_invalid "a/b"))
      (mark "a/b");
    let contents = text_of [ metadata_record ~version:"1.5" ] in
    write_file (record_path home ~workspace ~id:session_id) contents;
    write_file (record_path home ~workspace:"wd_other_0123456789ab" ~id:session_id) contents;
    match mark session_id with
    | Error (Log.Session_record_ambiguous { paths; _ }) ->
      check int "both workspace directories are named" 2 (List.length paths)
    | Ok () -> fail "a session held by two workspace directories was marked"
    | Error err -> failf "expected an ambiguous session, got %s" (Log.error_to_string err))
;;

let test_protocol_version_is_checked () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let mark () = Result.map (fun _ -> ()) (Log.mark (root_of home) ~session_id) in
    write_file path (text_of [ metadata_record ~version:"1.6"; binding_record ]);
    check
      (result unit error_t)
      "another version"
      (Error (Log.Unsupported_protocol { path; found = Some "1.6"; supported = "1.5" }))
      (mark ());
    write_file path
      (text_of [ {|{"type":"metadata","protocol_version":"1.5","protocol_version":"1.6"}|} ]);
    check
      (result unit error_t)
      "ambiguous protocol"
      (Error (Log.Unsupported_protocol { path; found = None; supported = "1.5" }))
      (mark ());
    write_file path (text_of [ binding_record ]);
    check
      (result unit error_t)
      "no metadata record first"
      (Error (Log.Unsupported_protocol { path; found = None; supported = "1.5" }))
      (mark ());
    write_file path "";
    check
      (result unit error_t)
      "an empty file"
      (Error (Log.Unsupported_protocol { path; found = None; supported = "1.5" }))
      (mark ()))
;;

(* ── What the prompt added ────────────────────────────────────────────────── *)

let test_counts_the_compactions_after_the_mark () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file
      path
      (text_of ((metadata_record ~version:"1.5" :: binding_record :: compaction_records) @ [ prompt_record ]));
    let mark = mark_of home in
    check_compactions "nothing written since the mark" Log.No_compactions mark;
    append_file path (text_of (prompt_record :: compaction_records));
    check_compactions "one compaction's begin and apply records" (Log.Applied 1) mark;
    append_file path (text_of compaction_records);
    check_compactions "two compactions' records since the mark" (Log.Applied 2) mark)
;;

let test_a_record_still_being_written_is_left_out () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let mark = mark_of home in
    let began = List.nth compaction_records 0 in
    append_file path began;
    check_compactions "a record without its newline" Log.No_compactions mark;
    append_file path "\n";
    check_compactions "the same record once it ends" Log.Unconfirmed mark)
;;

let test_a_record_cut_by_the_mark_is_earlier_activity () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let began = List.nth compaction_records 0 in
    let half = String.length began / 2 in
    write_file path (text_of [ metadata_record ~version:"1.5" ] ^ String.sub began 0 half);
    let mark = mark_of home in
    append_file path (String.sub began half (String.length began - half) ^ "\n");
    check_compactions "the rest of a record begun before the mark" Log.No_compactions mark;
    append_file path (text_of [ began ]);
    check_compactions "a whole record after it" Log.Unconfirmed mark)
;;

(* Each count returns where the next one starts, so consecutive counts see
   every record once, a record still being written included. *)
let test_the_next_count_starts_where_this_one_stopped () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let mark = mark_of home in
    append_file path (text_of compaction_records);
    let began = List.nth compaction_records 0 in
    append_file path began;
    let second = next_of mark in
    check_compactions "the first count" (Log.Applied 1) mark;
    check_compactions "nothing whole since the first count" Log.No_compactions second;
    append_file path "\n";
    let third = next_of second in
    check_compactions "the record that ended after the first count" Log.Unconfirmed second;
    check_compactions "nothing since the second count" Log.No_compactions third)
;;

(* With [compaction_trigger_ratio] below the block ratio, Kimi Code runs the
   compaction after a step without waiting for it, so the apply and complete
   records can land after the prompt's response. Only the prompt that saw the
   application reports a confirmed compaction. *)
let test_a_compaction_counts_where_applied () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let mark = mark_of home in
    let began, rest =
      match compaction_records with
      | began :: rest -> began, rest
      | [] -> fail "no compaction records"
    in
    append_file path (text_of [ prompt_record; began ]);
    let next = next_of mark in
    check_compactions "the prompt that began the compaction" Log.Unconfirmed mark;
    append_file path (text_of (rest @ [ prompt_record ]));
    (* The apply landed after the response. The compaction may summarize the
       next prompt's input too, so that prompt must invalidate retained context. *)
    check_compactions "the apply after the response counts for the next prompt" (Log.Applied 1) next)
;;

let test_delayed_completion () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let mark = mark_of home in
    let began, applied, completed = match compaction_records with
      | [ began; applied; completed ] -> began, applied, completed
      | _ -> fail "incomplete compaction fixture"
    in
    append_file path (text_of [ began; applied ]);
    check_compactions "observed installation" (Log.Applied 1) mark;
    let next = match Log.mark_next_prompt (next_of mark) with
      | Ok next -> next
      | Error err -> fail (Log.error_to_string err)
    in
    append_file path (text_of [ prompt_record; completed ]);
    check_compactions "late completion does not clear retention again" Log.No_compactions next;
    let later = next_of next in
    append_file path (text_of [ completed ]);
    check_compactions "one installation covers one completion" Log.Unconfirmed later;
    let last = next_of later in
    append_file path (text_of [ applied; began ]);
    let pending = next_of last in
    append_file path (text_of [ completed ]);
    check_compactions "a new start needs its own installation" Log.Unconfirmed pending)
;;

let test_compaction_ownership () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let slice label line expected =
      let mark = mark_of home in
      append_file path (text_of [ line ]);
      check_compactions label expected mark
    in
    slice "a child does not replace the main context"
      {|{"type":"context.apply_compaction","agentId":"child"}|} Log.No_compactions;
    slice "unattributed application"
      {|{"type":"context.apply_compaction"}|} Log.Unconfirmed;
    slice "a completion without an application"
      {|{"type":"full_compaction.complete","agentId":"main"}|} Log.Unconfirmed;
    slice "application without a start"
      {|{"type":"context.apply_compaction","agentId":"main"}|} (Log.Applied 1);
    List.iter (fun line ->
      let mark = mark_of home in
      append_file path (text_of [ line ]);
      match Log.read_prompt mark with
      | Error (Log.Malformed_record _) -> ()
      | Error err -> fail (Log.error_to_string err)
      | Ok _ -> fail "ambiguous evidence was accepted")
      [ {|{"type":"context.apply_compaction","type":"full_compaction.begin","agentId":"main"}|}
      ; {|{"type":"context.apply_compaction","agentId":"main","agentId":"child"}|}
      ; {|{"type":"turn.ended","reason":"completed","reason":"failed","agentId":"main"}|}
      ])
;;

let test_unreadable_slices () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let start = text_of [ metadata_record ~version:"1.5"; binding_record ] in
    write_file path start;
    let mark = mark_of home in
    append_file path "not json\n";
    (match Log.read_prompt mark with
     | Error (Log.Malformed_record { byte_offset; _ }) ->
       check int "the bad record's offset" (String.length start) byte_offset
     | Ok _ -> fail "a record that is not JSON was read"
     | Error err -> failf "expected a malformed record, got %s" (Log.error_to_string err));
    write_file path start;
    append_file path {|{"agentId":"main"}|};
    append_file path "\n";
    (match Log.read_prompt mark with
     | Error (Log.Malformed_record _) -> ()
     | Ok _ -> fail "a record without a type was read"
     | Error err -> failf "expected a malformed record, got %s" (Log.error_to_string err));
    write_file path (text_of [ metadata_record ~version:"1.5" ]);
    match Log.read_prompt mark with
    | Error (Log.Record_shrank { marked_at; _ }) ->
      check int "the length at the mark" (String.length start) marked_at
    | Ok _ -> fail "a shrunk record was read"
    | Error err -> failf "expected a shrunk record, got %s" (Log.error_to_string err))
;;

let test_replacement_rejects_an_old_mark () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let first = text_of [ metadata_record ~version:"1.5"; binding_record ] in
    write_file path first;
    let mark = mark_of home in
    let replacement = path ^ ".replacement" in
    write_file replacement (first ^ text_of [ prompt_record; completed_record ]);
    Unix.rename replacement path;
    (match Log.read_prompt mark with
     | Error (Log.Record_replaced { path = observed }) -> check string "file path" path observed
     | Error error -> fail (Log.error_to_string error)
     | Ok _ -> fail "the old mark was read against a different file");
    let settled = mark_of home in
    append_file path (text_of compaction_records);
    check_compactions "a fresh mark follows the replacement" (Log.Applied 1) settled)
;;

let turn_end_name = function
  | None -> "none"
  | Some Log.Turn_completed -> "completed"
  | Some Log.Turn_cancelled -> "cancelled"
  | Some (Log.Turn_failed { code; message; status; _ }) ->
    Printf.sprintf
      "failed %s %s %s"
      code
      (match status with
       | Some n -> string_of_int n
       | None -> "-")
      message
;;

let read_turn_end mark =
  match Log.read_prompt mark with
  | Ok (record, _) -> turn_end_name record.Log.turn_end
  | Error err -> failf "read failed: %s" (Log.error_to_string err)
;;

let test_quota_evidence () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let check_record label line expected =
      let mark = mark_of home in
      append_file path (text_of [ prompt_record; line ]);
      match Log.read_prompt mark with
      | Ok ({ turn_end = Some (Log.Turn_failed failure); _ }, _) ->
        check bool label expected (failure.quota_evidence = Log.Non_retryable_quota)
      | Ok _ -> failf "%s did not retain the failure" label
      | Error err -> fail (Log.error_to_string err)
    in
    check_record "recorded weekly exhaustion" weekly_limit_record true;
    let field key value = key, `String value in
    let provider = field "code" "provider.api_error" in
    let quota = field "name" "APIProviderQuotaExhaustedError" in
    let status n = "details", `Assoc [ "statusCode", `Int n ] in
    let no_retry = "retryable", `Bool false in
    let test label fields expected =
      let error = `Assoc (field "message" "changed wording" :: fields) in
      let record = `Assoc [ field "type" "turn.ended"; field "agentId" "main";
                             field "reason" "failed"; "error", error ] in
      check_record label (Yojson.Safe.to_string record) expected
    in
    test "independent of text" [ provider; quota; status 429; no_retry ] true;
    test "unnamed throttle" [ provider; status 429; no_retry ] false;
    test "other error" [ provider; field "name" "Other"; status 429; no_retry ] false;
    test "retryable" [ provider; quota; status 429; "retryable", `Bool true ] false;
    test "retryability missing" [ provider; quota; status 429 ] false;
    test "wrong retryability type" [ provider; quota; status 429; field "retryable" "false" ] false;
    test "no status" [ provider; quota; no_retry ] false;
    test "auth error" [ provider; quota; status 401; no_retry ] false;
    test "other code" [ field "code" "other"; quota; status 429; no_retry ] false)
;;

let test_failure_does_not_settle_the_next_prompt () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let previous = mark_of home in
    append_file path (text_of ([ prompt_record ] @ compaction_records @ [ weekly_limit_record ]));
    let current =
      match Log.mark_next_prompt previous with
      | Ok m -> m
      | Error err -> fail (Log.error_to_string err)
    in
    check string "the previous failure does not end a new prompt" "none" (read_turn_end current);
    append_file path (text_of [ weekly_limit_record ]);
    check string "a late ending needs its own start" "none" (read_turn_end current);
    append_file path (text_of [ prompt_record; completed_record ]);
    check string "the new prompt succeeds" "completed" (read_turn_end current);
    check_compactions "keep the failed prompt's compactions" (Log.Applied 1) current;
    check_compactions "count them only once" Log.No_compactions (next_of current))
;;

let test_numbered_endings () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let before = mark_of home in
    let first = {|{"type":"turn.prompt","agentId":"main","turnId":0}|} in
    let second = {|{"type":"turn.prompt","agentId":"main","turnId":1}|} in
    append_file path (text_of (first :: compaction_records));
    let current =
      match Log.mark_next_prompt before with
      | Ok mark -> mark
      | Error err -> fail (Log.error_to_string err)
    in
    append_file path (text_of [ second; weekly_limit_record ]);
    check string "old quota does not end the new turn" "none" (read_turn_end current);
    check_compactions "count prior compactions" (Log.Applied 1) current;
    let waiting = next_of current in
    append_file path (text_of
      [ {|{"type":"turn.ended","agentId":"sibling","turnId":1,"reason":"cancelled"}|}
      ; {|{"type":"turn.ended","agentId":"main","reason":"cancelled"}|} ]);
    check string "wrong agent or missing number" "none" (read_turn_end waiting);
    let still_waiting = next_of waiting in
    append_file path (text_of [ completed_record ]);
    check string "matched completion across reads" "completed" (read_turn_end still_waiting);
    check string "matched completion in one read" "completed" (read_turn_end current);
    check_compactions "no prior compactions twice" Log.No_compactions still_waiting;
    let fresh = next_of still_waiting in
    append_file path (text_of [ first; weekly_limit_record ]);
    (match Log.read_prompt fresh with
     | Ok ({ turn_end = Some (Log.Turn_failed { quota_evidence = Log.Non_retryable_quota; _ }); _ }, _) -> ()
     | Ok _ -> fail "matching quota failure was lost"
     | Error err -> fail (Log.error_to_string err));
    let bad = next_of fresh in
    append_file path (text_of [ {|{"type":"turn.prompt","agentId":"main","turnId":"0"}|} ]);
    match Log.read_prompt bad with
    | Error (Log.Malformed_record _) -> ()
    | Error err -> fail (Log.error_to_string err)
    | Ok _ -> fail "an invalid turn ID was treated as an unnumbered start")
;;

let test_unnumbered_overlap () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let before = mark_of home in
    append_file path (text_of [ prompt_record ]);
    let next =
      match Log.mark_next_prompt (next_of before) with
      | Ok m -> Log.expect_prompt m ~text:None
      | Error err -> fail (Log.error_to_string err)
    in
    append_file path (text_of (prompt_record :: compaction_records @ [ weekly_limit_record ]));
    check string "overlapping unnumbered start cannot prove a failure" "none" (read_turn_end next);
    check string "overlap in one read" "none" (read_turn_end before);
    check_compactions "overlap does not hide compactions" (Log.Applied 1) next;
    let after = next_of next in
    check bool "waiting longer cannot identify an unnumbered overlap"
      false (Log.can_still_end after);
    let after =
      match Log.mark_next_prompt after with
      | Ok m -> m
      | Error err -> fail (Log.error_to_string err)
    in
    append_file path (text_of [ prompt_record; weekly_limit_record ]);
    check string "the remaining old ending cannot settle a third start" "none" (read_turn_end after);
    append_file path (text_of [ completed_record; prompt_record;
      {|{"type":"turn.ended","agentId":"other","turnId":1,"reason":"cancelled"}|} ]);
    check string "another agent cannot settle the next start" "none" (read_turn_end after);
    append_file path (text_of [ completed_record ]);
    check string "next unambiguous completion" "completed" (read_turn_end after))
;;

let test_mixed_turn_numbers () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let read m =
      match Log.read_prompt m with
      | Ok pair -> pair
      | Error err -> fail (Log.error_to_string err)
    in
    let before = Log.expect_prompt (mark_of home) ~text:(Some "current") in
    let old = {|{"type":"turn.prompt","agentId":"main","turnId":0,"input":[{"type":"text","text":"older"}]}|} in
    let unnumbered = {|{"type":"turn.prompt","agentId":"main","input":[{"type":"text","text":"current"}]}|} in
    append_file path (text_of [ unnumbered ]);
    let _, marked = read before in
    append_file path (text_of [ old; weekly_limit_record ]);
    let mixed, pending = read marked in
    check string "mixed overlap in the same read" "none" (read_turn_end before);
    check bool "no further polling resolves a mixed overlap" false (Log.can_still_end pending);
    check string "an older numbered failure cannot settle the current unnumbered prompt" "none"
      (turn_end_name mixed.turn_end);
    append_file path (text_of [ completed_record ]);
    let drained, _ = read pending in
    check string "neither ambiguous ending proves quota" "none" (turn_end_name drained.turn_end);
    let submit previous text =
      match Log.mark_next_prompt previous with
      | Ok m -> Log.expect_prompt m ~text:(Some text)
      | Error err -> fail (Log.error_to_string err)
    in
    let waiting = Log.expect_prompt (mark_of home) ~text:(Some "current") in
    append_file path (text_of [ unnumbered ]);
    let _, open_start = read waiting in
    let numbered = submit open_start "older" in
    append_file path (text_of [ old; weekly_limit_record ]);
    let result, _ = read numbered in
    match result.turn_end with
    | Some (Log.Turn_failed { quota_evidence = Log.Non_retryable_quota; _ }) -> ()
    | Some _ | None -> fail "a missing older end must not suppress a numbered quota")
;;

let test_numbered_turn_between_unnumbered_starts () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let submit mark text =
      match Log.mark_next_prompt mark with
      | Ok m -> Log.expect_prompt m ~text:(Some text)
      | Error err -> fail (Log.error_to_string err)
    in
    let start text =
      {|{"type":"turn.prompt","agentId":"main","input":[{"type":"text","text":"|} ^ text ^ {|"}]}|}
    in
    let middle = {|{"type":"turn.prompt","agentId":"main","turnId":1,"input":[{"type":"text","text":"middle"}]}|} in
    let first = Log.expect_prompt (mark_of home) ~text:(Some "first") in
    append_file path (text_of [ start "first" ]);
    let second = submit (next_of first) "middle" in
    append_file path (text_of [ middle; completed_record ]);
    check string "the numbered prompt can complete" "completed" (read_turn_end second);
    let third = submit (next_of second) "third" in
    append_file path (text_of (start "third" :: compaction_records));
    let waiting = next_of third in
    check bool "the first prompt is still open" false (Log.can_still_end waiting);
    append_file path (text_of [ weekly_limit_record; completed_record ]);
    check string "a late failure cannot reach the third prompt" "none" (read_turn_end waiting);
    check string "reading both endings with the third start" "none" (read_turn_end third);
    check_compactions "the overlap still has one application" (Log.Applied 1) third;
    let last = submit (next_of waiting) "last" in
    append_file path (text_of [ start "last"; completed_record ]);
    check string "the next isolated prompt completes" "completed" (read_turn_end last);
    check_compactions "the earlier compaction stays counted" Log.No_compactions last)
;;

let test_numbered_quota_with_late_unnumbered_start () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let first = Log.expect_prompt (mark_of home) ~text:(Some "older") in
    let current =
      match Log.mark_next_prompt first with
      | Ok m -> Log.expect_prompt m ~text:(Some "current")
      | Error err -> fail (Log.error_to_string err)
    in
    let numbered = {|{"type":"turn.prompt","agentId":"main","turnId":0,"input":[{"type":"text","text":"current"}]}|} in
    let late = {|{"type":"turn.prompt","agentId":"main","input":[{"type":"text","text":"older"}]}|} in
    append_file path (text_of [ numbered; late ]);
    let waiting = next_of current in
    check bool "an exact match is still possible" true (Log.can_still_end waiting);
    append_file path (text_of [ weekly_limit_record; completed_record ]);
    List.iter (fun mark ->
      match Log.read_prompt mark with
      | Ok ({ turn_end = Some (Log.Turn_failed { quota_evidence = Log.Non_retryable_quota; _ }); _ }, _) -> ()
      | Ok _ -> fail "an unnumbered start hid a numbered quota"
      | Error err -> fail (Log.error_to_string err))
      [ current; waiting ];
    let duplicate = Log.expect_prompt (mark_of home) ~text:(Some "current") in
    append_file path (text_of [ numbered; numbered; weekly_limit_record ]);
    check string "two open starts with the same key cannot prove quota"
      "none" (read_turn_end duplicate);
    let ambiguous = next_of duplicate in
    append_file path (text_of [ weekly_limit_record ]);
    check string "the second ending cannot disambiguate identical keys"
      "none" (read_turn_end ambiguous))
;;

let test_unidentified_start ~earlier ~middle ~retry () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let submit m text =
      match Log.mark_next_prompt m with
      | Ok m -> Log.expect_prompt m ~text
      | Error err -> fail (Log.error_to_string err)
    in
    let lost = List.fold_left submit (mark_of home) earlier in
    let rows, prompt, during = middle in
    append_file path (text_of rows);
    let marked = submit lost (Some prompt) in
    append_file path (text_of during);
    let retry_mark =
      match during with
      | [] -> marked
      | _ -> submit (next_of marked) (Some retry)
    in
    let start turn =
      Printf.sprintf
        {|{"type":"turn.prompt","agentId":"main","turnId":%d,"input":[{"type":"text","text":"%s"}]}|}
        turn retry
    in
    append_file path (text_of [ start 0; weekly_limit_record; start 2;
      {|{"type":"turn.ended","agentId":"main","turnId":2,"reason":"completed"}|} ]);
    check string "neither start proves which RPC failed" "none" (read_turn_end retry_mark);
    let clear = submit (next_of retry_mark) (Some retry) in
    append_file path (text_of [ start 1; completed_record ]);
    check string "no anonymous starts left" "completed" (read_turn_end clear))
;;

let text_b =
  {|{"type":"turn.prompt","agentId":"main","turnId":1,"input":[{"type":"text","text":"B"}]}|}
;;

let test_reattached_prompt () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let old = {|{"type":"turn.prompt","agentId":"main","turnId":0}|} in
    write_file path (text_of ([ metadata_record ~version:"1.5"; binding_record; old ] @ compaction_records));
    let before = Log.expect_prompt (mark_of home) ~text:None in
    append_file path (text_of [ prompt_record; weekly_limit_record; completed_record ]);
    check string "a pre-existing prompt can still be waiting" "none" (read_turn_end before);
    check_compactions "old compactions stay outside the mark" Log.No_compactions before;
    let drained = mark_of home in
    append_file path (text_of [ prompt_record; completed_record ]);
    check string "closed history is harmless" "completed" (read_turn_end drained))
;;

let test_duplicate_before_mark () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let started = {|{"type":"turn.prompt","agentId":"main","turnId":0}|} in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record; started ]);
    let before = Log.expect_prompt (mark_of home) ~text:None in
    append_file path (text_of [ started; weekly_limit_record ]);
    check string "a duplicate number across the mark is still ambiguous" "none"
      (read_turn_end before))
;;

let test_incomplete_agent_id () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let unnamed = {|{"type":"turn.prompt","turnId":0}|} in
    let named = {|{"type":"turn.prompt","agentId":"main","turnId":0}|} in
    let other = {|{"type":"turn.prompt","agentId":"sibling","turnId":0}|} in
    let missing_agent_end = {|{"type":"turn.ended","turnId":0,"reason":"completed"}|} in
    let check_pair label prior current ending expected =
      write_file path (text_of [ metadata_record ~version:"1.5"; binding_record; prior ]);
      let before = Log.expect_prompt (mark_of home) ~text:None in
      append_file path (text_of [ current ]);
      let pending = next_of before in
      append_file path (text_of [ ending ]);
      check string label expected (read_turn_end before);
      check string (label ^ " across slices") expected (read_turn_end pending)
    in
    check_pair "a child pair cannot own a main submission" binding_record other
      {|{"type":"turn.ended","agentId":"sibling","turnId":0,"reason":"completed"}|} "none";
    check_pair "an unidentified pair cannot own a main submission" binding_record unnamed
      missing_agent_end "none";
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let mark = Log.expect_prompt (mark_of home) ~text:None in
    append_file path (text_of [ other; named; weekly_limit_record ]);
    (match Log.read_prompt mark with
     | Ok ({ turn_end = Some (Log.Turn_failed { quota_evidence = Log.Non_retryable_quota; _ }); _ }, _) -> ()
     | Ok _ -> fail "a child consumed the pending main submission"
     | Error err -> fail (Log.error_to_string err));
    check_pair "late named failure after an unidentified start" unnamed prompt_record
      weekly_limit_record "none";
    check_pair "same number with unknown earlier agent" unnamed named weekly_limit_record "none";
    check_pair "same number with unknown later agent" named unnamed missing_agent_end "none";
    check_pair "distinct known agents can reuse a number" other named
      {|{"type":"turn.ended","agentId":"main","turnId":0,"reason":"completed"}|} "completed")
;;

let test_history_hole_around_open_key () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    let started = {|{"type":"turn.prompt","agentId":"main","turnId":0}|} in
    List.iter (fun history ->
      write_file path (text_of (metadata_record ~version:"1.5" :: history));
      let before = Log.expect_prompt (mark_of home) ~text:None in
      append_file path (text_of (started :: compaction_records @ [ weekly_limit_record ]));
      check string "a damaged row cannot hide a duplicate key" "none" (read_turn_end before);
      check_compactions "only new compactions count" (Log.Applied 1) before;
      let next = match Log.mark_next_prompt (next_of before) with
        | Ok m -> Log.expect_prompt m ~text:(Some "B")
        | Error err -> fail (Log.error_to_string err)
      in
      append_file path (text_of [ text_b; completed_record ]);
      check string "another number can still finish" "completed" (read_turn_end next))
      [ [ started; "bad old row" ]; [ "bad old row"; started ] ])
;;

let test_unreadable_history () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; "bad old row" ]);
    let before = mark_of home in
    append_file path (text_of (prompt_record :: weekly_limit_record :: compaction_records));
    check string "incomplete history cannot settle an unnumbered turn" "none"
      (read_turn_end before);
    check_compactions "read new compactions even with an incomplete history" (Log.Applied 1) before;
    let next = next_of before in
    append_file path (text_of [ text_b; completed_record ]);
    check string "numbered turns can still settle" "completed" (read_turn_end next))
;;

let test_input_attribution () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let read m =
      match Log.read_prompt m with
      | Ok pair -> pair
      | Error err -> fail (Log.error_to_string err)
    in
    let before = Log.expect_prompt (mark_of home) ~text:(Some "current") in
    let old = {|{"type":"turn.prompt","agentId":"main","turnId":0,"input":[{"type":"text","text":"older"}]}|} in
    let current = {|{"type":"turn.prompt","agentId":"main","turnId":1,"input":[{"type":"text","text":"current"}]}|} in
    append_file path (text_of (old :: compaction_records @ [ weekly_limit_record ]));
    let late, waiting = read before in
    check string "a different input cannot prove quota" "none" (turn_end_name late.turn_end);
    check int "keep the late start" 1 late.starts;
    check compactions_t "keep the late application" (Log.Applied 1) late.compactions;
    append_file path (text_of [ current; old; weekly_limit_record ]);
    let still_pending, started = read waiting in
    check string "old pair cannot settle a confirmed start" "none"
      (turn_end_name still_pending.turn_end);
    append_file path (text_of [ completed_record ]);
    let accepted, _ = read started in
    check string "the matching ending settles across reads" "completed" (turn_end_name accepted.turn_end);
    check bool "input confirmation survives the split" true (Log.can_still_end started);
    check compactions_t "compactions are not counted twice" Log.No_compactions accepted.compactions;
    let submit previous text =
      match Log.mark_next_prompt previous with
      | Ok m -> Log.expect_prompt m ~text:(Some text)
      | Error err -> fail (Log.error_to_string err)
    in
    let failed_rpc = Log.expect_prompt (mark_of home) ~text:(Some "older") in
    let other = submit failed_rpc "current" in
    append_file path (text_of [ current; completed_record ]);
    let middle, next = read other in
    check string "a distinct middle prompt succeeds" "completed" (turn_end_name middle.turn_end);
    let retry = submit next "older" in
    append_file path (text_of [ old; weekly_limit_record ]);
    let repeated, pending = read retry in
    check string "earlier identical RPC was not erased" "none" (turn_end_name repeated.turn_end);
    check bool "another identical start can still arrive" true (Log.can_still_end pending);
    append_file path (text_of [ old; weekly_limit_record ]);
    let ambiguous, drained = read pending in
    check string "neither identical pair proves a failure" "none" (turn_end_name ambiguous.turn_end);
    check bool "polling cannot distinguish the two calls" false (Log.can_still_end drained);
    let fresh = submit drained "older" in
    append_file path (text_of [ old; weekly_limit_record; current; completed_record ]);
    let settled, _ = read fresh in
    match settled.turn_end with
    | Some (Log.Turn_failed { quota_evidence = Log.Non_retryable_quota; _ }) -> ()
    | Some _ | None -> fail "a later unrelated start erased a confirmed quota")
;;

let test_reads_how_the_prompt_ended () =
  with_home (fun home ->
    let path = record_path home ~workspace ~id:session_id in
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let first = mark_of home in
    append_file path (text_of [ prompt_record ]);
    check string "a prompt the host has not ended" "none" (read_turn_end first);
    append_file path (text_of [ weekly_limit_record ]);
    check
      string
      "a prompt the weekly limit refused"
      "failed provider.api_error 429 You've reached your weekly (7-day) usage limit."
      (read_turn_end first);
    (* A failed prompt keeps its mark, so the next prompt is read from it. *)
    append_file path (text_of [ prompt_record ]);
    check
      string
      "the prompt after a failure starts with no ending"
      "none"
      (read_turn_end first);
    append_file path {|{"type":"turn.ended","agentId":"main","turnId":1,"reason":"cancel|};
    check string "an ending still being written is no ending" "none" (read_turn_end first);
    let partial = next_of first in
    let separate =
      match Log.mark_next_prompt partial with
      | Ok m -> m
      | Error err -> fail (Log.error_to_string err)
    in
    append_file path "led\",\"time\":1}\n";
    check string "a cancelled prompt" "cancelled" (read_turn_end first);
    check string "continue the pending record" "cancelled" (read_turn_end partial);
    check string "the next prompt has no ending yet" "none" (read_turn_end separate);
    let second = next_of first in
    append_file path (text_of [ prompt_record; completed_record ]);
    check string "the next prompt reads only its own ending" "completed" (read_turn_end second);
    let third = next_of second in
    append_file
      path
      (text_of
         [ {|{"type":"turn.ended","agentId":"main","turnId":2,"reason":"paused","time":1}|} ]);
    (match Log.read_prompt third with
     | Error (Log.Malformed_record _) -> ()
     | Ok (record, _) ->
       failf "an unknown reason was read as %s" (turn_end_name record.Log.turn_end)
     | Error err -> failf "expected a malformed record, got %s" (Log.error_to_string err));
    write_file path (text_of [ metadata_record ~version:"1.5"; binding_record ]);
    let fresh = mark_of home in
    append_file
      path
      (text_of [ {|{"type":"turn.ended","agentId":"main","turnId":0,"reason":"failed","time":1}|} ]);
    match Log.read_prompt fresh with
    | Error (Log.Malformed_record _) -> ()
    | Ok (record, _) ->
      failf "a failure without its error was read as %s" (turn_end_name record.Log.turn_end)
    | Error err -> failf "expected a malformed record, got %s" (Log.error_to_string err))
;;

(* ── Through the ACP client ───────────────────────────────────────────────── *)

(* A stand-in for [kimi acp]: it creates the session record when the session is
   made, appends to it while a prompt runs, and like Kimi Code 2.7.3 sends one
   [usage_update] per prompt, just before the response. The prompt text says
   whether the prompt compacts, whether it fails or the weekly limit refuses it,
   and what [used] the update carries. *)
let kimi_mock_host_script =
  Printf.sprintf
    {|#!/usr/bin/env python3
import json, os, re, sys, time

SESSION = %S
WORKSPACE = %S
METADATA = %S
PROMPT_RECORD = %S
COMPACTION = %S
WEEKLY_LIMIT = %S
COMPLETED = %S

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

record = None
delayed = None
number = 0

def ended(template, turn):
    return json.dumps(dict(json.loads(template), turnId=turn)) + "\n"

# Kimi Code 2.7.3 writes how a prompt ended after its answer: on 2026-11-27
# the [turn.ended] record came 100 ms to 1 s after [end_turn] (#55292).
def answer_then_record(mid, ending):
    send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    time.sleep(0.3)
    append(ending)

# The test removes the record before its last prompt; the host goes on.
def append(text):
    try:
        with open(record, "a", encoding="utf-8") as f:
            f.write(text)
    except FileNotFoundError:
        pass

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if mid is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"loadSession": True}
        }})
    elif method == "session/new":
        directory = os.path.join(
            os.environ["KIMI_CODE_HOME"], "sessions", WORKSPACE, SESSION, "agents", "main")
        os.makedirs(directory)
        record = os.path.join(directory, "wire.jsonl")
        append(METADATA)
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": SESSION}})
    elif method == "session/prompt":
        text = json.dumps(msg.get("params"))
        number += 1
        current = json.dumps(dict(json.loads(PROMPT_RECORD), input=msg["params"]["prompt"], turnId=number)) + "\n"
        refused = ended(WEEKLY_LIMIT, number)
        completed = ended(COMPLETED, number)
        if delayed is not None:
            append(delayed)
            delayed = None
            if "same-input" in text:
                send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
                continue
        if "defer-record" in text:
            deferred_rpc = current + COMPACTION + refused
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": "mock failure"}})
            continue
        if "continue-after-defer" in text:
            # The earlier RPC's complete record is flushed only now.
            append(deferred_rpc)
            if "unrecorded" in text:
                if "flush-next" in text:
                    delayed = current + COMPACTION + refused
                send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
            else:
                answer_then_record(mid, current + completed)
            continue
        if "late-start" in text:
            # ACP answered before the host flushed even the prompt record.
            answer_then_record(mid, current + completed)
            continue
        append(current)
        if "begin-only" in text:
            append(COMPACTION.splitlines(keepends=True)[0])
        if "apply-only" in text:
            append(COMPACTION.splitlines(keepends=True)[1])
        if "compact" in text:
            append(COMPACTION)
        if "fail" in text:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": "mock failure"}})
            continue
        # Like Kimi Code 2.7.3 past the weekly limit: no message, end_turn, and
        # the cause only in the record.
        if "weekly" in text:
            answer_then_record(mid, refused)
            continue
        if "throttle" in text:
            # Identical 429 and human-readable message, no named quota failure.
            ending = json.loads(refused)
            del ending["error"]["name"]
            answer_then_record(mid, json.dumps(ending) + "\n")
            continue
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": SESSION,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "pong"}}
        }})
        used = int(re.search(r"used=([0-9]+)", text).group(1))
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": SESSION,
            "update": {"sessionUpdate": "usage_update", "used": used, "size": 1048576}
        }})
        answer_then_record(mid, completed)
    else:
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
|}
    session_id
    workspace
    (text_of [ metadata_record ~version:"1.5"; binding_record ])
    (text_of [ prompt_record ])
    (text_of compaction_records)
    (text_of [ weekly_limit_record ])
    (text_of [ completed_record ])
;;

let with_kimi_code_home dir f =
  let previous = Sys.getenv_opt "KIMI_CODE_HOME" in
  Unix.putenv "KIMI_CODE_HOME" dir;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Unix.putenv "KIMI_CODE_HOME" value
      | None -> Unix.unsetenv "KIMI_CODE_HOME")
    f
;;

let compaction_name = function
  | Runtime_acp_client.No_compaction_observed -> "not compacted"
  | Runtime_acp_client.Compacted -> "compacted"
  | Runtime_acp_client.Compaction_unknown unknown ->
    "unknown: " ^ Runtime_acp_client.compaction_unknown_to_string unknown
;;

let test_a_kimi_prompt_reads_its_compactions_from_the_session_record () =
  with_home (fun home ->
    let mock_script = Filename.concat home "mock_kimi.py" in
    Out_channel.with_open_text mock_script (fun oc -> output_string oc kimi_mock_host_script);
    with_kimi_code_home home (fun () ->
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
        let cfg =
          { (Runtime_acp_protocol.default_config ~driver:Runtime_acp_driver.Kimi_code ~cwd:home) with
            cli_path = "python3"
          ; args = [ mock_script ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ~keeps_session:true () with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
            let session =
              match Runtime_acp_session.new_session client ~cwd:home () with
              | Ok s -> s
              | Error err ->
                failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
            in
            let prompt ~prior text =
              match
                Runtime_acp_client.prompt
                  client
                  ~session_id:session.session_id
                  ~blocks:[ Runtime_acp_protocol.Text_block text ]
                  ~prior_context_used:prior
                  ()
              with
              | Ok result -> result.Runtime_acp_client.context_compaction
              | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)
            in
            (* A late compaction while waiting for writer admission. The peer
               records only the refreshed text. Matching the outgoing delta's
               old fingerprint would miss the recorded refusal. *)
            let before = Runtime_acp_connection.session_compactions client ~session_id:session.session_id in
            let before_send () =
              Runtime_acp_connection.dispatch_incoming_message client
                (`Assoc [ "method", `String "session/update"
                        ; "params", `Assoc [
                            "sessionId", `String session.session_id
                          ; "update", `Assoc [ "sessionUpdate", `String "compaction_update"
                                             ; "compactionId", `String "admission"
                                             ; "status", `String "completed" ] ] ]);
              Ok ()
            in
            let project_context current =
              match Runtime_acp_compaction.since ~unconfirmed:() ~previous:before current with
              | Compacted -> Some [ Runtime_acp_protocol.Text_block "weekly begin-only" ]
              | No_compaction_observed | Compaction_unknown () -> None
            in
            (match
               Runtime_acp_client.prompt client ~session_id:session.session_id
                 ~before_send ~project_context
                 ~blocks:[ Runtime_acp_protocol.Text_block "delta used=20000" ]
                 ~prior_context_used:20000 ()
             with
             | Error (Runtime_acp_error.Host_turn_failed _) -> ()
             | Error err -> fail (Runtime_acp_error.error_to_string err)
             | Ok _ -> fail "the host refused this turn");
            (match prompt ~prior:20000 "carry on used=30000" with
             | Runtime_acp_client.Compaction_unknown Runtime_acp_client.Kimi_application_unconfirmed -> ()
             | other -> failf "carrying a start must preserve uncertainty: %s" (compaction_name other));
            (match prompt ~prior:30000 "begin-only used=40000" with
             | Runtime_acp_client.Compaction_unknown Runtime_acp_client.Kimi_application_unconfirmed -> ()
             | other -> failf "a start cannot prove application: %s" (compaction_name other));
            (match prompt ~prior:40000 "apply-only used=50000" with
             | Runtime_acp_client.Compacted -> ()
             | other -> failf "the delayed application was lost: %s" (compaction_name other));
            (* The count rose past the previous prompt's: only the record shows
               the compaction. *)
            check
              string
              "a compaction the prompt grew past"
              "compacted"
              (compaction_name (prompt ~prior:50000 "compact used=60000"));
            check
              string
              "a prompt that did not compact"
              "not compacted"
              (compaction_name (prompt ~prior:60000 "carry on used=70000"));
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:session.session_id
                 ~blocks:[ Runtime_acp_protocol.Text_block "compact and fail" ]
                 ~prior_context_used:70000
                 ()
             with
             | Error _ -> ()
             | Ok _ -> fail "the mock host answers this prompt with an error");
            check
              string
              "a compaction during a failed prompt counts at the next one"
              "compacted"
              (compaction_name (prompt ~prior:70000 "carry on used=80000"));
            (match prompt ~prior:80000 "carry on used=30000" with
             | Runtime_acp_client.Compaction_unknown Runtime_acp_client.Occupancy_decreased -> ()
             | other ->
               failf "a fall alone cannot prove compaction: %s" (compaction_name other));
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:session.session_id
                 ~blocks:[ Runtime_acp_protocol.Text_block "weekly after a compact" ]
                 ~prior_context_used:30000
                 ()
             with
             | Error
                 (Runtime_acp_error.Host_turn_failed
                    { code
                    ; message
                    ; refusal = Some (Llm_provider.Retry.Signal_hard_quota { retry_after = None; _ })
                    ; _
                    }) ->
               check string "the host's code" "provider.api_error" code;
               check
                 string
                 "the host's message"
                 "You've reached your weekly (7-day) usage limit."
                 message
             | Error err ->
               failf
                 "expected a hard quota without a stated reset, got %s"
                 (Runtime_acp_error.error_to_string err)
             | Ok _ -> fail "a prompt the host recorded as failed was read as an answer");
            check
              string
              "a compaction during a recorded failure counts at the next prompt"
              "compacted"
              (compaction_name (prompt ~prior:30000 "late-start"));
            check
              string
              "the prompt after that counts only its own records"
              "not compacted"
              (compaction_name (prompt ~prior:31000 "carry on used=32000"));
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:session.session_id
                 ~blocks:[ Runtime_acp_protocol.Text_block "throttle" ]
                 ~prior_context_used:32000
                 ()
             with
             | Error
                 (Runtime_acp_error.Host_turn_failed
                    { refusal = Some (Llm_provider.Retry.Signal_rate_limited _); _ }) -> ()
             | Error err ->
               failf "expected an ordinary throttle, got %s" (Runtime_acp_error.error_to_string err)
             | Ok _ -> fail "the host's throttle was read as an answer");
            let defer_failure () =
              match Runtime_acp_client.prompt client ~session_id:session.session_id
                      ~blocks:[ Runtime_acp_protocol.Text_block "defer-record" ] () with
              | Error _ -> ()
              | Ok _ -> fail "expected RPC failure for first prompt"
            in
            defer_failure ();
            check string "a delayed pair cannot settle the next prompt"
              "compacted" (compaction_name (prompt ~prior:32000 "continue-after-defer"));
            defer_failure ();
            check string "one pair for two calls cannot establish a quota even at the deadline"
              "compacted" (compaction_name (prompt ~prior:32000 "continue-after-defer unrecorded"));
            (match Runtime_acp_client.prompt client ~session_id:session.session_id
                     ~blocks:[ Runtime_acp_protocol.Text_block "weekly" ] () with
             | Error (Runtime_acp_error.Host_turn_failed
                 { refusal = Some (Llm_provider.Retry.Signal_hard_quota _); _ }) -> ()
             | Error err -> failf "expected quota on the next distinct prompt: %s"
                              (Runtime_acp_error.error_to_string err)
             | Ok _ -> fail "a fresh prompt with its own quota must still fail");
            (* The host records the text it was sent, U+FFFD for the broken byte. *)
            (match Runtime_acp_client.prompt client ~session_id:session.session_id
                     ~blocks:[ Runtime_acp_protocol.Text_block "weekly \x80" ] () with
             | Error (Runtime_acp_error.Host_turn_failed
                 { refusal = Some (Llm_provider.Retry.Signal_hard_quota _); _ }) -> ()
             | Error err -> failf "expected quota on a prompt with a broken byte: %s"
                              (Runtime_acp_error.error_to_string err)
             | Ok _ -> fail "the host's record of a repaired prompt was not found");
            defer_failure ();
            let flush_next = "continue-after-defer unrecorded flush-next" in
            check string "the delayed prompt has no result at its deadline"
              "compacted" (compaction_name (prompt ~prior:32000 flush_next));
            check string "a delayed pair after the next RPC mark does not assign quota"
              "compacted" (compaction_name (prompt ~prior:32000 "new request used=34000"));
            check string "a failed start's compactions are counted once"
              "not compacted" (compaction_name (prompt ~prior:34000 "carry on used=35000"));
            defer_failure ();
            let repeated = flush_next ^ " same-input" in
            ignore (prompt ~prior:35000 repeated);
            check string "the same text does not identify a lone pair"
              "compacted" (compaction_name (prompt ~prior:35000 repeated));
            Fs_compat.remove_tree (Filename.concat home "sessions");
            (match prompt ~prior:32000 "carry on used=40000" with
             | Runtime_acp_client.Compaction_unknown
                 (Runtime_acp_client.Kimi_session_record_unreadable (Log.Read_failed _)) -> ()
             | other ->
               failf
                 "a record gone since the last count must leave the compaction unknown, got %s"
                 (compaction_name other));
            match prompt ~prior:40000 "carry on used=50000" with
            | Runtime_acp_client.Compaction_unknown
                (Runtime_acp_client.Kimi_session_record_unreadable
                   (Log.Session_record_not_found _)) -> ()
            | other ->
              failf
                "a session without a record must leave the compaction unknown, got %s"
                (compaction_name other))))))
;;

let () =
  run
    "runtime_kimi_session_log"
    [ ( "record"
      , [ test_case "home from the host's environment" `Quick test_root_of_environment
        ; test_case "a session that cannot be located" `Quick test_locate_errors
        ; test_case "the format version is checked" `Quick test_protocol_version_is_checked
        ; test_case
            "compactions written after the mark"
            `Quick
            test_counts_the_compactions_after_the_mark
        ; test_case
            "a record still being written"
            `Quick
            test_a_record_still_being_written_is_left_out
        ; test_case
            "a record cut by the mark"
            `Quick
            test_a_record_cut_by_the_mark_is_earlier_activity
        ; test_case
            "the next count starts where this one stopped"
            `Quick
            test_the_next_count_starts_where_this_one_stopped
        ; test_case
            "only the application confirms a split compaction"
            `Quick
            test_a_compaction_counts_where_applied
        ; test_case "late completion does not invalidate retained input twice" `Quick test_delayed_completion
        ; test_case "only an unambiguous main application counts" `Quick test_compaction_ownership
        ; test_case "another file cannot reuse the old mark" `Quick test_replacement_rejects_an_old_mark
        ; test_case "slices that cannot be read" `Quick test_unreadable_slices
        ; test_case "how the prompt ended" `Quick test_reads_how_the_prompt_ended
        ; test_case "quota evidence in a failed prompt" `Quick test_quota_evidence
        ; test_case "a numbered ending must match its start" `Quick test_numbered_endings
        ; test_case "overlapping unnumbered prompts" `Quick test_unnumbered_overlap
        ; test_case "mixed numbered and unnumbered starts" `Quick test_mixed_turn_numbers
        ; test_case "numbered turn between unnumbered starts" `Quick
            test_numbered_turn_between_unnumbered_starts
        ; test_case "numbered quota with late unnumbered start" `Quick
            test_numbered_quota_with_late_unnumbered_start
        ; test_case "missing input on the middle start" `Quick
            (test_unidentified_start ~earlier:[ Some "A" ]
               ~middle:([], "B", [ prompt_record; completed_record ]) ~retry:"A")
        ; test_case "missing input on an earlier RPC" `Quick
            (test_unidentified_start ~earlier:[ None ]
               ~middle:([], "B", [ text_b; completed_record ]) ~retry:"A")
        ; test_case "missing input after the first ambiguity" `Quick
            (test_unidentified_start ~earlier:[ Some "A"; Some "B" ]
               ~middle:([], "B", [ text_b; completed_record; prompt_record; completed_record ]) ~retry:"A")
        ; test_case "missing input before the next prompt mark" `Quick
            (test_unidentified_start ~earlier:[ Some "B"; None ]
               ~middle:([ prompt_record; completed_record ], "A", []) ~retry:"A")
        ; test_case "a prompt was pending before the first mark" `Quick test_reattached_prompt
        ; test_case "a duplicate number across a cold mark" `Quick test_duplicate_before_mark
        ; test_case "overlapping starts with a missing agent ID" `Quick test_incomplete_agent_id
        ; test_case "open keys on both sides of a history hole" `Quick test_history_hole_around_open_key
        ; test_case "unreadable history leaves new compactions intact" `Quick test_unreadable_history
        ; test_case "a recorded input identifies a late prompt" `Quick test_input_attribution
        ; test_case "a late prompt start cannot recycle a failure" `Quick
            test_failure_does_not_settle_the_next_prompt
        ] )
    ; ( "acp client"
      , [ test_case
            "a kimi prompt reads its compactions from the session record"
            `Quick
            test_a_kimi_prompt_reads_its_compactions_from_the_session_record
        ] )
    ]
;;
