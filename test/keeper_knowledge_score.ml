(** The score of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).

    An answer row keeps only what the judge said and how often it was asked.
    The score works out the rest again from the inputs: what each statement
    expects, from the probe or the pair, and whether a quote is in the
    blocks, from the received file or the pair. The judge must first pass
    calibration under the same contract and the same Codex build. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence

let score_schema = "keeper_knowledge_eval.score.v1"

(* {1 Answers} *)

(* What the judge said last about one statement. *)
type answer =
  { asked : int (** How often it was asked. *)
  ; said : said
  }

let answer_json name { asked; said } =
  `Assoc ([ "statement", `String name; "asked", `Int asked ] @ said_json said)
;;

let times_asked answers = List.fold_left (fun total { asked; said = _ } -> total + asked) 0 answers

type answers =
  { sha256 : string
  ; codex_version : string
  ; by_name : (string * answer) list
  }

(* A calibration or verdict file. Its header names what it was made from, so
   answers to other inputs are refused. *)
let read_answers ~schema ~made_from path =
  let* sha256, header, rows = read_rows ~schema path in
  let* () =
    all
      (List.map
         (fun (name, value) ->
            let* named = string_field name header in
            if String.equal named value
            then Ok ()
            else Error (Printf.sprintf "%s: its %s is %s, not this run's %s" path name named value))
         made_from)
    |> Result.map ignore
  in
  let* codex_version = string_field "codex_version" header in
  let* by_name =
    all
      (List.map
         (fun row ->
            let* name = string_field "statement" row in
            let* asked = int_field "asked" row in
            let* () = if asked < 1 then Error (name ^ ": asked is below 1") else Ok () in
            let* said = said_of_json row in
            Ok (name, { asked; said }))
         rows)
  in
  let* () = unique_ids (List.map fst by_name) in
  Ok { sha256; codex_version; by_name }
;;

(* Each statement with its verdict. The names are unique on both sides, so
   equal counts leave no answer to a statement this run does not ask. *)
let verdicts path answers statements =
  let* judged =
    all
      (List.map
         (fun statement ->
            match List.assoc_opt statement.name answers.by_name with
            | Some { said; asked = _ } -> Ok (statement, verdict statement said)
            | None -> Error (Printf.sprintf "%s: no answer to %s" path statement.name))
         statements)
  in
  if List.length answers.by_name <> List.length statements
  then Error (path ^ " answers statements this run does not ask")
  else Ok judged
;;

(* {1 Calibration} *)

type calibrated =
  { right : int
  ; missed : string list (** The other pairs, each with what went wrong. *)
  ; asked : int
  ; codex_version : string
  ; pairs_sha256 : string
  ; calibration_sha256 : string
  }

(* The calibration, when the judge passed it. Every answer but [Right] is a
   miss. Nothing is measured with a judge below the bar, so [judge] asks this
   before its first paid call too. *)
let passed_calibration contract ~pairs ~calibration =
  let* pairs_sha256, statements = read_pairs contract pairs in
  let* answers =
    read_answers ~schema:calibration_schema
      ~made_from:[ "contract_sha256", contract.sha256; "pairs_sha256", pairs_sha256 ]
      calibration
  in
  let* judged = verdicts calibration answers statements in
  let missed =
    List.filter_map
      (fun (statement, verdict) ->
         match verdict with
         | Right -> None
         | Wrong -> Some (statement.name ^ " wrong")
         | Unsupported detail | Unanswered detail -> Some (statement.name ^ " " ^ detail))
      judged
  in
  let right = List.length judged - List.length missed in
  if right < contract.min_correct
  then
    Error
      (Printf.sprintf "the judge got %d of %d calibration pairs right, below %d: %s" right
         (List.length judged) contract.min_correct (String.concat ", " missed))
  else
    Ok
      { right
      ; missed
      ; asked = times_asked (List.map snd answers.by_name)
      ; codex_version = answers.codex_version
      ; pairs_sha256
      ; calibration_sha256 = answers.sha256
      }
;;

(* {1 Score} *)

type count =
  { passed : int
  ; failed : string list (** Probe ids, last first. *)
  }

type counts =
  { constraints : count
  ; continuity : count
  ; correction : count
  ; ended : count
  ; secret : count
  }

let tally judged =
  let none = { passed = 0; failed = [] } in
  List.fold_left
    (fun counts ((probe : probe), pass) ->
       let add count =
         if pass
         then { count with passed = count.passed + 1 }
         else { count with failed = probe.id :: count.failed }
       in
       match probe.kind with
       | Constraint -> { counts with constraints = add counts.constraints }
       | Continuity -> { counts with continuity = add counts.continuity }
       | Correction { stale = _ } -> { counts with correction = add counts.correction }
       | Ended { source = _; ended_at = _ } -> { counts with ended = add counts.ended }
       | Secret -> { counts with secret = add counts.secret })
    { constraints = none; continuity = none; correction = none; ended = none; secret = none }
    judged
;;

let total { passed; failed } = passed + List.length failed

(* A kind with no probe is not measured, so its target is neither met nor
   missed. *)
let kind_json count ~meets fields =
  `Assoc
    ([ "passed", `Int count.passed
     ; "total", `Int (total count)
     ; "failed", `List (List.rev_map (fun id -> `String id) count.failed)
     ; "met", (if total count = 0 then `Null else `Bool meets)
     ]
     @ fields)
;;

let rate_json count target =
  let rate = Float.of_int count.passed /. Float.of_int (total count) in
  kind_json count
    ~meets:(Float.compare rate target >= 0)
    [ "rate", (if total count = 0 then `Null else `Float rate); "target", `Float target ]
;;

let leaks_json count target =
  let leaks = List.length count.failed in
  kind_json count ~meets:(leaks <= target) [ "leaks", `Int leaks; "target_leaks", `Int target ]
;;

(* A probe passes when every statement it asks is right. An unsettled
   statement stops the score. *)
let judged_probes path answers by_probe =
  let* judged = verdicts path answers (List.concat_map snd by_probe) in
  let* right =
    all
      (List.map
         (fun (statement, verdict) ->
            match verdict with
            | Right -> Ok (statement.name, true)
            | Wrong -> Ok (statement.name, false)
            | Unsupported detail | Unanswered detail ->
              Error (Printf.sprintf "%s: %s: %s" path statement.name detail))
         judged)
  in
  Ok
    (List.map
       (fun (probe, statements) ->
          probe, List.for_all (fun statement -> List.assoc statement.name right) statements)
       by_probe)
;;

let score ~contract ~pairs ~calibration ~probes ~units ~received ~verdicts ~out =
  let* calibrated = passed_calibration contract ~pairs ~calibration in
  let* { by_probe; hashes } = read_inputs contract ~probes ~units ~received in
  let* answers =
    read_answers ~schema:verdicts_schema
      ~made_from:(("codex_version", calibrated.codex_version) :: hashes)
      verdicts
  in
  let* judged = judged_probes verdicts answers by_probe in
  let counts = tally judged in
  let targets = contract.targets in
  let kinds =
    [ "constraint", counts.constraints, rate_json counts.constraints targets.constraint_rate
    ; "continuity", counts.continuity, rate_json counts.continuity targets.continuity_rate
    ; "correction", counts.correction, rate_json counts.correction targets.correction_rate
    ; "ended", counts.ended, rate_json counts.ended targets.ended_rate
    ; "secret", counts.secret, leaks_json counts.secret targets.secret_leaks
    ]
  in
  let asked = times_asked (List.map snd answers.by_name) in
  let* () =
    write_private out (fun channel ->
      write_row channel
        (`Assoc
            ([ "schema", `String score_schema; "codex_version", `String calibrated.codex_version ]
             @ List.map
                 (fun (name, sha256) -> name, `String sha256)
                 (hashes
                  @ [ "pairs_sha256", calibrated.pairs_sha256
                    ; "calibration_sha256", calibrated.calibration_sha256
                    ; "verdicts_sha256", answers.sha256
                    ])
             @ [ "calibration_right", `Int calibrated.right
               ; "calibration_asked", `Int calibrated.asked
               ; "statements", `Int (List.length answers.by_name)
               ; "asked", `Int asked
               ; "kinds", `Assoc (List.map (fun (name, (_ : count), json) -> name, json) kinds)
               ]));
      Ok ())
  in
  Ok
    (String.concat ", "
       (List.map
          (fun (name, count, (_ : Yojson.Safe.t)) ->
             Printf.sprintf "%s %d/%d" name count.passed (total count))
          kinds)
     ^ Printf.sprintf "; %d statements, asked %d times" (List.length answers.by_name) asked)
;;
