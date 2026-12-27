module Foundation = Design_studio_foundation
module Reply = Design_studio_reply

type t =
  | Facet of Foundation.facet
  | Build
  | Content

let all = List.map (fun facet -> Facet facet) Foundation.facets @ [ Build; Content ]

let text = function
  | Facet facet -> Foundation.facet_text facet
  | Build -> "build"
  | Content -> "content"

let in_words aspects = Reply.listed (List.map text aspects)

let word = Argument_shape.one_of (List.map (fun aspect -> text aspect, aspect) all)

let label = function
  | Facet Foundation.Colour -> "색"
  | Facet Type -> "글자체"
  | Facet Scale -> "글자 크기"
  | Facet Space -> "여백"
  | Facet Shape -> "모양"
  | Facet Motion -> "움직임"
  | Build -> "배치"
  | Content -> "내용"
