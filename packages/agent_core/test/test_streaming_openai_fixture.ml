open Llm_provider.Types

module S = Llm_provider.Streaming

module OW = Llm_provider.Openai_wire

let expect_reported_start ?(id="c") ?(model="m") = function
  | MessageStart {id=reported_id;model=reported_model;usage} :: events ->
      Alcotest.(check string) "reported response id" id reported_id;
      Alcotest.(check string) "reported response model" model reported_model;
      Alcotest.(check bool) "usage stays on its existing delta" true (Option.is_none usage);
      Alcotest.(check bool) "one response prelude" false
        (List.exists (function MessageStart _ -> true | _ -> false) events);
      events
  | _ -> Alcotest.fail "expected one reported response prelude before content"
;;

let idless_openai_tool_start () =
  let state = S.create_openai_stream_state () in
  let events, _ =
    S.openai_chunk_to_events
      state
      { chunk_id = "same-provider-chunk"
      ; chunk_model = "model"
      ; delta_content = None
      ; delta_refusal = false
      ; delta_reasoning = None
      ; delta_reasoning_details = None
      ; delta_tool_calls =
          [ { OW.tc_index = 0
            ; tc_id = None
            ; tc_name = Some "lookup"
            ; tc_arguments = Some (OW.Args_fragment {|{"q":"same"}|})
            }
          ]
      ; delta_images = []
      ; finish_reason = None
      ; chunk_usage = None
      ; chunk_timings = None
      ; chunk_upstream_provider = None
      }
  in
  match events with
  | [ MessageStart {id="same-provider-chunk";model="model";usage=None}
    ; ContentBlockStart { index = 0; content_type = "tool_use"; tool_id = Some id; _ }
    ; ContentBlockDelta { index = 0; delta = InputJsonDelta _ }
    ] -> id, state, events
  | _ -> Alcotest.fail "expected id-less call to receive one identity at block start"
;;
