type t =
  | Html
  | Markdown
  | Document of Export_format.t
[@@deriving enumerate]

let html_token = "html"
let markdown_token = "markdown"

let to_string = function
  | Html -> html_token
  | Markdown -> markdown_token
  | Document format -> Export_format.to_string format
;;

let of_string raw =
  if String.equal raw html_token
  then Some Html
  else if String.equal raw markdown_token
  then Some Markdown
  else Option.map (fun format -> Document format) (Export_format.of_string raw)
;;

let extension = function
  | Html -> ".html"
  | Markdown -> Text_format.extension Text_format.Markdown
  | Document format -> Export_format.extension format
;;

let output_filename format = "export" ^ extension format

let content_type = function
  | Html -> "text/html; charset=utf-8"
  | Markdown -> "text/markdown; charset=utf-8"
  | Document format -> Document_format.wire_mime (Export_format.to_document_format format)
;;
