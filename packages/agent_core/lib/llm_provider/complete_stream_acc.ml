(** Sequential effect shell for the pure stream state machine. *)

type stream_acc = { state : Complete_stream_state.t ref }

let create_stream_acc () = { state = ref Complete_stream_state.empty }
let message_stopped acc = Complete_stream_state.message_stopped !(acc.state)
let stream_failed acc = Complete_stream_state.has_failed !(acc.state)
let failure acc = Complete_stream_state.failure !(acc.state)

let resolve_event acc event =
  let state, resolution =
    Complete_stream_state.transition_with_resolution !(acc.state) event
  in
  acc.state := state;
  resolution
;;

let is_tool_use_at acc index = Complete_stream_state.is_tool_use_at !(acc.state) index

let accumulate_event acc event =
  let (_ : Types.stream_event_resolution) = resolve_event acc event in
  ()
;;

let finalize_stream_acc acc =
  match Complete_stream_state.finalize !(acc.state) with
  | Complete_stream_state.Completed response -> Ok response
  | Complete_stream_state.Failed failure -> Error failure
;;
