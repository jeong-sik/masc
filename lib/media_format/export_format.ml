type t =
  | Docx
  | Pptx
  | Pdf
  | Xlsx
  | Hwpx
  | Hwp
[@@deriving enumerate]

let to_string = function
  | Docx -> "docx"
  | Pptx -> "pptx"
  | Pdf -> "pdf"
  | Xlsx -> "xlsx"
  | Hwpx -> "hwpx"
  | Hwp -> "hwp"
;;

let of_string raw =
  List.find_opt (fun format -> String.equal (to_string format) raw) all
;;

let to_document_format = function
  | Docx -> Document_format.Docx
  | Pptx -> Document_format.Pptx
  | Pdf -> Document_format.Pdf
  | Xlsx -> Document_format.Xlsx
  | Hwpx -> Document_format.Hwpx
  | Hwp -> Document_format.Hwp
;;

let extension format = Document_format.extension (to_document_format format)

let output_filename format = "export" ^ extension format
