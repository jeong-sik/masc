type t =
  | Text of string
  | Element of {
      namespace : string;
      name : string;
      attributes : ((string * string) * string) list;
      children : t list;
    }

let node_of_text parts = Text (String.concat "" parts)

let node_of_element (namespace, name) attributes children =
  Element { namespace; name; attributes; children }

(* HTML parsing adjustments, not XML case folding. Markup 1.0.3 leaves these
   attribute tokens lowercased and exposes foreign prefixes as namespaces.
   https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-attributes *)
module Attribute_names = Map.Make (String)

let svg_attribute_names =
  [ "attributeName"; "attributeType"; "baseFrequency"; "baseProfile";
    "calcMode"; "clipPathUnits"; "diffuseConstant"; "edgeMode";
    "filterUnits"; "glyphRef"; "gradientTransform"; "gradientUnits";
    "kernelMatrix"; "kernelUnitLength"; "keyPoints"; "keySplines";
    "keyTimes"; "lengthAdjust"; "limitingConeAngle"; "markerHeight";
    "markerUnits"; "markerWidth"; "maskContentUnits"; "maskUnits";
    "numOctaves"; "pathLength"; "patternContentUnits"; "patternTransform";
    "patternUnits"; "pointsAtX"; "pointsAtY"; "pointsAtZ"; "preserveAlpha";
    "preserveAspectRatio"; "primitiveUnits"; "refX"; "refY"; "repeatCount";
    "repeatDur"; "requiredExtensions"; "requiredFeatures"; "specularConstant";
    "specularExponent"; "spreadMethod"; "startOffset"; "stdDeviation";
    "stitchTiles"; "surfaceScale"; "systemLanguage"; "tableValues";
    "targetX"; "targetY"; "textLength"; "viewBox"; "viewTarget";
    "xChannelSelector"; "yChannelSelector"; "zoomAndPan" ]
  |> List.to_seq |> Seq.map (fun name -> String.lowercase_ascii name, name)
  |> Attribute_names.of_seq

let html_element (namespace, name) attributes children =
  let foreign = namespace = Markup.Ns.svg || namespace = Markup.Ns.mathml in
  let adjust ((ns, local), value) =
    let qualified = if foreign then match ns, local with
      | "xlink", ("actuate" | "arcrole" | "href" | "role" | "show" | "title" | "type") ->
        Markup.Ns.xlink, local
      | "xml", ("lang" | "space") -> Markup.Ns.xml, local
      | "", "xmlns" | "xmlns", "xlink" -> Markup.Ns.xmlns, local
      | _ -> ns, local
    else ns, local in
    let ns, local = qualified in
    let local = if ns = "" && namespace = Markup.Ns.svg then
      match Attribute_names.find_opt local svg_attribute_names with
      | Some canonical -> canonical | None -> local
    else if ns = "" && namespace = Markup.Ns.mathml && local = "definitionurl"
    then "definitionURL" else local in
    (ns, local), value
  in
  node_of_element (namespace, name) (List.map adjust attributes) children

let trees ~element signals =
  Markup.trees ~text:node_of_text ~element signals
  |> Markup.to_list

(* WORKAROUND: Markup 1.0.3 builds its named character reference table in a
   [lazy] the first time a document uses one (&amp;), and [Lazy.force] raises
   [Lazy.Undefined] when two domains force it at once. Web fetch, search,
   link preview, PDF inspection and Telegram rendering parse HTML on pool
   domains. Reading one reference here, while the program initializes on the
   main domain, builds the table before any of them runs. Root fix: Markup
   builds the table without [lazy]. *)
let () =
  Markup.string "&amp;" |> Markup.parse_html ~context:`Document |> Markup.signals |> Markup.drain

let is_hex_digit = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false

(* The last character is number 10FFFF. *)
let most_hex_digits = 6

(* WORKAROUND: Markup 1.0.3 takes a hexadecimal character number into an [int]
   without looking at its size. A number of sixteen digits becomes negative, passes
   for a character, and [Buffer] raises [Assert_failure]. HTML reads every number
   outside Unicode as U+FFFD, and Markup does so for 110000, so 110000 goes in the
   place of a number that has too many digits. Root fix: Markup refuses negative
   numbers. *)
let with_character_numbers source =
  let length = String.length source in
  let rec past ok at = if at < length && ok source.[at] then past ok (at + 1) else at in
  let fixed = Buffer.create length in
  let rec copy from at =
    match String.index_from_opt source at '&' with
    | None -> Buffer.add_substring fixed source from (length - from)
    | Some start ->
      let digits = start + 3 in
      if digits < length && source.[start + 1] = '#' && Char.lowercase_ascii source.[start + 2] = 'x'
      then (
        let first = past (Char.equal '0') digits in
        let last = past is_hex_digit first in
        if last - first > most_hex_digits
        then (
          Buffer.add_substring fixed source from (digits - from);
          Buffer.add_string fixed "110000";
          copy last last)
        else copy from last)
      else copy from (start + 1)
  in
  copy 0 0;
  Buffer.contents fixed

type html_context = Document | Body_fragment

let html_parser ~context ?encoding source =
  let context = match context with Document -> `Document | Body_fragment -> `Fragment "body" in
  source
  |> with_character_numbers
  |> Markup.string
  |> Markup.parse_html ~context ?encoding

let html_signals ~context ?encoding source =
  Markup.signals (html_parser ~context ?encoding source)

let parse_html ~context source = trees ~element:html_element (html_signals ~context source)

let parse_html_text ~context text =
  trees ~element:html_element (html_signals ~context ~encoding:Markup.Encoding.utf_8 text)

(* This limits the depth of emitted elements. The HTML parser may buffer
   a subtree internally before emitting even the first start signal. *)
let deepest_element = 100
exception Depth_limit

let bounded_depth signals =
  let depth = ref 0 in
  let check signal =
    (match signal with
     | `Start_element _ ->
       incr depth;
       if !depth > deepest_element then raise Depth_limit
     | `End_element -> decr depth
     | `Text _ | `Doctype _ | `Xml _ | `PI _ | `Comment _ -> ());
    signal in
  Markup.map check signals

let depth_problem () = Error (Printf.sprintf "elements stand more than %d deep" deepest_element)

(* A recovered DOM also contains elements the parser closed at EOF. Pair a
   parser error with its own start tag, never with another element of the
   same name. An error can be emitted before the last buffered signal. *)
module Locations = Set.Make (struct
  type t = Markup.location
  let compare = Stdlib.compare
end)

type html_limits = {
  recoveries : int;
  cpu_seconds : int;
  allocated_mib : int;
}

type html_refusal = Allocation | Cpu | Recoveries | Depth | Unclosed

let bounded_html_text ~context ~limits ~report text consume =
  let exception Budget of html_refusal in
  let errors = ref 0 in
  let start = Sys.time () and allocated = Gc.allocated_bytes () in
  let bytes = float_of_int limits.allocated_mib *. 1024. *. 1024. in
  let check () =
    if Gc.allocated_bytes () -. allocated > bytes then raise (Budget Allocation);
    if Sys.time () -. start > float_of_int limits.cpu_seconds then raise (Budget Cpu) in
  let recovery location error =
    incr errors;
    if !errors > limits.recoveries then raise (Budget Recoveries);
    check ();
    report location error in
  (* Markup may retain formatting elements until EOF, without emitting
     either errors or signals. Check while it consumes the input too. *)
  let parse () =
    let source = with_character_numbers text and cursor = ref 0 in
    let input = Markup.stream (fun () ->
      let i = !cursor in
      if i mod 1024 = 0 || i = String.length source then check ();
      if i = String.length source then None
      else (incr cursor; Some source.[i])) in
    let parser = Markup.parse_html ~context ~report:recovery ~encoding:Markup.Encoding.utf_8 input in
    let signals = Markup.signals parser |> bounded_depth |> Markup.map (fun signal -> check (); signal) in
    (* Only expose the checked stream. The source position still belongs
       to the original parser, including for buffered signals. *)
    let result = consume ~location:(fun () -> Markup.location parser) signals in
    check ();
    result in
  match parse () with
  | exception Budget why -> Error why
  | exception Depth_limit -> Error Depth
  | result -> Ok result

let parse_html_text_with_closed_element ~limits ~name ~id text =
  let selected = ref Locations.empty and unmatched = ref Locations.empty in
  let report location = function
    | `Unmatched_start_tag tag when String.equal name tag ->
      unmatched := Locations.add location !unmatched
    | _ -> () in
  let document ~location signals =
    let remember (signal : Markup.signal) =
      (match signal with
       | `Start_element ((_, tag), attributes)
         when String.equal tag name && List.assoc_opt ("", "id") attributes = Some id ->
         selected := Locations.add (location ()) !selected
       | _ -> ());
      signal in
    signals |> Markup.map remember |> trees ~element:html_element in
  match bounded_html_text ~context:`Document ~limits ~report text document with
  | Error _ as error -> error
  | Ok nodes when Locations.disjoint !selected !unmatched -> Ok nodes
  | Ok _ -> Error Unclosed

(* Reads the first element the parser opens and stops. Markup's parser takes time
   that grows faster than the input on deep or misnested markup (4.6 s for 34 KB of
   unclosed inline tags), so a caller that needs only the root does not build the
   tree. As a document, text without an html tag opens an html element of the
   parser's own at once. As a fragment, it would open with its first element, and
   the parser holds an inline one back until it closes (24 s for 68 KB). *)
let root_html_attribute key source =
  let signals = html_signals ~context:Document source in
  let rec first () =
    match Markup.next signals with
    | None -> None
    | Some (`Start_element ((_, name), attributes)) ->
      if String.equal name "html" then List.assoc_opt ("", key) attributes else None
    | Some (`End_element | `Text _ | `Doctype _ | `Xml _ | `PI _ | `Comment _) -> first ()
  in
  first ()

let html_head source =
  let signals = html_signals ~context:Document source in
  match Markup.next (Markup.elements (fun (_, name) _ -> String.equal name "head") signals) with
  | None -> []
  | Some head ->
    let children = function Element { children; _ } -> children | Text _ -> [] in
    List.concat_map children (trees ~element:html_element head)

let html_head_meta_text ~limits text =
  (* Markup discards repeated attributes. It reports the token (the name)
     at the start tag's location. An error in a value or a neighbouring
     tag must not discredit another attribute with the same name. *)
  let tokens = Hashtbl.create 8 and broken_boundary = ref false in
  let report location = function
    | `Bad_token (name, _, _) -> Hashtbl.add tokens location name
    | `Unmatched_start_tag ("template" | "noscript") | `Bad_content "noscript" ->
      broken_boundary := true
    | _ -> () in
  let recovered location attributes =
    let named token ((prefix, name), _) =
      String.equal token (if prefix = "" then name else prefix ^ ":" ^ name) in
    Hashtbl.find_all tokens location
    |> List.filter (fun token -> List.exists (named token) attributes) in
  let metadata ~location signals =
    let rec head () =
      match Markup.next signals with
      | None -> []
      | Some (`Start_element ((_, "head"), _)) -> inside (location ()) 0 []
      | Some _ -> head ()
    and inside opening depth kept =
      match (Markup.next signals : Markup.signal option) with
      | None -> List.rev kept
      | Some _ when !broken_boundary -> List.rev kept
      (* An implicit head and its first child are emitted for one token. *)
      | Some _ when location () = opening -> []
      | Some `End_element when depth = 0 -> List.rev kept
      | Some `End_element -> inside opening (depth - 1) kept
      | Some (`Start_element (((ns, "meta") as tag), attributes)) when depth = 0 && ns = Markup.Ns.html ->
        let errors = recovered (location ()) attributes in
        inside opening (depth + 1) ((html_element tag attributes [], errors) :: kept)
      | Some (`Start_element _) -> inside opening (depth + 1) kept
      | Some (`Text _ | `Doctype _ | `Xml _ | `PI _ | `Comment _) -> inside opening depth kept in
    head () in
  bounded_html_text ~context:`Document ~limits ~report text metadata

(* https://www.w3.org/TR/xml/#charsets *)
let is_xml_character character =
  match Uchar.to_int character with
  | 0x9 | 0xA | 0xD -> true
  | code -> code >= 0x20 && code <> 0xFFFE && code <> 0xFFFF

let is_xml_text text =
  let rec from at =
    at >= String.length text
    || (let decoded = String.get_utf_8_uchar text at in
        Uchar.utf_decode_is_valid decoded
        && is_xml_character (Uchar.utf_decode_uchar decoded)
        && from (at + Uchar.utf_decode_length decoded))
  in
  from 0

let rec has_xml_text = function
  | Text text -> is_xml_text text
  | Element { attributes; children; _ } ->
    List.for_all (fun (_, value) -> is_xml_text value) attributes && List.for_all has_xml_text children

(* WORKAROUND: Markup 1.0.3 compares each attribute of an element with all those
   before it, and looks a namespace up through every element around it. 32,000
   attributes took 14.8 s, and nothing can stop the parser meanwhile. The three
   podcast feeds looked at on 28 December 2026 have 6 attributes and 4 levels at
   most. Root fix: Markup looks both up in a map. *)
let most_attributes = 100

(* Before the parser runs. An attribute has one [=] outside its quotes and no [<]
   in them: the parser reports any other, and [parse_xml] ends at the first
   report. Comments, CDATA and declarations have no attributes. *)
let has_crowded_element source =
  let length = String.length source in
  let rec text at =
    match String.index_from_opt source at '<' with
    | None -> false
    | Some start -> opened (start + 1)
  and opened at =
    if at < length && (source.[at] = '!' || source.[at] = '?') then text at else tag 0 at
  and tag attributes at =
    if attributes > most_attributes then true
    else if at >= length then false
    else
      match source.[at] with
      | '<' -> opened (at + 1)
      | '>' -> text (at + 1)
      | '=' -> tag (attributes + 1) (at + 1)
      | ('"' | '\'') as quote -> value quote attributes (at + 1)
      | _ -> tag attributes (at + 1)
  and value quote attributes at =
    if at >= length then false
    else if source.[at] = '<' then opened (at + 1)
    else if source.[at] = quote then tag attributes (at + 1)
    else value quote attributes (at + 1)
  in
  text 0

(* WORKAROUND: Markup 1.0.3 writes any character number of an XML document as
   bytes, without a report. A number outside Unicode raises [Assert_failure], and a
   surrogate or a control character ends up in the text. So the exception and the
   text are looked at here. Root fix: Markup reports numbers that are not XML
   characters. *)
let parse_xml source =
  let exception Refused of string in
  let report location error = raise (Refused (Markup.Error.to_string ~location error)) in
  let bad_number = "a character number is not an XML character" in
  if has_crowded_element source then
    Error (Printf.sprintf "an element has more than %d attributes" most_attributes)
  else
    match source |> Markup.string |> Markup.parse_xml ~report ~encoding:Markup.Encoding.utf_8
      |> Markup.signals |> bounded_depth |> trees ~element:node_of_element with
    | exception Depth_limit -> depth_problem ()
    | exception Assert_failure _ -> Error bad_number
    | exception Refused why -> Error why
    | document -> if List.for_all has_xml_text document then Ok document else Error bad_number

let text_content node =
  let text = Buffer.create 256 in
  let rec add = function
    | Text value -> Buffer.add_string text value
    | Element { children; _ } -> List.iter add children
  in
  add node;
  Buffer.contents text

let attribute key = function
  | Text _ -> None
  | Element { attributes; _ } -> List.assoc_opt ("", key) attributes

let to_xml node =
  let first_error = ref None in
  let report _ error =
    if Option.is_none !first_error then
      first_error := Some (Markup.Error.to_string error)
  in
  let xml_node = function
    | Text value -> `Text value
    | Element { namespace; name; attributes; children } ->
      (* A detached root may have inherited its declarations. Reconstruct
         declarations from expanded names at each element, including xmlns=""
         when leaving a default namespace. XML's own prefix is predefined. *)
      let attributes = List.filter (fun ((ns, _), _) -> ns <> Markup.Ns.xmlns) attributes in
      let namespaces = attributes |> List.filter_map (fun ((ns, _), _) ->
        if ns = "" || ns = Markup.Ns.xml then None else Some ns)
        |> List.sort_uniq String.compare in
      let declarations = namespaces |> List.mapi (fun index ns ->
        (Markup.Ns.xmlns, "ns" ^ string_of_int (index + 1)), ns) in
      let attributes = ((Markup.Ns.xmlns, "xmlns"), namespace)
        :: declarations @ attributes in
      `Element ((namespace, name), attributes, children)
  in
  let source = node |> Markup.from_tree xml_node |> Markup.write_xml ~report
    |> Markup.to_string in
  match !first_error with None -> Ok source | Some detail -> Error detail

let rec elements_named name nodes =
  List.concat_map
    (function
      | Text _ -> []
      | (Element element as node) ->
        let nested = elements_named name element.children in
        if String.equal element.name name then node :: nested else nested)
    nodes

let rec first_element_named name = function
  | [] -> None
  | Text _ :: rest -> first_element_named name rest
  | (Element element as node) :: rest ->
    if String.equal element.name name
    then Some node
    else (
      match first_element_named name element.children with
      | Some _ as found -> found
      | None -> first_element_named name rest)

let html_space_tokens value =
  let is_html_space = function
    | ' ' | '\t' | '\n' | '\012' | '\r' -> true
    | _ -> false
  in
  let buffer = Buffer.create 16 in
  let tokens = ref [] in
  let flush () =
    if Buffer.length buffer > 0
    then (
      tokens := Buffer.contents buffer :: !tokens;
      Buffer.clear buffer)
  in
  String.iter
    (fun character ->
       if is_html_space character then flush () else Buffer.add_char buffer character)
    value;
  flush ();
  List.rev !tokens
