open Result.Syntax

type compaction_anchor =
  { epoch_id : int
  ; coverage : Keeper_compaction_atom.coverage
  ; archived_epochs_through : int option
  ; active_intent : string
  ; observations : (Keeper_compaction_observation.t * Keeper_compaction_atom.name) list
  }

type compaction_trigger =
  | Provider_context_overflow of { provider_limit_tokens : int option }
  | Provider_counted_window of
      { used_tokens : int
      ; limit_tokens : int
      }
  | Explicit_hard_limit of
      { capacity_bytes : int
      ; observed_bytes : int
      }

type store_error =
  | Sqlite_error of
      { operation : string
      ; detail : string
      }
  | Corrupt_record of
      { context : string
      ; detail : string
      }
  | Schema_not_current of
      { path : string
      ; found : int64
      }
  | Invalid_eviction of string

(* The atom-coverage layout (RFC compaction-anchor-names-a-turn-atom). A store
   written before it has the same tables at user_version 0 and is refused. *)
let schema_version = 1L

let store_error_to_string = function
  | Sqlite_error { operation; detail } ->
    Printf.sprintf "compaction sqlite error (%s): %s" operation detail
  | Corrupt_record { context; detail } ->
    Printf.sprintf "compaction corrupt record (%s): %s" context detail
  | Schema_not_current { path; found } ->
    Printf.sprintf
      "compaction store %s has user_version %Ld; this build reads %Ld only (fresh state required)"
      path
      found
      schema_version
  | Invalid_eviction detail -> Printf.sprintf "compaction eviction invalid: %s" detail
;;

let global_on_epoch_committed
    : (keepers_dir:string -> keeper_id:string -> compaction_anchor -> unit) option Atomic.t
  =
  Atomic.make None
;;

let set_on_epoch_committed cb = Atomic.set global_on_epoch_committed cb

let global_on_canonical_epoch_committed
    : (keepers_dir:string -> keeper_id:string -> compaction_anchor -> unit) option Atomic.t
  =
  Atomic.make None
;;

let set_on_canonical_epoch_committed cb = Atomic.set global_on_canonical_epoch_committed cb

let notify_epoch_committed ?on_epoch_committed ~keepers_dir ~keeper_id anchor =
  let module Notices = Keeper_memory_budget_laws.Notices in
  let run ~propagate label pending work =
    match work () with
    | () -> pending
    | exception exn ->
      let failure = exn, Printexc.get_raw_backtrace () in
      (match Notices.remember (fun (exn, _) -> propagate exn) pending failure with
       | Defer all -> all
       | Log ->
         Log.Keeper.warn ~keeper_name:keeper_id "compaction %s failed: %s"
           label (Printexc.to_string exn);
         pending)
  in
  let global observer label pending =
    match Atomic.get observer with
    | None -> pending
    | Some cb ->
      run ~propagate:Llm_provider.Reserved_exn.contains_reserved label pending
        (fun () -> cb ~keepers_dir ~keeper_id anchor)
  in
  let pending = global global_on_canonical_epoch_committed "canonical watermark observer" [] in
  (* SQLite committed. Even if the watermark observer cancelled its caller,
     attempt the structural wake and the per-call notification before raising. *)
  let remaining () =
    let pending = global global_on_epoch_committed "on_epoch_committed listener" pending in
    match on_epoch_committed with
    | None -> pending
    | Some cb -> run ~propagate:(fun _ -> true) "per-call observer" pending (fun () -> cb anchor)
  in
  let pending =
    match Fs_compat.execution_context () with
    | Eio_fiber -> Eio.Cancel.protect remaining
    | Non_eio -> remaining ()
  in
  match Notices.deliver pending with
  | Complete -> ()
  | Single (exn, trace) -> Printexc.raise_with_backtrace exn trace
  | Multiple failures -> raise (Eio.Exn.Multiple failures)
;;

(* --- Strict JSON codecs --- *)

let decode_list f items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      let* decoded = f item in
      loop (decoded :: acc) rest
  in
  loop [] items
;;

let observation_to_json (observation, name) =
  `Assoc
    [ "atom", Keeper_compaction_atom.name_to_json name
    ; "observation", Keeper_compaction_observation.to_yojson observation
    ]
;;

let observation_of_json = function
  | `Assoc fields ->
    (match List.sort compare fields with
     | [ "atom", atom; "observation", json ] ->
       let* observation = Keeper_compaction_observation.of_yojson json in
       let* name = Keeper_compaction_atom.name_of_json atom in
       Ok (observation, name)
     | _ -> Error "expected atom and observation")
  | _ -> Error "expected an anchored observation object"
;;

let anchor_to_json (a : compaction_anchor) =
  `Assoc
    [ "active_intent", `String a.active_intent
    ; ( "archived_epochs_through"
      , Option.fold ~none:`Null ~some:(fun n -> `Int n) a.archived_epochs_through )
    ; "coverage", Keeper_compaction_atom.coverage_to_json a.coverage
    ; "epoch_id", `Int a.epoch_id
    ; "observations", `List (List.map observation_to_json a.observations)
    ]
;;

let anchor_of_json = function
  | `Assoc fields ->
    (match List.sort compare fields with
     | [ "active_intent", `String active_intent
       ; "archived_epochs_through", archived
       ; "coverage", coverage
       ; "epoch_id", `Int epoch_id
       ; "observations", `List rows
       ] ->
       if epoch_id < 1
       then Error "epoch_id must be positive"
       else
         let* archived_epochs_through =
           match archived with
           | `Null -> Ok None
           | `Int n when n >= 1 && n <= epoch_id -> Ok (Some n)
           | _ -> Error "archived_epochs_through must be null or an epoch in range"
         in
         let* coverage = Keeper_compaction_atom.coverage_of_json coverage in
         let* observations = decode_list observation_of_json rows in
         Ok { epoch_id; coverage; archived_epochs_through; active_intent; observations }
     | _ -> Error "compaction_anchor field set mismatch")
  | _ -> Error "expected JSON object for compaction_anchor"
;;

let trigger_to_json = function
  | Provider_context_overflow { provider_limit_tokens } ->
    `Assoc
      [ "kind", `String "provider_context_overflow"
      ; ( "provider_limit_tokens"
        , match provider_limit_tokens with
          | None -> `Null
          | Some n -> `Int n )
      ]
  | Provider_counted_window { used_tokens; limit_tokens } ->
    `Assoc
      [ "kind", `String "provider_counted_window"
      ; "limit_tokens", `Int limit_tokens
      ; "used_tokens", `Int used_tokens
      ]
  | Explicit_hard_limit { capacity_bytes; observed_bytes } ->
    `Assoc
      [ "kind", `String "explicit_hard_limit"
      ; "capacity_bytes", `Int capacity_bytes
      ; "observed_bytes", `Int observed_bytes
      ]
;;

let trigger_of_json = function
  | `Assoc fields ->
    let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) fields in
    (match sorted with
     | [ "kind", `String "provider_context_overflow"; "provider_limit_tokens", `Null ] ->
       Ok (Provider_context_overflow { provider_limit_tokens = None })
     | [ "kind", `String "provider_context_overflow"; "provider_limit_tokens", `Int n ] ->
       Ok (Provider_context_overflow { provider_limit_tokens = Some n })
     | [ "capacity_bytes", `Int capacity_bytes
       ; "kind", `String "explicit_hard_limit"
       ; "observed_bytes", `Int observed_bytes
       ] ->
       Ok (Explicit_hard_limit { capacity_bytes; observed_bytes })
     | [ "kind", `String "provider_counted_window"
       ; "limit_tokens", `Int limit_tokens
       ; "used_tokens", `Int used_tokens
       ] ->
       Ok (Provider_counted_window { used_tokens; limit_tokens })
     | _ -> Error "unknown or malformed compaction_trigger")
  | _ -> Error "expected JSON object for compaction_trigger"
;;

(* What wrote an epoch. The next summary folds onto an evicted epoch's anchor.
   A cleared epoch ends the summary: the conversation it told of is over. *)
type epoch_cause =
  | Evicted of compaction_trigger
  | History_cleared

let epoch_cause_to_json = function
  | Evicted trigger -> trigger_to_json trigger
  | History_cleared -> `Assoc [ "kind", `String "history_cleared" ]
;;

let epoch_cause_of_json = function
  | `Assoc [ "kind", `String "history_cleared" ] -> Ok History_cleared
  | json -> Result.map (fun trigger -> Evicted trigger) (trigger_of_json json)
;;

(* --- Anchor rendering as pinned Agent_core message --- *)

let render_anchor_text (a : compaction_anchor) =
  let buf = Buffer.create 512 in
  let covers = Keeper_compaction_atom.coverage_to_string a.coverage in
  (match a.archived_epochs_through with
   | None -> Printf.bprintf buf "[compaction anchor epoch=%d covers=%s]\n" a.epoch_id covers
   | Some through_ep ->
     Printf.bprintf
       buf
       "[compaction anchor epoch=%d covers=%s archived_epochs=1..%d]\n"
       a.epoch_id
       covers
       through_ep);
  Printf.bprintf
    buf
    "Last archived user excerpt: %s\n"
    (Yojson.Safe.to_string (`String a.active_intent));
  (* A request and its receipts often share an atom. Only consecutive rows
     share a label. Rendering after eviction also labels the first survivor
     when the row that used to open its group has rolled off. *)
  let rec rows previous = function
    | [] -> ()
    | (observation, name) :: rest ->
      (match previous with
       | Some prior when Keeper_compaction_atom.equal_name prior name ->
         Buffer.add_string buf "  "
       | Some _ | None ->
         Printf.bprintf buf "[atom:%s] " (Keeper_compaction_atom.name_to_string name));
      Buffer.add_string buf (Keeper_compaction_observation.render observation);
      Buffer.add_char buf '\n';
      rows (Some name) rest
  in
  rows None a.observations;
  Buffer.contents buf
;;

let anchor_to_message (a : compaction_anchor) : Agent_core.Types.message =
  { origin = Llm_provider.Types.Outside_context
  ; role = Agent_core.Types.User
  ; content = [ Agent_core.Types.Text (render_anchor_text a) ]
  ; name = None
  ; tool_call_id = None
  ; metadata = Runtime_model_input_tail_window.compaction_anchor_metadata
  }
;;

(* --- Incremental anchored fold --- *)

type archived_atom =
  { name : Keeper_compaction_atom.name
  ; messages : Agent_core.Types.message list
  }

let first_nonblank_text (blocks : Agent_core.Types.content_block list) =
  List.find_map
    (function
      | Agent_core.Types.Text s ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed
      | ToolUse _ | ToolResult _ | ToolReference _ | Thinking _
      | ReasoningDetails _ | RedactedThinking _ | Image _ | Document _ | Audio _ -> None)
    blocks
;;

(* Index of the last atom of [atoms] whose turn an observation of [previous]
   names, or [-1]. Observations of atoms still archived past a boundary
   ([beyond]) do not count: they are tool rounds of a turn in progress, whose
   request the summary has not taken.

   A turn that comes back later in the list counts at its last atom, so the
   turns between its runs do not set the intent either. The names say which
   turns the summary holds, not which of a turn's runs, and the later run may
   hold a request newer than those turns: stopping at the first run would let
   an older request replace it. *)
let last_held_index
      ~(previous : compaction_anchor option)
      ~(latest : Keeper_compaction_atom.latest)
      (atoms : Keeper_compaction_atom.atom array)
  =
  match previous with
  | None -> -1
  | Some anchor ->
    let in_progress : (string, unit) Hashtbl.t = Hashtbl.create 8 in
    List.iter
      (fun (coverage : Keeper_compaction_atom.coverage) ->
         List.iter
           (fun name -> Hashtbl.replace in_progress (Keeper_compaction_atom.name_to_string name) ())
           coverage.beyond)
      (List.filter_map Fun.id [ latest.message_history; latest.canonical_turns ]);
    let turns : (string, unit) Hashtbl.t = Hashtbl.create 64 in
    let leading : (int, unit) Hashtbl.t = Hashtbl.create 8 in
    List.iter
      (fun (_, (name : Keeper_compaction_atom.name)) ->
         if not (Hashtbl.mem in_progress (Keeper_compaction_atom.name_to_string name))
         then (
           match name with
           | In_turn { turn; ordinal = _ } -> Hashtbl.replace turns (Ids.Turn_id.to_string turn) ()
           | Leading position -> Hashtbl.replace leading position ()))
      anchor.observations;
    let held (atom : Keeper_compaction_atom.atom) =
      match atom.name with
      | In_turn { turn; ordinal = _ } -> Hashtbl.mem turns (Ids.Turn_id.to_string turn)
      | Leading position -> Hashtbl.mem leading position
    in
    let rec scan index =
      if index < 0 then -1 else if held atoms.(index) then index else scan (index - 1)
    in
    scan (Array.length atoms - 1)
;;

(* The text of a request a person made: a conversational User message whose
   speaker, fixed where the message was created, is a person. A host prompt
   (the autonomous wake, an official-client resume) is text the host wrote,
   and an Ask answer quoted in the wake answers a request rather than making
   one. A message whose speaker is unknown is not taken for a person. *)
let person_request_text (msg : Agent_core.Types.message) =
  if Llm_provider.Message_origin_lowering.is_caller_query msg
  then
    match Keeper_input_speaker.classify msg.metadata with
    | Keeper_input_speaker.Present (Keeper_input_speaker.Person _) ->
      first_nonblank_text msg.content
    | Keeper_input_speaker.Present
        (Keeper_input_speaker.Host_prompt
           (Keeper_input_speaker.Autonomous_wake _ | Keeper_input_speaker.Official_client_resume))
    | Keeper_input_speaker.Absent
    | Keeper_input_speaker.Invalid _
    | Keeper_input_speaker.Duplicate -> None
  else None
;;

(* The newest person request of [atoms], which are in list order. *)
let newest_person_request (atoms : archived_atom list) =
  List.fold_left
    (fun newest (atom : archived_atom) ->
       List.fold_left
         (fun newest msg ->
            match person_request_text msg with
            | Some _ as text -> text
            | None -> newest)
         newest
         atom.messages)
    None
    atoms
;;

(* Fold the newly archived atoms onto the previous anchor: its observations
   are kept and the observations of [fresh] follow, each naming its atom. The
   active intent is the newest person request of [intent_atoms], a tail of
   [fresh], or [archived_intent] when they hold none. The previous anchor's
   intent is not carried over: it is a string that does not say who wrote
   it, and the archive, which keeps each message's speaker, answers instead. *)
let fold_anchor
      ~epoch_id
      ~(previous : compaction_anchor option)
      ~coverage
      ~(fresh : archived_atom list)
      ~(intent_atoms : archived_atom list)
      ~(archived_intent : string option)
  =
  let active_intent =
    match newest_person_request intent_atoms with
    | Some text -> text
    | None -> Option.value archived_intent ~default:""
  in
  let observations =
    List.concat_map
      (fun (atom : archived_atom) ->
         List.map
           (fun observation -> observation, atom.name)
           (Keeper_compaction_observation.of_messages atom.messages))
      fresh
  in
  { epoch_id
  ; coverage
  ; archived_epochs_through = Option.bind previous (fun a -> a.archived_epochs_through)
  ; active_intent
  ; observations =
      Option.fold ~none:[] ~some:(fun a -> a.observations) previous @ observations
  }
;;

(* --- Structural Anchor Budget & Lossless Roll-Off --- *)

let compaction_bytes_per_token = 4

let saturating_mul a b =
  if a <= 0 || b <= 0
  then 0
  else if a > max_int / b
  then max_int
  else a * b
;;

let compaction_bytes_of_tokens tokens =
  saturating_mul (max 0 tokens) compaction_bytes_per_token
;;

(* Structural 1/4 anchor-window ratio. This is intentionally NOT
   [compaction_bytes_per_token]: that factor translates provider tokens
   into bytes, while this quarters a byte window into an anchor budget.
   Both happen to be 4 today but they are different concepts; retuning
   one must not silently re-size the other. *)
let anchor_budget_for_window ~capacity_bytes ~reserved_bytes =
  max 0 ((capacity_bytes - reserved_bytes) / 4)
;;

let utf8_safe_prefix s max_bytes =
  let len = String.length s in
  if max_bytes <= 0
  then ""
  else if len <= max_bytes
  then s
  else (
    let rec advance pos =
      if pos >= max_bytes
      then pos
      else (
        let d = String.get_utf_8_uchar s pos in
        let next = pos + Uchar.utf_decode_length d in
        if next > max_bytes then pos else advance next)
    in
    String.sub s 0 (advance 0))
;;

let truncate_intent_to_budget s budget =
  if String.length s <= budget
  then s
  else if budget <= 3
  then utf8_safe_prefix s budget
  else utf8_safe_prefix s (budget - 3) ^ "..."
;;

(* Rank sections by the stand-alone size of each row, including its own
   "[atom:" + "] " + "\n". Any surviving row can become its group's first.
   [fits] measures the actual grouped message for every proposed cut. *)
let observation_line_overhead = 9

(* The turn an observation belongs to. Atoms written before turn ids were
   stamped are grouped by their leading position. *)
type turn_group =
  | Leading_group of int
  | Turn_group of Ids.Turn_id.t

let turn_group_of_name : Keeper_compaction_atom.name -> turn_group = function
  | Leading position -> Leading_group position
  | In_turn { turn; ordinal = _ } -> Turn_group turn
;;

let equal_turn_group left right =
  match left, right with
  | Leading_group a, Leading_group b -> Int.equal a b
  | Turn_group a, Turn_group b -> Ids.Turn_id.equal a b
  | Leading_group _, Turn_group _ | Turn_group _, Leading_group _ -> false
;;

(* [runs.(i)] numbers, oldest first, the run of consecutive observations of
   one turn that observation [i] belongs to. A fold whose front is only a
   lower bound appends turns the anchor already holds; each such copy is a
   newer run, so the stale copy leaves before the turns after it. *)
let turn_runs (observations : (Keeper_compaction_observation.t * Keeper_compaction_atom.name) list) =
  let runs = Array.make (List.length observations) 0 in
  let _, count =
    List.fold_left
      (fun (previous, count) (index, group) ->
         let count =
           match previous with
           | Some last when equal_turn_group last group -> count
           | Some _ | None -> count + 1
         in
         runs.(index) <- count - 1;
         Some group, count)
      (None, 0)
      (List.mapi (fun index (_, name) -> index, turn_group_of_name name) observations)
  in
  runs, count
;;

(* Within one turn, the oldest entries of the heaviest observation section go
   first, so a long assistant quotation does not evict the turn's tool
   receipts before it is trimmed. *)
let roll_off_sections ~fits (anchor : compaction_anchor) =
  let requests = Queue.create (), ref 0 in
  let results = Queue.create (), ref 0 in
  let statements = Queue.create (), ref 0 in
  let weights =
    Array.of_list
      (List.mapi
         (fun index (observation, name) ->
            let queue, bytes =
              match observation with
              | Keeper_compaction_observation.Tool_requested _ -> requests
              | Tool_result_recorded _ -> results
              | Assistant_said _ -> statements
            in
            let weight =
              String.length (Keeper_compaction_observation.render observation)
              + String.length (Keeper_compaction_atom.name_to_string name)
              + observation_line_overhead
            in
            Queue.add index queue;
            bytes := !bytes + weight;
            weight)
         anchor.observations)
  in
  let count = Array.length weights in
  let rank = Array.make count 0 in
  for step = 1 to count do
    let heavier ((_, a) as left) ((_, b) as right) = if !a >= !b then left else right in
    let queue, bytes = heavier statements (heavier results requests) in
    let index = Queue.take queue in
    rank.(index) <- step;
    bytes := !bytes - weights.(index)
  done;
  let after drop =
    { anchor with observations = List.filteri (fun i _ -> rank.(i) > drop) anchor.observations }
  in
  let rec first_fit lo hi =
    if lo = hi then after lo
    else
      let mid = lo + (hi - lo) / 2 in
      if fits (after mid) then first_fit lo mid else first_fit (mid + 1) hi
  in
  first_fit 0 count
;;

let bound_anchor_to_budget ~measure_message_bytes ~max_anchor_bytes (anchor : compaction_anchor) =
  let fits a = measure_message_bytes (anchor_to_message a) <= max 0 max_anchor_bytes in
  if fits anchor then anchor
  else
    let rolled = { anchor with archived_epochs_through = Some anchor.epoch_id } in
    (* The oldest turn leaves whole: its tool requests, tool results and what
       the Keeper said go together, so no tool line outlives the statements of
       its turn. Only the newest turn, alone over the budget, is trimmed by
       section. *)
    let run, run_count = turn_runs rolled.observations in
    let without_oldest runs =
      { rolled with observations = List.filteri (fun i _ -> run.(i) >= runs) rolled.observations }
    in
    let rec first_fit lo hi =
      if lo >= hi then lo
      else
        let mid = lo + (hi - lo) / 2 in
        if fits (without_oldest mid) then first_fit lo mid else first_fit (mid + 1) hi
    in
    let kept = without_oldest (first_fit 0 (max 0 (run_count - 1))) in
    let candidate = if fits kept then kept else roll_off_sections ~fits kept in
    if fits candidate then candidate
    else
      let with_intent bytes =
        { candidate with active_intent = truncate_intent_to_budget candidate.active_intent bytes }
      in
      let rec fit_intent lo hi =
        if lo = hi then with_intent lo
        else
          let mid = lo + (hi - lo + 1) / 2 in
          if fits (with_intent mid) then fit_intent mid hi else fit_intent lo (mid - 1)
      in
      fit_intent 0 (String.length candidate.active_intent)
;;

(* --- Secret redaction at the compaction storage boundary --- *)

let default_redact_for_keepers_dir ~keepers_dir ~keeper_id =
  match Common.base_path_of_masc_subdir keepers_dir with
  | Some base_path ->
    Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper_id
  | None -> Keeper_secret_redaction.empty
;;

let resolve_redact ?redact ~keepers_dir ~keeper_id () =
  match redact with
  | Some r -> Keeper_secret_redaction.copy_for_current_domain r
  | None -> default_redact_for_keepers_dir ~keepers_dir ~keeper_id
;;

let rec redact_content_block redact (block : Agent_core.Types.content_block) =
  match block with
  | Agent_core.Types.Text s ->
    Agent_core.Types.Text (Keeper_secret_redaction.redact_text redact s)
  | Thinking t ->
    Thinking { t with content = Keeper_secret_redaction.redact_text redact t.content }
  | RedactedThinking s ->
    RedactedThinking (Keeper_secret_redaction.redact_text redact s)
  | ToolUse tu ->
    ToolUse { tu with input = Keeper_secret_redaction.redact_json redact tu.input }
  | ToolResult tr ->
    ToolResult
      { tr with
        content = Keeper_secret_redaction.redact_text redact tr.content
      ; json = Option.map (Keeper_secret_redaction.redact_json redact) tr.json
      ; content_blocks = Option.map (List.map (redact_content_block redact)) tr.content_blocks
      }
  | (ToolReference _ | ReasoningDetails _ | Image _ | Document _ | Audio _) as unchanged ->
    unchanged
;;

let redact_message redact (msg : Agent_core.Types.message) =
  { msg with content = List.map (redact_content_block redact) msg.content }
;;

let redact_anchor redact (a : compaction_anchor) =
  let redact = Keeper_secret_redaction.redact_text redact in
  { a with
    active_intent = redact a.active_intent
  ; observations =
      List.map
        (fun (obs, name) -> Keeper_compaction_observation.redact redact obs, name)
        a.observations
  }
;;

(* --- Per-Keeper SQLite WAL store --- *)

let db_suffix = ".compaction.db"

let db_path ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ db_suffix)
;;

let sqlite_err db operation rc =
  Sqlite_error
    { operation
    ; detail = Printf.sprintf "%s: %s" (Sqlite3.Rc.to_string rc) (Sqlite3.errmsg db)
    }
;;

let exec_sql db operation sql =
  match Sqlite3.exec db sql with
  | rc when Sqlite3.Rc.is_success rc -> Ok ()
  | rc -> Error (sqlite_err db operation rc)
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Error (Sqlite_error { operation; detail })
;;

let with_stmt db operation sql f =
  match Sqlite3.prepare db sql with
  | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
    Error (Sqlite_error { operation; detail })
  | stmt ->
    Fun.protect
      ~finally:(fun () ->
        try ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t) with
        | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
      (fun () ->
         try f stmt with
         | Sqlite3.Error detail | Sqlite3.SqliteError detail ->
           Error (Sqlite_error { operation; detail }))
;;

let bind_values db operation stmt values =
  let rec loop idx = function
    | [] -> Ok ()
    | v :: rest ->
      let rc = Sqlite3.bind stmt idx v in
      if Sqlite3.Rc.is_success rc then loop (idx + 1) rest
      else Error (sqlite_err db operation rc)
  in
  loop 1 values
;;

let table_exists db table_name =
  with_stmt db "check_table"
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1 LIMIT 1"
    (fun stmt ->
       let* () = bind_values db "bind_table_name" stmt [ Sqlite3.Data.TEXT table_name ] in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then Ok true
       else if rc = Sqlite3.Rc.DONE
       then Ok false
       else Error (sqlite_err db "check_table" rc))
;;

let read_user_version db =
  with_stmt db "read_user_version" "PRAGMA user_version" (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW
    then Ok (Sqlite3.column_int64 stmt 0)
    else Error (sqlite_err db "read_user_version" rc))
;;

let read_auto_vacuum db =
  with_stmt db "read_auto_vacuum" "PRAGMA auto_vacuum" (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW
    then Ok (Sqlite3.column_int64 stmt 0)
    else Error (sqlite_err db "read_auto_vacuum" rc))
;;

(* [`Absent] when the file holds no compaction tables yet. *)
let schema_state db ~path =
  let* present = table_exists db "compaction_epochs" in
  if not present
  then Ok `Absent
  else
    let* found = read_user_version db in
    if Int64.equal found schema_version
    then Ok `Current
    else Error (Schema_not_current { path; found })
;;

let create_schema_in_tx db ~path =
  let* state = schema_state db ~path in
  match state with
  | `Current -> Ok ()
  | `Absent ->
    let* () =
      exec_sql
        db
        "create_epochs"
        "CREATE TABLE compaction_epochs (\
         epoch_id INTEGER PRIMARY KEY, \
         frame TEXT NOT NULL CHECK (frame IN ('message_history', 'canonical_turns')), \
         anchor_json TEXT NOT NULL, \
         trigger_json TEXT NOT NULL, \
         previous_epoch_id INTEGER)"
    in
    (* Each tool-list build reads the latest epoch of each frame; without the
       index, a frame with no epoch scans every epoch. *)
    let* () =
      exec_sql
        db
        "create_epochs_by_frame"
        "CREATE INDEX compaction_epochs_by_frame ON compaction_epochs (frame, epoch_id)"
    in
    let* () =
      exec_sql
        db
        "create_archived_atoms"
        "CREATE TABLE archived_atoms (\
         epoch_id INTEGER NOT NULL, \
         sequence_ord INTEGER NOT NULL, \
         atom_json TEXT NOT NULL, \
         messages_json TEXT NOT NULL, \
         PRIMARY KEY (epoch_id, sequence_ord), \
         FOREIGN KEY(epoch_id) REFERENCES compaction_epochs(epoch_id))"
    in
    exec_sql
      db
      "set_user_version"
      (Printf.sprintf "PRAGMA user_version=%Ld;" schema_version)
;;

(* The writer creates this file with this journal and readers open it with it. *)
let sqlite_journal = Sqlite_file.Wal

let init_schema db ~path =
  let* () = exec_sql db "pragma_busy" "PRAGMA busy_timeout=5000;" in
  let* () = exec_sql db "pragma_fk" "PRAGMA foreign_keys=ON;" in
  let* () = exec_sql db "pragma_sync" "PRAGMA synchronous=NORMAL;" in
  let* state = schema_state db ~path in
  match state with
  | `Current -> Ok ()
  | `Absent ->
    (* auto_vacuum must be set before the first table is created so SQLite
       persists INCREMENTAL (2) in the header, and journal_mode cannot change
       inside a transaction. The tables and the version are written under one
       write lock, so a second process never reads the tables at version 0. *)
    let* () = exec_sql db "pragma_auto_vacuum" "PRAGMA auto_vacuum=INCREMENTAL;" in
    let* () =
      Sqlite_file.set_journal db sqlite_journal
      |> Result.map_error (fun error ->
        Sqlite_error
          { operation = "pragma_wal"; detail = Sqlite_file.journal_error_to_string error })
    in
    let* () = exec_sql db "begin_schema_tx" "BEGIN IMMEDIATE;" in
    let rollback () =
      ignore (exec_sql db "rollback_schema_tx" "ROLLBACK;" : (unit, store_error) result)
    in
    (match create_schema_in_tx db ~path with
     | Ok () -> exec_sql db "commit_schema_tx" "COMMIT;"
     | Error _ as err ->
       rollback ();
       err
     | exception exn ->
       rollback ();
       raise exn)
;;

let sqlite_companions_absent path =
  let rec check = function
    | [] -> Ok true
    | suffix :: rest ->
      (match Unix.lstat (path ^ suffix) with
       | _ -> Ok false
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check rest
       | exception Unix.Unix_error (code, fn, arg) ->
         Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
  in
  check
    [ Common.sqlite_journal_suffix
    ; Common.sqlite_wal_suffix
    ; Common.sqlite_shm_suffix
    ]
;;

let ensure_dir_result dir =
  try
    Fs_compat.mkdir_p dir;
    Ok ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error (Sqlite_error { operation = "mkdir_p"; detail })
  | Unix.Unix_error (code, fn, arg) ->
    Error
      (Sqlite_error
         { operation = "mkdir_p"
         ; detail = Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
         })
;;

let existing_db_present path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (code, fn, arg) ->
    Error
      (Sqlite_error
         { operation = "lstat"
         ; detail = Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
         })
  | { Unix.st_size = 0; _ } ->
    (match sqlite_companions_absent path with
     | Ok true -> Ok false
     | Ok false ->
       Error
         (Sqlite_error
            { operation = "db_open"
            ; detail = "empty compaction database with present sqlite companions"
            })
     | Error detail -> Error (Sqlite_error { operation = "lstat_companion"; detail }))
  | _ -> Ok true
;;

(* [f] runs against a store at {!schema_version}. A read of a file with no
   compaction tables is [Ok None], like a missing file.
   A read opens through Sqlite_file.open_reader with the
   journal the writer sets (#36195). *)
let with_db ~create ~keepers_dir ~keeper_id f =
  let path = db_path ~keepers_dir ~keeper_id in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let should_open =
      if create
      then
        let* () = ensure_dir_result keepers_dir in
        Ok true
      else existing_db_present path
    in
    let* open_now = should_open in
    if not open_now
    then Ok None
    else (
      let* () =
        if create
        then (
          match
            Unix.openfile
              path
              [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC ]
              0o600
          with
          | fd ->
            Unix.close fd;
            Ok ()
          | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ()
          | exception Unix.Unix_error (code, fn, arg) ->
            Error
              (Sqlite_error
                 { operation = "precreate_db"
                 ; detail = Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)
                 }))
        else Ok ()
      in
      match
        if create
        then (
          try Ok (Sqlite3.db_open ~mode:`NO_CREATE path) with
          | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error detail)
        else Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path
      with
      | Error detail -> Error (Sqlite_error { operation = "db_open"; detail })
      | Ok db ->
        Fun.protect
          ~finally:(fun () ->
            try ignore (Sqlite3.db_close db : bool) with
            | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
          (fun () ->
             if create
             then
               let* () = init_schema db ~path in
               f db
             else
               let* state = schema_state db ~path in
               match state with
               | `Absent -> Ok None
               | `Current -> f db)))
;;

let decode_anchor_string ~context raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error detail -> Error (Corrupt_record { context; detail })
  | json ->
    anchor_of_json json
    |> Result.map_error (fun detail -> Corrupt_record { context; detail })
;;

let encode_messages (msgs : Agent_core.Types.message list) =
  Yojson.Safe.to_string (`List (List.map Agent_core.Checkpoint.message_to_json msgs))
;;

let decode_cause_string ~context raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error detail -> Error (Corrupt_record { context; detail })
  | json ->
    epoch_cause_of_json json
    |> Result.map_error (fun detail -> Corrupt_record { context; detail })
;;

type latest_epoch =
  { last : compaction_anchor
  ; cause : epoch_cause
  ; stored_bytes : int
  }

let select_latest_epoch db ~operation =
  with_stmt
    db
    operation
    "SELECT anchor_json, trigger_json FROM compaction_epochs ORDER BY epoch_id DESC LIMIT 1"
    (fun stmt ->
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then (
         let raw = Sqlite3.column_text stmt 0 in
         let* last = decode_anchor_string ~context:operation raw in
         let* cause = decode_cause_string ~context:operation (Sqlite3.column_text stmt 1) in
         Ok (Some { last; cause; stored_bytes = String.length raw }))
       else if rc = Sqlite3.Rc.DONE
       then Ok None
       else Error (sqlite_err db operation rc))
;;

(* The epoch that holds the running conversation's summary. *)
let summary_epoch = function
  | None | Some { cause = History_cleared; last = _; stored_bytes = _ } -> None
  | Some { cause = Evicted (_ : compaction_trigger); last = _; stored_bytes = _ } as epoch ->
    epoch
;;

let summary_of latest = Option.map (fun epoch -> epoch.last) (summary_epoch latest)

let last_epoch_id = function
  | None -> 0
  | Some { last; cause = _; stored_bytes = _ } -> last.epoch_id
;;

let latest_anchor ~keepers_dir ~keeper_id =
  with_db ~create:false ~keepers_dir ~keeper_id (fun db ->
    Result.map summary_of (select_latest_epoch db ~operation:"latest_anchor"))
;;

type stats =
  { present : bool
  ; epoch_count : int
  ; latest_anchor : compaction_anchor option
  ; archived_atom_count : int
  ; anchor_bytes : int
  }

let query_count db ~op ~sql =
  with_stmt db op sql (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW
    then Ok (Int64.to_int (Sqlite3.column_int64 stmt 0))
    else if rc = Sqlite3.Rc.DONE
    then Ok 0
    else Error (sqlite_err db op rc))
;;

let inspect_stats ~keepers_dir ~keeper_id =
  let* res =
    with_db ~create:false ~keepers_dir ~keeper_id (fun db ->
      let* epoch_count =
        query_count db ~op:"count_compaction_epochs" ~sql:"SELECT COUNT(*) FROM compaction_epochs"
      in
      let* archived_atom_count =
        query_count db ~op:"count_archived_atoms" ~sql:"SELECT COUNT(*) FROM archived_atoms"
      in
      let* latest = select_latest_epoch db ~operation:"inspect_stats" in
      Ok
        (Some
           { present = true
           ; epoch_count
           ; latest_anchor = summary_of latest
           ; archived_atom_count
           ; anchor_bytes =
               Option.fold ~none:0 ~some:(fun epoch -> epoch.stored_bytes) (summary_epoch latest)
           }))
  in
  match res with
  | Some s -> Ok s
  | None ->
    Ok
      { present = false
      ; epoch_count = 0
      ; latest_anchor = None
      ; archived_atom_count = 0
      ; anchor_bytes = 0
      }
;;

let maintain ~keepers_dir ~keeper_id ?(vacuum_pages = 64) () =
  if vacuum_pages <= 0
  then
    Error
      (Sqlite_error
         { operation = "maintain"
         ; detail = Printf.sprintf "vacuum_pages must be positive (got %d)" vacuum_pages
         })
  else (
    let path = db_path ~keepers_dir ~keeper_id in
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let* open_now = existing_db_present path in
      if not open_now
      then Ok ()
      else (
        match Sqlite3.db_open ~mode:`NO_CREATE path with
        | exception (Sqlite3.Error detail | Sqlite3.SqliteError detail) ->
          Error (Sqlite_error { operation = "db_open"; detail })
        | db ->
          Fun.protect
            ~finally:(fun () ->
              try ignore (Sqlite3.db_close db : bool) with
              | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
            (fun () ->
               let* () = exec_sql db "pragma_busy" "PRAGMA busy_timeout=5000;" in
               let* () = exec_sql db "pragma_sync" "PRAGMA synchronous=NORMAL;" in
               let* state = schema_state db ~path in
               match state with
               | `Absent -> Ok ()
               | `Current ->
                 let* () = exec_sql db "pragma_optimize" "PRAGMA optimize;" in
                 let* auto_vacuum = read_auto_vacuum db in
                 let* () =
                   if Int64.equal auto_vacuum 2L
                   then
                     exec_sql
                       db
                       "pragma_incremental_vacuum"
                       (Printf.sprintf "PRAGMA incremental_vacuum(%d);" vacuum_pages)
                   else Ok ()
                 in
                 exec_sql db "pragma_wal_checkpoint" "PRAGMA wal_checkpoint(PASSIVE);"))))
;;

(* Stream-extract ONLY live blob/media references (plus any malformed refs so
   sweep fails closed) from each SQLite JSON row and discard the full row AST
   immediately, avoiding O(entire-archive) RAM allocation. *)
let history_tool_payload_key fields =
  match List.assoc_opt "type" fields with
  | Some (`String "tool_use") -> Some "input"
  | Some (`String "tool_result") -> Some "tool_result_json"
  | _ -> None
;;

let rec extract_blob_refs_from_json ~history_media ~seen ~acc_rev (json : Yojson.Safe.t) =
  match json with
  | `String text ->
    let keep_text (ref_ : Tool_output.artifact_ref) =
      let key = "s:" ^ ref_.sha256 ^ ":" ^ ref_.mime ^ ":" ^ text in
      if not (Hashtbl.mem seen key)
      then (
        Hashtbl.add seen key ();
        acc_rev := `String text :: !acc_rev)
    in
    (* Preserve invalid markers so Tool_blob_maintenance still fails closed. *)
    let keep_invalid () = acc_rev := `String text :: !acc_rev in
    (match Tool_output.decode_structured_reference text with
     | Tool_output.Structured_handle ref_ -> keep_text ref_
     | Tool_output.Invalid_structured_handle _
     | Tool_output.Invalid_result_envelope_manifest _ -> keep_invalid ()
     | Tool_output.Result_envelope_manifest ref_ ->
       (* A result that went to a model inline is archived as its envelope
          text. The sweep needs the manifest it names, not the text. *)
       let key = "a:" ^ ref_.sha256 ^ ":" ^ ref_.mime in
       if not (Hashtbl.mem seen key)
       then (
         Hashtbl.add seen key ();
         acc_rev := Tool_output.normalized_artifact_ref_to_json ref_ :: !acc_rev)
     | Tool_output.No_structured_reference ->
       (match Tool_output.decode_from_agent_core text with
        | Tool_output.Not_marker -> ()
        | Tool_output.Decoded ref_ -> keep_text ref_
        | Tool_output.Invalid_marker _ -> keep_invalid ()))
  | `Assoc fields ->
    (match Tool_output.normalized_artifact_ref_of_json json with
     | Tool_output.Decoded_normalized_artifact_ref ref_ ->
       let key = "a:" ^ ref_.sha256 ^ ":" ^ ref_.mime in
       if not (Hashtbl.mem seen key)
       then (
         Hashtbl.add seen key ();
         acc_rev := json :: !acc_rev)
     | Tool_output.Invalid_normalized_artifact_ref _ -> acc_rev := json :: !acc_rev
     | Tool_output.Not_normalized_artifact_ref ->
       let media_decoded =
         if history_media
         then Agent_core_base.History.stored_source_of_json json
         else Agent_core_base.History.Not_stored_source
       in
       (match media_decoded with
        | Agent_core_base.History.Decoded_stored_source { stored; media_type = _ } ->
          let key = "m:" ^ Agent_core_sha256.to_hex stored.sha256 in
          if not (Hashtbl.mem seen key)
          then (
            Hashtbl.add seen key ();
            acc_rev := json :: !acc_rev)
        | Agent_core_base.History.Invalid_stored_source _ -> acc_rev := json :: !acc_rev
        | Agent_core_base.History.Not_stored_source ->
          let skipped_media_key = if history_media then history_tool_payload_key fields else None in
          List.iter
            (fun (k, v) ->
               let child_media =
                 history_media
                 &&
                 match skipped_media_key with
                 | Some skip -> not (String.equal k skip)
                 | None -> true
               in
               extract_blob_refs_from_json ~history_media:child_media ~seen ~acc_rev v)
            fields))
  | `List items ->
    List.iter (extract_blob_refs_from_json ~history_media ~seen ~acc_rev) items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ -> ()
;;

let stream_blob_refs_from_column db ~operation ~sql ~seen ~acc_rev =
  with_stmt db operation sql (fun stmt ->
    let rec loop () =
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.ROW
      then (
        let raw = Sqlite3.column_text stmt 0 in
        match Yojson.Safe.from_string raw with
        | json ->
          extract_blob_refs_from_json ~history_media:true ~seen ~acc_rev json;
          loop ()
        | exception Yojson.Json_error detail ->
          Error (Corrupt_record { context = operation; detail }))
      else if rc = Sqlite3.Rc.DONE
      then Ok ()
      else Error (sqlite_err db operation rc)
    in
    loop ())
;;

let decode_live_blob_references_json path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
    | exception Unix.Unix_error (code, fn, arg) ->
      Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    | { Unix.st_size = 0; _ } ->
      (match sqlite_companions_absent path with
       | Ok true -> Ok None
       | Error reason -> Error reason
       | Ok false -> Error "empty compaction database with present sqlite companions")
    | _ ->
      (* Opens through Sqlite_file.open_reader (#36195). *)
      (match Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path with
       | Error detail ->
         Error (Printf.sprintf "compaction sqlite db_open failed: %s" detail)
       | Ok db ->
         Fun.protect
           ~finally:(fun () ->
             try ignore (Sqlite3.db_close db : bool) with
             | Sqlite3.Error _ | Sqlite3.SqliteError _ -> ())
           (fun () ->
              let res =
                let* () = exec_sql db "begin_read_tx" "BEGIN DEFERRED;" in
                let rollback () =
                  ignore (exec_sql db "rollback_read_tx" "ROLLBACK;" : (unit, store_error) result)
                in
                let work () =
                  let* state = schema_state db ~path in
                  match state with
                  | `Absent ->
                    let* () = exec_sql db "commit_read_tx" "COMMIT;" in
                    Ok None
                  | `Current ->
                    let seen = Hashtbl.create 32 in
                    let acc_rev = ref [] in
                    let* () =
                      stream_blob_refs_from_column
                        db
                        ~operation:"scan_epochs"
                        ~sql:"SELECT anchor_json FROM compaction_epochs ORDER BY epoch_id ASC"
                        ~seen
                        ~acc_rev
                    in
                    let* () =
                      stream_blob_refs_from_column
                        db
                        ~operation:"scan_archived_atoms"
                        ~sql:
                          "SELECT messages_json FROM archived_atoms \
                           ORDER BY epoch_id ASC, sequence_ord ASC"
                        ~seen
                        ~acc_rev
                    in
                    let* () = exec_sql db "commit_read_tx" "COMMIT;" in
                    (match List.rev !acc_rev with
                     | [] -> Ok None
                     | non_empty -> Ok (Some (`List non_empty)))
                in
                match work () with
                | Ok _ as ok -> ok
                | Error _ as err ->
                  rollback ();
                  err
                | exception exn ->
                  rollback ();
                  raise exn
              in
              Result.map_error store_error_to_string res)))
;;

let insert_epoch_and_atoms_in_tx db ~frame ~cause ~anchor ~(archived : archived_atom list) =
  let previous_epoch =
    if anchor.epoch_id > 1
    then Sqlite3.Data.INT (Int64.of_int (anchor.epoch_id - 1))
    else Sqlite3.Data.NULL
  in
  let* () =
    with_stmt
      db
      "insert_epoch"
      "INSERT INTO compaction_epochs \
       (epoch_id, frame, anchor_json, trigger_json, previous_epoch_id) \
       VALUES (?1, ?2, ?3, ?4, ?5)"
      (fun stmt ->
         let* () =
           bind_values
             db
             "bind_epoch"
             stmt
             [ Sqlite3.Data.INT (Int64.of_int anchor.epoch_id)
             ; Sqlite3.Data.TEXT (Keeper_compaction_atom.frame_to_string frame)
             ; Sqlite3.Data.TEXT (Yojson.Safe.to_string (anchor_to_json anchor))
             ; Sqlite3.Data.TEXT (Yojson.Safe.to_string (epoch_cause_to_json cause))
             ; previous_epoch
             ]
         in
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.DONE
         then Ok ()
         else Error (sqlite_err db "insert_epoch" rc))
  in
  with_stmt
    db
    "insert_archived_atom"
    "INSERT INTO archived_atoms (epoch_id, sequence_ord, atom_json, messages_json) \
     VALUES (?1, ?2, ?3, ?4)"
    (fun stmt ->
       let rec insert_all ord = function
         | [] -> Ok ()
         | (atom : archived_atom) :: rest ->
           let* () =
             bind_values
               db
               "bind_archived_atom"
               stmt
               [ Sqlite3.Data.INT (Int64.of_int anchor.epoch_id)
               ; Sqlite3.Data.INT (Int64.of_int ord)
               ; Sqlite3.Data.TEXT
                   (Yojson.Safe.to_string (Keeper_compaction_atom.name_to_json atom.name))
               ; Sqlite3.Data.TEXT (encode_messages atom.messages)
               ]
           in
           let rc = Sqlite3.step stmt in
           if rc = Sqlite3.Rc.DONE
           then (
             let rc = Sqlite3.reset stmt in
             if Sqlite3.Rc.is_success rc
             then insert_all (ord + 1) rest
             else Error (sqlite_err db "reset_archived_atom" rc))
           else Error (sqlite_err db "insert_archived_atom" rc)
       in
       insert_all 0 archived)
;;

let in_write_tx db work =
  let* () = exec_sql db "begin_tx" "BEGIN IMMEDIATE;" in
  let rollback () =
    ignore (exec_sql db "rollback_tx" "ROLLBACK;" : (unit, store_error) result)
  in
  match
    let* value = work () in
    let* () = exec_sql db "commit_tx" "COMMIT;" in
    Ok value
  with
  | Ok _ as ok -> ok
  | Error _ as err ->
    rollback ();
    err
  | exception exn ->
    rollback ();
    raise exn
;;

(* An epoch over each kind of list that covers nothing: the next list starts
   with none of its atoms archived, and the next summary folds onto none. The
   numbers go on, because the turn store compares them with its own. *)
let clear_summary_in_tx db =
  let* latest_epoch = select_latest_epoch db ~operation:"clear_summary" in
  match latest_epoch with
  | None | Some { cause = History_cleared; last = _; stored_bytes = _ } ->
    Ok (last_epoch_id latest_epoch)
  | Some { cause = Evicted (_ : compaction_trigger); last; stored_bytes = _ } ->
    let empty epoch_id frame =
      insert_epoch_and_atoms_in_tx
        db
        ~frame
        ~cause:History_cleared
        ~anchor:
          { epoch_id
          ; coverage = { Keeper_compaction_atom.through = None; beyond = [] }
          ; archived_epochs_through = None
          ; active_intent = ""
          ; observations = []
          }
        ~archived:[]
    in
    let* () = empty (last.epoch_id + 1) Keeper_compaction_atom.Message_history in
    let* () = empty (last.epoch_id + 2) Keeper_compaction_atom.Canonical_turns in
    Ok (last.epoch_id + 2)
;;

let clear_summary ~keepers_dir ~keeper_id =
  let* present = existing_db_present (db_path ~keepers_dir ~keeper_id) in
  if not present
  then Ok 0
  else
    with_db ~create:true ~keepers_dir ~keeper_id (fun db ->
      Result.map Option.some (in_write_tx db (fun () -> clear_summary_in_tx db)))
    |> Result.map (Option.value ~default:0)
;;

let default_anchor_message_bytes (msg : Agent_core.Types.message) =
  List.fold_left
    (fun acc -> function
      | Agent_core.Types.Text s -> acc + String.length s
      | Thinking { content; _ } -> acc + String.length content
      | RedactedThinking s -> acc + String.length s
      | ToolResult { content; _ } -> acc + String.length content
      | ToolUse { name; input; _ } ->
        acc + String.length name + String.length (Yojson.Safe.to_string input)
      | ToolReference { tool_name; _ } -> acc + String.length tool_name
      | ReasoningDetails _ | Image _ | Document _ | Audio _ -> acc)
    0
    msg.content
;;

let prefix_eviction_of_window ~offered ~windowed =
  let drop_preamble =
    List.filter (fun msg -> not (Runtime_model_input_tail_window.is_synthetic_preamble msg))
  in
  let offered = drop_preamble offered in
  let _, offered_atoms = Runtime_model_input_tail_window.annotate offered in
  let _, kept_atoms = Runtime_model_input_tail_window.annotate (drop_preamble windowed) in
  offered, Int.max 0 (offered_atoms - kept_atoms)
;;

let effective_anchor_budget ?max_anchor_bytes trigger =
  (* The configured ceiling bounds every anchor; a window the trigger names
     lowers it to a quarter of that window. Provider token limits become
     bytes via [compaction_bytes_of_tokens] first. *)
  match max_anchor_bytes with
  | Some n -> max 0 n
  | None ->
    let ceiling = Env_config_keeper.KeeperTurn.compaction_anchor_max_bytes () in
    (match trigger with
     | Explicit_hard_limit { capacity_bytes; _ } ->
       Int.min ceiling (anchor_budget_for_window ~capacity_bytes ~reserved_bytes:0)
     | Provider_context_overflow { provider_limit_tokens = Some tok }
     | Provider_counted_window { limit_tokens = tok; used_tokens = _ } ->
       let capacity_bytes = compaction_bytes_of_tokens tok in
       Int.min ceiling (anchor_budget_for_window ~capacity_bytes ~reserved_bytes:0)
     | Provider_context_overflow { provider_limit_tokens = None } -> ceiling)
;;

let decode_archived_messages ~context raw =
  let corrupt detail = Error (Corrupt_record { context; detail }) in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error detail -> corrupt detail
  | `List items ->
    List.fold_right
      (fun item acc ->
         let* messages = acc in
         match Agent_core.Checkpoint.message_of_json item with
         | Ok message -> Ok (message :: messages)
         | Error error -> corrupt (Agent_core.Error.to_string error))
      items
      (Ok [])
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    corrupt "archived atom messages must be a JSON list"
;;

(* The newest person request the archive holds of the running conversation, in
   commit order: the newest epoch first and, inside it, the last atom and its
   last message. That is the order the summary carries itself on in
   ([select_latest_epoch]), across both kinds of list. The scan stops at the
   first one it finds, or at a clear. *)
let latest_archived_person_request db =
  let operation = "latest_archived_person_request" in
  with_stmt
    db
    operation
    "SELECT epoch.trigger_json, atom.messages_json \
     FROM compaction_epochs AS epoch \
     LEFT JOIN archived_atoms AS atom ON atom.epoch_id = epoch.epoch_id \
     ORDER BY epoch.epoch_id DESC, atom.sequence_ord DESC"
    (fun stmt ->
       let rec next () =
         let rc = Sqlite3.step stmt in
         if rc = Sqlite3.Rc.ROW
         then (
           let* cause = decode_cause_string ~context:operation (Sqlite3.column_text stmt 0) in
           match cause with
           | History_cleared -> Ok None
           | Evicted (_ : compaction_trigger) ->
             let* messages =
               decode_archived_messages ~context:operation (Sqlite3.column_text stmt 1)
             in
             (match List.find_map person_request_text (List.rev messages) with
              | Some _ as text -> Ok text
              | None -> next ()))
         else if rc = Sqlite3.Rc.DONE
         then Ok None
         else Error (sqlite_err db operation rc)
       in
       next ())
;;

(* The coverage of the latest epoch committed over [frame]. Names are counted
   inside one list, so a producer carries on only its own kind: coverage
   written over the other kind would claim atoms its list holds differently
   or never held. *)
let latest_coverage_in_frame db ~frame =
  let operation = "latest_coverage_in_frame" in
  with_stmt
    db
    operation
    "SELECT anchor_json FROM compaction_epochs WHERE frame = ?1 \
     ORDER BY epoch_id DESC LIMIT 1"
    (fun stmt ->
       let* () =
         bind_values
           db
           "bind_frame"
           stmt
           [ Sqlite3.Data.TEXT (Keeper_compaction_atom.frame_to_string frame) ]
       in
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then (
         let* anchor =
           decode_anchor_string ~context:operation (Sqlite3.column_text stmt 0)
         in
         Ok (Some anchor.coverage))
       else if rc = Sqlite3.Rc.DONE
       then Ok None
       else Error (sqlite_err db operation rc))
;;

let latest_coverages db =
  let* message_history =
    latest_coverage_in_frame db ~frame:Keeper_compaction_atom.Message_history
  in
  let* canonical_turns =
    latest_coverage_in_frame db ~frame:Keeper_compaction_atom.Canonical_turns
  in
  Ok { Keeper_compaction_atom.message_history; canonical_turns }
;;

(* Fold the atoms [eviction] drops onto the running conversation's summary,
   reading the store inside the caller's transaction: the next epoch's anchor
   and the atoms it archives, or [None] when no evicted atom is new. The
   latest epoch of either kind carries the summary on; only an epoch over this
   kind of list says which atoms are archived. *)
let fold_evicted_in_tx
      db
      ~effective_redact
      ~budget
      ~measure_message_bytes
      ~frame
      ~(atoms : Keeper_compaction_atom.atom array)
      ~eviction
  =
  let* latest_epoch = select_latest_epoch db ~operation:"latest_epoch_tx" in
  let previous = summary_of latest_epoch in
  let* latest = latest_coverages db in
  let* step =
    Keeper_compaction_atom.advance
      ~previous:(Keeper_compaction_atom.latest_over frame latest)
      atoms
      eviction
    |> Result.map_error (fun detail -> Invalid_eviction detail)
  in
  match step with
  | None -> Ok None
  | Some { coverage; fresh } ->
    (* An atom at or before the front either kind has reached is archived
       for this kind but stays out of the summary: the summary already
       passed its turn, and folding it again would put an older turn after
       newer ones. *)
    let front = Keeper_compaction_atom.front ~frame latest atoms in
    let summarized_end = Keeper_compaction_atom.front_index front in
    (* A front that is only a lower bound may lie before turns the summary
       holds. Their atoms join the observations again, but none at or before
       the last of them sets the active intent: its request is no newer than
       the summary's. *)
    let intent_floor =
      match front with
      | Keeper_compaction_atom.Front _ -> summarized_end
      | Keeper_compaction_atom.Front_at_least _ ->
        Int.max summarized_end (last_held_index ~previous ~latest atoms)
    in
    let archived =
      List.map
        (fun index ->
           let (atom : Keeper_compaction_atom.atom) = atoms.(index) in
           ( index
           , { name = atom.name
             ; messages = List.map (redact_message effective_redact) atom.messages
             } ))
        fresh
    in
    let unsummarized = List.filter (fun (index, _) -> index > summarized_end) archived in
    let intent_atoms =
      List.filter_map
        (fun (index, atom) -> if index > intent_floor then Some atom else None)
        unsummarized
    in
    (* The archive is read only when this batch holds no person request; its
       rows were written before this transaction. *)
    let* archived_intent =
      match newest_person_request intent_atoms with
      | Some _ -> Ok None
      | None -> latest_archived_person_request db
    in
    let anchor =
      fold_anchor
        ~epoch_id:(last_epoch_id latest_epoch + 1)
        ~previous
        ~coverage
        ~fresh:(List.map snd unsummarized)
        ~intent_atoms
        ~archived_intent
      |> redact_anchor effective_redact
      |> bound_anchor_to_budget ~measure_message_bytes ~max_anchor_bytes:budget
    in
    Ok (Some (anchor, List.map snd archived))
;;

let compact_evicted_messages
      ?redact
      ?max_anchor_bytes
      ?(measure_message_bytes = default_anchor_message_bytes)
      ?on_epoch_committed
      ~keepers_dir
      ~keeper_id
      ~trigger
      ~frame
      ~messages
      ~(eviction : Keeper_compaction_atom.eviction)
      ()
  =
  match eviction with
  | { prefix = 0; later = [] } -> Ok None
  | { prefix = _; later = _ } ->
    let atoms = Keeper_compaction_atom.atoms_of_messages messages in
    let budget = effective_anchor_budget ?max_anchor_bytes trigger in
    (* Read, fold, and commit in one [BEGIN IMMEDIATE] transaction so
       concurrent callers never fold onto a stale anchor. A cancelled pool
       submission joins an entered worker but can discard its return value.
       Record the committed anchor separately for the submitting domain. *)
    let module Publication = Keeper_memory_budget_laws.Publication in
    let publication = Atomic.make Publication.Not_written in
    let transact () =
      with_db ~create:true ~keepers_dir ~keeper_id (fun db ->
        let effective_redact = resolve_redact ?redact ~keepers_dir ~keeper_id () in
        let* committed =
          in_write_tx db (fun () ->
            let* folded =
              fold_evicted_in_tx
                db
                ~effective_redact
                ~budget
                ~measure_message_bytes
                ~frame
                ~atoms
                ~eviction
            in
            match folded with
            | None -> Ok None
            | Some (anchor, archived) ->
              let* () =
                insert_epoch_and_atoms_in_tx db ~frame ~cause:(Evicted trigger) ~anchor ~archived
              in
              Ok (Some anchor))
        in
        Option.iter (fun anchor -> Atomic.set publication (Publication.Saved anchor)) committed;
        Ok committed)
    in
    let notify () =
      let state, anchor = Publication.publish (Atomic.get publication) in
      Atomic.set publication state;
      let dispatch () =
        Option.iter (notify_epoch_committed ?on_epoch_committed ~keepers_dir ~keeper_id) anchor
      in
      match Fs_compat.execution_context () with
      | Eio_fiber when Eio.Fiber.is_cancelled () -> Eio.Cancel.protect dispatch
      | Eio_fiber | Non_eio -> dispatch ()
    in
    Keeper_memory_commit_notifications.with_cleanup transact notify
;;

(* What [commit_prepared_anchor] needs to fold again under the write lock,
   and the anchor the fold gave over the store as [prepare_evicted_anchor]
   read it. *)
type prepared_anchor =
  { anchor : compaction_anchor
  ; redact : Keeper_secret_redaction.t option
  ; max_anchor_bytes : int option
  ; measure_message_bytes : Agent_core.Types.message -> int
  ; keepers_dir : string
  ; keeper_id : string
  ; trigger : compaction_trigger
  ; frame : Keeper_compaction_atom.frame
  ; messages : Agent_core.Types.message list
  ; eviction : Keeper_compaction_atom.eviction
  }

let prepared_anchor (prepared : prepared_anchor) = prepared.anchor

let prepare_evicted_anchor
      ?redact
      ?max_anchor_bytes
      ?(measure_message_bytes = default_anchor_message_bytes)
      ~keepers_dir
      ~keeper_id
      ~trigger
      ~frame
      ~messages
      ~(eviction : Keeper_compaction_atom.eviction)
      ()
  =
  match eviction with
  | { prefix = 0; later = [] } -> Ok None
  | { prefix = _; later = _ } ->
    let atoms = Keeper_compaction_atom.atoms_of_messages messages in
    let budget = effective_anchor_budget ?max_anchor_bytes trigger in
    (* One read transaction, so every read sees the same committed state; it
       ends without writing. *)
    let* folded =
      with_db ~create:true ~keepers_dir ~keeper_id (fun db ->
        let effective_redact = resolve_redact ?redact ~keepers_dir ~keeper_id () in
        let* () = exec_sql db "begin_read_tx" "BEGIN;" in
        let end_read () = exec_sql db "end_read_tx" "ROLLBACK;" in
        match
          fold_evicted_in_tx
            db
            ~effective_redact
            ~budget
            ~measure_message_bytes
            ~frame
            ~atoms
            ~eviction
        with
        | exception exn ->
          ignore (end_read () : (unit, store_error) result);
          raise exn
        | folded ->
          let ended = end_read () in
          let* folded = folded in
          let* () = ended in
          Ok folded)
    in
    Ok
      (Option.map
         (fun (anchor, (_ : archived_atom list)) ->
            { anchor
            ; redact
            ; max_anchor_bytes
            ; measure_message_bytes
            ; keepers_dir
            ; keeper_id
            ; trigger
            ; frame
            ; messages
            ; eviction
            })
         folded)
;;

let commit_prepared_anchor ?on_epoch_committed (prepared : prepared_anchor) =
  compact_evicted_messages
    ?redact:prepared.redact
    ?max_anchor_bytes:prepared.max_anchor_bytes
    ~measure_message_bytes:prepared.measure_message_bytes
    ?on_epoch_committed
    ~keepers_dir:prepared.keepers_dir
    ~keeper_id:prepared.keeper_id
    ~trigger:prepared.trigger
    ~frame:prepared.frame
    ~messages:prepared.messages
    ~eviction:prepared.eviction
    ()
;;

let messages_after_front ~latest messages =
  (* Cut past the later of the last inline compaction anchor message and the
     furthest front the latest epochs cover, so a stale inline anchor from an
     earlier epoch never hides a newer persisted boundary. *)
  let _, inline_pos =
    List.fold_left
      (fun (position, last) msg ->
         ( position + 1
         , if Runtime_model_input_tail_window.is_compaction_anchor msg then position else last ))
      (0, -1)
      messages
  in
  let atoms = Keeper_compaction_atom.atoms_of_messages messages in
  (* A front that is only a lower bound cuts no later than it: the list keeps
     what the summary may already hold, and loses nothing. *)
  let covered =
    Keeper_compaction_atom.front_index
      (Keeper_compaction_atom.front ~frame:Keeper_compaction_atom.Message_history latest atoms)
  in
  let covered_pos = if covered < 0 then -1 else atoms.(covered).last_position in
  let cut_pos = Int.max inline_pos covered_pos in
  if cut_pos < 0
  then messages
  else List.filteri (fun pos _ -> pos > cut_pos) messages
;;

let live_history_after_latest_anchor ~keepers_dir ~keeper_id messages =
  (* The two reads run outside a transaction, so they may straddle a commit.
     Each still returns the boundary of a committed epoch, so the furthest of
     the two is a front some epoch covered. *)
  let* latest =
    with_db ~create:false ~keepers_dir ~keeper_id (fun db ->
      let* latest = latest_coverages db in
      Ok (Some latest))
  in
  match latest with
  | None | Some { Keeper_compaction_atom.message_history = None; canonical_turns = None } ->
    Ok messages
  | Some ({ Keeper_compaction_atom.message_history = Some _; canonical_turns = _ } as latest)
  | Some ({ Keeper_compaction_atom.message_history = None; canonical_turns = Some _ } as latest)
    ->
    Ok
      (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         messages_after_front ~latest messages))
;;
