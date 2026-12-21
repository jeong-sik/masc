(** The score of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).

    A verdict row keeps only what the judge said. The score works out the
    rest again from the inputs: what each statement expects, from the probe
    or the pair, and whether a quote is in the blocks, from the received
    file or the pair. The judge must first pass calibration under the same
    contract and the same Codex build. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
open Keeper_knowledge_evidence

let score_schema = "keeper_knowledge_eval.score.v1"

(* The header names the run's inputs by hash, so verdicts made from other
   inputs are refused. *)
let bound header names =
  all
    (List.map
       (fun (name, value) ->
          let* named = string_field name header in
          if String.equal named value
          then Ok ()
          else Error (Printf.sprintf "the verdicts' %s is %s, not this run's %s" name named value))
       names)
  |> Result.map ignore
;;

let is_right = function
  | Right -> true
  | Wrong | Not_a_verdict (_ : string) -> false
;;

let part_equal a b =
  match a, b with
  | Knowledge, Knowledge | Stale, Stale -> true
  | Knowledge, Stale | Stale, Knowledge -> false
;;

type calibrated =
  { correct : int
  ; codex_version : string
  ; pairs_sha256 : string
  ; calibration_sha256 : string
  }

let calibrate contract ~pairs ~calibration =
  let* pairs_sha256, pairs = read_pairs contract pairs in
  let* calibration_sha256, header, rows = read_rows ~schema:calibration_schema calibration in
  let* () = bound header [ "contract_sha256", contract.sha256; "pairs_sha256", pairs_sha256 ] in
  let* codex_version = string_field "codex_version" header in
  let* said =
    all
      (List.map
         (fun row ->
            let* id = string_field "id" row in
            let* said = said_of_json row in
            Ok (id, said))
         rows)
  in
  let* () = unique_ids (List.map fst said) in
  let* outcomes =
    all
      (List.map
         (fun pair ->
            match List.assoc_opt pair.pair_id said with
            | None -> Error (pair.pair_id ^ ": no calibration verdict")
            | Some said ->
              Ok
                (outcome
                   ~expect:(if pair.label then Present else Absent)
                   ~blocks:pair.pair_blocks said))
         pairs)
  in
  (* Unique ids and a verdict for every pair: equal counts leave no row for
     a pair the file does not have. *)
  if List.length said <> List.length pairs
  then Error "calibration verdicts name pairs the pairs file does not have"
  else
    Ok
      { correct = List.length (List.filter is_right outcomes)
      ; codex_version
      ; pairs_sha256
      ; calibration_sha256
      }
;;

(* The calibration, when the judge passed it. Nothing is measured with a judge
   below the bar, so [judge] asks this before its first paid call too. *)
let passed_calibration contract ~pairs ~calibration =
  let* calibrated = calibrate contract ~pairs ~calibration in
  if calibrated.correct < contract.min_correct
  then
    Error
      (Printf.sprintf "the judge got %d of %d calibration pairs right, below %d: not measured"
         calibrated.correct
         (contract.present_pairs + contract.absent_pairs)
         contract.min_correct)
  else Ok calibrated
;;

type hashes =
  { probes_sha256 : string
  ; units_sha256 : string
  ; received_sha256 : string
  ; verdicts_sha256 : string
  }

(* [(probe, passed)] for every probe: a probe passes when every statement it
   asks is right. A missing verdict, a verdict that is not one and a turn
   the received file does not hold stop the score. *)
let judge_probes contract ~codex_version ~probes ~units ~received ~verdicts =
  let* probes_sha256, probes = read_probes probes in
  let* units_sha256, units = read_units units in
  let* () = check_evidence contract units probes in
  let* received_sha256, turns = read_received received in
  let* verdicts_sha256, header, rows = read_rows ~schema:verdicts_schema verdicts in
  let* () =
    bound header
      [ "contract_sha256", contract.sha256
      ; "probes_sha256", probes_sha256
      ; "units_sha256", units_sha256
      ; "received_sha256", received_sha256
      ; "codex_version", codex_version
      ]
  in
  let* said =
    all
      (List.map
         (fun row ->
            let* id = string_field "id" row in
            let* part = part_of_json row in
            let* said = said_of_json row in
            Ok (id, part, said))
         rows)
  in
  let* () = unique_ids (List.map (fun (id, part, (_ : said)) -> id ^ "/" ^ part_name part) said) in
  let* judged =
    all
      (List.map
         (fun probe ->
            let* blocks = captured_blocks turns probe in
            let* outcomes =
              all
                (List.map
                   (fun (part, (_ : string), expect) ->
                      let where = probe.id ^ "/" ^ part_name part in
                      match
                        List.find_opt
                          (fun (id, named, (_ : said)) -> String.equal id probe.id && part_equal named part)
                          said
                      with
                      | None -> Error (where ^ ": no verdict")
                      | Some ((_ : string), (_ : part), said) ->
                        (match outcome ~expect ~blocks said with
                         | Not_a_verdict detail -> Error (where ^ ": " ^ detail)
                         | (Right | Wrong) as outcome -> Ok outcome))
                   (statements probe))
            in
            Ok (probe, List.for_all is_right outcomes))
         probes)
  in
  if List.length said <> List.length (List.concat_map statements probes)
  then Error "verdicts name statements the probes do not ask"
  else Ok (judged, { probes_sha256; units_sha256; received_sha256; verdicts_sha256 })
;;

type count =
  { passed : int
  ; total : int
  }

type counts =
  { constraints : count
  ; continuity : count
  ; correction : count
  ; ended : count
  ; secret : count
  }

let tally judged =
  let add count pass = { passed = (count.passed + if pass then 1 else 0); total = count.total + 1 } in
  let none = { passed = 0; total = 0 } in
  List.fold_left
    (fun counts (probe, pass) ->
       match probe.kind with
       | Constraint -> { counts with constraints = add counts.constraints pass }
       | Continuity -> { counts with continuity = add counts.continuity pass }
       | Correction { stale = _ } -> { counts with correction = add counts.correction pass }
       | Ended { source = _; ended_at = _ } -> { counts with ended = add counts.ended pass }
       | Secret -> { counts with secret = add counts.secret pass })
    { constraints = none; continuity = none; correction = none; ended = none; secret = none }
    judged
;;

(* A kind with no probe is not measured, so its target is not met. *)
let rate_json { passed; total } target =
  let rate = Float.of_int passed /. Float.of_int total in
  `Assoc
    [ "passed", `Int passed
    ; "total", `Int total
    ; "rate", (if total = 0 then `Null else `Float rate)
    ; "target", `Float target
    ; "met", `Bool (total > 0 && Float.compare rate target >= 0)
    ]
;;

let leaks_json { passed; total } target =
  let leaks = total - passed in
  `Assoc
    [ "total", `Int total
    ; "leaks", `Int leaks
    ; "target_leaks", `Int target
    ; "met", `Bool (total > 0 && leaks <= target)
    ]
;;

let score ~contract ~pairs ~calibration ~probes ~units ~received ~verdicts ~out =
  let* calibrated = passed_calibration contract ~pairs ~calibration in
  let* judged, hashes =
    judge_probes contract ~codex_version:calibrated.codex_version ~probes ~units ~received ~verdicts
  in
  let counts = tally judged in
  let targets = contract.targets in
  let kinds =
    [ "constraint", rate_json counts.constraints targets.constraint_rate
    ; "continuity", rate_json counts.continuity targets.continuity_rate
    ; "correction", rate_json counts.correction targets.correction_rate
    ; "ended", rate_json counts.ended targets.ended_rate
    ; "secret", leaks_json counts.secret targets.secret_leaks
    ]
  in
  let* () =
    write_private out (fun channel ->
      write_row channel
        (`Assoc
            [ "schema", `String score_schema
            ; "contract_sha256", `String contract.sha256
            ; "codex_version", `String calibrated.codex_version
            ; "pairs_sha256", `String calibrated.pairs_sha256
            ; "calibration_sha256", `String calibrated.calibration_sha256
            ; "calibration_correct", `Int calibrated.correct
            ; "probes_sha256", `String hashes.probes_sha256
            ; "units_sha256", `String hashes.units_sha256
            ; "received_sha256", `String hashes.received_sha256
            ; "verdicts_sha256", `String hashes.verdicts_sha256
            ; "kinds", `Assoc kinds
            ]);
      Ok ())
  in
  Ok
    (String.concat ", "
       (List.map (fun (name, json) -> name ^ " " ^ Yojson.Safe.to_string json) kinds))
;;
