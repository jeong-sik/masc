module Types = Masc.Keeper_memory_os_types
module Render = Masc.Keeper_memory_os_render

let fact ~claim =
  Types.observed
    ~claim
    ~category:Types.Fact
    ~now:1_000_000_000.0
    ~origin:{ Types.kind = Types.Authored; trace_id = "" }
;;

let contains ~needle haystack =
  let needle_length = String.length needle in
  let haystack_length = String.length haystack in
  let rec loop index =
    if index + needle_length > haystack_length
    then false
    else if String.equal
      (String.sub haystack index needle_length)
      needle
    then true
    else loop (index + 1)
  in
  needle_length = 0 || loop 0
;;

(* A recalled fact carries its own memory_id so the keeper can retract it by
   that id. The id shown must be the same identity the retraction surface
   validates with. *)
let test_render_fact_embeds_the_memory_id () =
  let fact = fact ~claim:"task-195 is blocked by the openssl link drift" in
  let rendered = Render.render_fact fact in
  let expected_id = Types.memory_id fact in
  Alcotest.(check bool) "rendered fact embeds its memory_id" true
    (contains ~needle:("id=" ^ expected_id) rendered);
  Alcotest.(check bool) "rendered fact keeps its claim" true
    (contains ~needle:fact.claim rendered);
  Alcotest.(check bool) "rendered fact names its category" true
    (contains ~needle:"category=" rendered)
;;

(* Two facts render one id each, in order. *)
let test_render_facts_embeds_every_id () =
  let facts = [ fact ~claim:"first"; fact ~claim:"second" ] in
  let rendered = Render.render_facts facts in
  List.iter
    (fun fact ->
       Alcotest.(check bool) "every fact embeds its memory_id" true
         (contains ~needle:("id=" ^ Types.memory_id fact) rendered))
    facts
;;

let () =
  Alcotest.run
    "keeper_memory_os_render"
    [ ( "renderf"
      , [ Alcotest.test_case "render_fact embeds the memory_id" `Quick test_render_fact_embeds_the_memory_id
        ; Alcotest.test_case "render_facts embeds every id" `Quick test_render_facts_embeds_every_id
        ] )
    ]
;;
