(** The judge of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1).

    The judge model reads a turn's memory blocks and says whether they give
    one piece of knowledge, with the passage that does. It runs as the Codex
    CLI on the operator's machine, without the user's Codex config or rules,
    and the Codex build is named in every verdict file. Verdict rows keep only
    what the judge said; the score works out the rest. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence

(* The last line [codex] wrote to stderr, which names why it failed. *)
let last_line text =
  String.split_on_char '\n' text
  |> List.filter (fun line -> not (String.equal (String.trim line) ""))
  |> List.rev
  |> function
  | line :: _ -> line
  | [] -> "no output"
;;

type run =
  | Exited of { stdout : string }
  | Failed_run of string

let run_codex ~process_mgr ~stdin args =
  let stdout = Buffer.create 256 in
  let stderr = Buffer.create 256 in
  match
    Eio.Switch.run
    @@ fun sw ->
    Eio.Process.await
      (Eio.Process.spawn ~sw process_mgr ~stdin:(Eio.Flow.string_source stdin)
         ~stdout:(Eio.Flow.buffer_sink stdout) ~stderr:(Eio.Flow.buffer_sink stderr) ("codex" :: args))
  with
  | `Exited 0 -> Exited { stdout = Buffer.contents stdout }
  | `Exited code ->
    Failed_run (Printf.sprintf "codex exited %d: %s" code (last_line (Buffer.contents stderr)))
  | `Signaled signal -> Failed_run (Printf.sprintf "codex killed by signal %d" signal)
  | exception (Eio.Io _ as error) -> Failed_run ("codex: " ^ Printexc.to_string error)
;;

(* Read once before any case, so a missing Codex stops the run before it
   writes anything. Calibration and verdicts must name the same build. *)
let codex_version ~process_mgr =
  match run_codex ~process_mgr ~stdin:"" [ "--version" ] with
  | Exited { stdout } ->
    (match String.trim stdout with
     | "" -> Error "codex --version printed nothing"
     | version -> Ok version)
  | Failed_run detail -> Error detail
;;

type judge =
  { dir : string (** Private work folder next to the output: the schema and each answer. *)
  ; contract : contract
  }

let schema_path judge = Filename.concat judge.dir "answer-schema.json"
let answer_path judge = Filename.concat judge.dir "answer.json"

let ask ~process_mgr judge ~blocks ~question ~knowledge =
  let answer_path = answer_path judge in
  let cleared =
    match Sys.remove answer_path with
    | () -> Ok ()
    | exception Sys_error (_ : string) when not (Sys.file_exists answer_path) -> Ok ()
    | exception Sys_error detail -> Error detail
  in
  match cleared with
  | Error detail -> No_answer detail
  | Ok () ->
    let args =
      [ "exec"
      ; "-m"; judge.contract.model
      ; "-c"; "model_reasoning_effort=" ^ judge.contract.reasoning_effort
      ; "--ignore-user-config"
      ; "--ignore-rules"
      (* The work folder may lie in a git checkout. Without this, Codex
         reads the AGENTS.md files from that checkout's root down. *)
      ; "-c"; "project_doc_max_bytes=0"
      ; "--sandbox"; "read-only"
      ; "--skip-git-repo-check"
      ; "--ephemeral"
      ; "-C"; judge.dir
      ; "--output-schema"; schema_path judge
      ; "-o"; answer_path
      ; "-"
      ]
    in
    (match run_codex ~process_mgr ~stdin:(prompt judge.contract ~blocks ~question ~knowledge) args with
     | Failed_run detail -> No_answer detail
     | Exited { stdout = (_ : string) } ->
       (match
          let* text = read_file answer_path in
          let* json =
            match Yojson.Safe.from_string text with
            | json -> Ok json
            | exception Yojson.Json_error detail -> Error ("judge answer: " ^ detail)
          in
          said_of_json json
        with
        | Ok said -> said
        | Error detail -> No_answer detail))
;;

(* The work folder holds the judge's answers, which quote private blocks.
   It sits next to the output, in the operator's private folder, and goes
   when the run ends, whatever ends it; a folder left by a killed run stays
   there. A folder that cannot be removed does not undo complete verdicts:
   the summary names it. *)
let with_judge ~contract ~out f =
  let dir = out ^ ".work" in
  match Sys.mkdir dir 0o700 with
  | exception Sys_error detail -> Error detail
  | () ->
    let judge = { dir; contract } in
    (* The files go before the folder: a [let], since the operands of [@]
       are evaluated right to left. *)
    let cleanup () =
      let files =
        List.filter_map
          (fun path ->
             match Sys.remove path with
             | () -> None
             | exception Sys_error (_ : string) when not (Sys.file_exists path) -> None
             | exception Sys_error detail -> Some detail)
          [ answer_path judge; schema_path judge ]
      in
      match Sys.rmdir dir with
      | () -> files
      | exception Sys_error detail -> files @ [ detail ]
    in
    let run () =
      match
        write_private (schema_path judge) (fun channel ->
          output_string channel (Yojson.Safe.to_string contract.answer_schema);
          Ok ())
      with
      | Error detail -> Error detail
      | Ok () -> f judge
    in
    let left = function
      | [] -> ""
      | details -> "; the work folder stays: " ^ String.concat "; " details
    in
    (match run () with
     | Ok summary -> Ok (summary ^ left (cleanup ()))
     | Error detail -> Error (detail ^ left (cleanup ()))
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       (match cleanup () with
        | [] -> ()
        | details -> prerr_endline ("the work folder stays: " ^ String.concat "; " details));
       Printexc.raise_with_backtrace exn backtrace)
;;

let header contract ~schema ~codex_version inputs =
  `Assoc
    ([ "schema", `String schema
     ; "contract_sha256", `String contract.sha256
     ; "codex_version", `String codex_version
     ]
     @ List.map (fun (name, sha256) -> name, `String sha256) inputs)
;;

let count_answers said =
  List.length
    (List.filter
       (function
         | No_answer (_ : string) -> false
         | Holds { quote = _ } | Lacks -> true)
       said)
;;

(* Everything the score will check before a statement can count is checked
   here first, so no paid call goes to a file that cannot be scored:
   [calibrated_codex] is the build that passed the calibration, and another
   build is refused. Rows are written as the judge answers, so the count grows
   on disk. A failure removes the file: no partial verdicts stay to be
   scored. *)
let judge_probes ~process_mgr ~contract ~calibrated_codex ~probes ~units ~received ~out =
  let* probes_sha256, probes = read_probes probes in
  let* units_sha256, units = read_units units in
  let* () = check_evidence contract units probes in
  let* received_sha256, turns = read_received received in
  let* cases = all (List.map (fun probe -> Result.map (fun blocks -> probe, blocks) (captured_blocks turns probe)) probes) in
  let* codex_version = codex_version ~process_mgr in
  let* () =
    if String.equal codex_version calibrated_codex
    then Ok ()
    else Error (Printf.sprintf "this Codex is %s, and the calibration used %s" codex_version calibrated_codex)
  in
  with_judge ~contract ~out
  @@ fun judge ->
  write_private out (fun channel ->
    write_row channel
      (header contract ~schema:verdicts_schema ~codex_version
         [ "probes_sha256", probes_sha256; "units_sha256", units_sha256; "received_sha256", received_sha256 ]);
    let said =
      List.concat_map
        (fun (probe, blocks) ->
           List.map
             (fun (part, knowledge, (_ : expect)) ->
                let said = ask ~process_mgr judge ~blocks ~question:probe.question ~knowledge in
                write_row channel
                  (`Assoc ([ "id", `String probe.id; "part", `String (part_name part) ] @ said_json said));
                flush channel;
                said)
             (statements probe))
        cases
    in
    Ok (Printf.sprintf "verdicts %d, answered %d" (List.length said) (count_answers said)))
;;

let judge_pairs ~process_mgr ~contract ~pairs ~out =
  let* pairs_sha256, pairs = read_pairs contract pairs in
  let* codex_version = codex_version ~process_mgr in
  with_judge ~contract ~out
  @@ fun judge ->
  write_private out (fun channel ->
    write_row channel
      (header contract ~schema:calibration_schema ~codex_version [ "pairs_sha256", pairs_sha256 ]);
    let said =
      List.map
        (fun pair ->
           let said =
             ask ~process_mgr judge ~blocks:pair.pair_blocks ~question:pair.pair_question
               ~knowledge:pair.pair_knowledge
           in
           write_row channel (`Assoc (("id", `String pair.pair_id) :: said_json said));
           flush channel;
           said)
        pairs
    in
    Ok (Printf.sprintf "verdicts %d, answered %d" (List.length said) (count_answers said)))
;;
