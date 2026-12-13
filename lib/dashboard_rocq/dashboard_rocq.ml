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
  ; coqc : string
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

let descriptor (suite : suite) =
  Evidence.{ suite_name = suite.name; logical_name = suite.namespace;
             proof_path = suite.proof; extraction_path = suite.extraction;
             listed = suite.listed }
;;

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

let verify ~now ~compare_inputs suites raw =
  let* () = require (report_tokens raw) in
  let* json =
    match Yojson.Safe.from_string raw with
    | exception (Yojson.Json_error _ | Stack_overflow) -> Error Invalid_report
    | body -> Ok body
  in
  let* get = fields ["schema"; "verified_at"; "inputs_sha256"; "coqc"; "ocaml"; "suites"] json in
  let* () = require (get "schema" = `String "masc.rocq.verification.v1") in
  let* at = number (get "verified_at") in
  let* () = require (Float.is_finite now && at > 0 && Float.of_int at <= now
                     && Result.is_ok (Time_codec.rfc3339_of_unix_checked now)) in
  let* verified_at = Time_codec.rfc3339_of_unix_checked (Float.of_int at)
    |> Result.map_error (fun _ -> Invalid_report) in
  let* coqc = text (get "coqc") in
  let* ocaml = text (get "ocaml") in
  let* inputs_sha256 = text (get "inputs_sha256") in
  let* () = require (String.length inputs_sha256 = 64
    && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) inputs_sha256) in
  let* entries = match get "suites" with
    | `List entries -> rows [] entries
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error Invalid_report in
  match Evidence.review String.equal descriptor 2_147_483_647 suites entries raw
          (fun () -> compare_inputs inputs_sha256) with
  | Accept results -> Ok { verified_at; coqc; ocaml; inputs_sha256; results }
  | Reject Bad_report -> Error Invalid_report
  | Reject Unreadable -> Error Unreadable_source
  | Reject Different_inventory -> Error Inventory_changed
  | Reject Different_inputs -> Error Inputs_changed
;;

let compare_source ~after_hash ~root ~registry ~report suites digest =
  match Rocq_inputs.verify ~root ~registry suites ~digest with
  | Error Unreadable -> Evidence.Source_unreadable
  | Error Inventory -> Evidence.Inventory_drift
  | Error Changed -> Evidence.Digest_drift
  | Ok () ->
    after_hash ();
    Evidence.Compared (Rocq_inputs.report ~root report |> Result.value ~default:None)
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

let observe f =
  match f () with
  | result -> result
  | exception (Sys_error _ | Unix.Unix_error _) -> Unavailable Unreadable_source
;;

let directory path = Filename.dirname (Filename.concat (absolute path) "proofs")

let read_with ~after_hash ~root ~report ~now =
  observe @@ fun () ->
  let root = directory root and report = absolute report in
  match Rocq_inputs.registry ~root with
  | Ok None -> Unavailable No_registry
  | Error () -> Unavailable Unreadable_source
  | Ok (Some registry) ->
    (match Rocq_registry.decode registry with
     | Error () -> Unavailable Invalid_registry
     | Ok suites ->
       match Rocq_inputs.report ~root report with
       | Ok None -> Not_run suites
       | Error () -> Stale (suites, Invalid_report)
       | Ok (Some raw) ->
         let compare_inputs = compare_source ~after_hash ~root ~registry ~report suites in
         match verify ~now ~compare_inputs suites raw with
         | Ok run -> Verified run
         | Error reason -> Stale (suites, reason))
;;

module For_testing = struct
  let read = read_with
end

let read = read_with ~after_hash:Fun.id

let configured name ~default =
  match Sys.getenv_opt name with
  | Some s when not (String.equal (String.trim s) "") -> s
  | None | Some _ -> default ()
;;

let source_root () = directory (configured "MASC_LAUNCH_SOURCE_ROOT" ~default:Sys.getcwd)

let report_path ~root = Filename.concat root "artifacts/rocq/verified.json"

let snapshot_at ~now =
  observe @@ fun () ->
  let root = source_root () in
  read ~root ~report:(report_path ~root) ~now
;;

let snapshot () = snapshot_at ~now:(Time_compat.now ())
