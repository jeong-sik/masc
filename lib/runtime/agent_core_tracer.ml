module Tracing = Agent_core.Tracing

(* A model call leaves this process, which is what [Client] tells a trace
   viewer. Everything else happens here. *)
let kind : Tracing.span_kind -> Opentelemetry.Span.kind = function
  | Api_call -> Span_kind_client
  | Agent_run | Tool_exec | Hook_invoke -> Span_kind_internal
;;

module Tracer = struct
  let with_span (span : Tracing.span) f =
    Otel_spans.with_span
      ~name:(Tracing.span_kind_to_string span.kind ^ "/" ^ span.name)
      ~kind:(kind span.kind)
      ~attrs:
        [ Otel_genai.Attr_key.gen_ai_agent_name, `String span.agent_name
        ; "agent_core.turn", `Int span.turn
        ]
      (fun _span_context -> f ())
  ;;

  let trace_context_headers () =
    Otel_trace_context.from_ambient ()
    |> Option.map (fun traceparent -> Otel_trace_context.header_name, traceparent)
    |> Option.to_list
  ;;
end

let tracer : Tracing.t = (module Tracer)
