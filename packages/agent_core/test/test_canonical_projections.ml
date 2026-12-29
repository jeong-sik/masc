(** Tests for the canonical type projections exposed on AGENT_CORE ADTs:
    - [Response_shape.summarize_blocks] (the content-block-list core of
      [summarize]).
    - [Types.total_tokens] (billable token pair on [api_usage]). *)

open Alcotest
open Llm_provider

let mk_image () =
  Types.Image { media_type = "image/png"; source = Types.Base64 "AAAA" }
;;

(* summarize_blocks folds a bare content_block list into the redacted shape. *)
let test_summarize_blocks_counts () =
  let blocks =
    [ Types.Text "  e\u{0301}한😀  "
    ; Types.Thinking { signature = None; content = "A한😀" }
    ; Types.RedactedThinking "opaque"
    ; Types.Text "   " (* whitespace-only: trimmed to 0 chars *)
    ; mk_image ()
    ]
  in
  let t = Response_shape.summarize_blocks blocks in
  check int "text_blocks" 2 t.Response_shape.text_blocks;
  check int "trimmed bytes" 10 t.Response_shape.text_bytes;
  check (option int) "combining marks are scalar values" (Some 4) t.text_codepoints;
  check int "thinking_blocks" 1 t.Response_shape.thinking_blocks;
  check int "thinking bytes" 8 t.Response_shape.thinking_bytes;
  check (option int) "thinking code points" (Some 3) t.thinking_codepoints;
  check int "redacted_thinking_blocks" 1 t.Response_shape.redacted_thinking_blocks;
  check int "image_count" 1 t.Response_shape.image_count;
  check int "distinct content_kinds" 4 (List.length t.Response_shape.content_kinds);
  let damaged = Response_shape.summarize_blocks
    (Types.Thinking { signature = None; content = "\255" } :: blocks) in
  check int "count all observed bytes" 9 damaged.thinking_bytes;
  check (option int) "no repaired scalar count" None damaged.thinking_codepoints;
  check (option int) "visible text stays independently measured" (Some 4) damaged.text_codepoints
;;

(* The empty list yields all-zero counts. *)
let test_summarize_blocks_empty () =
  let t = Response_shape.summarize_blocks [] in
  check int "text_blocks" 0 t.Response_shape.text_blocks;
  check int "thinking_blocks" 0 t.Response_shape.thinking_blocks;
  check int "tool_use_count" 0 t.Response_shape.tool_use_count;
  check int "content_kinds" 0 (List.length t.Response_shape.content_kinds)
;;

(* total_tokens sums the billable pair and excludes cache tokens. *)
let test_total_tokens () =
  let u =
    { Types.input_tokens = 10
    ; output_tokens = 5
    ; cache_creation_input_tokens = 100
    ; cache_read_input_tokens = 200
    ; cost_usd = Some 0.01
    }
  in
  check int "input + output, cache excluded" 15 (Types.total_tokens u);
  check int "zero usage totals zero" 0 (Types.total_tokens Types.zero_api_usage)
;;

let () =
  run
    "canonical_projections"
    [ ( "response_shape"
      , [ test_case "summarize_blocks counts" `Quick test_summarize_blocks_counts
        ; test_case "summarize_blocks empty" `Quick test_summarize_blocks_empty
        ] )
    ; "usage", [ test_case "total_tokens" `Quick test_total_tokens ]
    ]
;;
