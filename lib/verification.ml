(** Verification - Cross-agent task output verification for MASC

    Based on MAST taxonomy (Cemri et al., 2025, arXiv:2503.13657).
    Task verification is one of the three failure categories in multi-agent
    systems. Independent verification ensures Worker Agent ≠ Verifier Agent.

    Design:
    - File-based storage under .masc/verifications/
    - Exact operator-authored completion criteria
    - Cross-agent enforcement (worker cannot verify own output)
    - Integration with existing task lifecycle
*)

open Result.Syntax

type criterion = string
[@@deriving eq]

let criterion_to_yojson criterion = `String criterion

let criterion_of_yojson = function
  | `String criterion when not (String.equal (String.trim criterion) "") ->
    Ok criterion
  | `String _ -> Error "criterion must be a non-empty string"
  | _ -> Error "criterion must be a string"

(** A stored file the current schema cannot read.

    Kept as a value rather than collapsed into a failure. A request that cannot
    be parsed says nothing about the requests beside it, so it must not decide
    their fate: [list_projected] returns these alongside the ones it did read,
    and the caller reports both. Nothing here is shaped to accept a superseded
    schema — an unreadable file stays unreadable, it just stops being fatal. *)
type unreadable_request = {
  unreadable_path: string;
  unreadable_detail: string;
}

(** Verification request *)
type verification_request = {
  id: string;
  task_id: string;
  output: Yojson.Safe.t;
  criteria: criterion list;
  worker: string;           (** Agent who produced the output *)
  created_at: float;
}

let producer_execution (request : verification_request) =
  match request.output with
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> String.equal name "producer_execution") fields with
     | [] -> Ok None
     | [ _, `Null ] -> Ok None
     | [ _, json ] ->
       let* identity = Runtime_response_identity.of_yojson json in
       if String.equal identity.actor request.worker then Ok (Some identity)
       else Error "verification producer execution does not belong to its worker"
     | _ -> Error "verification request has duplicate producer execution fields")
  | _ -> Ok None

(** What one pass over the request directory found, each readable request
    as the reader keeps it.

    Both fields are reported. Returning only [readable] would drop the rest
    silently; returning an error for the whole scan lets one file decide for
    every other. The directory being unenumerable is still an error, because
    then neither list is known. *)
type 'a scan = {
  readable: 'a list;
  unreadable: unreadable_request list;
}

type request_scan = verification_request scan

(** Serialization *)

let request_to_yojson req =
  `Assoc [
    ("id", `String req.id);
    ("task_id", `String req.task_id);
    ("output", req.output);
    ("criteria", `List (List.map criterion_to_yojson req.criteria));
    ("worker", `String req.worker);
    ("created_at", `Float req.created_at);
  ]

let request_of_yojson = function
  | `Assoc fields ->
      let* header =
        Workspace_verification_store.request_header_of_yojson (`Assoc fields)
      in
      let required_field key =
        match List.assoc_opt key fields with
        | Some value -> Ok value
        | None ->
          Error
            (Printf.sprintf
               "verification request missing required field %s (object had keys: [%s])"
               key
               (String.concat ", " (List.map fst fields)))
      in
      let required_criteria () =
        let* value = required_field "criteria" in
        match value with
        | `List values ->
          let rec parse index = function
            | [] -> Ok []
            | value :: rest ->
              let* criterion =
                criterion_of_yojson value
                |> Result.map_error (fun detail ->
                       Printf.sprintf "criteria[%d]: %s" index detail)
              in
              let* criteria = parse (index + 1) rest in
              Ok (criterion :: criteria)
          in
          (match parse 0 values with
           | Ok criteria -> Ok criteria
           | Error detail ->
             Error (Printf.sprintf "verification request criteria: %s" detail))
        | other ->
          Error
            (Printf.sprintf
               "verification request field criteria must be a JSON array, got %s"
               (Json_util.excerpt other))
      in
      let* output = required_field "output" in
      let* criteria = required_criteria () in
      Ok
        { id = header.id
        ; task_id = header.task_id
        ; output
        ; criteria
        ; worker = header.worker
        ; created_at = header.created_at
        }
  | other ->
      Error
        (Printf.sprintf
           "verification request must be a JSON object, got %s: %s"
           (Json_util.kind_name other)
           (Json_util.excerpt other))

let generate_id () =
  Random_id.prefixed ~prefix:"vrf-" ~bytes:16

(** File-based storage *)

let verifications_dir = Workspace_verification_store.verifications_dir

let request_path base_path req_id =
  Workspace_verification_store.request_path base_path req_id

type verification_directory =
  | Missing_directory
  | Present_directory

let verification_directory dir =
  try
    let (_ : Unix.stats) = Unix.stat dir in
    Ok Present_directory
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok Missing_directory
  | Eio.Cancel.Cancelled _ as error -> raise error
  | exn ->
    Keeper_fd_pressure.note_exception ~site:"verification.list_projected.stat" exn;
    Error
      (Printf.sprintf
         "verification request directory unavailable at %s: %s"
         dir
         (Printexc.to_string exn))

(* A listing keeps the projections one reader made, per file version, together
   with the projection that made them, so every value it holds came from that
   projection. File_version_cache asks a writer to drop the entry for the file
   it wrote, so every listing made here is registered, and [save_request] and
   [delete_request] drop the path they wrote from all of them. *)
type 'a listing =
  { projections : 'a File_version_cache.t
  ; project : verification_request -> ('a, string) result
  }

let listing_forgets : (string -> unit) list Atomic.t = Atomic.make []

let listing ~project () =
  let projections = File_version_cache.create () in
  let forget path = File_version_cache.forget projections path in
  let rec register () =
    let registered = Atomic.get listing_forgets in
    if not (Atomic.compare_and_set listing_forgets registered (forget :: registered))
    then register ()
  in
  register ();
  { projections; project }

let forget_listed path = List.iter (fun forget -> forget path) (Atomic.get listing_forgets)

(* Whether a write may have changed the file. Only a writer that knows it left
   the file as it was answers [Untouched]; a write that raises counts as
   [Touched], since it may have stopped after changing the file. *)
type write_effect =
  | Touched
  | Untouched

(* A write that fails part way may already have replaced the file, so the
   listings drop their entry for it however the write ends. Dashboard readers
   are told after every write that may have changed the file, failed ones
   included, and not after one that left it as it was. *)
let forgetting_after ~base_path path write =
  let notify () =
    Dashboard_observation_commit.written ~base_path
      ~scope:`Workspace `Verification_requests
  in
  match Fun.protect ~finally:(fun () -> forget_listed path) write with
  | result, Touched ->
    notify ();
    result
  | result, Untouched -> result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    notify ();
    Printexc.raise_with_backtrace exn backtrace

let save_request base_path req =
  try
    let json = request_to_yojson req in
    let* _validated = request_of_yojson json in
    let dir = verifications_dir base_path in
    Fs_compat.mkdir_p dir;
    let path = request_path base_path req.id in
    let* () =
      forgetting_after ~base_path path (fun () ->
        (Fs_compat.save_file_atomic path (Yojson.Safe.pretty_to_string json), Touched))
    in
    Workspace_dataset_event.announce Workspace_dataset_event.Verification_requests;
    Ok req.id
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
      Error
        (Printf.sprintf
           "save_request %s: %s"
           req.id
           (Printexc.to_string exn))

(* Compensation for atomic submit. Remove a verification record
   when the status commit it was written for did not land, so the record store
   and [task_status] are never left disagreeing. A missing file is success
   (idempotent), so the caller can compensate without first checking existence. *)
let delete_request base_path req_id =
  try
    let path = request_path base_path req_id in
    let removed =
      forgetting_after ~base_path path (fun () ->
        try
          Unix.unlink path;
          (true, Touched)
        with
        | Unix.Unix_error (Unix.ENOENT, _, _) -> (false, Untouched))
    in
    if removed then Workspace_dataset_event.announce Workspace_dataset_event.Verification_requests;
    Ok ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
      Error
        (Printf.sprintf "delete_request %s: %s" req_id (Printexc.to_string exn))

let load_request_opt base_path req_id =
  let path = request_path base_path req_id in
  if Sys.file_exists path then
    try
      let json = Safe_ops.read_json_eio path in
      Result.map Option.some (request_of_yojson json)
    with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
      Error (Printf.sprintf "Failed to load verification %s: %s" req_id (Printexc.to_string exn))
  else Ok None

let load_request base_path req_id =
  match load_request_opt base_path req_id with
  | Ok (Some request) -> Ok request
  | Ok None -> Error (Printf.sprintf "Verification %s not found" req_id)
  | Error detail -> Error detail

let check_shown (req : verification_request) =
  match Masc_domain.iso8601_of_unix_seconds req.created_at with
  | (_ : string) -> Ok ()
  | exception Unix.Unix_error (error, call, _) ->
    Error
      (Printf.sprintf
         "verification %s cannot be shown: %s: %s"
         req.id
         call
         (Unix.error_message error))

let unreadable_to_yojson { unreadable_path; unreadable_detail } =
  `Assoc
    [ ("path", `String unreadable_path);
      ("detail", `String unreadable_detail);
    ]

(* Every reader of the request store reports a file it could not read the same
   way: a persistence read drop on the [verification] surface, counted. *)
let report_drop ~reason ~path ~detail =
  let surface = "verification" in
  let reason_wire = Read_drop_reason.to_wire reason in
  Safe_ops.report_persistence_read_drop
    ~on_drop:(fun () ->
      Otel_metric_store.inc_counter Otel_metric_store.metric_persistence_read_drops
        ~labels:[("surface", surface); ("reason", reason_wire)] ())
    ~surface
    ~reason
    ~path
    ~detail

(* [load] reads the request a file id names; the directory walk, the drop
   report and the split into readable and unreadable are the same for every
   reader. *)
let scan_directory base_path ~load =
  let dir = verifications_dir base_path in
  match Safe_ops.list_dir_safe dir with
  | Error detail ->
    report_drop ~reason:Read_drop_reason.List_dir_error ~path:dir ~detail;
    Error (Printf.sprintf "verification request directory unreadable: %s" detail)
  | Ok files ->
    let files = List.filter (fun f -> Filename.check_suffix f ".json") files in
    let rec scan readable unreadable = function
      | [] -> Ok { readable = List.rev readable; unreadable = List.rev unreadable }
      | file :: rest ->
        let id = Filename.chop_suffix file ".json" in
        (match load id with
         | Ok kept -> scan (kept :: readable) unreadable rest
         | Error detail ->
           let path = Filename.concat dir file in
           report_drop
             ~reason:Read_drop_reason.Entry_load_error
             ~path
             ~detail;
           scan
             readable
             ({ unreadable_path = path; unreadable_detail = detail } :: unreadable)
             rest)
    in
    scan [] [] files

let scan_present_directory base_path ~load =
  let dir = verifications_dir base_path in
  match verification_directory dir with
  | Error detail -> Error detail
  | Ok Missing_directory -> Ok { readable = []; unreadable = [] }
  | Ok Present_directory -> scan_directory base_path ~load

(* A listing reads the request a file id names through the per-version cache.
   The file must hold the request its name says: every reader joins on that
   name, so a file holding another id is unreadable rather than kept under the
   wrong one. Both walks share this decode, and so the cache slots they fill. *)
let load_listed listing base_path id =
  File_version_cache.load listing.projections (request_path base_path id)
    ~decode:(fun () ->
      Result.bind (load_request base_path id) (fun req ->
        if String.equal req.id id then listing.project req
        else
          Error
            (Printf.sprintf "file %s.json holds request %S, not %S" id req.id id)))

(* A request whose projection fails is reported unreadable with the reason, as
   one the schema cannot read is; neither is kept. The walk runs on the domain
   pool when one is installed: the first one after a start reads, parses and
   projects every request file, and that must not hold the domain that asked,
   which in the server is the one serving requests. *)
let list_projected listing base_path =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    scan_present_directory base_path ~load:(load_listed listing base_path))

type 'a named = {
  named : 'a scan;
  absent : string list;
}

(* A request id names one file in the request directory. An id that is not a
   plain file name would name another path, so it is reported, not opened. *)
let request_file_name id =
  if String.equal id ""
     || not (String.equal id (String.trim id))
     || not (String.equal (Filename.basename id) id)
     || String.equal id Filename.current_dir_name
     || String.equal id Filename.parent_dir_name
  then None
  else Some (id ^ ".json")

type 'a lookup =
  | Found of 'a
  | Absent
  | Unreadable of unreadable_request

let look_up listing base_path id =
  let unreadable path detail =
    report_drop ~reason:Read_drop_reason.Entry_load_error ~path ~detail;
    Unreadable { unreadable_path = path; unreadable_detail = detail }
  in
  match request_file_name id with
  | None ->
    unreadable
      (Filename.concat (verifications_dir base_path) id)
      (Printf.sprintf "verification request id %S is not a file name" id)
  | Some file ->
    let path = Filename.concat (verifications_dir base_path) file in
    (match Unix.stat path with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Absent
     | exception (Eio.Cancel.Cancelled _ as error) -> raise error
     | exception exn -> unreadable path (Printexc.to_string exn)
     | (_ : Unix.stats) ->
       (match load_listed listing base_path id with
        | Ok kept -> Found kept
        | Error detail -> unreadable path detail))

(* The queue a reader asks for names a handful of requests out of every one
   ever submitted, so it opens those files and no others. The lookups run on
   the domain pool when one is installed, as the full walk does. *)
let list_projected_ids listing base_path ids =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    (* Each id once, in the order asked. *)
    let ids =
      List.fold_left
        (fun (seen, kept) id ->
          if Set_util.StringSet.mem id seen then (seen, kept)
          else (Set_util.StringSet.add id seen, id :: kept))
        (Set_util.StringSet.empty, [])
        ids
      |> snd
      |> List.rev
    in
    let readable, unreadable, absent =
      List.fold_left
        (fun (readable, unreadable, absent) id ->
          match look_up listing base_path id with
          | Found kept -> (kept :: readable, unreadable, absent)
          | Unreadable entry -> (readable, entry :: unreadable, absent)
          | Absent -> (readable, unreadable, id :: absent))
        ([], [], [])
        ids
    in
    { named = { readable = List.rev readable; unreadable = List.rev unreadable }
    ; absent = List.rev absent
    })

(** High-level API *)

let create_request ~base_path ~task_id ~output ~criteria ~worker ?request_id () =
  let id = match request_id with Some rid -> rid | None -> generate_id () in
  let req = {
    id;
    task_id;
    output;
    criteria;
    worker;
    created_at = Time_compat.now ();
  } in
  let* _req_id = save_request base_path req in
  Ok req
