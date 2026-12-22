(** Command line of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).

    [units] and [received] read a live workspace ({!Keeper_knowledge_units},
    {!Keeper_knowledge_received}).
    [calibrate] and [judge] ask the judge model ({!Keeper_knowledge_judge}).
    [score] scores verdicts under the pinned contract
    ({!Keeper_knowledge_score}).

    Every file is JSONL whose first row is a header naming its schema
    ({!Keeper_knowledge_contract}). Probes and calibration pairs are written
    by hand; the other files come from earlier commands. The order of the
    commands and the rows written by hand are in
    [benchmarks/keeper_knowledge/README.md].

    Every command reads only the pinned contract and writes only [--out],
    created 0600; a path that exists is refused. A run that fails while it
    reads or writes leaves no output. [calibrate] also fails when the judge
    is below the bar, and [judge] when it left a statement unsettled. Then
    the file stays, for [--previous]. So does what a run had written when a
    signal ended it.

    Output files hold conversation content and belong in the operator's
    private evaluation directory. Standard output carries counts and the ids
    of calibration pairs. Exit 0: done. 1: failed. 2: usage. *)

open Masc

let usage =
  "keeper_knowledge_eval units --base-path DIR --keeper NAME --out FILE\n\
   keeper_knowledge_eval received --base-path DIR --keeper NAME --out FILE (--captured | TURN_REF...)\n\
   keeper_knowledge_eval calibrate --contract FILE --pairs FILE [--previous FILE] --out FILE\n\
   keeper_knowledge_eval judge --contract FILE --pairs FILE --calibration FILE --probes FILE \
   --units FILE --received FILE [--previous FILE] --out FILE\n\
   keeper_knowledge_eval score --contract FILE --pairs FILE --calibration FILE --probes FILE \
   --units FILE --received FILE --verdicts FILE --out FILE"
;;

type command =
  | Units
  | Received
  | Calibrate
  | Judge
  | Score

let fail_usage message =
  prerr_endline message;
  prerr_endline usage;
  exit 2
;;

let finish = function
  | Ok summary -> print_endline summary
  | Error detail ->
    prerr_endline detail;
    exit 1
;;

(* The workspace [--base-path] names, adopted for the whole process so no
   reader falls back to the recorded default. *)
let with_workspace base_path f =
  match Workspace_root.resolve_current ~flag:(Some base_path) with
  | Error error -> Error (Workspace_root.error_message error)
  | Ok workspace when not ((Workspace_root.observe ~flag:None ()).is_workspace workspace.root) ->
    (* A flag may name a root that is not a workspace yet; reading it would
       create its folders. *)
    Error ("no workspace at " ^ workspace.root)
  | Ok workspace ->
    Workspace_root.adopt workspace;
    print_endline ("workspace " ^ workspace.root);
    Eio_main.run
    @@ fun env ->
    if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
    f (Workspace.default_config workspace.root)
;;

let () =
  let command, rest =
    match Array.to_list Sys.argv with
    | _ :: "units" :: rest -> Units, rest
    | _ :: "received" :: rest -> Received, rest
    | _ :: "calibrate" :: rest -> Calibrate, rest
    | _ :: "judge" :: rest -> Judge, rest
    | _ :: "score" :: rest -> Score, rest
    | _ -> fail_usage "no command"
  in
  let flags = Hashtbl.create 8 in
  let flag name = name, Arg.String (Hashtbl.replace flags name), "" in
  let positional = ref [] in
  let captured = ref false in
  (* A flag of another command is an unknown option. *)
  let specs =
    let judged = [ "--contract"; "--pairs"; "--calibration"; "--probes"; "--units"; "--received" ] in
    List.map flag
      ("--out"
       ::
       (match command with
        | Units | Received -> [ "--base-path"; "--keeper" ]
        | Calibrate -> [ "--contract"; "--pairs"; "--previous" ]
        | Judge -> "--previous" :: judged
        | Score -> "--verdicts" :: judged))
    @
    match command with
    | Received -> [ "--captured", Arg.Set captured, "" ]
    | Units | Calibrate | Judge | Score -> []
  in
  (try
     Arg.parse_argv ~current:(ref 0)
       (Array.of_list ("keeper_knowledge_eval" :: rest))
       specs
       (fun arg -> positional := arg :: !positional)
       usage
   with
   | Arg.Bad message | Arg.Help message -> fail_usage message);
  let positional = List.rev !positional in
  let need name =
    match Hashtbl.find_opt flags name with
    | Some value when not (String.equal value "") -> value
    | Some _ | None -> fail_usage ("missing " ^ name)
  in
  let no_positional () =
    match positional with
    | [] -> ()
    | arg :: _ -> fail_usage ("unexpected argument " ^ arg)
  in
  let contract () =
    match Keeper_knowledge_contract.read_contract (need "--contract") with
    | Ok contract -> contract
    | Error detail ->
      prerr_endline detail;
      exit 1
  in
  let out = need "--out" in
  let previous = Hashtbl.find_opt flags "--previous" in
  match command with
  | Units ->
    no_positional ();
    let keeper = need "--keeper" in
    finish
      (with_workspace (need "--base-path") (fun config ->
         Keeper_knowledge_units.units (Keeper_knowledge_export.place ~config ~keeper) ~out))
  | Received ->
    let turns : Keeper_knowledge_received.turns =
      match positional, !captured with
      | [], true -> Every_captured
      | (_ :: _ as turn_refs), false -> Named turn_refs
      | [], false -> fail_usage "received needs --captured or at least one TURN_REF"
      | _ :: _, true -> fail_usage "received takes --captured or TURN_REFs, not both"
    in
    let keeper = need "--keeper" in
    finish
      (with_workspace (need "--base-path") (fun config ->
         Keeper_knowledge_received.received (Keeper_knowledge_export.place ~config ~keeper) ~out turns))
  | Calibrate ->
    no_positional ();
    let contract = contract () in
    let pairs = need "--pairs" in
    finish
      (Eio_main.run (fun env ->
         Keeper_knowledge_judge.calibrate ~process_mgr:(Eio.Stdenv.process_mgr env) ~contract ~pairs ~previous ~out))
  | Judge ->
    no_positional ();
    let contract = contract () in
    let pairs = need "--pairs" in
    let calibration = need "--calibration" in
    let probes = need "--probes" in
    let units = need "--units" in
    let received = need "--received" in
    finish
      (Result.bind
         (Keeper_knowledge_score.passed_calibration contract ~pairs ~calibration)
         (fun (calibrated : Keeper_knowledge_score.calibrated) ->
            Eio_main.run (fun env ->
              Keeper_knowledge_judge.judge ~process_mgr:(Eio.Stdenv.process_mgr env) ~contract
                ~calibrated_codex:calibrated.codex_version ~probes ~units ~received ~previous ~out)))
  | Score ->
    no_positional ();
    let contract = contract () in
    finish
      (Keeper_knowledge_score.score ~contract ~pairs:(need "--pairs") ~calibration:(need "--calibration")
         ~probes:(need "--probes") ~units:(need "--units") ~received:(need "--received") ~verdicts:(need "--verdicts") ~out)
;;
