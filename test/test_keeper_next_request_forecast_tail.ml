(* RFC keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3d5c: over a
   checkpoint tail, the turn's first-request forecast gives the whole
   history's answer, its atoms counted from the tail's first, or names the
   position before the tail that the whole history needs. Each case tries
   every base that opens an atom and compares the two answers in message
   numbers. *)

open Alcotest
open Masc
module T = Agent_core.Types
module Window = Runtime_model_input_tail_window
module Forecast = Keeper_next_request_forecast
module Front = Keeper_carried_front
module Ledger = Keeper_model_input_ledger
module Point = Keeper_covered_point

let keeper_name = "forecast-tail"
let trace_id = "forecast-tail-trace"
let runtime_id = "forecast-tail-runtime"
let text role body = T.make_message ~role [ T.Text body ]

let tool_round id : T.message list =
  [ { T.origin = Llm_provider.Types.Conversation
    ; role = T.Assistant
    ; content = [ T.ToolUse { id; name = "masc_probe"; input = `Assoc [] } ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  ; { T.origin = Llm_provider.Types.Conversation
    ; role = T.Tool
    ; content =
        [ T.ToolResult
            { tool_use_id = id
            ; content = "ok"
            ; outcome = T.Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; name = None
    ; tool_call_id = Some id
    ; metadata = []
    }
  ]
;;

(* Messages 0 to 10. The tool results, 2 and 8, join the atom their call
   opens, so no tail starts there. *)
let history =
  [ text T.User "Build the patch." ]
  @ tool_round "c1"
  @ [ text T.Assistant "The build passed."
    ; text T.User "Ship it."
    ; text T.Assistant "Shipped."
    ; text T.User "Check the deploy."
    ]
  @ tool_round "c2"
  @ [ text T.Assistant "The deploy is green."; text T.User "Next task." ]
;;

let whole = Window.openings history

let bases =
  List.filter
    (fun message -> Option.is_some (Window.atom_opened_by whole ~message))
    (List.init (List.length history) Fun.id)
;;

let rec drop n = function
  | _ :: rest when n > 0 -> drop (n - 1) rest
  | list -> list
;;

let atom_of message =
  match Window.atom_opened_by whole ~message with
  | Some atom -> atom
  | None -> fail (Printf.sprintf "message %d opens no atom" message)
;;

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let with_workspace f () =
  let base = Filename.temp_file "forecast-tail" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> rm_rf base)
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Ledger.Table.For_testing.reset ();
  Fun.protect
    ~finally:(fun () ->
      Ledger.Table.For_testing.reset ();
      Fs_compat.clear_fs ())
    (fun () -> f ~config:(Workspace.default_config base))
;;

let turn_log_ends_after config closed_messages =
  Masc_test_deps.start_turn_log ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_name
    ~trace_id ~closed_messages
;;

(* The runtime's last request carried from the atom message [front] opens
   to the end of the history. *)
let ledger_from ~front =
  let first_atom = atom_of front in
  let atom_count = Window.openings_atom_count whole in
  let digest_at = Window.opening_digest whole in
  let ends =
    match digest_at first_atom, digest_at (atom_count - 1) with
    | Some front_digest, Some end_digest -> Ledger.Carried_atoms { front_digest; end_digest }
    | None, (Some _ | None) | Some _, None -> fail "the history opens both ends"
  in
  let request : Ledger.request =
    { prefix_digest = "forecast-tail-prefix"
    ; first_atom
    ; atom_count
    ; ends
    ; tail_bytes = 100
    ; turn_context = false
    ; turn_boundary = None
    ; finished_turn = Ledger.Carried_whole
    ; demote_before = 0
    ; working_state = None
    }
  in
  ignore
    (Ledger.Table.observe ~keeper_name ~runtime_id ~session_id:trace_id ~openings:whole ~request
       ~usage:(Some { Ledger.input_tokens = 1_000; cache_read_input_tokens = None })
     : Ledger.observation)
;;

let recorded ~transmitted_atoms model_input_front : Turn_record.t =
  let window =
    { Turn_record.transmitted_atoms; measurement = Turn_record.Wire_shape; model_input_front }
  in
  { request_observations = []
  ; execution_ids = []
  ; keeper = keeper_name
  ; agent_name = "forecast-tail-agent"
  ; turn_kind = Turn_record.Direct
  ; trace_id
  ; absolute_turn = 3
  ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:3
  ; blocks = []
  ; input_components = None
  ; tool_surface_ref = None
  ; runtime_profile = runtime_id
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
  ; response_observed_model_input = Some { runtime_profile = runtime_id; window }
  ; refused_model_input = None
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
  ; ts = 1_787_600_000.
  }
;;

(* The newest response carried from the atom message [message] opens. *)
let seed_at message =
  match Window.opening_witness whole (atom_of message) with
  | Some witness -> recorded ~transmitted_atoms:2 (Model_input_front.Stored.At_atom witness)
  | None -> fail "the history opens the atom"
;;

let empty_history_seed = recorded ~transmitted_atoms:0 Model_input_front.Stored.Empty_history

(* The Memory writer's read end after [closed_messages] closed messages, as
   the turn reads it over the history a tail of [first_message] holds. *)
let read_end ~closed_messages ~first_message =
  let view : Librarian_writer.view =
    { turn_log = Keeper_turn_log.Log_id.fresh ()
    ; turn_log_offset = 0
    ; covers_through = Librarian_log.Through { line = 0; within = Librarian_log.Whole }
    ; covered =
        { Keeper_turn_log.trace = trace_id
        ; closed_messages
        ; session = "forecast-tail-session"
        ; history_bytes = 0
        ; internal_bytes = 0
        ; chat_bytes = 0
        ; external_rows = 0
        }
    ; working_state = Some "Shipping the patch."
    }
  in
  let openings = Window.openings_from ~first_message (drop first_message history) in
  Keeper_turn_continuity.continuity_of_read
    (Ok
       (Point.of_view ~trace_id ~openings
          ~unread_lines:(fun ~line:(_ : int) ~within:(_ : Librarian_log.within) ->
            Point.No_reset { read_through = None })
          view))
;;

let reads ~config ~seeds ?read_end_after first_message =
  let reads =
    Forecast.read_range ~config ~keeper_name ~trace_id ~first_message (drop first_message history)
  in
  let reads =
    { reads with
      Forecast.seed_read =
        lazy
          (Front.seed_read_of_rows ~trace_id ~runtime_id ~openings:reads.Forecast.openings
             (List.map Turn_record.to_json seeds))
    }
  in
  match read_end_after with
  | None -> reads
  | Some closed_messages ->
    let continuity, continuity_note = read_end ~closed_messages ~first_message in
    { reads with Forecast.continuity; continuity_note }
;;

(* A request in message numbers: the atoms it names are counted from the
   list's first, which a tail and the whole history count differently. *)
let in_messages (reads : Forecast.range_reads) (request : Forecast.first_request) =
  let at atom =
    match Window.message_of_position reads.openings atom with
    | Some message -> Printf.sprintf "message %d" message
    | None -> "the end"
  in
  check bool "where the range opens is known before a message is measured" false
    (Lazy.is_val request.carried);
  let carried = Lazy.force request.carried in
  check int "the measured range opens at the same atom" request.start_atom carried.first_atom;
  let origin =
    match carried.origin with
    | Front.Carried source -> "carried from " ^ Front.source_to_string source
    | Front.Covered { end_atom } -> "covered to " ^ at end_atom
    | Front.Turn_start { end_atom } -> "turn start at " ^ at end_atom
    | Front.Turn_start_unknown { reason = _ } -> "unknown turn start"
  in
  let ledger_front =
    match request.ledger_front with
    | None -> "no ledger front"
    | Some seed ->
      Printf.sprintf "ledger front at %s, %s" (at seed.first_atom)
        (Yojson.Safe.to_string (Model_input_front.to_json seed.front))
  in
  let system_front =
    match
      Keeper_turn_system.front ~digest_at:reads.digest_at ~first_atom:carried.first_atom
        ~previous:request.ledger_front
    with
    | Keeper_turn_system.Same_front -> "same front"
    | Keeper_turn_system.Moved_front -> "moved front"
    | Keeper_turn_system.No_previous_request -> "no previous request"
  in
  String.concat "; "
    [ "from " ^ at carried.first_atom
    ; Printf.sprintf "%d atoms" carried.kept_atoms
    ; Printf.sprintf "%d bytes" carried.transmitted_bytes
    ; Printf.sprintf "preamble %s"
        (Option.fold ~none:"none" ~some:string_of_int carried.preamble_bytes)
    ; Printf.sprintf "counted %s"
        (Option.fold ~none:"none" ~some:string_of_int carried.counted_tokens)
    ; origin
    ; ledger_front
    ; system_front
    ]
;;

type outcome =
  | Same
  | Whole of Forecast.whole_history_required
  | Differs of
      { whole : string
      ; tail : string
      }

let outcome_t =
  testable
    (fun fmt -> function
       | Same -> Format.pp_print_string fmt "same"
       | Whole reason ->
         Format.fprintf fmt "whole: %s" (Forecast.whole_history_required_to_string reason)
       | Differs { whole; tail } -> Format.fprintf fmt "differs: whole %s; tail %s" whole tail)
    ( = )
;;

let outcomes ~config ?(seeds = []) ?read_end_after () =
  let whole_reads = reads ~config ~seeds ?read_end_after 0 in
  let whole =
    in_messages whole_reads
      (Forecast.first_request ~keeper_name ~trace_id ~runtime_id whole_reads)
  in
  List.map
    (fun base ->
       let tail_reads = reads ~config ~seeds ?read_end_after base in
       match Forecast.first_request_after ~keeper_name ~trace_id ~runtime_id tail_reads with
       | Forecast.Whole_history_required reason -> Whole reason
       | Forecast.First_request request ->
         let tail = in_messages tail_reads request in
         if String.equal tail whole then Same else Differs { whole; tail })
    bases
;;

let boundary closed_messages = Whole (Forecast.Turn_boundary_before_base { closed_messages })
let ledger = Whole Forecast.Ledger_before_base
let seed message = Whole (Forecast.Seed_before_base { message })
let read_end_before closed_messages = Whole (Forecast.Read_end_before_base { closed_messages })

let test_the_bases_are_the_messages_that_open_an_atom () =
  check (list int) "every message but the tool results" [ 0; 1; 3; 4; 5; 6; 7; 9; 10 ] bases
;;

let test_a_tail_past_the_turn_log_end_needs_the_whole_history =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  check (list outcome_t) "the range starts at the boundary while the tail holds it"
    [ Same; Same; Same; Same; Same; Same; boundary 6; boundary 6; boundary 6 ]
    (outcomes ~config ())
;;

let test_a_tail_with_no_turn_ended_needs_the_whole_history =
  with_workspace
  @@ fun ~config ->
  check (list outcome_t) "with no unit, the boundary is message 0"
    [ Same; boundary 0; boundary 0; boundary 0; boundary 0; boundary 0; boundary 0; boundary 0
    ; boundary 0 ]
    (outcomes ~config ())
;;

let test_a_tail_past_the_ledger_front_needs_the_whole_history =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  ledger_from ~front:4;
  check (list outcome_t) "the range starts at the ledger's front while the tail holds it"
    [ Same; Same; Same; Same; ledger; ledger; boundary 6; boundary 6; boundary 6 ]
    (outcomes ~config ())
;;

let test_a_tail_past_the_recorded_front_needs_the_whole_history =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  check (list outcome_t) "the range starts at the seed while the tail holds it"
    [ Same; Same; Same; seed 3; seed 3; seed 3; boundary 6; boundary 6; boundary 6 ]
    (outcomes ~config ~seeds:[ seed_at 3 ] ())
;;

let test_a_seed_the_range_does_not_read_needs_nothing_before_the_tail =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  ledger_from ~front:4;
  check (list outcome_t) "a holding ledger with no read end leaves the seed unread"
    [ Same; Same; Same; Same; ledger; ledger; boundary 6; boundary 6; boundary 6 ]
    (outcomes ~config ~seeds:[ seed_at 1 ] ())
;;

let test_an_empty_history_front_needs_the_whole_history_past_message_0 =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  check (list outcome_t) "an empty-history front names message 0"
    [ Same; seed 0; seed 0; seed 0; seed 0; seed 0; boundary 6; boundary 6; boundary 6 ]
    (outcomes ~config ~seeds:[ empty_history_seed ] ())
;;

let test_a_tail_past_the_read_end_needs_the_whole_history =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  check (list outcome_t) "the working state rides from the read end while the tail holds it"
    [ Same; Same; Same; Same; Same; read_end_before 5; read_end_before 5; read_end_before 5
    ; read_end_before 5 ]
    (outcomes ~config ~read_end_after:5 ())
;;

(* Under a read end the range reads the seed even when a ledger holds, so
   the tail asks for the whole history when the seed is before the base. The
   seed cannot move a start that a read end covers past it, so the ask is
   wider than the answer needs; the S3f loader keeps the seed in the tail. *)
let test_a_read_end_reads_the_seed_under_a_holding_ledger =
  with_workspace
  @@ fun ~config ->
  turn_log_ends_after config 6;
  ledger_from ~front:4;
  check (list outcome_t) "read end, ledger and seed, each while the tail holds it"
    [ Same; Same; seed 1; seed 1; ledger; read_end_before 5; read_end_before 5; read_end_before 5
    ; read_end_before 5 ]
    (outcomes ~config ~seeds:[ seed_at 1 ] ~read_end_after:5 ())
;;

let () =
  run "keeper next request forecast tail"
    [ ( "first request after a base"
      , [ test_case "the bases are the messages that open an atom" `Quick
            test_the_bases_are_the_messages_that_open_an_atom
        ; test_case "a tail past the turn log end needs the whole history" `Quick
            test_a_tail_past_the_turn_log_end_needs_the_whole_history
        ; test_case "a tail with no turn ended needs the whole history" `Quick
            test_a_tail_with_no_turn_ended_needs_the_whole_history
        ; test_case "a tail past the ledger front needs the whole history" `Quick
            test_a_tail_past_the_ledger_front_needs_the_whole_history
        ; test_case "a tail past the recorded front needs the whole history" `Quick
            test_a_tail_past_the_recorded_front_needs_the_whole_history
        ; test_case "a seed the range does not read needs nothing before the tail" `Quick
            test_a_seed_the_range_does_not_read_needs_nothing_before_the_tail
        ; test_case "an empty-history front needs the whole history past message 0" `Quick
            test_an_empty_history_front_needs_the_whole_history_past_message_0
        ; test_case "a tail past the read end needs the whole history" `Quick
            test_a_tail_past_the_read_end_needs_the_whole_history
        ; test_case "a read end reads the seed under a holding ledger" `Quick
            test_a_read_end_reads_the_seed_under_a_holding_ledger
        ] )
    ]
;;
