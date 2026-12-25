open Agent_core_test_deps
open Llm_provider
open Inline_reasoning_split

(* Bytes with their type: the comparison does not depend on where the
   transport cut the stream. *)
let typed_bytes segments =
  List.concat_map
    (function
      | Text bytes -> List.map (fun byte -> `Spoken byte) (List.of_seq (String.to_seq bytes))
      | Reasoning bytes ->
        List.map (fun byte -> `Thought byte) (List.of_seq (String.to_seq bytes)))
    segments
;;

let split pieces =
  let state = create () in
  let fed = List.concat_map (feed_segments state) pieces in
  fed @ flush_segments state
;;

let rules =
  [ holds "ordered segments preserve text reasoning text within one delta" (fun () ->
      feed_segments (create ()) "A<think>B</think>C<think>D</think>E"
      = [Text "A"; Reasoning "B"; Text "C"; Reasoning "D"; Text "E"])
  ; holds "every two-cut partition preserves typed bytes including partial tags" (fun () ->
      let cases =
        [ ( "A<think>B</think>C<think>D</think>E"
          , [ Text "A"; Reasoning "B"; Text "C"; Reasoning "D"; Text "E" ] )
        ; "<think>unfinished</thi", [ Reasoning "unfinished</thi" ]
        ; "literal<thi", [ Text "literal<thi" ]
        ; "plain</think>reply", [ Text "plain</think>reply" ]
        ; "<think></think>reply", [ Text "reply" ]
        ]
      in
      List.for_all
        (fun (input, expected) ->
           let len = String.length input in
           let pieces first second =
             [ String.sub input 0 first
             ; String.sub input first (second - first)
             ; String.sub input second (len - second)
             ]
           in
           List.for_all
             (fun first ->
                List.for_all
                  (fun offset -> typed_bytes (split (pieces first (first + offset))) = typed_bytes expected)
                  (List.init (len - first + 1) Fun.id))
             (List.init (len + 1) Fun.id))
        cases)
  ; holds "one-byte fragments preserve UTF-8 bytes and flush only once" (fun () ->
      let input = "앞<think>생각</think>뒤" in
      let state = create () in
      let fed =
        List.concat_map
          (fun byte -> feed_segments state (String.make 1 byte))
          (List.of_seq (String.to_seq input))
      in
      let flushed = flush_segments state in
      typed_bytes (fed @ flushed)
      = typed_bytes [ Text "앞"; Reasoning "생각"; Text "뒤" ]
      && flush_segments state = [])
  ]
;;

let suites = [ "inline_reasoning_split", rules ]
