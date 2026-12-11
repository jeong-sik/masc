open Result.Syntax
module Source = Patchbay_goal_source
module Cursor = Patchbay_goal_source.Cursor
module StringMap = Set_util.StringMap

(* Every log line of this module starts with its name. *)
let warn fmt = Log.Keeper.warn ("patchbay_goal_producer: " ^^ fmt)

type refused_row = {
  event_id : string;
  error : Patchbay_runtime.emit_error;
}

type hold_reason =
  | Engine_refused_row of refused_row
  | Ledger_unreadable of string
  | Pass_raised of string

type held = {
  reason : hold_reason;
  since : float;
}

(* The tag a held reason is written under. *)
type hold_kind =
  | Kind_engine_refused_row
  | Kind_ledger_unreadable
  | Kind_pass_raised
[@@deriving enumerate]

let hold_kind_to_string = function
  | Kind_engine_refused_row -> "engine_refused_row"
  | Kind_ledger_unreadable -> "ledger_unreadable"
  | Kind_pass_raised -> "pass_raised"

let hold_kind_of_string raw =
  List.find_opt (fun kind -> String.equal (hold_kind_to_string kind) raw) all_of_hold_kind

let hold_kind = function
  | Engine_refused_row _ -> Kind_engine_refused_row
  | Ledger_unreadable _ -> Kind_ledger_unreadable
  | Pass_raised _ -> Kind_pass_raised

(* What the producer has read. [goals] holds what [Source.route] carries from
   row to row for each Goal; [held] says why the last pass stopped: the row
   the engine refused, the one the cursor stands before, or a ledger read or
   a pass that failed. *)
type file = {
  cursor : Cursor.t;
  goals : Source.memory StringMap.t;
  held : held option;
}

type error =
  | File_unusable of string
  | Ledger_unusable of Source.error
  | Engine_refused of { event_id : string; error : Patchbay_runtime.emit_error }

let error_to_string = function
  | File_unusable detail -> detail
  | Ledger_unusable error -> Source.error_to_string error
  | Engine_refused { event_id; error } ->
      Printf.sprintf "the engine refused the event of %s: %s" event_id
        (Patchbay_runtime.emit_error_to_string error)

let equal_memory (a : Source.memory) (b : Source.memory) =
  a.last_measurement = b.last_measurement
  && Option.equal String.equal a.outside_move b.outside_move
  && Option.equal
       (fun (a : Source.last_review) (b : Source.last_review) ->
         String.equal a.criterion_revision b.criterion_revision
         && Source.equal_review_verdict a.verdict b.verdict)
       a.last_review b.last_review

let equal_reason a b =
  match (a, b) with
  | Engine_refused_row a, Engine_refused_row b ->
      String.equal a.event_id b.event_id
      && Patchbay_runtime.equal_emit_refusal a.error.refusal b.error.refusal
      && String.equal a.error.detail b.error.detail
  | Ledger_unreadable a, Ledger_unreadable b | Pass_raised a, Pass_raised b -> String.equal a b
  | (Engine_refused_row _ | Ledger_unreadable _ | Pass_raised _), _ -> false

let equal_held a b = equal_reason a.reason b.reason && Float.equal a.since b.since

let equal_file a b =
  Cursor.equal a.cursor b.cursor
  && StringMap.equal equal_memory a.goals b.goals
  && Option.equal equal_held a.held b.held

let same_file = Option.equal equal_file

(* {1 The file} *)

(* The names of the file's fields. Writing, reading and the list of fields an
   object must hold all take them from here. *)
module Field = struct
  let cursor = "cursor"
  let goals = "goals"
  let held = "held"
  let kind = "kind"
  let outside_move = "outside_move"
  let last_review = "last_review"
  let last_measurement = "last_measurement"
  let content_digest = "content_digest"
  let criterion_revision = "criterion_revision"
  let verdict = "verdict"
  let event_id = "event_id"
  let refusal = "refusal"
  let detail = "detail"
  let since = "since"
end

let nullable to_yojson = function None -> `Null | Some value -> to_yojson value

let last_review_to_yojson ({ criterion_revision; verdict } : Source.last_review) : Yojson.Safe.t =
  `Assoc
    [
      (Field.criterion_revision, `String criterion_revision);
      (Field.verdict, `String (Source.review_verdict_to_string verdict));
    ]

let memory_to_yojson ({ outside_move; last_review; last_measurement } : Source.memory) : Yojson.Safe.t =
  let observation = match last_measurement with
    | None -> []
    | Some m -> [Field.last_measurement, `Assoc
        [Field.criterion_revision, `String m.measured_criterion; Field.content_digest, `String m.content_digest]] in
  `Assoc
    ([
      (Field.outside_move, nullable (fun event_id -> `String event_id) outside_move);
      (Field.last_review, nullable last_review_to_yojson last_review);
    ] @ observation)

let held_to_yojson { reason; since } : Yojson.Safe.t =
  let fields =
    match reason with
    | Engine_refused_row { event_id; error } ->
        [
          (Field.event_id, `String event_id);
          (Field.refusal, `String (Patchbay_runtime.emit_refusal_to_string error.refusal));
          (Field.detail, `String error.detail);
        ]
    | Ledger_unreadable detail | Pass_raised detail -> [ (Field.detail, `String detail) ]
  in
  `Assoc
    (((Field.kind, `String (hold_kind_to_string (hold_kind reason))) :: fields)
    @ [ (Field.since, `Float since) ])

let file_to_yojson { cursor; goals; held } : Yojson.Safe.t =
  `Assoc
    [
      (Field.cursor, Cursor.to_yojson cursor);
      ( Field.goals,
        `Assoc
          (List.map
             (fun (goal_id, memory) -> (goal_id, memory_to_yojson memory))
             (StringMap.bindings goals)) );
      (Field.held, nullable held_to_yojson held);
    ]

(* An object with exactly the fields [names], each once. [read] looks the
   fields up by name. *)
let object_with ~what names (json : Yojson.Safe.t) read =
  match json with
  | `Assoc members ->
      let sorted fields = List.sort String.compare fields in
      if List.equal String.equal (sorted (List.map fst members)) (sorted names) then
        read (fun name ->
            match List.assoc_opt name members with
            | Some value -> Ok value
            | None -> Error (Printf.sprintf "%s has no field %s" what name))
      else
        Error
          (Printf.sprintf "%s needs exactly the fields %s" what (String.concat ", " names))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (what ^ " must be an object")

(* A string the ledger could have written there: [valid] is the ledger's own
   rule for that value. *)
let ledger_string ~what ~valid : Yojson.Safe.t -> (string, string) result = function
  | `String value when valid value -> Ok value
  | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
      Error (what ^ " is not a value the Goal ledger writes")

let nullable_of of_yojson : Yojson.Safe.t -> ('a option, string) result = function
  | `Null -> Ok None
  | json -> Result.map Option.some (of_yojson json)

let event_id_of ~what = ledger_string ~what ~valid:Goal_event_row.is_row_id

let last_review_of_yojson json =
  object_with ~what:Field.last_review
    [ Field.criterion_revision; Field.verdict ]
    json
    (fun field ->
      let* criterion_revision =
        Result.bind (field Field.criterion_revision)
          (ledger_string ~what:Field.criterion_revision ~valid:Goal_event_row.is_text_value)
      in
      let* verdict = field Field.verdict in
      match verdict with
      | `String raw -> (
          match Source.review_verdict_of_string raw with
          | Some verdict -> Ok { Source.criterion_revision; verdict }
          | None -> Error (Printf.sprintf "%s %S is not a review verdict" Field.verdict raw))
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
          Error (Field.verdict ^ " must be a string"))

(* A source first enabled at EOF has no observed measurement. Its entry
   acquires this field on the first complete measured row it actually reads. *)
let memory_of_yojson json =
  let observation = match json with
    | `Assoc fields -> List.assoc_opt Field.last_measurement fields
    | `Null | `String _ | `Float _ | `Int _ | `Intlit _ | `Bool _ | `List _ -> None in
  let* last_measurement, fields = match observation with
    | None -> Ok (None, [])
    | Some value ->
        object_with ~what:Field.last_measurement [Field.criterion_revision; Field.content_digest] value
          (fun field ->
            let* measured_criterion = Result.bind (field Field.criterion_revision)
                (ledger_string ~what:Field.criterion_revision ~valid:Goal_event_row.is_text_value) in
            let valid_sha s = String.length s = 64 && String.for_all
                (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) s in
            let* content_digest = Result.bind (field Field.content_digest)
                (ledger_string ~what:Field.content_digest ~valid:valid_sha) in
            Ok (Some {Source.measured_criterion; content_digest}, [Field.last_measurement]))
  in
  object_with ~what:"a Goal's entry"
    (Field.outside_move :: Field.last_review :: fields)
    json
    (fun field ->
      let* outside_move =
        Result.bind (field Field.outside_move)
          (nullable_of (event_id_of ~what:Field.outside_move))
      in
      let* last_review =
        Result.bind (field Field.last_review) (nullable_of last_review_of_yojson)
      in
      Ok { Source.outside_move; last_review; last_measurement })

let goals_of_yojson : Yojson.Safe.t -> (Source.memory StringMap.t, string) result = function
  | `Assoc members ->
      List.fold_left
        (fun acc (goal_id, json) ->
          let* goals = acc in
          if not (Goal_event_row.is_row_id goal_id) then
            Error (Printf.sprintf "%s holds an id the Goal ledger does not write" Field.goals)
          else if StringMap.mem goal_id goals then
            Error (Printf.sprintf "%s holds %S twice" Field.goals goal_id)
          else
            let* memory = memory_of_yojson json in
            Ok (StringMap.add goal_id memory goals))
        (Ok StringMap.empty) members
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error (Field.goals ^ " must be an object")

let string_field ~what : Yojson.Safe.t -> (string, string) result = function
  | `String value -> Ok value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
      Error (what ^ " must be a string")

let refusal_of_yojson json =
  let* raw = string_field ~what:Field.refusal json in
  match Patchbay_runtime.emit_refusal_of_string raw with
  | Some refusal -> Ok refusal
  | None -> Error (Printf.sprintf "%s %S is not an engine refusal" Field.refusal raw)

let since_of_yojson : Yojson.Safe.t -> (float, string) result = function
  | `Float since when Float.is_finite since -> Ok since
  | `Float _ | `Null | `Bool _ | `Int _ | `Intlit _ | `String _ | `List _ | `Assoc _ ->
      Error (Field.since ^ " must be a finite number")

(* Each kind has its own fields, and only those. *)
let held_of_yojson (json : Yojson.Safe.t) =
  let* raw_kind =
    match json with
    | `Assoc members -> (
        match List.assoc_opt Field.kind members with
        | Some kind -> string_field ~what:Field.kind kind
        | None -> Error (Printf.sprintf "%s has no field %s" Field.held Field.kind))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Error (Field.held ^ " must be an object")
  in
  let* kind =
    Option.to_result
      ~none:(Printf.sprintf "%s %S is not a held reason" Field.kind raw_kind)
      (hold_kind_of_string raw_kind)
  in
  let detail field = Result.bind (field Field.detail) (string_field ~what:Field.detail) in
  let since field = Result.bind (field Field.since) since_of_yojson in
  let with_detail make =
    object_with ~what:Field.held [ Field.kind; Field.detail; Field.since ] json (fun field ->
        let* detail = detail field in
        let* since = since field in
        Ok { reason = make detail; since })
  in
  match kind with
  | Kind_engine_refused_row ->
      object_with ~what:Field.held
        [ Field.kind; Field.event_id; Field.refusal; Field.detail; Field.since ]
        json
        (fun field ->
          let* event_id = Result.bind (field Field.event_id) (event_id_of ~what:Field.event_id) in
          let* refusal = Result.bind (field Field.refusal) refusal_of_yojson in
          let* detail = detail field in
          let* since = since field in
          Ok
            {
              reason = Engine_refused_row { event_id; error = { Patchbay_runtime.refusal; detail } };
              since;
            })
  | Kind_ledger_unreadable -> with_detail (fun detail -> Ledger_unreadable detail)
  | Kind_pass_raised -> with_detail (fun detail -> Pass_raised detail)

(* The file this module writes and no other shape: a new state file has no
   older reader. *)
let file_of_yojson json =
  object_with ~what:"the file"
    [ Field.cursor; Field.goals; Field.held ]
    json
    (fun field ->
      let* cursor = Result.bind (field Field.cursor) Cursor.of_yojson in
      let* goals = Result.bind (field Field.goals) goals_of_yojson in
      let* held = Result.bind (field Field.held) (nullable_of held_of_yojson) in
      Ok { cursor; goals; held })

let load path : (file option, string) result =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "stat %s: %s" path (Unix.error_message code))
  | { Unix.st_kind = Unix.S_REG; _ } -> (
      match Fs_compat.load_file path with
      | exception Unix.Unix_error (code, _, _) ->
          Error (Printf.sprintf "read %s: %s" path (Unix.error_message code))
      | exception Sys_error detail -> Error detail
      | content ->
          let* json = Safe_ops.parse_json_safe ~context:path content in
          Result.map Option.some
            (Result.map_error
               (fun detail -> Printf.sprintf "%s %s" path detail)
               (file_of_yojson json)))
  | {
      Unix.st_kind =
        ( Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
        | Unix.S_SOCK );
      _;
    } ->
      Error (Printf.sprintf "%s is not a regular file" path)

let save path file =
  Fs_compat.save_file_atomic_strict path
    (Yojson.Safe.pretty_to_string (file_to_yojson file) ^ "\n")

let file_path (config : Workspace.config) =
  Patchbay_runtime.goal_producer_file_path
    ~config_root:
      (Config_dir_resolver.config_root_path_for_base_path ~base_path:config.base_path)

let unusable result = Result.map_error (fun detail -> File_unusable detail) result

(* {1 One step} *)

type 'a unmoved =
  | Unmoved of 'a
  | Moved  (** Another reader moved the cursor after this pass read it. *)

(* [body] runs under the file's lock. *)
let locked ~path (body : unit -> ('a, error) result) =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | exception Unix.Unix_error (code, _, _) ->
      Error (File_unusable (Printf.sprintf "mkdir %s: %s" path (Unix.error_message code)))
  | exception Sys_error detail -> Error (File_unusable detail)
  | () -> (
      let lock_path = File_lock_eio.lock_file_path path in
      match File_lock_eio.with_durable_lock_observed ~lock_path body with
      | File_lock_eio.Lock_not_acquired error ->
          Error (File_unusable (File_lock_eio.durable_lock_error_to_string error))
      | File_lock_eio.Body_completed { value; release_error } ->
          Option.iter
            (fun error ->
              warn "lock release warning lock=%s: %s" lock_path
                (File_lock_eio.durable_lock_error_to_string error))
            release_error;
          value)

(* [body] runs under the file's lock while the file is still [on_disk]. *)
let if_unmoved ~path ~on_disk (body : file option -> ('a, error) result) =
  locked ~path (fun () ->
      let* current = unusable (load path) in
      if same_file current on_disk then Result.map (fun value -> Unmoved value) (body current)
      else Ok Moved)

let envelope_of (signal : Source.signal) =
  Patchbay_producer.envelope
    (Patchbay_producer.Goal_recorded
       {
         event_id = signal.event_id;
         goal_id = signal.goal_id;
         move = signal.fact;
         revision_digest = signal.revision_digest;
         actor = signal.actor;
       })

(* The same stop again keeps the time it began, so a pass that meets it again
   finds nothing new to write: a refusal of the same row, or another failure
   of the same kind. *)
let continues previous reason =
  match (previous, reason) with
  | Engine_refused_row previous, Engine_refused_row next -> String.equal previous.event_id next.event_id
  | Ledger_unreadable _, Ledger_unreadable _ | Pass_raised _, Pass_raised _ -> true
  | (Engine_refused_row _ | Ledger_unreadable _ | Pass_raised _), _ -> false

let hold ~now reason = function
  | Some held when continues held.reason reason -> { held with reason }
  | Some _ | None -> { reason; since = now }

(* Notes why a pass stopped in the file, for {!stopped} to show. A file not
   written yet has no cursor to keep, so nothing is noted then. *)
let note ~path ~now reason =
  locked ~path (fun () ->
      let* current = unusable (load path) in
      match current with
      | None -> Ok ()
      | Some file ->
          let next = { file with held = Some (hold ~now reason file.held) } in
          if equal_file file next then Ok () else unusable (save path next))

(* The engine routes the row's event and saves its state, and then the file
   is saved. When the engine refuses, the file keeps the cursor before the
   row ([before]) and says why. *)
let ring ~config ~now ~path ~on_disk ~before ~raw_line next (signal : Source.signal) =
  if_unmoved ~path ~on_disk (fun current ->
      let event = envelope_of signal in
      let* goal_input = unusable (Patchbay_goal_input.make ~event ~row:raw_line) in
      match Patchbay_runtime.emit_goal_row ~config ~now ~goal_input event with
      | Ok effects ->
          let* () = unusable (save path next) in
          Ok (Ok effects)
      | Error error ->
          let reason = Engine_refused_row { event_id = signal.event_id; error } in
          let stopped = { before with held = Some (hold ~now reason before.held) } in
          let* () =
            if same_file current (Some stopped) then Ok () else unusable (save path stopped)
          in
          Ok (Error (Engine_refused { event_id = signal.event_id; error })))

let read_step ~ledger_path window (at : file) =
  match Source.read window (Some at.cursor) with
  | Ok step -> Ok step
  | Error (Source.Cursor_past_end _ | Source.Cursor_off_row _) ->
      let* relocated = Source.relocate ~path:ledger_path at.cursor in
      Source.read window (Some relocated)
  | Error ((Source.Ledger_missing _ | Source.Ledger_unreadable _ | Source.Ledger_moved _
           | Source.Malformed_row _) as error) -> Error error

let memory_of (file : file) goal_id =
  Option.value (StringMap.find_opt goal_id file.goals) ~default:Source.no_memory

(* A Goal stays in the file only while it holds something. *)
let remember goals goal_id = function
  | Source.Forget -> StringMap.remove goal_id goals
  | Source.Remember memory when equal_memory memory Source.no_memory ->
      StringMap.remove goal_id goals
  | Source.Remember memory -> StringMap.add goal_id memory goals

let catch_up ~(config : Workspace.config) ?now () =
  (* The engine already owns these effects. Recovery is independent of new
     ledger rows or enabled patches. A malformed state still goes through
     the row-specific refusal path when this pass reaches a row that rings. *)
  (match Patchbay_runtime.retry_pending_deliveries ~config with
   | Ok () -> ()
   | Error error -> warn "pending delivery recovery: %s" (Patchbay_runtime.emit_error_to_string error));
  let now = match now with Some now -> now | None -> Time_compat.now () in
  let path = file_path config in
  let ledger_path = Goal_store.goal_events_path config in
  let window = Source.ledger_window ~path:ledger_path in
  let ledger result = Result.map_error (fun error -> Ledger_unusable error) result in
  (* A ledger that cannot be read stops the pass; the file says so. *)
  let ledger_failed error =
    (match note ~path ~now (Ledger_unreadable (Source.error_to_string error)) with
     | Ok () -> ()
     | Error noted -> warn "the ledger failure was not noted: %s" (error_to_string noted));
    Error (Ledger_unusable error)
  in
  (* [on_disk] is the file as the pass last read or wrote it, and [at] is how
     far the pass has read. A row that rings nothing moves [at] only; it is
     saved with the next row that rings, or at the end. *)
  let rec pass dispatched =
    let* on_disk = unusable (load path) in
    match on_disk with
    | Some at -> walk ~on_disk ~at dispatched
    | None ->
        let* cursor = ledger (Source.start window) in
        let initial = { cursor; goals = StringMap.empty; held = None } in
        let* saved = if_unmoved ~path ~on_disk (fun _ -> unusable (save path initial)) in
        (match saved with
         | Unmoved () -> walk ~on_disk:(Some initial) ~at:initial dispatched
         | Moved -> pass dispatched)
  and walk ~on_disk ~at dispatched =
    match read_step ~ledger_path window at with
    | Error error -> ledger_failed error
    | Ok (Source.End { cursor }) -> (
        (* A pass that reaches the end leaves no stop behind. *)
        let next = { at with cursor; held = None } in
        if same_file on_disk (Some next) then Ok (List.rev dispatched)
        else
          let* saved = if_unmoved ~path ~on_disk (fun (_ : file option) -> unusable (save path next)) in
          match saved with
          | Unmoved () -> Ok (List.rev dispatched)
          | Moved -> pass dispatched)
    | Ok (Source.Row { row; raw_line; after }) -> (
        let routed = Source.route ~memory:(memory_of at row.goal_id) row in
        let next =
          { cursor = after; goals = remember at.goals row.goal_id routed.memory; held = None }
        in
        match routed.signal with
        | None -> walk ~on_disk ~at:next dispatched
        | Some signal -> (
            let* rung = ring ~config ~now ~path ~on_disk ~before:at ~raw_line next signal in
            match rung with
            | Unmoved (Ok effects) ->
                walk ~on_disk:(Some next) ~at:next (List.rev_append effects dispatched)
            | Unmoved (Error error) -> Error error
            | Moved -> pass dispatched))
  in
  pass []

(* {1 What the file shows} *)

type stopped =
  | Held of held
  | Unreadable of string

let stopped ~config =
  match load (file_path config) with
  | Ok (Some { held = Some held; _ }) -> Some (Held held)
  | Ok (Some { held = None; _ } | None) -> None
  | Error detail -> Some (Unreadable detail)

(* {1 The fiber} *)

type t = {
  asks : unit Eio.Stream.t;
  asked : bool Atomic.t;
}

(* [asked] is true from an ask until the fiber starts the pass that answers
   it. Only the ask that sets it adds to the stream, and the stream is empty
   then, so [add] never waits. An ask while it is true is folded into that
   pass, which has not read the ledger yet. *)
let wake t =
  if Atomic.compare_and_set t.asked false true then Eio.Stream.add t.asks ()

(* A pass that raises is logged, the file says so, and the fiber serves the
   next ask; only cancellation and the runtime's own failures go on up. *)
let pass ~config =
  match catch_up ~config () with
  | Ok (_ : Patchbay_engine.dispatched_effect list) -> ()
  | Error error -> warn "%s" (error_to_string error)
  | exception exn -> (
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      let detail = Printexc.to_string exn in
      warn "a pass raised: %s" detail;
      match note ~path:(file_path config) ~now:(Time_compat.now ()) (Pass_raised detail) with
      | Ok () -> ()
      | Error noted -> warn "the raise was not noted: %s" (error_to_string noted)
      | exception exn ->
          Llm_provider.Reserved_exn.reraise_if_reserved exn;
          warn "noting the raise raised: %s" (Printexc.to_string exn))

let start ~sw ~(config : Workspace.config) =
  let t = { asks = Eio.Stream.create 1; asked = Atomic.make false } in
  (* Every ledger write asks, whichever workspace it was for: a pass that
     finds no new row takes neither the producer's lock nor the engine's,
     and writes nothing. *)
  let unsubscribe = Goal_event_observation.subscribe (fun ~base_path:_ -> wake t) in
  Eio.Switch.on_release sw unsubscribe;
  wake t;
  Eio.Fiber.fork ~sw (fun () ->
      let rec serve () =
        Eio.Stream.take t.asks;
        Atomic.set t.asked false;
        pass ~config;
        serve ()
      in
      serve ());
  t
