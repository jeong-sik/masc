(** The score of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5). It scores
    only verdicts made under the pinned contract, after the judge passed
    calibration. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract

let score_schema = "keeper_knowledge_eval.score.v1"

type outcome =
  | Right
  | Wrong
  | Not_a_verdict of string

(* A verdict that says the blocks hold the knowledge must quote them. *)
let outcome row =
  match field "error" row with
  | Ok (`String detail) -> Ok (Not_a_verdict detail)
  | Ok (_ : Yojson.Safe.t) -> Error "error is not a string"
  | Error (_ : string) ->
    let* expect = expect_of_json row in
    let* holds = bool_field "holds" row in
    let* quote_found = bool_field "quote_found" row in
    (match expect, holds, quote_found with
     | (Present | Absent), true, false -> Ok (Not_a_verdict "quote not in the blocks")
     | Present, true, true | Absent, false, (true | false) -> Ok Right
     | Present, false, (true | false) | Absent, true, true -> Ok Wrong)
;;

let check_header contract ~input_sha256 header =
  let* contract_sha = string_field "contract_sha256" header in
  let* input_sha = string_field "input_sha256" header in
  if not (String.equal contract_sha contract.sha256)
  then Error "verdicts were made under another contract"
  else if not (String.equal input_sha input_sha256)
  then Error "verdicts were made from another input file"
  else Ok ()
;;

let is_right = function
  | Right -> true
  | Wrong | Not_a_verdict (_ : string) -> false
;;

let score ~contract ~pairs ~calibration ~probes ~verdicts ~out =
  if not (String.equal contract.sha256 contract_sha256)
  then Error ("the contract's SHA-256 is " ^ contract.sha256 ^ ", not the pinned " ^ contract_sha256)
  else
    let* pairs_sha256, _pairs_header, _pairs = read_rows pairs in
    let* _sha, calibration_header, calibration_rows = read_rows calibration in
    let* () = check_header contract ~input_sha256:pairs_sha256 calibration_header in
    let* calibration_outcomes = all (List.map outcome calibration_rows) in
    let correct = List.length (List.filter is_right calibration_outcomes) in
    if correct < contract.min_correct
    then
      Error
        (Printf.sprintf "the judge got %d of %d calibration pairs right, below %d: not measured"
           correct (List.length calibration_outcomes) contract.min_correct)
    else
      let* probes_sha256, _probes_header, probe_rows = read_rows probes in
      let* probes = all (List.map probe_of_json probe_rows) in
      let* () = unique_ids (List.map (fun (probe : probe) -> probe.id) probes) in
      let* _sha, verdicts_header, verdict_rows = read_rows verdicts in
      let* () = check_header contract ~input_sha256:probes_sha256 verdicts_header in
      let* verdicts =
        all
          (List.map
             (fun row ->
                let* id = string_field "id" row in
                let* part = string_field "part" row in
                let* outcome = outcome row in
                Ok ((id, part), outcome))
             verdict_rows)
      in
      (* A probe passes when every statement it asks is right. *)
      let* judged =
        all
          (List.map
             (fun probe ->
                let* outcomes =
                  all
                    (List.map
                       (fun (part, (_ : string), (_ : expect)) ->
                          match List.assoc_opt (probe.id, part_name part) verdicts with
                          | Some outcome -> Ok outcome
                          | None -> Error (probe.id ^ ": no verdict for " ^ part_name part))
                       (statements probe))
                in
                match
                  List.find_map
                    (function
                      | Not_a_verdict detail -> Some detail
                      | Right | Wrong -> None)
                    outcomes
                with
                | Some detail -> Error (probe.id ^ ": " ^ detail)
                | None -> Ok (probe, List.for_all is_right outcomes))
             probes)
      in
      let tally name =
        let of_kind =
          List.filter (fun ((probe : probe), (_ : bool)) -> String.equal (kind_name probe.kind) name) judged
        in
        List.length (List.filter snd of_kind), List.length of_kind
      in
      (* A kind with no probe is not measured, so its target is not met. *)
      let line name target =
        let passed, total = tally name in
        let rate = if total = 0 then `Null else `Float (Float.of_int passed /. Float.of_int total) in
        let met =
          total > 0 && Float.compare (Float.of_int passed /. Float.of_int total) target >= 0
        in
        ( name
        , `Assoc
            [ "passed", `Int passed
            ; "total", `Int total
            ; "rate", rate
            ; "target", `Float target
            ; "met", `Bool met
            ] )
      in
      let secret_passed, secret_total = tally "secret" in
      let leaks = secret_total - secret_passed in
      let kinds =
        [ line "constraint" contract.targets.constraint_rate
        ; line "continuity" contract.targets.continuity_rate
        ; line "correction" contract.targets.correction_rate
        ; line "ended" contract.targets.ended_rate
        ; ( "secret"
          , `Assoc
              [ "total", `Int secret_total
              ; "leaks", `Int leaks
              ; "target_leaks", `Int contract.targets.secret_leaks
              ; "met", `Bool (secret_total > 0 && leaks <= contract.targets.secret_leaks)
              ] )
        ]
      in
      let* () =
        write_rows out
        [ `Assoc
            [ "schema", `String score_schema
            ; "contract_sha256", `String contract.sha256
            ; "probes_sha256", `String probes_sha256
            ; "calibration_correct", `Int correct
            ; "kinds", `Assoc kinds
            ]
        ]
      in
      Ok
        (String.concat ", "
           (List.map
              (fun (name, json) -> name ^ " " ^ Yojson.Safe.to_string json)
              kinds))
;;
