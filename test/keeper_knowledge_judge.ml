(** The judge of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1).

    The judge model reads a turn's memory blocks and says whether they give
    one piece of knowledge, with the passage that does. It runs as the Codex
    CLI on the operator's machine. Probes, calibration pairs and verdicts
    hold conversation content and stay out of the repository. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract

let verdicts_schema = "keeper_knowledge_eval.verdicts.v1"

(* {1 Asking the judge} *)

type answer =
  { holds : bool
  ; quote : string
  ; quote_found : bool
  (** The quote is in the blocks byte for byte. A [holds] without such a
      quote is not a verdict. *)
  }

let answer_schema =
  {|{"type":"object","properties":{"holds":{"type":"boolean"},"quote":{"type":"string"}},"required":["holds","quote"],"additionalProperties":false}|}
;;

let prompt contract ~blocks ~question ~knowledge =
  String.concat ""
    [ contract.opening
    ; "\n\nMemory blocks:\n<<<\n"
    ; blocks
    ; "\n>>>\n\nQuestion: "
    ; question
    ; "\nKnowledge: "
    ; knowledge
    ; "\n\n"
    ; contract.rules
    ; "\n"
    ]
;;

let contains ~sub text =
  let length = String.length sub in
  let rec from index =
    index + length <= String.length text
    && (String.equal (String.sub text index length) sub || from (index + 1))
  in
  length > 0 && from 0
;;

type judge =
  { dir : string (** Private scratch directory: the schema and each answer. *)
  ; contract : contract
  }

let schema_path judge = Filename.concat judge.dir "answer-schema.json"
let answer_path judge = Filename.concat judge.dir "answer.json"

let remove_if_there path =
  match Sys.remove path with
  | () -> ()
  | exception Sys_error (_ : string) -> ()
;;

let ask ~process_mgr judge ~blocks ~question ~knowledge =
  let schema_path = schema_path judge in
  let answer_path = answer_path judge in
  remove_if_there answer_path;
  let args =
    [ "codex"; "exec"
    ; "-m"; judge.contract.model
    ; "-c"; "model_reasoning_effort=" ^ judge.contract.reasoning_effort
    ; "--sandbox"; "read-only"
    ; "--skip-git-repo-check"
    ; "--ephemeral"
    ; "-C"; judge.dir
    ; "--output-schema"; schema_path
    ; "-o"; answer_path
    ; "-"
    ]
  in
  let output = Buffer.create 4096 in
  let status =
    Eio.Switch.run
    @@ fun sw ->
    let process =
      Eio.Process.spawn ~sw process_mgr
        ~stdin:(Eio.Flow.string_source (prompt judge.contract ~blocks ~question ~knowledge))
        ~stdout:(Eio.Flow.buffer_sink output)
        ~stderr:(Eio.Flow.buffer_sink output)
        args
    in
    Eio.Process.await process
  in
  match status with
  | `Exited 0 ->
    let* text = read_file answer_path in
    let* json =
      match Yojson.Safe.from_string text with
      | json -> Ok json
      | exception Yojson.Json_error detail -> Error ("judge answer: " ^ detail)
    in
    let* holds = bool_field "holds" json in
    let* quote = string_field "quote" json in
    Ok { holds; quote; quote_found = contains ~sub:quote blocks }
  | `Exited code -> Error (Printf.sprintf "codex exited %d" code)
  | `Signaled signal -> Error (Printf.sprintf "codex killed by signal %d" signal)
;;

let verdict_row ~id ~part ~expect result =
  let base =
    [ "id", `String id
    ; "part", `String (part_name part)
    ; "expect", `String (expect_name expect)
    ]
  in
  match result with
  | Ok { holds; quote; quote_found } ->
    `Assoc (base @ [ "holds", `Bool holds; "quote", `String quote; "quote_found", `Bool quote_found ])
  | Error detail -> `Assoc (base @ [ "error", `String detail ])
;;

let header contract ~input_sha256 =
  `Assoc
    [ "schema", `String verdicts_schema
    ; "contract_sha256", `String contract.sha256
    ; "model", `String contract.model
    ; "reasoning_effort", `String contract.reasoning_effort
    ; "input_sha256", `String input_sha256
    ]
;;

(* {1 Received memory} *)

(* The memory blocks of each captured turn, as [received] wrote them. *)
let received_blocks path =
  let* _sha, _header, rows = read_rows path in
  let* pairs =
    all
      (List.map
         (fun row ->
            let* turn_ref = string_field "turn_ref" row in
            match field "blocks" row with
            | Error (_ : string) -> Ok (turn_ref, None)
            | Ok _ ->
              let* blocks = list_field "blocks" row in
              let* texts =
                all
                  (List.map
                     (fun block ->
                        let* id = string_field "id" block in
                        let* text = string_field "text" block in
                        Ok ("## " ^ id ^ "\n" ^ text))
                     blocks)
              in
              Ok (turn_ref, Some (String.concat "\n\n" texts)))
         rows)
  in
  Ok pairs
;;

(* {1 Commands} *)

(* The scratch directory holds the judge's answers, which quote private
   blocks, so it goes when the run ends. *)
let with_judge ~contract f =
  let judge = { dir = Filename.temp_dir ~perms:0o700 "keeper-knowledge-judge-" ""; contract } in
  Out_channel.with_open_bin (schema_path judge) (fun channel -> output_string channel answer_schema);
  Fun.protect
    ~finally:(fun () ->
      remove_if_there (answer_path judge);
      remove_if_there (schema_path judge);
      match Sys.rmdir judge.dir with
      | () -> ()
      | exception Sys_error (_ : string) -> ())
    (fun () -> f judge)
;;

let judge_probes ~process_mgr ~contract ~probes ~received ~out =
  let* probes_sha256, _header, probe_rows = read_rows probes in
  let* probes = all (List.map probe_of_json probe_rows) in
  let* () = unique_ids (List.map (fun (probe : probe) -> probe.id) probes) in
  let* blocks = received_blocks received in
  with_judge ~contract
  @@ fun judge ->
  let rows =
    List.concat_map
      (fun probe ->
         List.map
           (fun (part, knowledge, expect) ->
              let result =
                match List.assoc_opt probe.turn_ref blocks with
                | Some (Some blocks) -> ask ~process_mgr judge ~blocks ~question:probe.question ~knowledge
                | Some None -> Error "turn not captured"
                | None -> Error "turn not in the received file"
              in
              verdict_row ~id:probe.id ~part ~expect result)
           (statements probe))
      probes
  in
  let* () = write_rows out (header contract ~input_sha256:probes_sha256 :: rows) in
  Ok (Printf.sprintf "verdicts %d" (List.length rows))
;;

type pair =
  { pair_id : string
  ; pair_blocks : string
  ; pair_question : string
  ; pair_knowledge : string
  ; label : bool (** The operator's verdict: the blocks give the knowledge. *)
  }

let pair_of_json json =
  let* pair_id = string_field "id" json in
  let* pair_blocks = string_field "blocks" json in
  let* pair_question = string_field "question" json in
  let* pair_knowledge = string_field "knowledge" json in
  let* label = bool_field "holds" json in
  Ok { pair_id; pair_blocks; pair_question; pair_knowledge; label }
;;

let judge_pairs ~process_mgr ~contract ~pairs ~out =
  let* pairs_sha256, _header, pair_rows = read_rows pairs in
  let* pairs = all (List.map pair_of_json pair_rows) in
  let* () = unique_ids (List.map (fun pair -> pair.pair_id) pairs) in
  let present = List.length (List.filter (fun pair -> pair.label) pairs) in
  let absent = List.length pairs - present in
  if present <> contract.present_pairs || absent <> contract.absent_pairs
  then
    Error
      (Printf.sprintf "calibration needs %d present and %d absent pairs, the file has %d and %d"
         contract.present_pairs contract.absent_pairs present absent)
  else
    with_judge ~contract
    @@ fun judge ->
    let rows =
      List.map
        (fun pair ->
           verdict_row ~id:pair.pair_id ~part:Knowledge
             ~expect:(if pair.label then Present else Absent)
             (ask ~process_mgr judge ~blocks:pair.pair_blocks ~question:pair.pair_question
                ~knowledge:pair.pair_knowledge))
        pairs
    in
    let* () = write_rows out (header contract ~input_sha256:pairs_sha256 :: rows) in
    Ok (Printf.sprintf "verdicts %d" (List.length rows))
;;
