(* See openai_stream_state.mli for module rationale. *)

module Blocks = Block_events
module Index_map = Map.Make (Int)

type thinking =
  | Not_thinking
  | Thinking_since of float
  | Thinking_done

type prelude =
  | Awaiting_reported_metadata
  | Reported_prelude_published
  | Output_without_prelude

type t =
  { blocks : Blocks.t
  ; thinking : thinking
  ; refusal_seen : bool
  ; prelude : prelude
  ; gemini_model : Model_id.t option
  ; response_id : string option
  ; response_items : Responses_item.t Index_map.t
  }

let with_blocks change t = { t with blocks = change t.blocks }
let emit event = with_blocks (Blocks.emit event)

let rec each read items t =
  match items with
  | [] -> Ok t
  | item :: rest -> Result.bind (read item t) (each read rest)
;;

(* {1 The reasoning clock} *)

let resume_thinking t =
  match t.thinking with
  | Thinking_since _ -> t
  | Not_thinking | Thinking_done ->
    { t with thinking = Thinking_since (Unix.gettimeofday ()) }
;;

let start_thinking t =
  match t.thinking with
  | Not_thinking -> resume_thinking t
  | Thinking_since _ | Thinking_done -> t
;;

let stop_thinking t =
  match t.thinking with
  | Thinking_since _ -> { t with thinking = Thinking_done }
  | Not_thinking | Thinking_done -> t
;;

(* {1 The stream} *)

type openai_stream_state =
  { mutable current : t
  ; provider : string
  ; model : string
  }

let create_openai_stream_state
      ?(provider = "")
      ?(model = "")
      ?(inline_reasoning = false)
      ?(preserve_inline_content = false)
      ()
  =
  { current =
      { blocks = Blocks.create ~inline_reasoning ~preserve_inline_content
      ; thinking = Not_thinking
      ; refusal_seen = false
      ; prelude = Awaiting_reported_metadata
      ; gemini_model = None
      ; response_id = None
      ; response_items = Index_map.empty
      }
  ; provider
  ; model
  }
;;

let thinking_complete stream ~before ~after =
  match before.thinking, after.thinking with
  | Thinking_since started, Thinking_done ->
    let thinking_duration_ms = (Unix.gettimeofday () -. started) *. 1000.0 in
    let { provider; model; current = _ } = stream in
    Some (Telemetry_event.Thinking_complete { provider; model; thinking_duration_ms })
  | Thinking_since _, (Not_thinking | Thinking_since _)
  | (Not_thinking | Thinking_done), (Not_thinking | Thinking_since _ | Thinking_done) ->
    None
;;

let advance stream read =
  let before = stream.current in
  match read before with
  | Error refusal -> [ refusal ], None
  | Ok after ->
    let events, blocks = Blocks.take_events after.blocks in
    stream.current <- { after with blocks };
    events, thinking_complete stream ~before ~after
;;
