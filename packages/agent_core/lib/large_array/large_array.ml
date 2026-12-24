(* [Array.of_list] makes its array filled with the first item. An array of
   more than 256 words (the runtime's Max_young_wosize) starts in the major
   heap, and the runtime will not fill it with a value still in the minor
   heap: it collects the minor heap first, which stops every domain.
   [Array.concat] copies item by item instead, so pieces the minor heap can
   hold are joined without a collection. *)
let largest_minor_array = 256

let rec pieces = function
  | [] -> []
  | items ->
    let piece = Array.of_list (List.take largest_minor_array items) in
    piece :: pieces (List.drop largest_minor_array items)
;;

let of_list items = Array.concat (pieces items)
