module Schema = Gql_field_error.Schema
module R = Dashboard_rocq
type snapshot = {
  generated_at : string;
  report : R.t Lazy.t;
}

type state = Unavailable | Not_run | Stale | Verified

let state = function
  | R.Unavailable _ -> Unavailable
  | R.Not_run _ -> Not_run
  | R.Stale _ -> Stale
  | R.Verified _ -> Verified
;;

let problem = function
  | R.Unavailable code | R.Stale (_, code) -> Some code
  | R.Not_run _ | R.Verified _ -> None
;;

let evidence extract = function
  | R.Verified run -> Some (extract run)
  | R.Unavailable _ | R.Not_run _ | R.Stale _ -> None
;;

let entries = function
  | R.Unavailable _ -> []
  | R.Not_run suites | R.Stale (suites, _) -> List.map (fun s -> s, None) suites
  | R.Verified run -> List.map (fun (s, n) -> s, Some n) run.results
;;

let snapshot_type () =
  let status_type =
    Schema.enum "VerificationRocqStatus" ~values:
      [ Schema.enum_value "UNAVAILABLE" ~value:Unavailable
      ; Schema.enum_value "NOT_RUN" ~value:Not_run
      ; Schema.enum_value "STALE" ~value:Stale
      ; Schema.enum_value "VERIFIED" ~value:Verified ]
  in
  let problem_type =
    let value p = Schema.enum_value (String.uppercase_ascii (R.problem_code p)) ~value:p in
    Schema.enum "VerificationRocqProblem" ~values:
      (List.map value R.[No_registry; Invalid_registry; Unreadable_source;
                         Invalid_report; Inventory_changed; Inputs_changed])
  in
  let suite_type =
    let field name get =
      Schema.field name ~typ:(Schema.non_null Schema.string) ~args:[]
        ~resolve:(fun _ ((s : R.suite), _) -> get s)
    in
    Schema.obj "VerificationRocqSuite" ~fields:
      [ field "name" (fun s -> s.name)
      ; field "namespace" (fun s -> s.namespace)
      ; field "proof" (fun s -> s.proof)
      ; field "extraction" (fun s -> s.extraction)
      ; Schema.field "listed" ~typ:(Schema.non_null Schema.int) ~args:[]
          ~resolve:(fun _ ((s : R.suite), _) -> s.listed)
      ; Schema.field "closed" ~typ:Schema.int ~args:[] ~resolve:(fun _ (_, n) -> n) ]
  in
  let recorded name get =
    Schema.field name ~typ:Schema.string ~args:[]
      ~resolve:(fun _ s -> evidence get (Lazy.force s.report))
  in
  Schema.obj "VerificationRocqSnapshot" ~fields:
    [ Schema.field "generatedAt" ~typ:(Schema.non_null Schema.string) ~args:[]
        ~resolve:(fun _ s -> s.generated_at)
    ; Schema.field "status" ~typ:(Schema.non_null status_type) ~args:[]
        ~resolve:(fun _ s -> state (Lazy.force s.report))
    ; Schema.field "problem" ~typ:problem_type ~args:[]
        ~resolve:(fun _ s -> problem (Lazy.force s.report))
    ; recorded "verifiedAt" (fun run -> run.verified_at)
    ; recorded "prover" (fun run -> run.prover)
    ; recorded "ocaml" (fun run -> run.ocaml)
    ; recorded "inputsSha256" (fun run -> Agent_core_sha256.to_hex run.inputs_sha256)
    ; Schema.field "suites" ~typ:(Schema.non_null (Schema.list (Schema.non_null suite_type)))
        ~args:[] ~resolve:(fun _ s -> entries (Lazy.force s.report)) ]
;;
