module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module P = Patchbay_producer
module FC = Patchbay_first_class

let filter_name = function
  | P.Tool_name -> "TOOL_NAME"
  | P.Goal_id -> "GOAL_ID"
  | P.Verdict_approved -> "VERDICT_APPROVED"
  | P.Verdict_rejected -> "VERDICT_REJECTED"

let local_name = function
  | P.Panel_all -> "PANEL_ALL"
  | P.Panel_settled -> "PANEL_SETTLED"
  | P.Panel_degraded -> "PANEL_DEGRADED"
  | P.Walk_answered -> "WALK_ANSWERED"
  | P.Walk_blocked -> "WALK_BLOCKED"
  | P.Walk_failed -> "WALK_FAILED"

let enum name labels values =
  Schema.enum name
    ~values:(List.map (fun value -> Schema.enum_value (labels value) ~value) values)

let fields () =
  let filter = enum "PatchbaySignalFilter" filter_name P.all_of_signal_filter in
  let reference =
    enum "PatchbaySignalReference"
      (fun kind -> String.uppercase_ascii (FC.payload_ref_kind_to_string kind))
      FC.all_payload_ref_kinds
  in
  let signal =
    Schema.non_null
      (Schema.obj "PatchbaySignalFields"
         ~fields:
           [
             Schema.field "canNameActor" ~typ:(Schema.non_null Schema.bool)
               ~doc:"Whether a Keeper can be excluded as the event actor. A verdict's producer is separate."
               ~args:Arg.[] ~resolve:(fun _ (s : P.signal_fields) -> s.can_name_actor);
             Schema.field "filters"
               ~typ:(Schema.non_null (Schema.list (Schema.non_null filter)))
               ~args:Arg.[] ~resolve:(fun _ (s : P.signal_fields) -> s.filters);
             Schema.field "references"
               ~typ:(Schema.non_null (Schema.list (Schema.non_null reference)))
               ~args:Arg.[] ~resolve:(fun _ (s : P.signal_fields) -> s.references);
           ])
  in
  let cases = Schema.non_null (Schema.list signal) in
  let example_input =
    enum "PatchbayExampleInput"
      (fun input -> String.uppercase_ascii (P.example_input_name input))
      P.all_of_example_input
  in
  let output = enum "PatchbayLocalOutput" local_name P.all_of_local_output in
  let local =
    Schema.obj "PatchbayLocalSignal"
      ~fields:
        [
          Schema.field "output" ~typ:(Schema.non_null output) ~args:Arg.[]
            ~resolve:(fun _ (name, _) -> name);
          Schema.field "signalCases" ~typ:cases ~args:Arg.[]
            ~resolve:(fun _ (_, fields) -> fields);
        ]
  in
  ( Schema.field "signalCases" ~typ:cases ~args:Arg.[]
      ~doc:"One field set per distinct observer event shape. Host paths use writer, channel or effect rules instead."
      ~resolve:(fun _ (j : Patchbay_offered_jacks.out_jack_view) -> P.signal_cases j.jack),
    Schema.field "exampleInput" ~typ:example_input ~args:Arg.[]
      ~doc:"The example a concrete output accepts. Rehearsal rechecks access and availability."
      ~resolve:(fun _ (j : Patchbay_offered_jacks.out_jack_view) ->
        Option.map P.example_input (P.example j.jack)),
    Schema.field "localSignals" ~typ:(Schema.non_null (Schema.list (Schema.non_null local)))
      ~args:Arg.[] ~resolve:(fun _ _ -> P.local_signals) )
