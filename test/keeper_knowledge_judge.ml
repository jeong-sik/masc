(** The judge of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1).

    The judge model reads a turn's memory blocks and says whether they give
    one piece of knowledge, with the passage that does. It runs as the Codex
    CLI on the operator's login, in a private Codex home that holds nothing
    else of the operator's. The Codex build is named in every answer file.

    A run asks each statement once and keeps what the judge said. A run given
    that file as its previous one asks only the statements that have no
    verdict yet, and a row counts how often its statement was asked. When to
    ask again is the operator's call. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence
open Keeper_knowledge_score

(* The last line [codex] wrote to stderr, which names why it failed. *)
let last_line text =
  String.split_on_char '\n' text
  |> List.filter (fun line -> not (is_blank line))
  |> List.rev
  |> function
  | line :: _ -> line
  | [] -> "no output"
;;

(* What [codex] printed, or why it failed. *)
let run_codex ~process_mgr ?env ~stdin args =
  let stdout = Buffer.create 256 in
  let stderr = Buffer.create 256 in
  match
    Eio.Switch.run
    @@ fun sw ->
    Eio.Process.await
      (Eio.Process.spawn ~sw process_mgr ?env ~stdin:(Eio.Flow.string_source stdin)
         ~stdout:(Eio.Flow.buffer_sink stdout) ~stderr:(Eio.Flow.buffer_sink stderr) ("codex" :: args))
  with
  | `Exited 0 -> Ok (Buffer.contents stdout)
  | `Exited code -> Error (Printf.sprintf "codex exited %d: %s" code (last_line (Buffer.contents stderr)))
  | `Signaled signal -> Error (Printf.sprintf "codex killed by signal %d" signal)
  | exception (Eio.Io _ as error) -> Error ("codex: " ^ Printexc.to_string error)
;;

(* Read before any case, so a missing Codex stops the run before it writes
   anything. Calibration and verdicts must name the same build. *)
let codex_version ~process_mgr =
  let* printed = run_codex ~process_mgr ~stdin:"" [ "--version" ] in
  if is_blank printed then Error "codex --version printed nothing" else Ok (String.trim printed)
;;

type judge =
  { dir : string (** Private work folder: the Codex home, the answer schema and each answer. *)
  ; contract : contract
  ; environment : string array
  ; overrides : string list (** What the private home turns off, as [-c] settings. *)
  }

let schema_path judge = Filename.concat judge.dir "answer-schema.json"
let answer_path judge = Filename.concat judge.dir "answer.json"

let ask ~process_mgr judge { name = _; blocks; question; knowledge; expect = _ } =
  let args =
    [ "exec"
    ; "-m"; judge.contract.model
    ; "-c"; "model_reasoning_effort=" ^ judge.contract.reasoning_effort
    (* The private home keeps the operator's connection settings. The judge
       runs on the login's own provider, whatever they say. *)
    ; "--ignore-user-config"
    ; "--ignore-rules"
    (* The work folder may lie in a git checkout. Without this, Codex reads
       the AGENTS.md files from that checkout's root down. *)
    ; "-c"; "project_doc_max_bytes=0"
    (* Codex also finds skills under the user's home, outside its own. *)
    ; "-c"; "skills.include_instructions=false"
    ; "-c"; "features.apps=false"
    ]
    @ List.concat_map (fun override -> [ "-c"; override ]) judge.overrides
    @ [ "--sandbox"; "read-only"
      ; "--skip-git-repo-check"
      ; "--ephemeral"
      ; "-C"; judge.dir
      ; "--output-schema"; schema_path judge
      ; "-o"; answer_path judge
      ; "-"
      ]
  in
  let answer =
    (* An answer left by the statement before must not be read as this one's. *)
    let* () =
      match Sys.remove (answer_path judge) with
      | () -> Ok ()
      | exception Sys_error (_ : string) when not (Sys.file_exists (answer_path judge)) -> Ok ()
      | exception Sys_error detail -> Error detail
    in
    let* (_ : string) =
      run_codex ~process_mgr ~env:judge.environment
        ~stdin:(prompt judge.contract ~blocks ~question ~knowledge)
        args
    in
    let* text = read_file (answer_path judge) in
    match Yojson.Safe.from_string text with
    | json -> said_of_json json
    | exception Yojson.Json_error detail -> Error ("judge answer: " ^ detail)
  in
  match answer with
  | Ok said -> said
  | Error detail -> No_answer detail
;;

(* The operator's own Codex home may hold instructions, skills, memories and
   tool servers. A private home holds a link to the login file and none of
   those, and the child gets the environment a masc Codex client gets. *)
let prepare ~contract dir =
  let* account = Runtime_official_account.capture ~client:Codex ~declaration:None in
  let* home =
    Runtime_verification_codex_home.prepare
      ~source_home:(Runtime_official_account.home account)
      ~directory:dir ()
  in
  let* environment = Runtime_official_account.private_codex_environment ~home account in
  let judge =
    { dir; contract; environment; overrides = Runtime_verification_codex_home.cli_overrides ~home }
  in
  let* () =
    write_private (schema_path judge) (fun channel ->
      output_string channel (Yojson.Safe.to_string contract.answer_schema);
      Ok ())
  in
  Ok judge
;;

(* The work folder holds the judge's last answer, which quotes private
   blocks. It sits next to the output, in the operator's private folder, and
   goes when the run ends, whatever ends it. The login goes with it as a link
   alone. A folder left by a killed run stays there, and so does one that
   cannot be removed: the answers already given are kept. *)
let with_judge ~contract ~out f =
  let dir = out ^ ".work" in
  match Sys.mkdir dir 0o700 with
  | exception Sys_error detail -> Error detail
  | () ->
    Fun.protect
      ~finally:(fun () ->
        match Fs_compat.remove_tree dir with
        | () -> ()
        | exception ((Sys_error _ | Unix.Unix_error _) as error) ->
          prerr_endline ("the work folder stays: " ^ Printexc.to_string error))
      (fun () ->
         let* judge = prepare ~contract dir in
         f judge)
;;

(* Asks the statements that have no verdict in [previous] and writes one row
   for each statement as the judge answers, so the count grows on disk. *)
let ask_all ~process_mgr ~contract ~schema ~made_from ~previous ~out statements =
  let* earlier =
    match previous with
    | None -> Ok []
    | Some path -> Result.map (fun answers -> answers.by_name) (read_answers ~schema ~made_from path)
  in
  let answer judge statement =
    match List.assoc_opt statement.name earlier with
    | Some ({ said; asked = _ } as answer) when Result.is_ok (verdict statement said) -> answer
    | Some { asked; said = _ } -> { asked = asked + 1; said = ask ~process_mgr judge statement }
    | None -> { asked = 1; said = ask ~process_mgr judge statement }
  in
  with_judge ~contract ~out
  @@ fun judge ->
  write_private out (fun channel ->
    write_row channel
      (`Assoc
          (("schema", `String schema) :: List.map (fun (name, value) -> name, `String value) made_from));
    Ok
      (List.map
         (fun statement ->
            let answer = answer judge statement in
            write_row channel (answer_json statement.name answer);
            flush channel;
            statement, answer)
         statements))
;;

(* A judge below the bar is a failure, and its file stays: it says which
   pairs it got wrong. *)
let calibrate ~process_mgr ~contract ~pairs ~previous ~out =
  let* pairs_sha256, statements = read_pairs contract pairs in
  let* codex_version = codex_version ~process_mgr in
  let* (_ : (statement * answer) list) =
    ask_all ~process_mgr ~contract ~schema:calibration_schema
      ~made_from:
        [ "contract_sha256", contract.sha256
        ; "codex_version", codex_version
        ; "pairs_sha256", pairs_sha256
        ]
      ~previous ~out statements
  in
  let* calibrated = passed_calibration contract ~pairs ~calibration:out in
  Ok
    (Printf.sprintf "right %d of %d, asked %d times%s" calibrated.right (List.length statements)
       calibrated.asked
       (match calibrated.missed with
        | [] -> ""
        | missed -> ": " ^ String.concat ", " missed))
;;

(* [calibrated_codex] is the build that passed the calibration, and another
   build is refused. Statements left without a verdict end the run as a
   failure, and its file stays to be the next run's previous one. *)
let judge ~process_mgr ~contract ~calibrated_codex ~probes ~units ~received ~previous ~out =
  let* { by_probe; hashes } = read_inputs contract ~probes ~units ~received in
  let* codex_version = codex_version ~process_mgr in
  let* () =
    if String.equal codex_version calibrated_codex
    then Ok ()
    else Error (Printf.sprintf "this Codex is %s, and the calibration used %s" codex_version calibrated_codex)
  in
  let* answers =
    ask_all ~process_mgr ~contract ~schema:verdicts_schema
      ~made_from:(("codex_version", codex_version) :: hashes)
      ~previous ~out
      (List.concat_map snd by_probe)
  in
  let unsettled =
    List.filter_map
      (fun (statement, { said; asked = _ }) ->
         match verdict statement said with
         | Ok (_ : bool) -> None
         | Error detail -> Some (statement.name ^ ": " ^ detail))
      answers
  in
  match unsettled with
  | [] ->
    Ok
      (Printf.sprintf "verdicts %d, asked %d times" (List.length answers)
         (times_asked (List.map snd answers)))
  | _ :: _ ->
    Error
      (Printf.sprintf "%d of %d statements have no verdict. To ask them again: --previous %s\n%s"
         (List.length unsettled) (List.length answers) out
         (String.concat "\n" unsettled))
;;
