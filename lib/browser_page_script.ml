(* Fixed observation script shared by the native browser reader's callers.
   Selectors are generated from the observed DOM, never inferred from text. *)

(* A text read: the page's visible text up to [arguments[0]] Unicode code
   points, with its full length so a reader knows what was cut. *)
let text =
  "const text=document.body?.innerText ?? ''; const chars=Array.from(text); return {url:location.href,title:document.title,text:chars.slice(0,arguments[0]).join(''),chars:chars.length,truncated:chars.length>arguments[0]};"

(* A text read that has the address of each link beside its words. It reads
   this document alone, never a frame in it. *)
let linked_text = Browser_script_source.page_linked_text

(* A read that answers for the whole document. A connection that does not
   wait for the parser runs its body through this, so a document still being
   parsed is refused instead of answered with the part that exists so far. *)
let parsed body = "if (document.readyState === 'loading') return {documentLoading:true};\n" ^ body

(* A read of what the page shows so far, which says when more may follow. *)
let shown body =
  Browser_script_source.say_loading ^ "return sayLoading((function(){\n" ^ body ^ "\n}).apply(null, arguments));"

let document_loading_refused = "the document is still loading; read it again"

(* The document identity and viewport a capture compares before and after
   the screenshot. It reads no page text. Needs the scene runtime. *)
let capture_state = "return {url:location.href,title:document.title,viewport:browserScene({mode:'viewport'})};"

(* What a text read returns when it names no cap, and the most it returns. *)
let default_text_chars = 50_000
let max_text_chars = 100_000

let text_cap_refused = Printf.sprintf "maxChars must be between 1 and %d" max_text_chars

let text_cap requested =
  let cap = match requested with Some cap -> cap | None -> default_text_chars in
  if cap < 1 || cap > max_text_chars then Error text_cap_refused else Ok cap
;;

let elements = Browser_script_source.page_elements

(* The browser's CSS engine validates syntax; boundary parsing validates types. *)
let css_filter_of_json key = function
  | None -> Ok None
  | Some (`String "") -> Error (key ^ " must be a non-empty CSS selector")
  | Some (`String selector) -> Ok (Some selector)
  | Some _ -> Error (key ^ " must be a CSS selector string")
;;

let elements_filter_of_json field =
  let open Result.Syntax in
  let* within = css_filter_of_json "within" (field "within") in
  let* selector = css_filter_of_json "selector" (field "selector") in
  Ok Browser_lane.{within; selector}
;;

(* [answer_limit_units] is what one answer of the connection holds. A longer
   inventory leaves its largest values out and names them. *)
let elements_args ~answer_limit_units filter =
  `Assoc (Browser_lane.elements_filter_fields filter @ ["answerLimit", `Int answer_limit_units])

(* An extension may still run an older background script after its files were
   updated. Never pass its unfiltered controls on as a filtered answer. *)
let check_scoped_elements ~(filter : Browser_lane.elements_filter) reply =
  let fields = match reply with `Assoc fields -> fields | _ -> [] in
  let rec check = function
    | [] -> Ok reply
    | (key, requested) :: rest ->
        (match requested with
         | None -> check rest
         | Some value ->
             match List.assoc_opt key fields, List.assoc_opt (key ^ "Matches") fields with
             | Some (`String applied), Some (`Int count) when applied = value && count >= 0 -> check rest
             | _ -> Error ("the connected browser did not confirm " ^ key)) in
  check ["within", filter.within; "selector", filter.selector]
;;
