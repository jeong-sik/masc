type suite = Rocq_registry.suite

type problem =
  | No_registry
  | Invalid_registry
  | Unreadable_source
  | Invalid_report
  | Inventory_changed
  | Inputs_changed

type run =
  { verified_at : string
  ; prover : string
  ; ocaml : string
  ; inputs_sha256 : string
  ; results : (suite * int) list
  }

type t =
  | Unavailable of problem
  | Not_run of suite list
  | Stale of suite list * problem
  | Verified of run

let problem_code = function
  | No_registry -> "no_registry"
  | Invalid_registry -> "invalid_registry"
  | Unreadable_source -> "unreadable_source"
  | Invalid_report -> "invalid_report"
  | Inventory_changed -> "inventory_changed"
  | Inputs_changed -> "inputs_changed"
;;

let ( let* ) = Result.bind
let require condition = if condition then Ok () else Error Invalid_report

let fields expected = function
  | `Assoc pairs ->
    let sorted = List.sort String.compare in
    let* () = require (List.equal String.equal (sorted expected) (sorted (List.map fst pairs))) in
    Ok (fun name -> List.assoc name pairs)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error Invalid_report
;;

let text = function
  | `String s when String.length s <= 200 && not (String.equal (String.trim s) "")
                   && String.for_all (fun c -> c >= ' ' && c <= '~') s -> Ok s
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error Invalid_report
;;

let number = function
  | `Int n when n >= 0 -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error Invalid_report
;;

module Evidence = Verification_report_laws

let result_row json =
  let* get = fields ["suite"; "namespace"; "proof"; "extraction"; "listed"; "closed"] json in
  let path key =
    match get key with
    | `String s -> Ok s
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
      Error Inventory_changed
  in
  let* suite_name = path "suite" in
  let* logical_name = path "namespace" in
  let* proof_path = path "proof" in
  let* extraction_path = path "extraction" in
  let* listed = number (get "listed") in
  let* closed = number (get "closed") in
  Ok (Evidence.{ suite_name; logical_name; proof_path; extraction_path; listed }, closed)
;;

let rec rows acc = function
  | [] -> Ok (List.rev acc)
  | item :: rest ->
    let* row = result_row item in
    rows (row :: acc) rest
;;

(* Yojson also accepts comments and unquoted keys. This report schema
   has only string and integer leaves. Leave the grammar, escapes and
   numeric decoding to Yojson, but reject its extra tokens. *)
let report_tokens raw =
  let n = String.length raw in
  let rec outside i =
    if i = n then true
    else match raw.[i] with
      | '"' -> quoted (i + 1)
      | ' ' | '\n' | '\r' | '\t' | '{' | '}' | '[' | ']' | ',' | ':' | '-' | '0' .. '9' ->
        outside (i + 1)
      | _ -> false
  and quoted i =
    if i >= n then false
    else match raw.[i] with
      | '"' -> outside (i + 1)
      | '\\' -> quoted (i + 2)
      | c -> c >= ' ' && quoted (i + 1)
  in
  outside 0
;;

let failure : Evidence.failure -> problem = function
  | Bad_report -> Invalid_report
  | Unreadable -> Unreadable_source
  | Different_inventory -> Inventory_changed
  | Different_inputs -> Inputs_changed
;;

let verify ~now suites raw =
  let* () = require (report_tokens raw) in
  let* json =
    match Yojson.Safe.from_string raw with
    | exception (Yojson.Json_error _ | Stack_overflow) -> Error Invalid_report
    | body -> Ok body
  in
  let* get = fields ["schema"; "verified_at"; "inputs_sha256"; "prover"; "ocaml"; "suites"] json in
  let* () = require (get "schema" = `String "masc.rocq.verification.v2") in
  let* at = number (get "verified_at") in
  let* () = require (Float.is_finite now && at > 0 && Float.of_int at <= now
                     && Result.is_ok (Time_codec.rfc3339_of_unix_checked now)) in
  let* verified_at = Time_codec.rfc3339_of_unix_checked (Float.of_int at)
    |> Result.map_error (fun _ -> Invalid_report) in
  let* prover = text (get "prover") in
  let* ocaml = text (get "ocaml") in
  let* inputs_sha256 = text (get "inputs_sha256") in
  let* () = require (String.length inputs_sha256 = 64
    && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) inputs_sha256) in
  let* entries = match get "suites" with
    | `List entries -> rows [] entries
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error Invalid_report in
  match Evidence.Publication.prepare String.equal Rocq_registry.descriptor
          Rocq_registry.count_limit suites entries with
  | Accept results -> Ok { verified_at; prover; ocaml; inputs_sha256; results }
  | Reject reason -> Error (failure reason)
;;

(* Resolve leading parent components against the physical working
   directory. Do not follow links or collapse "name/.." across one. *)
let absolute path =
  let rec resolve dir = function
    | [] -> dir
    | ("" | ".") :: rest -> resolve dir rest
    | ".." :: rest -> resolve (Filename.dirname dir) rest
    | names -> List.fold_left Filename.concat dir names
  in
  if Filename.is_relative path then resolve (Sys.getcwd ()) (String.split_on_char '/' path)
  else path
;;

let observe ~on_error f =
  match f () with
  | result -> result
  | exception (Sys_error _ | Unix.Unix_error _) -> on_error
;;

let directory path = Filename.dirname (Filename.concat (absolute path) "proofs")

type scan =
  | Resolved of t
  | Pending of
      { root : string
      ; report : string
      ; original : string
      ; suites : suite list
      ; run : run
      ; inputs : Rocq_inputs.capture
      }

let scan ~root ~report ~now =
  observe ~on_error:(Resolved (Unavailable Unreadable_source)) @@ fun () ->
  let root = directory root and report = absolute report in
  match Rocq_inputs.registry ~root with
  | Ok None -> Resolved (Unavailable No_registry)
  | Error () -> Resolved (Unavailable Unreadable_source)
  | Ok (Some registry) ->
    match Rocq_registry.decode registry with
    | Error () -> Resolved (Unavailable Invalid_registry)
    | Ok suites ->
      let stale reason = Resolved (Stale (suites, reason)) in
      match Rocq_inputs.report ~root report with
      | Ok None -> Resolved (Not_run suites)
      | Error () -> stale Invalid_report
      | Ok (Some original) ->
        match verify ~now suites original with
        | Error reason -> stale reason
        | Ok run ->
          match Rocq_inputs.capture ~root ~registry suites ~digest:run.inputs_sha256 with
          | Error Unreadable -> stale Unreadable_source
          | Error Inventory -> stale Inventory_changed
          | Error Changed -> stale Inputs_changed
          | Ok inputs -> Pending { root; report; original; suites; run; inputs }
;;

let finish = function
  | Resolved observation -> observation
  | Pending { root; report; original; suites; run; inputs } ->
    observe ~on_error:(Stale (suites, Unreadable_source)) @@ fun () ->
    let published () = Rocq_inputs.report ~root report |> Result.value ~default:None in
    let confirm () =
      match Rocq_inputs.confirm inputs with
      | Error Unreadable -> Evidence.Source_unreadable
      | Error Inventory -> Evidence.Inventory_drift
      | Error Changed -> Evidence.Digest_drift
      | Ok () -> Evidence.Compared (published ())
    in
    match Evidence.Publication.finish String.equal original run.results (published ()) confirm with
    | Reject reason -> Stale (suites, failure reason)
    | Accept results -> Verified {run with results}
;;

let read ~root ~report ~now = finish (scan ~root ~report ~now)

let configured name ~default =
  match Sys.getenv_opt name with
  | Some s when not (String.equal (String.trim s) "") -> s
  | None | Some _ -> default ()
;;

let source_root () = directory (configured "MASC_LAUNCH_SOURCE_ROOT" ~default:Sys.getcwd)

let report_path ~root = Filename.concat root "artifacts/rocq/verified.json"

let snapshot_at ~now =
  observe ~on_error:(Unavailable Unreadable_source) @@ fun () ->
  let root = source_root () in
  read ~root ~report:(report_path ~root) ~now
;;

let snapshot () = snapshot_at ~now:(Time_compat.now ())
