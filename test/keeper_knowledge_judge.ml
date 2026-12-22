(** The judge of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1).

    The judge model reads a turn's memory blocks and says whether they give
    one piece of knowledge, with the passage that does. It runs as the Codex
    CLI on the operator's login, in a private Codex home without the
    operator's instructions, skills and tool servers. The Codex build is
    named in every answer file.

    A run asks each statement once and keeps what the judge said. A run given
    that file as its previous one asks only the statements it left open, and
    a row counts how often its statement was asked. When to ask again is the
    operator's call. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence
open Keeper_knowledge_score

(* Why [codex] failed, from what it wrote to stderr. An error in its settings
   ends it before anything else, and names the place on a second line. Later
   it repeats the question there and then writes the model's answer, which
   quotes memory. So once it has repeated the question, only the last line is
   given back. *)
let cause ~stdin stderr =
  let lines text = List.filter (fun line -> not (is_blank line)) (String.split_on_char '\n' text) in
  let asked = lines stdin in
  let said = lines stderr in
  match List.rev said, List.exists (fun line -> List.mem line asked) said with
  | [], (true | false) -> "no output"
  | last :: (_ : string list), true | [ last ], false -> last
  | last :: above :: (_ : string list), false -> above ^ " " ^ last
;;

(* What [codex] printed, or why it failed. A [codex] that ends before it has
   read everything breaks the pipe. Its own ending says why, so that is what
   is reported. One that then ends well answered a question it had not read. *)
let run_codex ~process_mgr ?env ~stdin args =
  let stdout = Buffer.create 256 in
  let stderr = Buffer.create 256 in
  match
    Eio.Switch.run
    @@ fun sw ->
    let input, feed = Eio.Process.pipe ~sw process_mgr in
    let codex =
      Eio.Process.spawn ~sw process_mgr ?env ~stdin:input ~stdout:(Eio.Flow.buffer_sink stdout)
        ~stderr:(Eio.Flow.buffer_sink stderr) ("codex" :: args)
    in
    Eio.Flow.close input;
    let read_everything =
      match Eio.Flow.copy_string stdin feed with
      | () -> true
      | exception error when Eio_process_capture.is_downstream_pipe_closed error -> false
    in
    Eio.Flow.close feed;
    Eio.Process.await codex, read_everything
  with
  | `Exited 0, true -> Ok (Buffer.contents stdout)
  | `Exited 0, false -> Error "codex ended before it had read the question"
  | `Exited code, (true | false) ->
    Error (Printf.sprintf "codex exited %d: %s" code (cause ~stdin (Buffer.contents stderr)))
  | `Signaled signal, (true | false) ->
    Error ("codex was killed by " ^ Process_exit_text.signal_name signal)
  | exception ((Eio.Io _ | Unix.Unix_error _) as error) -> Error ("codex: " ^ Printexc.to_string error)
;;

(* Read before any case, so a missing Codex stops the run before it writes
   anything. Calibration and verdicts must name the same build. *)
let codex_version ~process_mgr =
  let* printed = run_codex ~process_mgr ~stdin:"" [ "--version" ] in
  if is_blank printed then Error "codex --version printed nothing" else Ok (String.trim printed)
;;

type judge =
  { dir : string (** Private work folder: the Codex home and the answer schema. *)
  ; contract : contract
  ; environment : string array
  ; overrides : string list (** What the private home turns off, as [-c] settings. *)
  }

let schema_path judge = Filename.concat judge.dir "answer-schema.json"

(* The case goes in through stdin and the answer comes out through stdout,
   so neither is written to the work folder. *)
let ask ~process_mgr judge { name = _; blocks; question; knowledge; expect = _ } =
  let args =
    [ "exec"
    ; "-m"; judge.contract.model
    ; "-c"; "model_reasoning_effort=" ^ judge.contract.reasoning_effort
    (* The private home keeps the operator's connection settings. The judge
       runs on the login's own provider, whatever they say. *)
    ; "--ignore-user-config"
    ; "--ignore-rules"
    (* The temporary folder may lie in a git checkout. Without this, Codex
       reads the AGENTS.md files and skills from that checkout's root down. *)
    ; "-c"; "project_root_markers=[]"
    (* A [$name] in a memory block brings the skill of that name into the
       request, and Codex puts skills of its own in every home. *)
    ; "-c"; "skills.bundled.enabled=false"
    (* The one tool the private home leaves that reads a file. *)
    ; "-c"; "features.view_image=false"
    ; "--no-subagents"
    ; "-c"; "features.apps=false"
    ]
    @ List.concat_map (fun override -> [ "-c"; override ]) judge.overrides
    @ [ "--sandbox"; "read-only"
      ; "--skip-git-repo-check"
      ; "--ephemeral"
      ; "-C"; judge.dir
      ; "--output-schema"; schema_path judge
      ; "-"
      ]
  in
  let answer =
    let* printed =
      run_codex ~process_mgr ~env:judge.environment
        ~stdin:(prompt judge.contract ~blocks ~question ~knowledge)
        args
    in
    match Yojson.Safe.from_string printed with
    | json -> said_of_json json
    | exception Yojson.Json_error detail -> Error ("judge answer: " ^ detail)
  in
  match answer with
  | Ok said -> said
  | Error detail -> No_answer detail
;;

(* The operator's own Codex home may hold instructions, skills, memories and
   tool servers. A private home holds a link to the login file and none of
   those, and the child gets the environment a masc Codex client gets. Codex
   also finds skills under the user's home, so [HOME] is the work folder. *)
let prepare ~contract dir =
  let* account = Runtime_official_account.capture ~client:Codex ~declaration:None in
  let* home =
    Runtime_verification_codex_home.prepare
      ~source_home:(Runtime_official_account.home account)
      ~directory:dir ()
  in
  let* environment = Runtime_official_account.private_codex_environment ~home account in
  let judge =
    { dir
    ; contract
    ; environment = Runtime_child_environment.set [ "HOME", dir ] environment
    ; overrides = Runtime_verification_codex_home.cli_overrides ~home
    }
  in
  let* () =
    write_private (schema_path judge) (fun channel ->
      output_string channel (Yojson.Safe.to_string contract.answer_schema);
      Ok ())
  in
  Ok judge
;;

(* The work folder is new, in the system's temporary folder, and goes when
   the run ends. It is not made beside the output, which lies under the
   user's home: {!Runtime_verification_codex_home.prepare} turns off each
   tool server a [.codex/config.toml] above the folder names, and Codex
   refuses that for a server whose definition it does not read. A folder left
   by a killed run, or one that cannot be removed, holds nothing of a
   Keeper's: a link to the login, a copy of the operator's connection
   settings and what Codex keeps for itself. *)
let with_judge ~contract f =
  match Unix.realpath (Filename.temp_dir "masc-judge-" "") with
  | exception ((Sys_error _ | Unix.Unix_error _) as error) ->
    Error ("no work folder: " ^ Printexc.to_string error)
  | dir ->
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

(* Asks the statements whose verdict in [previous] is [left_open], and
   writes one row for each statement as the judge answers, so the count grows
   on disk. The header names the previous file: two files that go on from the
   same one are two measurements, and both are reported (RFC §5.1). *)
let ask_all ~process_mgr ~contract ~schema ~made_from ~left_open ~previous ~out statements =
  let* previous =
    match previous with
    | None -> Ok None
    | Some path -> Result.map Option.some (read_answers ~schema ~made_from path)
  in
  let earlier statement =
    Option.bind previous (fun (answers : answers) -> List.assoc_opt statement.name answers.by_name)
  in
  let answer judge statement =
    match earlier statement with
    | Some ({ said; asked = _ } as answer) when not (left_open (verdict statement said)) -> answer
    | Some { asked; said = _ } -> { asked = asked + 1; said = ask ~process_mgr judge statement }
    | None -> { asked = 1; said = ask ~process_mgr judge statement }
  in
  let previous_sha256 =
    Option.fold previous ~none:`Null ~some:(fun (answers : answers) -> `String answers.sha256)
  in
  with_judge ~contract
  @@ fun judge ->
  write_private out (fun channel ->
    write_row channel
      (`Assoc
          ([ "schema", `String schema; "previous_sha256", previous_sha256 ]
           @ List.map (fun (name, value) -> name, `String value) made_from));
    flush channel;
    Ok
      (List.map
         (fun statement ->
            let answer = answer judge statement in
            write_row channel (answer_json statement.name answer);
            flush channel;
            statement, answer)
         statements))
;;

(* The calibration measures the judge, so whatever it answered stands. Only a
   pair Codex gave no answer to is asked again. *)
let pair_left_open = function
  | Unanswered (_ : string) -> true
  | Right | Wrong | Unsupported (_ : string) -> false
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
      ~left_open:pair_left_open ~previous ~out statements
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
   build is refused. Unsettled statements end the run as a failure, and its
   file stays to be the next run's previous one. The failure says how many
   answers were wrong: [score] refuses such a file, and a run given up for a
   new one is reported too (RFC §5.1). *)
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
      ~left_open:(fun verdict -> Option.is_some (unsettled verdict))
      ~previous ~out
      (List.concat_map snd by_probe)
  in
  let verdicts = List.map (fun (statement, { said; asked = _ }) -> statement.name, verdict statement said) answers in
  let wrong =
    List.filter
      (fun ((_ : string), verdict) ->
         match verdict with
         | Wrong -> true
         | Right | Unsupported (_ : string) | Unanswered (_ : string) -> false)
      verdicts
  in
  let left =
    List.filter_map
      (fun (name, verdict) -> Option.map (fun detail -> name ^ ": " ^ detail) (unsettled verdict))
      verdicts
  in
  match left with
  | [] ->
    Ok
      (Printf.sprintf "verdicts %d, asked %d times" (List.length answers)
         (times_asked (List.map snd answers)))
  | _ :: _ ->
    Error
      (Printf.sprintf "%d of %d statements are not settled, %d wrong. To ask them again: --previous %s\n%s"
         (List.length left) (List.length answers) (List.length wrong) out
         (String.concat "\n" left))
;;
