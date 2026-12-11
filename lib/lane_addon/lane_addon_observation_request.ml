open Result.Syntax

type phase =
  | Queued
  | Calling of int
  | Observed of int
  | Instance_ended
  | Outcome_unknown of { seq : int; detail : string }
[@@deriving yojson]

type receipt = { instance_id : string; request_id : string; phase : phase;
                 input_causes : Patchbay_causes.causal_root list option }

let receipt_to_yojson row =
  `Assoc (["instance_id", `String row.instance_id; "request_id", `String row.request_id; "phase", phase_to_yojson row.phase]
    @ Option.fold ~none:[] ~some:(fun roots -> ["input_causes", Patchbay_causes.roots_to_yojson roots]) row.input_causes)

let receipt_of_yojson = function
  | `Assoc fields ->
      let* input_causes = match List.assoc_opt "input_causes" fields with
        | None -> Ok None
        | Some raw ->
            let* roots = Patchbay_causes.roots_of_yojson raw in
            if roots=[] then Error "named observation has empty recorded parents" else Ok (Some roots) in
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) (List.remove_assoc "input_causes" fields) with
       | ["instance_id", `String instance_id; "phase", raw; "request_id", `String request_id] ->
           let+ phase = phase_of_yojson raw in {instance_id;request_id;phase;input_causes}
       | _ -> Error "invalid named observation receipt fields")
  | _ -> Error "named observation receipt must be an object"
type entry = Waiting_for_worker | Running | Terminal of receipt

let lock_path store ~instance_id ~request_id =
  Filename.concat (Lane_addon_store.root store)
    (Lane_addon_store.observation_request_path ~instance_id ~request_id ^ ".lock")

let save store receipt =
  Lane_addon_store.save_observation_request store ~instance_id:receipt.instance_id
    ~request_id:receipt.request_id (receipt_to_yojson receipt)

let decode ~instance_id ~request_id json =
  let* receipt = receipt_of_yojson json in
  let valid = match receipt.phase with
    | Queued | Instance_ended -> true
    | Calling seq | Observed seq -> seq > 0
    | Outcome_unknown { seq; detail } -> seq > 0 && String.trim detail <> ""
  in
  if valid && receipt.instance_id = instance_id && receipt.request_id = request_id
  then Ok receipt else Error "named observation receipt disagrees with its identity"

(* The worker can complete more than one transition between two opens.
   A started request keeps its assigned sequence, and no terminal is republished. *)
let advances before after =
  match before with
  | Queued ->
      (match after with Queued -> false | Calling _ | Observed _ | Outcome_unknown _ | Instance_ended -> true)
  | Calling seq ->
      (match after with
       | Observed next | Outcome_unknown {seq=next; _} -> seq = next
       | Queued | Calling _ | Instance_ended -> false)
  | Observed _ | Outcome_unknown _ | Instance_ended -> false

let read_with observe store ~instance_id ~request_id =
  let rec read previous =
    let validate json =
      let* row = decode ~instance_id ~request_id json in
      match previous with
      | None -> Ok row
      | Some prior when prior.input_causes = row.input_causes && advances prior.phase row.phase -> Ok row
      | Some _ -> Error "republished named observation changed its original input or did not advance" in
    let* observed = observe store ~instance_id ~request_id in
    match observed with
    | Lane_addon_store.Record_missing ->
        (match previous with None -> Ok None | Some _ -> Error "republished named observation disappeared")
    | Record_current json -> let+ row = validate json in Some row
    | Record_republished json -> let* prior = validate json in read (Some prior)
  in
  read None

let read = read_with Lane_addon_store.observe_observation_request

module For_testing = struct
  let read ~sync_file ~sync_parent =
    read_with (Lane_addon_store.For_testing.observe_observation_request ~sync_file ~sync_parent)
end

let save_terminal store row phase =
  let row = {row with phase} in
  let+ () = save store row in Terminal row

let reconcile store row ~seq ~detail =
  let* committed = Lane_addon_store.committed_observation_request store
    ~instance_id:row.instance_id ~request_id:row.request_id ~seq in
  save_terminal store row (if committed then Observed seq else Outcome_unknown {seq; detail})

(* An OFD liveness lock dies with the executing process and never masks
   worker cancellation. Admission and the worker both take this same lock. *)
let with_claim path f =
  let* () = try Fs_compat.mkdir_p (Filename.dirname path); Ok () with
    | Sys_error detail -> Error detail
    | Unix.Unix_error (error, fn, arg) -> Error (fn ^ " " ^ arg ^ ": " ^ Unix.error_message error)
  in
  File_lock_eio.try_with_liveness_lock ~lock_path:path f
  |> Result.map_error File_lock_eio.durable_lock_error_to_string

let offer_with_causes store ~instance_id ~request_id ~input_causes ~retired =
  let path = lock_path store ~instance_id ~request_id in
  let* claim = with_claim path (fun () ->
    let* prior = read store ~instance_id ~request_id in
    match prior with
    | Some ({phase = Calling seq; _} as row) ->
        reconcile store row ~seq ~detail:"the named observation worker ended before acknowledging its call"
    | Some ({phase = Observed _ | Instance_ended | Outcome_unknown _; _} as row) -> Ok (Terminal row)
    | Some ({phase = Queued; _} as row) ->
        if retired then save_terminal store row Instance_ended else Ok Waiting_for_worker
    | None ->
        let* input_causes = match input_causes with
          | None -> Ok None
          | Some (_::_ as roots) when List.for_all Patchbay_causes.valid_root roots ->
              Ok (Some (Patchbay_causes.merge_causal_roots roots))
          | Some _ -> Error "invalid original named observation input" in
        let row = {instance_id; request_id; input_causes; phase = Queued} in
        if retired then save_terminal store row Instance_ended
        else let+ () = save store row in Waiting_for_worker) in
  match claim with File_lock_eio.Held_elsewhere -> Ok Running | Claimed value -> value

let offer store ~instance_id ~request_id ~retired =
  offer_with_causes store ~instance_id ~request_id ~retired ~input_causes:None

(* The worker calls [begin_call] immediately before transport. Preparation
   may fail/cancel first, leaving Queued for the next offer. A named native
   observation and its binding carry the receipt through a lost final write. *)
let perform store ~instance_id ~request_id work =
  let path = lock_path store ~instance_id ~request_id in
  let* claim = with_claim path (fun () ->
    let* prior = read store ~instance_id ~request_id in
    match prior with
    | None -> Error "named observation has no queued receipt"
    | Some {phase = Calling _ | Observed _ | Instance_ended | Outcome_unknown _; _} -> Ok ()
    | Some ({phase = Queued; _} as row) ->
        let started = ref None in
        let begin_call ~seq =
          let+ () = save store {row with phase = Calling seq} in started := Some seq
        in
        let result = work ~causal:(Option.is_some row.input_causes) ~begin_call in
        match !started, result with
        | None, Error _ -> result
        | None, Ok () -> Error "named observation ended before the worker call"
        | Some seq, Ok () ->
            let* committed = Lane_addon_store.committed_observation_request store ~instance_id ~request_id ~seq in
            if committed then save store {row with phase = Observed seq}
            else Error "named observation returned without its committed binding"
        | Some seq, Error detail ->
            let* (_ : entry) = reconcile store row ~seq ~detail in Error detail) in
  match claim with File_lock_eio.Held_elsewhere -> Ok () | Claimed value -> value
