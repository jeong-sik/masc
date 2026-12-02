type t =
  | Docx
  | Pptx
  | Pdf
  | Xlsx
  | Hwpx
[@@deriving enumerate]

let equal a b =
  match a, b with
  | Docx, Docx | Pptx, Pptx | Pdf, Pdf | Xlsx, Xlsx | Hwpx, Hwpx -> true
  | Docx, (Pptx | Pdf | Xlsx | Hwpx)
  | Pptx, (Docx | Pdf | Xlsx | Hwpx)
  | Pdf, (Docx | Pptx | Xlsx | Hwpx)
  | Xlsx, (Docx | Pptx | Pdf | Hwpx)
  | Hwpx, (Docx | Pptx | Pdf | Xlsx) -> false
;;

let to_string = function
  | Docx -> "docx"
  | Pptx -> "pptx"
  | Pdf -> "pdf"
  | Xlsx -> "xlsx"
  | Hwpx -> "hwpx"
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
;;

let extension format = Document_format.extension (to_document_format format)

let output_filename format = "export" ^ extension format
