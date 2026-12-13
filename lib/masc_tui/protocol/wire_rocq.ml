type problem = Verification_specs_graphql_t.rocq_problem =
  | NO_REGISTRY
  | INVALID_REGISTRY
  | UNREADABLE_SOURCE
  | INVALID_REPORT
  | INVENTORY_CHANGED
  | INPUTS_CHANGED

type suite =
  { name : string
  ; namespace : string
  ; proof : string
  ; extraction : string
  ; listed : int
  }

type t =
  | Unavailable of problem
  | Not_run of suite list
  | Stale of problem * suite list
  | Verified of
      { verified_at : string
      ; coqc : string
      ; ocaml : string
      ; inputs_sha256 : string
      ; results : (suite * int) list
      }

module Wire = Verification_specs_graphql_t
module Seen = Set.Make (String)

let ( let* ) = Result.bind
let invalid field = Error ("inconsistent verificationSpecs.rocq." ^ field)
let present s =
  not (String.equal (String.trim s) "") && String.for_all (fun c -> c >= ' ' && c <= '~') s
;;

let count n = n > 0 && n <= 2_147_483_647

let decode (input : Wire.rocq_snapshot) =
  let rec collect names namespaces outputs entries results = function
    | [] -> Ok (List.rev entries, List.rev results)
    | (row : Wire.rocq_suite) :: rest ->
      if not (List.for_all present [row.name; row.namespace; row.proof; row.extraction])
         || not (count row.listed)
         || Seen.mem row.name names || Seen.mem row.namespace namespaces
         || Seen.mem row.extraction outputs
      then invalid "suites"
      else
        let suite = { name = row.name; namespace = row.namespace; proof = row.proof;
                      extraction = row.extraction; listed = row.listed } in
        let* results =
          match input.status, row.closed with
          | VERIFIED, Some n when count n && n >= row.listed -> Ok ((suite, n) :: results)
          | (UNAVAILABLE | NOT_RUN | STALE), None -> Ok results
          | VERIFIED, _ | (UNAVAILABLE | NOT_RUN | STALE), Some _ -> invalid "suites.closed"
        in
        collect (Seen.add row.name names) (Seen.add row.namespace namespaces)
          (Seen.add row.extraction outputs) (suite :: entries) results rest
  in
  let* suites, results = collect Seen.empty Seen.empty Seen.empty [] [] input.suites in
  match input.status, input.problem, input.verified_at, input.coqc, input.ocaml, input.inputs_sha256 with
  | UNAVAILABLE, Some code, None, None, None, None when List.is_empty suites ->
    (match code with
     | NO_REGISTRY | INVALID_REGISTRY | UNREADABLE_SOURCE -> Ok (Unavailable code)
     | INPUTS_CHANGED | INVENTORY_CHANGED | INVALID_REPORT -> invalid "problem")
  | NOT_RUN, None, None, None, None, None when not (List.is_empty suites) -> Ok (Not_run suites)
  | STALE, Some code, None, None, None, None when not (List.is_empty suites) ->
    (match code with
     | UNREADABLE_SOURCE | INPUTS_CHANGED | INVENTORY_CHANGED | INVALID_REPORT ->
       Ok (Stale (code, suites))
     | NO_REGISTRY | INVALID_REGISTRY -> invalid "problem")
  | VERIFIED, None, Some verified_at, Some coqc, Some ocaml, Some inputs_sha256
    when not (List.is_empty results) && List.for_all present [verified_at; coqc; ocaml]
         && String.length inputs_sha256 = 64
         && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) inputs_sha256 ->
    let* _ = Wire_common.parse_rfc3339_unix verified_at in
    Ok (Verified { verified_at; coqc; ocaml; inputs_sha256; results })
  | (VERIFIED | UNAVAILABLE | NOT_RUN | STALE), _, _, _, _, _ -> invalid "status"
;;
