module Exact = Agent_core.Exact_output
module Fact = World_memory_types
module Miss = Memory_reader_failure
module Registry = Runtime_exact_output_registry
module Shape = Argument_shape
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk
open Result.Syntax

type refusal =
  | Lane_off
  | No_model
  | Every_model_resting
  | Too_large
  | Access_changed
  | No_answer
  | Instructions_unreadable

let refusal_text = function
  | Lane_off -> "Questions about shared memory are off in this workspace. query searches it by words."
  | No_model -> "No model can take a question about shared memory now. query searches it by words."
  | Every_model_resting ->
    "Every model that takes questions about shared memory is resting now. query searches it by words."
  | Too_large ->
    "No model for shared memory reads this much at once, even with a single memory. A shorter \
     question may fit. query searches it by words."
  | Access_changed ->
    "Access to a shared memory on the list changed, or could not be confirmed, while the question \
     waited. Nothing more was sent. Asked again, the question uses the access of that moment."
  | No_answer ->
    "The models gave no usable answer, so whether a shared memory helps is unknown. query searches \
     by words."
  | Instructions_unreadable ->
    "The instructions for reading shared memory cannot be loaded. query searches it by words."
;;

let lane = Standalone_lane.Workspace_memory_reader

let warn ~keeper_name detail = Log.Keeper.warn ~keeper_name "shared memory reader: %s" detail

let slots ~keeper_name =
  let unavailable detail =
    warn ~keeper_name detail;
    Error No_model
  in
  match Registry.await_current () with
  | Error error -> unavailable (Registry.publication_error_to_string error)
  | Ok registry ->
    (match Registry.resolve_lane registry ~lane_id:(Standalone_lane.to_id lane) with
     | Ok resolved ->
       (match Slots.of_resolved_lane resolved with
        | [] -> Error No_model
        | _ :: _ as slots -> Ok slots)
     | Error (Registry.Exact_lane_off _ | Registry.Exact_lane_unconfigured _) -> Error Lane_off
     | Error (Registry.No_admitted_lane_slots _ as error) ->
       unavailable (Registry.lane_resolution_error_to_string error))
;;

(* --- What the model is asked and what it may answer --- *)

(* The store gives the last changed fact first. In that order one change moves
   every line, and no provider could reuse the start of the last request. *)
let in_written_order facts =
  List.sort
    (fun (a : Fact.world_fact) (b : Fact.world_fact) ->
       match Int.compare a.created_seq b.created_seq with
       | 0 -> String.compare a.fact_id b.fact_id
       | order -> order)
    facts
;;

(* The list stands behind the instructions and not beside the question: the
   claude command keeps what it has read of its instructions for the next
   question, and reads a message anew each time.

   Each memory goes under its number as a JSON string, so no memory can pass for
   another number or for the instructions, and the list takes fewer tokens than
   a row of fields for each. *)
let with_list ~instructions memories =
  let numbered i (fact : Fact.world_fact) = string_of_int (i + 1), `String fact.claim in
  let list = `Assoc [ "memories", `Assoc (List.mapi numbered (Array.to_list memories)) ] in
  instructions ^ "\n\n" ^ Yojson.Safe.to_string list
;;

let message question = Yojson.Safe.to_string (`Assoc [ "question", `String question ])

(* How many memories there are is checked here and not said in the schema: some
   providers put the schema ahead of the message, where a new number would
   spoil the cached list. *)
let answer memories =
  let numbers =
    Shape.many (Shape.whole ~least:1 ~most:Shape.largest)
    |> Shape.marked ("uniqueItems", `Bool true)
    |> Shape.checked (fun numbers ->
      if List.exists (fun n -> n > Array.length memories) numbers
      then Error "names a number that is not in memories"
      else if List.compare_lengths (List.sort_uniq Int.compare numbers) numbers <> 0
      then Error "names a memory twice"
      else Ok (List.map (fun n -> memories.(n - 1)) numbers))
  in
  Shape.closed (Shape.need "sources" numbers)
;;

(* --- One walk over the models of the job --- *)

(* A request waits for a seat, follows a model that gave no answer, or carries
   the second half of a list. The Keeper can lose a memory by then, so each one
   is checked when it is about to leave, and the walk ends there. Nothing is
   recorded around a dispatch, so no callback fails for another reason. *)
type withheld = Withheld

let proceed (_ : 'a) : (unit, withheld) result = Ok ()

let refusal_of_stop ~keeper_name (stop : (Miss.rejection, withheld, Slots.no_wait_end) Slots.stop) =
  let ended detail =
    warn ~keeper_name detail;
    No_answer
  in
  match stop with
  | Slots.Record_failed Withheld -> Access_changed
  | Slots.Wait_ended _ -> .
  | Slots.Http_unstartable { slot_id; reason } -> ended (slot_id ^ ": " ^ reason)
  | Slots.Http_stopped
      { slot_id; error = Exact.Flow_execution_terminal { cause; prior_rejections = _ } } ->
    (match cause with
     | Exact.Flow_before_measurement_dispatch_callback_failed { cause = Withheld; _ }
     | Exact.Flow_measurement_terminal_callback_failed { cause = Withheld; _ }
     | Exact.Flow_before_dispatch_callback_failed { cause = Withheld; _ }
     | Exact.Flow_before_advance_callback_failed { cause = Withheld; _ } -> Access_changed
     | Exact.Flow_attempt_already_started _
     | Exact.Flow_attempt_start_failed _
     | Exact.Flow_measurement_start_failed _
     | Exact.Flow_candidates_exhausted _
     | Exact.Flow_exact_execution_failed _ -> ended (slot_id ^ ": the request was stopped"))
  | Slots.Http_stopped { slot_id; error = Exact.Flow_semantic_candidates_exhausted _ } ->
    ended (slot_id ^ ": the request was stopped")
;;

(* What a model picked, and the slot it answered from. *)
let ask ~keeper_name ~net ~clock ~base_path ~slots ~instructions ~may_send ~question memories =
  let system = with_list ~instructions memories in
  let prompt = message question in
  let shape = answer memories in
  let decode json =
    Shape.read shape "the answer" json
    |> Result.map_error (fun (_ : string) -> Miss.Invalid)
  in
  let validate_http success =
    match decode (Exact.flow_success_output success).output with
    | Ok picked -> Exact.Accept picked
    | Error rejection -> Exact.Reject_and_advance rejection
  in
  let before_sending () =
    if may_send (Array.to_list memories) then Ok () else Error Withheld
  in
  let walk () =
    Slots.walk
      ~codex_tools:`None
      ~net
      ~clock
      ~base_dir:base_path
      ~caller:(Standalone_lane.Standalone lane)
      ~messages:[ Llm_provider.Types.system_msg system; Llm_provider.Types.user_msg prompt ]
      ~requirement:
        (Exact.make_output_requirement
           ~schema:(Shape.schema shape)
           ~minimum_guarantee:Exact.Json_syntax)
      ~cli_request:(Some { Slots.system_prompt = system; prompt })
      ~before_measurement_dispatch:(fun (_ : Exact.flow_measurement_receipt) -> before_sending ())
      ~on_measurement_terminal:proceed
      ~before_dispatch:(fun (_ : Exact.flow_attempt_receipt) -> before_sending ())
      ~validate_http
      ~validate_cli:decode
      ~before_cli_visit:(fun ~runtime_id:(_ : string) -> before_sending ())
      ~on_failed:(fun ~failed:_ -> proceed ())
      ~on_advance:(fun ~failed:_ ~next:(_ : Slots.t) -> proceed ())
      slots
  in
  match Memory_lane_usage.observe Memory_lane_usage.Pick_memories walk with
  | Walk.Answered
      { slot = _; value = Slots.Http_answered { slot_id; success }; passed = _ } ->
    Ok (success.accepted, [ slot_id ])
  | Walk.Answered { slot = _; value = Slots.Cli_answered { runtime_id; accepted }; passed = _ } ->
    Ok (accepted, [ runtime_id ])
  | Walk.Stopped { slot = _; stop; passed = _ } -> Error (refusal_of_stop ~keeper_name stop)
  | Walk.Exhausted { passed; standing } ->
    let outcomes = Miss.collect passed in
    if Miss.input_too_large outcomes
    then Error Too_large
    else (
      (* The outcome names the kind of failure. Neither the question nor what a
         model wrote goes to the log. *)
      warn ~keeper_name
        ("no model answered: " ^ Miss.describe ~invalid:"answered no numbers of the list" outcomes);
      match standing with
      | Walk.Every_slot_resting -> Error Every_model_resting
      | Walk.Not_every_slot_resting -> Error No_answer)
;;

let halves memories =
  let middle = Array.length memories / 2 in
  Array.sub memories 0 middle, Array.sub memories middle (Array.length memories - middle)
;;

let pick ~keeper_name ~base_path ~may_send ~question facts =
  let* slots = slots ~keeper_name in
  match facts with
  | [] -> Ok []
  | _ :: _ ->
    let* net, clock =
      match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
      | Some net, Some clock -> Ok (net, clock)
      | None, _ | _, None -> Error No_model
    in
    let* instructions =
      Prompt_registry.render_prompt_template Prompt_names.workspace_memory_reader []
      |> Result.map_error (fun detail ->
        warn ~keeper_name detail;
        Instructions_unreadable)
    in
    let rec read memories =
      match
        ask ~keeper_name ~net ~clock ~base_path ~slots ~instructions ~may_send ~question memories
      with
      | Error Too_large when Array.length memories > 1 ->
        let first, rest = halves memories in
        let* first, first_slots = read first in
        let+ rest, rest_slots = read rest in
        first @ rest, first_slots @ rest_slots
      | ( Ok _
        | Error
            ( Too_large | Lane_off | No_model | Every_model_resting | Access_changed | No_answer
            | Instructions_unreadable ) ) as result -> result
    in
    let asked_at = Eio.Time.now clock in
    let+ picked, answered_by = read (Array.of_list (in_written_order facts)) in
    (* The Keeper has the question and the memories in its own result. Which
       model picked them is for the operator alone. *)
    Log.Keeper.info ~keeper_name "shared memory reader: %s picked %d of %d in %.1f s"
      (String.concat ", " answered_by) (List.length picked) (List.length facts)
      (Eio.Time.now clock -. asked_at);
    picked
;;
