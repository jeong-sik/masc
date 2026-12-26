module Turn_log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Scan = Private_jsonl_scan
module View = Keeper_tool_call_view
module String_map = Map.Make (String)

open Result.Syntax

type other_cause =
  | Keeper_answer
  | Workspace_message
  | Room_message
  | Ask_answer
  | Approval
  | Tool_result
  | Patchbay_event
  | Check_run
  | Bootstrap
  | Not_recorded
[@@deriving enumerate]

type cause =
  | Schedule of
      { schedule_id : string
      ; title : string option
      }
  | Task of { task_id : string }
  | Board_post of { post_id : string }
  | Other of
      { kind : other_cause
      ; from : string option
      }

type service_use =
  { provider_id : string
  ; label : string
  ; calls : int
  ; failed : int
  ; held : int
  }

type subject =
  { provider_id : string
  ; subject : Keeper_call_subject.t
  }

type position =
  { closed_at : float
  ; keeper_name : string
  ; opened : int
  }

let compare_position (a : position) (b : position) =
  match Float.compare b.closed_at a.closed_at with
  | 0 ->
    (match String.compare a.keeper_name b.keeper_name with
     | 0 -> Int.compare b.opened a.opened
     | by_name -> by_name)
  | by_time -> by_time
;;

type turn =
  { position : position
  ; turn_ref : Ids.Turn_ref.t
  ; opened_at : float
  ; calls_until : float
  ; outcome : Turn_log.outcome
  ; cause : cause
  ; services : service_use list
  ; subjects : subject list
  ; closing : (Keeper_turn_closing.t, string) result
  }

type unread =
  { keeper_name : string
  ; detail : string
  }

type newer =
  { newer : turn list
  ; start : position option
  ; all : bool
  ; newer_unread : unread list
  }

type page =
  { turns : turn list
  ; start : position option
  ; through : position option
  ; has_more : bool
  ; unread : unread list
  }

(* A record that could not be read. The reason can hold a path of this server,
   so it goes to the log, and a person is told which record it was. *)
let unreadable ?keeper_name record reason =
  Log.Keeper.warn ?keeper_name "connector turns: %s: %s" record reason;
  record ^ " could not be read"
;;

(* {1 What woke a turn} *)

let cause_of_stimulus : Turn_log.stimulus -> cause = function
  | Turn_log.Schedule { schedule; occurrence = _ } ->
    Schedule { schedule_id = schedule; title = None }
  | Turn_log.Completion_rejected { task; _ }
  | Turn_log.Completion_approved { task; _ }
  | Turn_log.Task_cancelled { task; _ } -> Task { task_id = task }
  | Turn_log.Board { post; _ }
  | Turn_log.Board_routing_pending { post; _ }
  | Turn_log.Board_attention { item = { post; _ }; _ } -> Board_post { post_id = post }
  | Turn_log.Delegate { keeper; _ } -> Other { kind = Keeper_answer; from = Some keeper }
  | Turn_log.Workspace_message { from; _ } -> Other { kind = Workspace_message; from = Some from }
  | Turn_log.Connector _ -> Other { kind = Room_message; from = None }
  | Turn_log.Ask _ -> Other { kind = Ask_answer; from = None }
  | Turn_log.Hitl _ -> Other { kind = Approval; from = None }
  | Turn_log.Tool_result _ | Turn_log.Composition _ | Turn_log.Fork _ ->
    Other { kind = Tool_result; from = None }
  | Turn_log.Patchbay_event _ -> Other { kind = Patchbay_event; from = None }
  | Turn_log.Check_run _ -> Other { kind = Check_run; from = None }
  | Turn_log.Bootstrap -> Other { kind = Bootstrap; from = None }
;;

(* The schedule goes before a held Task: a Keeper that keeps a Task for days
   wakes for its schedules all the while, and those turns are the schedule's. *)
let cause_of ~(task : Turn_log.task_evidence) stimuli =
  let causes = List.map cause_of_stimulus stimuli in
  let held =
    match task with
    | Turn_log.Task { task; goals = _ } -> Some (Task { task_id = Keeper_id.Task_id.to_string task })
    | Turn_log.No_task | Turn_log.Task_source_unavailable -> None
  in
  let schedule =
    List.find_opt (function Schedule _ -> true | Task _ | Board_post _ | Other _ -> false) causes
  in
  let judged =
    List.find_opt (function Task _ -> true | Schedule _ | Board_post _ | Other _ -> false) causes
  in
  let post =
    List.find_opt (function Board_post _ -> true | Schedule _ | Task _ | Other _ -> false) causes
  in
  match List.find_map Fun.id [ schedule; judged; held; post ], causes with
  | Some thread, _ -> thread
  | None, first :: _ -> first
  | None, [] -> Other { kind = Not_recorded; from = None }
;;

(* {1 Finished turns} *)

type finished =
  { at : position
  ; finished_ref : Ids.Turn_ref.t
  ; started_at : float
  ; ended : Turn_log.outcome
  ; woken_by : cause
  }

(* A [Closed] line read on the way back, until the [Opened] line it names. *)
type closed =
  { opened_line : int
  ; ended_at : float
  ; how : Turn_log.outcome
  }

let turn_log = "the turn log"

let log_unread ~keeper_name : Store.read_error -> string = function
  | Store.Read_failed { path = _; detail } -> unreadable ~keeper_name turn_log detail
  | (Store.Row_undecodable _ | Store.Log_start_missing | Store.Moved_while_reading) as error ->
    Store.read_error_to_string error
;;

(* The finished turns of one log, the last one first, and why the read ended
   before [f] or the log did. A log holds one open turn at a time, so a
   [Closed] line and the [Opened] line it names have no other turn between
   them. A line that does not decode ends the read: a skipped [Closed] would
   leave its turn out without a word. The turns after that line are kept. *)
let fold_finished ~path ~keeper_name ~init ~f =
  let line (closed, acc) (scanned : Store.scanned) =
    match scanned.line with
    | Error (Store.Not_json | Store.Malformed _) ->
      Scan.Stop
        (acc, Some (Printf.sprintf "%s line at byte %d does not decode" turn_log scanned.at))
    | Ok (Turn_log.Closed { turn; at; outcome; _ }) ->
      Scan.Continue (Some { opened_line = turn; ended_at = at; how = outcome }, acc)
    | Ok (Turn_log.Log_started _ | Turn_log.Reset _) -> Scan.Continue (closed, acc)
    | Ok (Turn_log.Opened { at; turn_ref; task; stimuli; _ }) ->
      (match closed with
       | Some { opened_line; ended_at; how } when Int.equal opened_line scanned.at ->
         let finished =
           { at = { closed_at = ended_at; keeper_name; opened = scanned.at }
           ; finished_ref = turn_ref
           ; started_at = at
           ; ended = how
           ; woken_by = cause_of ~task stimuli
           }
         in
         (match f acc finished with
          | Scan.Continue acc -> Scan.Continue (None, acc)
          | Scan.Stop acc -> Scan.Stop (acc, None))
       | Some _ | None -> Scan.Continue (None, acc))
  in
  match Store.read_for_scan path with
  | Error error -> init, Some (log_unread ~keeper_name error)
  | Ok None -> init, None
  | Ok (Some log) ->
    (match Store.scan_back log ~init:(None, init) ~f:line with
     | Ok (Scan.Reached_end (_, acc)) -> acc, None
     | Ok (Scan.Stopped ended) -> ended
     | Error (Scan.Read_failed { path = _; detail }) ->
       init, Some (unreadable ~keeper_name turn_log detail)
     | Error Scan.Moved -> init, Some (turn_log ^ ": " ^ Scan.error_to_string Scan.Moved))
;;

let compare_finished a b = compare_position a.at b.at

let turn_log_path ~config ~keeper_name =
  Store.path_for_keepers_dir
    ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper_name
;;

let clock_reversed (turn : finished) = turn.at.closed_at < turn.started_at

(* The ledger and the closing line can share a timestamp. A clock adjustment
   can put the closing line before the opening line. *)
let calls_until (turn : finished) =
  Float.succ (Float.max turn.started_at turn.at.closed_at)
;;

let turns_looked_at = 400
let candidates_per_log = turns_looked_at + 1

(* Only the log's newest window is shared. What a page reads of a file is kept
   by the version of the file alone: a reader's cursor, the ledger boundary,
   which services are attached, permissions and redacted text never are. *)
let recent_turns : (finished list * finished option) File_version_cache.Strict.t =
  File_version_cache.Strict.create ()
;;

(* One log's part of a page. *)
type window =
  { log_keeper : string
  ; candidates : finished list
  ; beyond : (finished option, string) result
        (* The finished turn after the candidates, or why the read ended. *)
  }

let before_cursor ~after (turn : finished) =
  Option.exists (fun cursor -> compare_position turn.at cursor <= 0) after
;;

(* File order need not be timestamp order. An idle turn after a clock
   adjustment can precede the ledger's oldest call while the preceding turn has
   retained calls. For the same reason another Keeper's oldest candidate is not
   a stopping point in this log. Bound the scan before merging by time. *)
let candidates_of ~path ~log_keeper ~after =
  let visit ((count, own, _) as state) turn =
    if count = candidates_per_log
    then Scan.Stop (count, own, Some turn)
    else if before_cursor ~after turn
    then Scan.Continue state
    else Scan.Continue (count + 1, turn :: own, None)
  in
  let (_, own, next), problem =
    fold_finished ~path ~keeper_name:log_keeper ~init:(0, [], None) ~f:visit
  in
  let own = List.sort compare_finished own in
  match problem with
  | Some detail -> Error (own, detail)
  | None -> Ok (own, next)
;;

let window_of_read log_keeper = function
  | Error (candidates, detail) -> { log_keeper; candidates; beyond = Error detail }
  | Ok (candidates, next) -> { log_keeper; candidates; beyond = Ok next }
;;

(* The last turns of a log, from memory while the log stays the same. *)
let newest_window ~config log_keeper =
  let path = turn_log_path ~config ~keeper_name:log_keeper in
  File_version_cache.Strict.load_lstat_regular recent_turns path ~decode:(fun () ->
    candidates_of ~path ~log_keeper ~after:None)
  |> window_of_read log_keeper
;;

let merged windows =
  List.fold_left
    (fun held window ->
      List.take candidates_per_log (List.merge compare_finished held window.candidates))
    [] windows
;;

(* The candidates a page starts from. A later page finds most of its turns
   among the last ones of each log too. Only a log whose turn after those may
   still belong on the page is read again from the file, past the cursor. *)
let windows_of ~config ~after keepers =
  let windows = List.map (newest_window ~config) keepers in
  match after with
  | None -> windows
  | Some _ ->
    let past window =
      { window with
        candidates = List.filter (fun turn -> not (before_cursor ~after turn)) window.candidates
      }
    in
    let windows = List.map past windows in
    let lookahead = List.nth_opt (merged windows) turns_looked_at in
    let short window =
      match window.beyond with
      | Error _ | Ok None -> false
      | Ok (Some next) ->
        Option.for_all (fun lookahead -> compare_finished next lookahead < 0) lookahead
    in
    let read_on window =
      let path = turn_log_path ~config ~keeper_name:window.log_keeper in
      window_of_read window.log_keeper
        (candidates_of ~path ~log_keeper:window.log_keeper ~after)
    in
    List.map (fun window -> if short window then read_on window else window) windows
;;

(* Rank the bounded candidates across Keepers by closing time. The ledger drops
   its oldest days, and the turn log does not: what a turn from entirely before
   [since], the oldest call it holds, used is no longer known. *)
let newest_finished ~after ~since windows =
  let retained turn = calls_until turn > since in
  List.fold_left
    (fun (held, boundaries, unread) { log_keeper; candidates; beyond } ->
      let own = List.filter retained candidates in
      let held = List.take candidates_per_log (List.merge compare_finished held own) in
      match beyond with
      | Ok (Some turn) when retained turn && not (before_cursor ~after turn) ->
        held, turn.at :: boundaries, unread
      | Ok (Some _ | None) -> held, boundaries, unread
      | Error detail -> held, boundaries, { keeper_name = log_keeper; detail } :: unread)
    ([], [], [])
    windows
;;

(* {1 What a turn used} *)

type service =
  { id : string
  ; name : string
  ; works_on : Keeper_call_subject.declared list
  }

(* A Keeper's connected tools by the name its turns call them, and why a
   service's could not be listed. *)
type connected =
  { tools : service String_map.t
  ; problems : string list
  }

(* The names a written catalog gives its tools. The rest of it is the schemas
   of the tools: the 180 catalogs of 25 Keepers held 12.7 MB on 2026-12-23, and
   every page read all of them for these names. *)
let catalog_tools : string list option File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:1024 ()
;;

let tool_names ~base_path ~keeper_name ~provider_id ~account =
  File_version_cache.Strict.load_lstat_regular catalog_tools
    (Keeper_identity_tools.catalog_path ~base_path ~keeper_name ~provider_id ~account)
    ~decode:(fun () ->
      Keeper_identity_tools.load ~base_path ~keeper_name ~provider_id ~account
      |> Result.map
           (Option.map (fun (catalog : Keeper_identity_tools.catalog) ->
              List.map (fun (tool : Mcp_client.tool) -> tool.name) catalog.tools)))
;;

let connected_to ~base_path ~keeper_name provider_ids =
  let of_account connected (provider : Keeper_oauth_provider.t) account =
    match tool_names ~base_path ~keeper_name ~provider_id:provider.id ~account with
    | Error problem ->
      { connected with
        problems =
          unreadable ~keeper_name
            (Printf.sprintf "the %s catalog of %s" provider.id
               (Keeper_oauth_account.to_string account))
            problem
          :: connected.problems
      }
    | Ok None -> connected
    | Ok (Some names) ->
      let service = { id = provider.id; name = provider.label; works_on = provider.works_on } in
      { connected with
        tools =
          List.fold_left
            (fun tools remote_name ->
              String_map.add
                (Keeper_identity_tools.model_tool_name ~provider ~remote_name)
                service tools)
            connected.tools names
      }
  in
  List.fold_left
    (fun connected provider_id ->
      match Keeper_oauth_declarations.find provider_id with
      (* No declaration file names it any more, so nothing says what it is. *)
      | None -> connected
      | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
        { connected with
          problems =
            unreadable ~keeper_name (Printf.sprintf "the %s declaration" provider_id) problem
            :: connected.problems
        }
      | Some (Keeper_oauth_declarations.Declared provider) ->
        (match Keeper_identity_tools.attached_accounts ~base_path ~keeper_name ~provider_id with
         | Error problem ->
           { connected with
             problems = Printf.sprintf "%s catalogs: %s" provider_id problem :: connected.problems
           }
         | Ok accounts ->
           List.fold_left (fun held account -> of_account held provider account) connected accounts))
    { tools = String_map.empty; problems = [] }
    provider_ids
;;

type used =
  { services : service_use list
  ; subjects : subject list
  ; cut : string list
        (* The tools whose arguments the ledger kept only the start of. *)
  }

let nothing_used = { services = []; subjects = []; cut = [] }

(* A pull request is also an issue on GitHub, so one thing can come with two
   addresses. The first call's stands. *)
let same_subject (a : subject) (b : subject) =
  String.equal a.provider_id b.provider_id
  && String.equal a.subject.label b.subject.label
  && String.equal a.subject.id b.subject.id
;;

let with_call service (row : View.row) used =
  let failed, held =
    match row.outcome with
    | View.Failed -> 1, 0
    | View.Deferred -> 0, 1
    | View.Succeeded | View.Unsettled | View.Malformed -> 0, 0
  in
  let of_service (use : service_use) = String.equal use.provider_id service.id in
  let services =
    if List.exists of_service used.services
    then
      List.map
        (fun (use : service_use) ->
          if of_service use
          then
            { use with
              calls = use.calls + 1
            ; failed = use.failed + failed
            ; held = use.held + held
            }
          else use)
        used.services
    else
      used.services
      @ [ ({ provider_id = service.id; label = service.name; calls = 1; failed; held }
           : service_use)
        ]
  in
  match service.works_on with
  | [] -> { used with services }
  | works_on ->
    (match Yojson.Safe.from_string row.input_json with
     (* Arguments past the ledger's limit are kept as the start of their text. *)
     | `String _ -> { used with services; cut = row.tool :: used.cut }
     | arguments ->
       let subjects =
         Keeper_call_subject.of_arguments works_on arguments
         |> List.fold_left
              (fun named subject ->
                let subject = { provider_id = service.id; subject } in
                if List.exists (same_subject subject) named then named else named @ [ subject ])
              used.subjects
       in
       { used with services; subjects })
;;

let ledger_unread error = unreadable "the tool-call ledger" (View.error_message error)

let call_span (turn : finished) =
  { Keeper_tool_call_index.keeper_name = turn.at.keeper_name
  ; from = turn.started_at
  ; until = calls_until turn
  }
;;

(* A single read covers the Keeper's turns. Keep each turn's bounds too:
   including another turn on the page must not change which calls it shows. *)
type call_windows =
  { span : Keeper_tool_call_index.span
  ; by_ref : Keeper_tool_call_index.span String_map.t
  }

let add_window windows (turn : finished) =
  let keeper_name = turn.at.keeper_name in
  let own = call_span turn in
  let key = Ids.Turn_ref.to_string turn.finished_ref in
  let add = function
    | None -> Some { span = own; by_ref = String_map.singleton key own }
    | Some { span; by_ref } ->
      let from = Float.min own.from span.from in
      let until = Float.max own.until span.until in
      Some { span = { span with from; until }; by_ref = String_map.add key own by_ref }
  in
  String_map.update keeper_name add windows
;;

(* What the calls of some turns were, by Keeper and then by turn, from one read
   of the ledger. [choose] names the turns, with whatever the caller needs to
   keep of that choice, once the read knows the oldest call the ledger holds.
   The read decodes only the rows of a Keeper's connected tools, and a Keeper
   one of whose rows does not decode has the reason instead. *)
let calls_of ~connected ~choose =
  let add ~tools ~windows by_turn (row : View.row) =
    match row.record_kind, row.turn_ref, String_map.find_opt row.tool tools with
    | Keeper_tool_call_log.Tool_call, Some turn_ref, Some service ->
      let key = Ids.Turn_ref.to_string turn_ref in
      (match String_map.find_opt key windows.by_ref with
       | Some own when own.from <= row.ts && row.ts < own.until ->
         String_map.update key
           (fun used -> Some (with_call service row (Option.value ~default:nothing_used used)))
           by_turn
       | Some _ | None -> by_turn)
    | ( ( Keeper_tool_call_log.Tool_call
        | Keeper_tool_call_log.Composition_run
        | Keeper_tool_call_log.Lifecycle_event )
      , (Some _ | None)
      , (Some _ | None) ) -> by_turn
  in
  View.fold_spans
    ~start:(fun ~ledger_from ->
      let turns, choice = choose ~ledger_from in
      let windows = List.fold_left add_window String_map.empty turns in
      ( List.map (fun (_, own) -> own.span) (String_map.bindings windows)
      , (choice, windows, String_map.empty) ))
    ~wants:(fun ~keeper_name ~tool ->
      match String_map.find_opt keeper_name connected with
      | None -> false
      | Some { tools; problems = _ } -> String_map.mem tool tools)
    ~f:(fun ((choice, windows, by_keeper) as read) ~keeper_name row ->
      match String_map.find_opt keeper_name connected, String_map.find_opt keeper_name windows with
      | None, _ | Some _, None -> read
      | Some { tools; problems = _ }, Some own_windows ->
        let own =
          let* by_turn =
            Option.value ~default:(Ok String_map.empty) (String_map.find_opt keeper_name by_keeper)
          in
          Result.map
            (add ~tools ~windows:own_windows by_turn)
            (Result.map_error View.error_message row)
        in
        choice, windows, String_map.add keeper_name own by_keeper)
  |> Result.map (fun (choice, _, by_keeper) -> choice, by_keeper)
  |> Result.map_error ledger_unread
;;

(* One Keeper's part of what [calls_of] answers. *)
let own_calls ~keeper_name calls =
  match String_map.find_opt keeper_name calls with
  | None -> Ok String_map.empty
  | Some own -> Result.map_error (unreadable ~keeper_name "a row of the tool-call ledger") own
;;

(* {1 A turn as the feed shows it} *)

(* The title the schedule's wake was given, while it wakes [keeper_name]. A
   schedule can be pointed at another Keeper after it woke this one, and its
   title is then for that Keeper's readers. A wake without a title has no name
   to show: its message tells the Keeper what to do. *)
let wake_title ~keeper_name request =
  let module Payload = Schedule_payload_projection in
  match Payload.dispatch_view_detailed request with
  | Ok (Payload.Keeper_wake, wake) ->
    let* woken = Payload.body_required_string wake "keeper_name" in
    if String.equal woken keeper_name
    then Payload.body_optional_string wake "title"
    else Ok None
  | Ok (Payload.Lane_act, _) -> Ok None
  | Error rejection -> Error (Payload.dispatch_rejection_message rejection)
;;

(* What the readers of a Keeper see a schedule among [causes] called, from one
   read of the store. *)
let schedule_titles ~config causes =
  let names_schedule = function
    | Schedule _ -> true
    | Task _ | Board_post _ | Other _ -> false
  in
  let untitled ~keeper_name:(_ : string) (_ : string) = None in
  if not (List.exists names_schedule causes)
  then untitled
  else (
    match Schedule_store.read_state_result config with
    | Error error ->
      Log.Keeper.warn "connector turns show schedules without a title: %s"
        (Schedule_store.read_error_to_string error);
      untitled
    | Ok state ->
      fun ~keeper_name schedule_id ->
        Option.bind (Schedule_store.find_schedule state ~schedule_id) (fun request ->
          match wake_title ~keeper_name request with
          | Ok title -> title
          | Error reason ->
            Log.Keeper.warn "connector turns show schedule %s without a title: %s" schedule_id
              reason;
            None))
;;

let titled ~schedule_title ~redact = function
  | Schedule { schedule_id; title = _ } ->
    Schedule { schedule_id; title = Option.map redact (schedule_title schedule_id) }
  | (Task _ | Board_post _ | Other _) as cause -> cause
;;

(* Making it looks at every file a Keeper's secrets are in. *)
let redaction ~base_path ~keeper_name =
  Keeper_secret_redaction.redact_text (Keeper_secret_redaction.snapshot ~base_path ~keeper_name)
;;

let shown ~base_path ~redact ~schedule_title (finished : finished) used =
  let keeper_name = finished.at.keeper_name in
  let holds_no_secret (subject : subject) =
    String.equal (redact subject.subject.id) subject.subject.id
  in
  { position = finished.at
  ; turn_ref = finished.finished_ref
  ; opened_at = finished.started_at
  ; calls_until = calls_until finished
  ; outcome = finished.ended
  ; cause =
      titled ~schedule_title:(schedule_title ~keeper_name) ~redact finished.woken_by
  ; services = used.services
  ; subjects = List.filter holds_no_secret used.subjects
  ; closing =
      (match
         Keeper_turn_closing.read ~base_path ~keeper_name ~turn_ref:finished.finished_ref
       with
       | Ok (Keeper_turn_closing.Text text) -> Ok (Keeper_turn_closing.Text (redact text))
       | Ok (Keeper_turn_closing.Nothing_written | Keeper_turn_closing.No_journal) as closing ->
         closing
       | Error reason ->
         Error
           (unreadable ~keeper_name
              (Printf.sprintf "the journal of turn %s"
                 (Ids.Turn_ref.to_string finished.finished_ref))
              reason))
  }
;;

(* {1 Reading a page} *)

let max_first = 50

(* The Keepers with a connected service, and their tools. *)
let attached_services ~base_path keepers =
  List.fold_left
    (fun (attached, unread) keeper_name ->
      match Keeper_identity_tools.attached_provider_ids ~base_path ~keeper_name with
      | Ok [] -> attached, unread
      | Ok (_ :: _ as provider_ids) ->
        String_map.add keeper_name (connected_to ~base_path ~keeper_name provider_ids) attached, unread
      | Error problem -> attached, { keeper_name; detail = "service catalogs: " ^ problem } :: unread)
    (String_map.empty, [])
    (List.sort_uniq String.compare keepers)
;;

(* The turns among [turns] that used a service, with what they used. Then the
   Keepers some of whose posts are left out because a record did not read, and
   apart from those the turns whose clock went back: reading again tells no more
   about these. *)
let with_service_calls ~attached ~calls turns =
  let connected =
    String_map.filter
      (fun keeper_name (_ : connected) ->
        List.exists (fun turn -> String.equal turn.at.keeper_name keeper_name) turns)
      attached
  in
  let read_calls, unread =
    String_map.fold
      (fun keeper_name { tools = _; problems } (read_calls, unread) ->
        let unread = List.map (fun detail -> { keeper_name; detail }) problems @ unread in
        match own_calls ~keeper_name calls with
        | Ok by_turn -> String_map.add keeper_name by_turn read_calls, unread
        | Error detail -> read_calls, { keeper_name; detail } :: unread)
      connected
      (String_map.empty, [])
  in
  let with_its_calls turn =
    Option.bind
      (String_map.find_opt turn.at.keeper_name read_calls)
      (String_map.find_opt (Ids.Turn_ref.to_string turn.finished_ref))
    |> Option.map (fun used -> turn, used)
  in
  let report_clock unread (turn : finished) =
    if clock_reversed turn
    then
      { keeper_name = turn.at.keeper_name
      ; detail = "a turn closed before it opened, so some tool calls may be missing"
      }
      :: unread
    else unread
  in
  List.filter_map with_its_calls turns, unread, List.fold_left report_clock [] turns
;;

let rec last = function
  | [] -> None
  | [ only ] -> Some only
  | _ :: rest -> last rest
;;

(* The posts as the feed shows them, and the Keepers a subject of whose post
   is not known. *)
let shown_posts ~(config : Workspace.config) posts =
  let base_path = config.base_path in
  let unnamed =
    List.concat_map
      (fun ((turn : finished), used) ->
        List.map
          (fun tool ->
            { keeper_name = turn.at.keeper_name
            ; detail =
                Printf.sprintf
                  "the ledger kept only the start of the arguments of %s, so what that call \
                   worked on is not known"
                  tool
            })
          used.cut)
      posts
  in
  let schedule_title =
    schedule_titles ~config (List.map (fun (turn, _) -> turn.woken_by) posts)
  in
  let show redactions ((turn : finished), used) =
    let keeper_name = turn.at.keeper_name in
    let redact =
      match String_map.find_opt keeper_name redactions with
      | Some redact -> redact
      | None -> redaction ~base_path ~keeper_name
    in
    ( String_map.add keeper_name redact redactions
    , shown ~base_path ~redact ~schedule_title turn used )
  in
  snd (List.fold_left_map show String_map.empty posts), unnamed
;;

(* A turn's last calls are in the ledger half a second after its end
   ([Keeper_tool_call_log]), and Keepers write their logs each on their own. By
   then nothing comes below it any more. *)
let settles_after_s = 1.

(* Where the turns that come later are all above: the newest of [turns], which
   are newest first, with none at or below it that may still change. A turn
   that closes in the future was timed by a clock that has been set back, and
   waiting would not settle it. *)
let settled_start ~now turns =
  let may_change turn =
    let age = now -. turn.at.closed_at in
    age >= 0. && age < settles_after_s
  in
  List.fold_left
    (fun start turn ->
      if may_change turn then None
      else Some (Option.value start ~default:turn.at))
    None turns
;;

let read_page ~(config : Workspace.config) ~now ~keepers ~first ~after =
  let base_path = config.base_path in
  let attached, unlisted = attached_services ~base_path keepers in
  let windows = windows_of ~config ~after (List.map fst (String_map.bindings attached)) in
  (* The other readers of the ledger wait while a page reads it, and every read
     first checks each file the ledger holds. So a page reads it once, for all
     the turns it may look at. *)
  let* (turns, boundaries, unread_logs), calls =
    calls_of ~connected:attached ~choose:(fun ~ledger_from ->
      let ((turns, _, _) as candidates) =
        match ledger_from with
        | None -> [], [], []
        | Some since -> newest_finished ~after ~since windows
      in
      List.take turns_looked_at turns, candidates)
  in
  let looked_at = List.take turns_looked_at turns in
  let found, left_out, reversed = with_service_calls ~attached ~calls looked_at in
  let unread = left_out @ reversed @ unread_logs @ unlisted in
  let posts = List.take first found in
  let through =
    (if List.compare_length_with found first >= 0
     then Option.map fst (last posts)
     else last looked_at)
    |> Option.map (fun turn -> turn.at)
  in
  let has_more =
    match through, last turns with
    | Some through, Some oldest -> compare_position oldest.at through > 0
    | None, _ | _, None -> false
  in
  (* A turn can outrank the lookahead and still belong on the next page.
     Only the actual page cursor tells us which turns it will exclude. *)
  let unread =
    List.fold_left
      (fun unread at ->
        match through with
        | Some cursor when has_more && compare_position at cursor > 0 -> unread
        | Some _ | None ->
          { keeper_name = at.keeper_name
          ; detail = "a retained turn outside the scan window may be skipped"
          } :: unread)
      unread boundaries
  in
  let turns, unnamed = shown_posts ~config posts in
  Ok
    { turns
    ; start = settled_start ~now looked_at
    ; through
    ; has_more
    ; unread = List.sort_uniq compare (unnamed @ unread)
    }
;;

let read_newer ~(config : Workspace.config) ~now ~keepers ~last ~before =
  let base_path = config.base_path in
  let attached, unlisted = attached_services ~base_path keepers in
  let windows = List.map (newest_window ~config) (List.map fst (String_map.bindings attached)) in
  let is_newer turn = compare_position turn.at before < 0 in
  let newer =
    List.map
      (fun window -> { window with candidates = List.filter is_newer window.candidates })
      windows
  in
  let turns = merged newer in
  let reached window =
    match window.beyond with
    | Error _ | Ok None -> true
    | Ok (Some next) -> not (is_newer next)
  in
  if List.compare_length_with turns turns_looked_at > 0 || not (List.for_all reached windows)
  then Ok { newer = []; start = None; all = false; newer_unread = [] }
  else
    let* found, left_out, reversed =
      match turns with
      (* Any Keeper's turn makes a reader look, also one without a service. The
         other readers of the ledger do not wait for that. *)
      | [] -> Ok ([], [], [])
      | _ :: _ ->
        let* (), calls =
          calls_of ~connected:attached ~choose:(fun ~ledger_from ->
            let retained turn = Option.exists (fun since -> calls_until turn > since) ledger_from in
            List.filter retained turns, ())
        in
        Ok (with_service_calls ~attached ~calls turns)
    in
    let unread_logs =
      List.filter_map
        (fun window ->
          match window.beyond with
          | Ok _ -> None
          | Error detail -> Some { keeper_name = window.log_keeper; detail })
        windows
    in
    (* A log that was read down to the place hides no turn above it. Without
       this, an old line that never decodes would hold the place for good. *)
    let hides_newer window =
      Result.is_error window.beyond && List.for_all is_newer window.candidates
    in
    let may_miss_posts =
      not (List.is_empty left_out && List.is_empty unlisted)
      || List.exists hides_newer windows
    in
    let above = List.length found - last in
    let posts = List.drop (max 0 above) found in
    let start =
      if above > 0
      then Option.map (fun ((turn : finished), _) -> turn.at) (List.nth_opt posts 0)
      else if may_miss_posts
      then None
      else settled_start ~now turns
    in
    let newer, unnamed = shown_posts ~config posts in
    Ok
      { newer
      ; start
      ; all = above <= 0
      ; newer_unread =
          List.sort_uniq compare (unnamed @ left_out @ reversed @ unread_logs @ unlisted)
      }
;;

let find_finished ~config ~keeper_name ~turn_ref =
  let path = turn_log_path ~config ~keeper_name in
  let trace = Ids.Turn_ref.trace_id turn_ref in
  let number = Ids.Turn_ref.absolute_turn turn_ref in
  let found, problem =
    fold_finished ~path ~keeper_name ~init:None ~f:(fun none (turn : finished) ->
      if Ids.Turn_ref.equal turn.finished_ref turn_ref
      then Scan.Stop (Some turn)
      else if
        (* A trace numbers its turns upwards, so the log holds no such turn. *)
        String.equal (Ids.Turn_ref.trace_id turn.finished_ref) trace
        && Ids.Turn_ref.absolute_turn turn.finished_ref < number
      then Scan.Stop none
      else Scan.Continue none)
  in
  match found, problem with
  | None, None -> Ok None
  | None, Some detail -> Error detail
  | Some turn, (Some _ | None) -> Ok (Some turn)
;;

type call_page =
  { from : float
  ; until : float
  ; entries : Yojson.Safe.t list
  ; truncated : bool
  ; clock_reversed : bool
  }

(* The same Keeper can log calls of distinct turns at the same instant.
   A caller supplies no scan bounds. Only the span of a closed turn in
   this Keeper's log is read. Never retain the whole span's payloads. *)
let read_calls ~config ~keeper_name ~turn_ref ~limit =
  let* found = find_finished ~config ~keeper_name ~turn_ref in
  match found with
  | None -> Ok None
  | Some _ when limit <= 0 -> Error "the call limit must be positive"
  | Some turn ->
    let span = call_span turn in
    let store =
      Dated_jsonl.open_store
        (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls)
    in
    (* The index can restart this fold from its initial value. Keep a pure
       FIFO, reversing the pending rows only when the front is exhausted. *)
    let keep state ~keeper_name:_ json =
      let* (n, front, back) = state in
      let* row = View.row_of_json json in
      match row.record_kind, row.turn_ref with
      | Keeper_tool_call_log.Tool_call, Some key when Ids.Turn_ref.equal key turn_ref ->
        let back = json :: back in
        if n < limit then Ok (n + 1, front, back)
        else
          (match front with
           | _ :: rest -> Ok (n + 1, rest, back)
           | [] -> Ok (n + 1, List.drop 1 (List.rev back), []))
      | (Keeper_tool_call_log.Tool_call | Composition_run | Lifecycle_event), _ -> state
    in
    let* result =
      Keeper_tool_call_index.fold_spans ~store
        ~start:(fun ~ledger_from:_ -> [ span ], Ok (0, [], []))
        ~wants:(fun ~keeper_name:_ ~tool:_ -> true)
        ~f:keep
    in
    let* (n, front, back) = result in
    let entries = front @ List.rev back in
    Ok
      (Some
         { from = span.from
         ; until = span.until
         ; entries
         ; truncated = n > limit
         ; clock_reversed = clock_reversed turn
         })
;;

let find ~(config : Workspace.config) ~keeper_name ~turn_ref =
  let base_path = config.base_path in
  let* found = find_finished ~config ~keeper_name ~turn_ref in
  match found with
  | None -> Ok None
  | Some turn ->
    let* provider_ids =
      Keeper_identity_tools.attached_provider_ids ~base_path ~keeper_name
      |> Result.map_error (fun problem -> "service catalogs: " ^ problem)
    in
    let connected = connected_to ~base_path ~keeper_name provider_ids in
    (match connected.problems with
     | _ :: _ as problems -> Error (String.concat "; " problems)
     | [] ->
       let* (), calls =
         calls_of
           ~connected:(String_map.singleton keeper_name connected)
           ~choose:(fun ~ledger_from:_ -> [ turn ], ())
       in
       let* by_turn = own_calls ~keeper_name calls in
       let used =
         String_map.find_opt (Ids.Turn_ref.to_string turn_ref) by_turn
         |> Option.value ~default:nothing_used
       in
       let schedule_title = schedule_titles ~config [ turn.woken_by ] in
       let redact = redaction ~base_path ~keeper_name in
       Ok (Some (shown ~base_path ~redact ~schedule_title turn used)))
;;
