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

let result_row (suite : suite) json =
  let* get = fields ["suite"; "namespace"; "proof"; "extraction"; "listed"; "closed"] json in
  let* listed = number (get "listed") in
  let* closed = number (get "closed") in
  let* () = require (listed > 0 && listed <= closed && closed <= 2_147_483_647) in
  if get "suite" = `String suite.name && get "namespace" = `String suite.namespace
     && get "proof" = `String suite.proof && get "extraction" = `String suite.extraction
     && listed = suite.listed
  then Ok (suite, closed)
  else Error Inventory_changed
;;

let rec rows acc suites entries =
  match suites, entries with
  | [], [] -> Ok (List.rev acc)
  | s :: rest, item :: more ->
    let* row = result_row s item in
    rows (row :: acc) rest more
  | [], _ :: _ | _ :: _, [] -> Error Inventory_changed
;;

let decode ~now suites json =
  let* get = fields ["schema"; "verified_at"; "inputs_sha256"; "coqc"; "ocaml"; "suites"] json in
  let* () = require (get "schema" = `String "masc.rocq.verification.v1") in
  let* at = number (get "verified_at") in
  let* () = require (at > 0 && Float.of_int at <= now) in
  let* verified_at = Time_codec.rfc3339_of_unix_checked (Float.of_int at)
    |> Result.map_error (fun _ -> Invalid_report) in
  let* coqc = text (get "coqc") in
  let* ocaml = text (get "ocaml") in
  let* inputs_sha256 = text (get "inputs_sha256") in
  let* () = require (String.length inputs_sha256 = 64
    && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) inputs_sha256) in
  let* results = match get "suites" with
    | `List entries -> rows [] suites entries
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error Invalid_report in
  Ok { verified_at; coqc; ocaml; inputs_sha256; results }
;;

let verify ~root ~registry ~now suites raw =
  let* run =
    match Yojson.Safe.from_string raw with
    | exception (Yojson.Json_error _ | Stack_overflow) -> Error Invalid_report
    | json -> decode ~now suites json
  in
  match Rocq_inputs.verify ~root ~registry suites ~digest:run.inputs_sha256 with
  | Ok () -> Ok run
  | Error Unreadable -> Error Unreadable_source
  | Error Inventory -> Error Inventory_changed
  | Error Changed -> Error Inputs_changed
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

let read ~root ~report ~now =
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
         match verify ~root ~registry ~now suites raw with
         | Ok run -> Verified run
         | Error reason -> Stale (suites, reason))
;;

let configured name ~default =
  match Sys.getenv_opt name with
  | Some s when not (String.equal (String.trim s) "") -> s
  | None | Some _ -> default ()
;;

let source_root () = directory (configured "MASC_LAUNCH_SOURCE_ROOT" ~default:Sys.getcwd)

let report_path ~root = Filename.concat root "artifacts/rocq/verified.json"

let snapshot () =
  observe @@ fun () ->
  let root = source_root () in
  read ~root ~report:(report_path ~root) ~now:(Time_compat.now ())
;;
