(* The front a turn starts from and the refusal that stands for its runtime are
   looked for among the records of the history the trace holds now. The turn log
   says where that history begins, and it is read back only as far as the records
   go. Here the answer over logs of many shapes is compared with the one worked
   out from every line. *)

open Alcotest
open Masc
module Front = Keeper_carried_front
module Log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Window = Runtime_model_input_tail_window

let trace = "trace-now"
let trace_before = "trace-before"
let runtime = "fixture.runtime-a"
let other_runtime = "fixture.runtime-b"

type observed =
  | Answered of string
  | Refused of string
  | Silent

type turn =
  { trace_id : string
  ; number : int
  ; record : observed option
  ; reset_inside : Log.reset_cause option
  ; closes : bool
  }

type event =
  | Turn of turn
  | Reset of
      { trace_id : string
      ; cause : Log.reset_cause
      }

(* {1 Random logs} *)

let random_events rng =
  let one_in n = Random.State.int rng n = 0 in
  let cause () : Log.reset_cause =
    match Random.State.int rng 3 with
    | 0 -> Announced Cleared
    | 1 -> Unannounced
    | _ -> Announced Recovered
  in
  let number = ref 1 in
  (* A turn whose lines were not written leaves a gap, and a retry may take the
     number of the turn before it. *)
  let next_number () =
    number := !number + (if one_in 10 then 0 else if one_in 8 then 2 else 1);
    !number
  in
  let turn ~trace_id ~closes =
    let number = next_number () in
    let record =
      match Random.State.int rng 6 with
      | 0 -> None
      | 1 -> Some Silent
      | 2 | 3 -> Some (Answered runtime)
      | 4 -> Some (Answered other_runtime)
      | _ -> Some (Refused runtime)
    in
    let reset_inside = if one_in 5 then Some (cause ()) else None in
    Turn { trace_id; number; record; reset_inside; closes }
  in
  let before =
    List.init (Random.State.int rng 3) (fun (_ : int) -> turn ~trace_id:trace_before ~closes:true)
  in
  let now =
    List.init (Random.State.int rng 12) (fun (_ : int) ->
      if one_in 4
      then Reset { trace_id = (if one_in 4 then trace_before else trace); cause = cause () }
      else turn ~trace_id:trace ~closes:true)
  in
  let running = if one_in 2 then [ turn ~trace_id:trace ~closes:false ] else [] in
  before @ now @ running
;;

(* {1 The answer from every line} *)

let counts trace_id : Log.reset_cause -> bool = function
  | Announced Cleared | Unannounced -> String.equal trace_id trace
  | Announced Recovered -> false
;;

(* The highest number among the turns closed before the last counted reset. *)
let floor events =
  let step (floor, closed) = function
    | Reset { trace_id; cause } -> (if counts trace_id cause then closed else floor), closed
    | Turn { trace_id; number; reset_inside; closes; record = _ } ->
      ( (match reset_inside with
         | Some cause when counts trace_id cause -> closed
         | Some _ | None -> floor)
      , if closes && String.equal trace_id trace
        then Some (Option.fold closed ~none:number ~some:(Int.max number))
        else closed )
  in
  fst (List.fold_left step (None, None) events)
;;

let expected events =
  let floor = floor events in
  let held { trace_id; number; _ } =
    String.equal trace_id trace && Option.fold floor ~none:true ~some:(fun floor -> number > floor)
  in
  let recorded =
    List.filter_map
      (function
        | Turn ({ record = Some observed; _ } as turn) -> Some (turn, observed)
        | Turn { record = None; _ } | Reset _ -> None)
      events
    |> List.rev
  in
  let rec newest_held = function
    | (turn, observed) :: older when held turn -> (turn.number, observed) :: newest_held older
    | _ :: _ | [] -> []
  in
  let records = newest_held recorded in
  ( List.find_map
      (function
        | number, Answered _ -> Some number
        | _, (Refused _ | Silent) -> None)
      records
  , List.find_map
      (function
        | _, Answered by when String.equal by runtime -> Some None
        | number, Refused by when String.equal by runtime -> Some (Some number)
        | _, (Answered _ | Refused _ | Silent) -> None)
      records
    |> Option.join )
;;

(* {1 The answer from the files} *)

let lines events =
  let mark trace_id = Masc_test_deps.turn_log_mark ~trace_id ~closed_messages:0 in
  let next = ref 0 in
  let written = ref [] in
  let add line =
    let at = !next in
    written := line :: !written;
    next := at + String.length (Yojson.Safe.to_string (Keeper_turn_log_codec.to_json line)) + 1;
    at
  in
  let add_reset trace_id cause =
    let (_ : int) =
      add
        (Log.Reset
           { at = 2.0; cause; before = mark trace_id; after = mark trace_id; closed_before = [] })
    in
    ()
  in
  let (_ : int) = add (Masc_test_deps.turn_log_started_line (mark trace_before)) in
  List.iter
    (function
      | Reset { trace_id; cause } -> add_reset trace_id cause
      | Turn { trace_id; number; reset_inside; closes; record = _ } ->
        let opened =
          add
            (Log.Opened
               { at = 2.0
               ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:number
               ; runtime
               ; task = No_task
               ; stimuli = []
               ; baseline = mark trace_id
               })
        in
        Option.iter (add_reset trace_id) reset_inside;
        if closes
        then (
          let (_ : int) =
            add
              (Log.Closed
                 { turn = opened
                 ; at = 3.0
                 ; outcome = Completed
                 ; after = mark trace_id
                 ; unattributed = []
                 ; own = []
                 })
          in
          ()))
    events;
  List.rev !written
;;

let record ~keeper_name { trace_id; number; _ } observed : Turn_record.t =
  let window : Turn_record.model_input_window =
    { transmitted_atoms = 1
    ; measurement = Wire_shape
    ; model_input_front = At_atom { message = number; digest = String.make 64 'a' }
    }
  in
  let answered, refused =
    match observed with
    | Answered runtime_profile ->
      Some ({ runtime_profile; window } : Turn_record.response_observed_model_input), None
    | Refused runtime_profile ->
      ( None
      , Some
          ({ runtime_profile; window; refusal = Model_error_not_retryable }
           : Turn_record.refused_model_input) )
    | Silent -> None, None
  in
  { request_observations = []
  ; execution_ids = []
  ; keeper = keeper_name
  ; agent_name = "recorded-generation-agent"
  ; turn_kind = Direct
  ; trace_id
  ; absolute_turn = number
  ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:number
  ; prompt_link = Prompt_capture_link.Legacy_prompt_link
  ; blocks = []
  ; input_components = None
  ; tool_surface_ref = None
  ; runtime_profile = runtime
  ; selected_model = None
  ; finish_reason = Some "completed"
  ; context_window = None
  ; provider_context_window = None
  ; price_input_per_million = None
  ; price_output_per_million = None
  ; request_latency_ms = None
  ; ttfrc_ms = None
  ; request_wire_observation = None
  ; model_input_window = Some window
  ; response_observed_model_input = answered
  ; refused_model_input = refused
  ; raw_trace_run_ref = None
  ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
  ; usage =
      { input_tokens = None
      ; output_tokens = None
      ; cache_creation_input_tokens = None
      ; cache_read_input_tokens = None
      ; scope = Runtime_usage_scope.Per_request
      ; input_provenance = None
      }
  ; turn_output_tokens = None
  ; causal_origin = None
  ; ts = 1_787_600_000.
  }
;;

let turn_log_path config keeper_name =
  Store.path_for_keepers_dir ~keepers_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper_name
;;

let write ~sw config ~keeper_name events =
  (match lines events with
   | [] -> fail "a log starts with its first line"
   | first :: rest ->
     (match Store.append ~path:(turn_log_path config keeper_name) ~at_end:0 (first, rest) with
      | Ok (_ : Store.appended) -> ()
      | Error error ->
        fail
          (Keeper_turn_log_recorder.not_recorded_to_string
             (Keeper_turn_log_recorder.Not_appended error))));
  let records = Keeper_types_support.keeper_turn_record_store config keeper_name in
  Eio.Switch.on_release sw (fun () -> Dated_jsonl.close records);
  List.iter
    (function
      | Turn ({ record = Some observed; _ } as turn) ->
        Dated_jsonl.append records (Turn_record.to_json (record ~keeper_name turn observed))
      | Turn { record = None; _ } | Reset _ -> ())
    events
;;

let read config ~keeper_name =
  Front.read_seed ~config ~keeper_name ~trace_id:trace ~scope:(Front.For_runtime runtime)
    ~openings:(Window.openings [])
;;

(* No history is in hand, so a position the read found is one it reports as
   dropped, with the turn it came from. *)
let found (read : Front.seed_read) =
  check (option string) "the log is read" None read.boundary_error;
  List.fold_left
    (fun (seed, refused) -> function
       | Front.Dropped_seed { turn; _ } -> Some turn, refused
       | Front.Dropped_refused_start { refused = { turn; _ }; _ } -> seed, Some turn)
    (None, None) read.dropped
;;

let with_workspace f () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  f ~sw (Workspace.default_config (Filename.temp_dir "recorded-generation" ""))
;;

let shapes = 300

let test_the_answer_is_the_one_every_line_gives =
  with_workspace
  @@ fun ~sw config ->
  let rng = Random.State.make [| 20_261_223 |] in
  for shape = 1 to shapes do
    let keeper_name = Printf.sprintf "generation-%d" shape in
    let events = random_events rng in
    write ~sw config ~keeper_name events;
    check
      (pair (option int) (option int))
      (Printf.sprintf "shape %d: the answered turn and the refused one" shape)
      (expected events)
      (found (read config ~keeper_name))
  done
;;

(* The line that cannot be read may be the reset that ended the history the
   record belongs to. *)
let test_an_unreadable_newer_line_gives_no_seed =
  with_workspace
  @@ fun ~sw config ->
  let keeper_name = "generation-unreadable" in
  let turn number =
    Turn
      { trace_id = trace
      ; number
      ; record = Some (Answered runtime)
      ; reset_inside = None
      ; closes = true
      }
  in
  write ~sw config ~keeper_name [ turn 1; turn 2 ];
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 (turn_log_path config keeper_name)
    (fun log -> Out_channel.output_string log "{}\n");
  let read = read config ~keeper_name in
  check bool "the reason is said" true (Option.is_some read.boundary_error);
  check int "no position is offered" 0 (List.length read.dropped);
  check bool "no seed" true (Option.is_none read.seed)
;;

let () =
  run "keeper-recorded-generation"
    [ ( "generation"
      , [ test_case "the answer is the one every line gives" `Quick
            test_the_answer_is_the_one_every_line_gives
        ; test_case "an unreadable newer line gives no seed" `Quick
            test_an_unreadable_newer_line_gives_no_seed
        ] )
    ]
;;
