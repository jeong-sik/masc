type problem = Verification_rocq_graphql_t.rocq_problem =
  | NO_REGISTRY
  | INVALID_REGISTRY
  | UNREADABLE_SOURCE
  | INVALID_REPORT
  | INVENTORY_CHANGED
  | INPUTS_CHANGED

type suite = Rocq_registry.suite

type t =
  | Unavailable of problem
  | Not_run of suite list
  | Stale of problem * suite list
  | Verified of
      { verified_at : string
      ; prover : string
      ; ocaml : string
      ; inputs_sha256 : Agent_core_sha256.t
      ; results : (suite * int) list
      }

module Wire = Verification_rocq_graphql_t

open Result.Syntax
let invalid field = Error ("inconsistent verificationRocq." ^ field)
let present s =
  String.length s <= 200 && not (String.equal (String.trim s) "")
  && String.for_all (fun c -> c >= ' ' && c <= '~') s
;;

let decode ~observed_at (input : Wire.rocq_snapshot) =
  let rec collect entries results = function
    | [] ->
      if Rocq_registry.unique entries then Ok (List.rev entries, List.rev results)
      else invalid "suites"
    | (row : Wire.rocq_suite) :: rest ->
      let* suite =
        Rocq_registry.of_fields ~name:row.name ~namespace:row.namespace ~proof:row.proof
          ~extraction:row.extraction ~listed:row.listed
        |> Result.map_error (fun () -> "invalid verificationRocq.suites entry")
      in
      let* results =
        match input.status, row.closed with
        | VERIFIED, Some n when Rocq_registry.valid_closed suite n -> Ok ((suite, n) :: results)
        | (UNAVAILABLE | NOT_RUN | STALE), None -> Ok results
        | VERIFIED, (None | Some _) | (UNAVAILABLE | NOT_RUN | STALE), Some _ ->
          invalid "suites.closed"
      in
      collect (suite :: entries) results rest
  in
  let* suites, results = collect [] [] input.suites in
  match input.status, input.problem, input.verified_at, input.prover, input.ocaml, input.inputs_sha256 with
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
  | VERIFIED, None, Some verified_at, Some prover, Some ocaml, Some inputs_sha256
    when not (List.is_empty results) && List.for_all present [verified_at; prover; ocaml] ->
    let* inputs_sha256 = match Agent_core_sha256.of_hex inputs_sha256 with
      | Ok digest -> Ok digest
      | Error _ -> invalid "inputsSha256" in
    (* A v1 report is published at a whole UTC second. Check its actual
       spelling so subsecond inputs cannot disappear in float conversion. *)
    (match Time_codec.parse_rfc3339_whole_seconds verified_at with
     | Ok at when at > 0. && Float.is_finite observed_at && at <= observed_at ->
       (match Time_codec.rfc3339_of_unix_checked at with
        | Ok canonical when String.equal verified_at canonical ->
          Ok (Verified { verified_at; prover; ocaml; inputs_sha256; results })
        | Ok _ | Error _ -> invalid "verifiedAt")
     | Ok _ | Error _ -> invalid "verifiedAt")
  | (VERIFIED | UNAVAILABLE | NOT_RUN | STALE), _, _, _, _, _ -> invalid "status"
;;
