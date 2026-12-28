(** Offline only. The same executable prints the exercise without answers
    and scores a recording collected separately. No model or workspace. *)
open Patch_assistant_cases

let invalid message =
  prerr_endline message;
  exit 2

let usage () =
  invalid "score_patch_assistant [--owner USER_ID] (single|edits) [case.toml [recording.json [--review]]]"

let review ~index ~request ~reply ~criterion =
  Printf.eprintf "\n요청 %d · %s\n답변 · %s\n기준 · %s\n기준을 충족합니까? [y/n/Enter 보류] %!"
    index request (Yojson.Safe.to_string (`String reply)) criterion;
  match read_line () with
  | "y" -> Addresses criterion
  | "n" -> Misses
  | _ -> Unreviewed
  | exception End_of_file -> Unreviewed

let score case file ~interactive =
  let recording_json =
    try Yojson.Safe.from_file file with
    | Sys_error reason | Yojson.Json_error reason -> invalid reason
  in
  let review = if interactive then Some review else None in
  match score_recording ?review case recording_json with
  | Error reason -> invalid reason
  | Ok [] -> Printf.printf "PASS · 요청 %d개\n" (List.length case.turns)
  | Ok issues ->
      List.iter (fun (index, issue) ->
        let reason = match issue with
          | Wrong_answer -> "기대 동작과 다름"
          | Needs_review criterion -> "사람의 검토가 필요함 · " ^ criterion
          | Failed_turn -> "요청 실패"
          | Missing_turn -> "응답 누락"
          | Extra_turn -> "추가 응답"
          | Activation_blocked why ->
              "활성화 차단 · " ^ Yojson.Safe.to_string (`String why)
        in
        Printf.printf "요청 %d · %s\n" index reason) issues;
      exit 1

let () =
  let owner, args = match Array.to_list Sys.argv with
    | _ :: "--owner" :: id :: args when String.trim id <> "" ->
        Some (Patchbay_toml.Owner.of_string id), args
    | _ :: args -> None, args
    | [] -> usage ()
  in
  let suite, args = match args with
    | "single" :: args -> Single, args
    | "edits" :: args -> Edits, args
    | _ -> usage ()
  in
  let available = names suite in
  match args with
  | [] -> List.iter print_endline available
  | name :: options ->
      if not (List.mem name available) then invalid "Unknown case. List the suite first.";
      let case = read ?owner suite name in
      match options with
      | [] -> print_endline (Yojson.Safe.pretty_to_string (inputs case))
      | [file] -> score case file ~interactive:false
      | [file; "--review"] -> score case file ~interactive:true
      | _ -> usage ()
